import Foundation
import Security
import FreeWindowNextCore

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
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        SecItemAdd(addQuery as CFDictionary, nil)
    }
}

/// OpenAI Chat Completions client with <= 8s hard timeout and strict sanitized-only input (B5).
final class OpenAIAdvisorClient {
    /// Resolve API key in Finder-safe order (never relies on .zshrc):
    /// 1. Keychain -> 2. ~/.freewindow/config.json (0600) -> 3. ProcessInfo env (if launched from terminal)
    static func resolveAPIKey(config: AppConfig) -> String? {
        if let kc = KeychainSecretStore.readAPIKey(), !kc.isEmpty { return kc }
        if let cfgKey = config.openAIApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !cfgKey.isEmpty {
            return cfgKey
        }
        if let envKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envKey.isEmpty {
            return envKey
        }
        return nil
    }

    static func fetchAdvice(
        stats: PhaseStats,
        config: AppConfig,
        timeoutSeconds: TimeInterval = 8.0,
        completion: @escaping (_ advice: String, _ usedAI: Bool) -> Void
    ) {
        guard let apiKey = resolveAPIKey(config: config), !apiKey.isEmpty else {
            DispatchQueue.main.async {
                completion(stats.localFallbackAdvice(), false)
            }
            return
        }

        let base = config.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            DispatchQueue.main.async {
                completion(stats.localFallbackAdvice(), false)
            }
            return
        }

        let sanitizedSummary = stats.sanitizedPromptPayload()
        let body: [String: Any] = [
            "model": config.openAIModel.isEmpty ? "gpt-4o-mini" : config.openAIModel,
            "temperature": 0.4,
            "max_tokens": 160,
            "messages": [
                [
                    "role": "system",
                    "content": "你是简洁温和的专注与健康助手。根据用户刚刚结束的一轮45分钟脱敏专注统计，用2-3句中文给出客观简短的复盘与下轮可执行建议（不超过90字），不要说教。"
                ],
                [
                    "role": "user",
                    "content": sanitizedSummary
                ]
            ]
        ]

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            DispatchQueue.main.async { completion(stats.localFallbackAdvice(), false) }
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
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any],
                  let content = msg["content"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                DispatchQueue.main.async {
                    completion(stats.localFallbackAdvice(), false)
                }
                return
            }
            DispatchQueue.main.async {
                completion(content.trimmingCharacters(in: .whitespacesAndNewlines), true)
            }
        }.resume()
    }
}
