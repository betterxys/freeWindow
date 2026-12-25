import Foundation
import Security
import FreeWindowNextCore

struct OpenAIAdviceResult {
    let advice: String
    let usedAI: Bool
    let latencyMs: Int
    let httpStatus: Int?
    let errorKind: String?
    let model: String
}

enum KeychainSecretStore {
    private static let service = "com.freewindow.next"
    private static let account = "openai_api_key"

    static func readAPIKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            return nil
        }
        return key
    }

    static func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteAPIKey()
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func deleteAPIKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// OpenAI Chat Completions client with <= 8s hard timeout and strict sanitized-only input (B5).
final class OpenAIAdvisorClient {
    /// Unified cross-process key resolution order (matches scripts/nightly_review.py, avoids launchd Keychain prompts):
    /// 1. ~/.freewindow/next-config.json (0600) -> 2. OPENAI_API_KEY env -> 3. Keychain fallback
    static func resolveAPIKey(config: AppConfig) -> String? {
        if let cfgKey = config.openAIApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !cfgKey.isEmpty {
            return cfgKey
        }
        if let envKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envKey.isEmpty {
            return envKey
        }
        if let kc = KeychainSecretStore.readAPIKey(), !kc.isEmpty { return kc }
        return nil
    }

    static func fetchAdvice(
        stats: PhaseStats,
        config: AppConfig,
        timeoutSeconds: TimeInterval = 8.0,
        completion: @escaping (OpenAIAdviceResult) -> Void
    ) {
        let model = config.openAIModel.isEmpty ? "gpt-4o-mini" : config.openAIModel
        let startedAt = Date()

        func finishFallback(httpStatus: Int? = nil, errorKind: String) {
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let res = OpenAIAdviceResult(
                advice: stats.localFallbackAdvice(),
                usedAI: false,
                latencyMs: ms,
                httpStatus: httpStatus,
                errorKind: errorKind,
                model: model
            )
            DispatchQueue.main.async { completion(res) }
        }

        guard let apiKey = resolveAPIKey(config: config), !apiKey.isEmpty else {
            finishFallback(errorKind: "no_api_key")
            return
        }

        let base = config.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            finishFallback(errorKind: "invalid_url")
            return
        }

        let sanitizedSummary = stats.sanitizedPromptPayload()
        let body: [String: Any] = [
            "model": model,
            "temperature": 0.4,
            "max_tokens": 160,
            "messages": [
                [
                    "role": "system",
                    "content": "你是简洁温和的专注与健康助手。根据用户刚刚结束的一轮脱敏专注统计，用2-3句中文给出客观简短的复盘与下轮可执行建议（不超过90字），不要说教。"
                ],
                [
                    "role": "user",
                    "content": sanitizedSummary
                ]
            ]
        ]

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            finishFallback(errorKind: "encode_error")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = min(8.0, timeoutSeconds)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = httpBody

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = min(8.0, timeoutSeconds)
        sessionCfg.timeoutIntervalForResource = min(8.0, timeoutSeconds)
        let session = URLSession(configuration: sessionCfg)

        session.dataTask(with: req) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            if let err = error as NSError? {
                let kind = (err.code == NSURLErrorTimedOut) ? "timeout" : "network_error"
                finishFallback(errorKind: kind)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                finishFallback(errorKind: "invalid_response")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let kind: String
                switch http.statusCode {
                case 401, 403: kind = "http_auth"
                case 429: kind = "http_rate_limit"
                case 500..<600: kind = "http_5xx"
                default: kind = "http_\(http.statusCode)"
                }
                finishFallback(httpStatus: http.statusCode, errorKind: kind)
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any],
                  let content = msg["content"] as? String else {
                finishFallback(httpStatus: http.statusCode, errorKind: "parse_error")
                return
            }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                finishFallback(httpStatus: http.statusCode, errorKind: "empty_content")
                return
            }
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let res = OpenAIAdviceResult(
                advice: trimmed,
                usedAI: true,
                latencyMs: ms,
                httpStatus: http.statusCode,
                errorKind: nil,
                model: model
            )
            DispatchQueue.main.async { completion(res) }
        }.resume()
    }
}
