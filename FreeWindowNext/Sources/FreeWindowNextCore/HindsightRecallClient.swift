import Foundation

/// Configuration for read-only Hindsight standard REST recall (`POST /v1/default/banks/{bank}/memories/recall`).
/// Strictly read-only: never exposes `retain` or any mutating endpoint.
public struct HindsightClientConfig: Equatable {
    public static let defaultBaseURL = "http://127.0.0.1:18888"
    public static let defaultBankID = "personal"
    public static let defaultTimeoutSeconds: TimeInterval = 2.5

    public let baseURL: String
    public let bankID: String
    public let apiToken: String?
    public let timeoutSeconds: TimeInterval
    public let enabled: Bool

    public init(
        baseURL: String = defaultBaseURL,
        bankID: String = defaultBankID,
        apiToken: String? = nil,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        enabled: Bool = true
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let trimmedBank = bankID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bankID = trimmedBank.isEmpty ? Self.defaultBankID : trimmedBank
        let trimmedToken = apiToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiToken = (trimmedToken?.isEmpty == false) ? trimmedToken : nil
        self.timeoutSeconds = max(0.2, min(10.0, timeoutSeconds))
        self.enabled = enabled
    }

    public var recallURL: URL? {
        guard !baseURL.isEmpty,
              let encodedBank = bankID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(baseURL)/v1/default/banks/\(encodedBank)/memories/recall"),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    /// Resolves Hindsight REST configuration with priority:
    /// env (`HINDSIGHT_BASE_URL` / `HINDSIGHT_BANK` / `HINDSIGHT_API_TOKEN`) -> AppConfig -> local `~/.hindsight/{coding-agent,cursor}.json` (read-only).
    /// Never logs or exposes token values.
    public static func resolve(
        appConfig: AppConfig? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hindsightDirectory: URL? = nil
    ) -> HindsightClientConfig {
        let disabledFlag = (environment["HINDSIGHT_DISABLED"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enabledFromEnv = !(disabledFlag == "1" || disabledFlag == "true" || disabledFlag == "yes")
        let enabledFromCfg = appConfig?.hindsightRecallEnabled ?? true
        let enabled = enabledFromEnv && enabledFromCfg

        let dir = hindsightDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hindsight", isDirectory: true)
        let localAgentCfg = readJSONDict(dir.appendingPathComponent("coding-agent.json"))
        let localCursorCfg = readJSONDict(dir.appendingPathComponent("cursor.json"))

        let baseURL = firstNonEmpty([
            environment["HINDSIGHT_BASE_URL"],
            appConfig?.hindsightBaseURL,
            localAgentCfg?["apiUrl"] as? String,
            localCursorCfg?["hindsightApiUrl"] as? String,
            defaultBaseURL,
        ]) ?? defaultBaseURL

        let bankID = firstNonEmpty([
            environment["HINDSIGHT_BANK"],
            appConfig?.hindsightBank,
            localAgentCfg?["bankId"] as? String,
            localCursorCfg?["bankId"] as? String,
            defaultBankID,
        ]) ?? defaultBankID

        let token = firstNonEmpty([
            environment["HINDSIGHT_API_TOKEN"],
            localAgentCfg?["apiToken"] as? String,
            localCursorCfg?["hindsightApiToken"] as? String,
        ])

        var timeout = defaultTimeoutSeconds
        if let rawTimeout = environment["HINDSIGHT_TIMEOUT_SECONDS"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Double(rawTimeout), parsed > 0 {
            timeout = parsed
        }

        return HindsightClientConfig(
            baseURL: baseURL,
            bankID: bankID,
            apiToken: token,
            timeoutSeconds: timeout,
            enabled: enabled
        )
    }

    private static func readJSONDict(_ url: URL) -> [String: Any]? {
        guard FileManager.default.isReadableFile(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        for v in values {
            if let s = v?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return nil
    }
}

/// Sanitized outcome of a read-only Hindsight recall call.
public struct HindsightRecallOutcome: Equatable {
    public let used: Bool
    public let snippets: [String]
    public let hits: Int
    public let latencyMs: Int
    public let httpStatus: Int?
    public let errorKind: String?

    public init(
        used: Bool,
        snippets: [String] = [],
        hits: Int = 0,
        latencyMs: Int = 0,
        httpStatus: Int? = nil,
        errorKind: String? = nil
    ) {
        self.used = used
        self.snippets = snippets
        self.hits = hits
        self.latencyMs = latencyMs
        self.httpStatus = httpStatus
        self.errorKind = errorKind
    }

    /// Strictly sanitized metadata safe for JSONL logs (never includes recall text or tokens).
    public func metadataLogPayload() -> [String: String] {
        var dict: [String: String] = [
            "hindsight_used": used ? "true" : "false",
            "hindsight_latency_ms": String(latencyMs),
            "hindsight_hits": String(hits),
        ]
        if let httpStatus {
            dict["hindsight_http_status"] = String(httpStatus)
        }
        if let errorKind, !errorKind.isEmpty {
            dict["hindsight_error_kind"] = errorKind
        }
        return dict
    }
}

/// Direct-connect URLSession helper that explicitly bypasses macOS system proxies for localhost and `*.woa.com`.
public enum DirectHTTPPolicy {
    public static func shouldBypassProxy(for url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return false }
        if host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" {
            return true
        }
        if host == "woa.com" || host.hasSuffix(".woa.com") {
            return true
        }
        return false
    }

    public static func makeSessionConfiguration(
        timeout: TimeInterval,
        bypassProxy: Bool
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        if bypassProxy {
            cfg.connectionProxyDictionary = [:]
        }
        return cfg
    }
}

/// Asynchronous, read-only Hindsight standard REST recall client (<= 2.5s default hard timeout, proxy-bypassing).
public final class HindsightRecallClient {
    public typealias HTTPTransport = (
        _ request: URLRequest,
        _ timeout: TimeInterval,
        _ completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> Void

    public static let defaultMaxTokens = 400
    public static let defaultMaxSnippets = 3
    public static let defaultMaxSnippetLength = 120

    private let configProvider: () -> HindsightClientConfig
    private let transport: HTTPTransport

    public init(
        config: HindsightClientConfig? = nil,
        configProvider: (() -> HindsightClientConfig)? = nil,
        transport: HTTPTransport? = nil
    ) {
        if let explicit = config {
            self.configProvider = { explicit }
        } else if let provider = configProvider {
            self.configProvider = provider
        } else {
            self.configProvider = { HindsightClientConfig.resolve() }
        }
        self.transport = transport ?? Self.defaultDirectHTTPTransport
    }

    public static func defaultDirectHTTPTransport(
        request: URLRequest,
        timeout: TimeInterval,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) {
        let cfg = DirectHTTPPolicy.makeSessionConfiguration(timeout: timeout, bypassProxy: true)
        let session = URLSession(configuration: cfg)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            completion(data, response as? HTTPURLResponse, error)
        }.resume()
    }

    public static func buildRecallRequestBody(
        query: String,
        maxTokens: Int = defaultMaxTokens,
        budget: String = "low",
        types: [String] = ["experience", "observation"]
    ) -> [String: Any] {
        [
            "query": query,
            "types": types,
            "budget": budget,
            "max_tokens": max(64, min(1500, maxTokens)),
        ]
    }

    /// Parses and strictly sanitizes Hindsight `RecallResponse` (`results[].text`), capping length and count.
    public static func parseSanitizedSnippets(
        from data: Data,
        maxSnippets: Int = defaultMaxSnippets,
        maxSnippetLength: Int = defaultMaxSnippetLength
    ) -> [String]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return nil
        }
        var snippets: [String] = []
        var seen: Set<String> = []
        for item in results {
            guard let rawText = item["text"] as? String else { continue }
            let collapsed = rawText
                .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !collapsed.isEmpty else { continue }
            let safe = BreakContextSanitizer.redactSensitivePatterns(collapsed)
            let clipped = BreakContextSanitizer.truncate(safe, maxLength: maxSnippetLength)
            let dedupKey = clipped.lowercased()
            guard clipped.count >= 4, seen.insert(dedupKey).inserted else { continue }
            snippets.append(clipped)
            if snippets.count >= maxSnippets {
                break
            }
        }
        return snippets
    }

    /// Executes one asynchronous read-only recall against `POST /v1/default/banks/{bank}/memories/recall`.
    /// Never blocks UI and always invokes `completion` with a safe outcome (falling back cleanly on any error).
    public func recall(
        query: String,
        maxTokens: Int = defaultMaxTokens,
        maxSnippets: Int = defaultMaxSnippets,
        timeoutSeconds: TimeInterval? = nil,
        completion: @escaping (HindsightRecallOutcome) -> Void
    ) {
        let startedAt = Date()
        let cfg = configProvider()
        let cleanQuery = BreakContextSanitizer.sanitizeWindowTitle(query, maxLength: 140)

        func finishFailure(httpStatus: Int? = nil, errorKind: String) {
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            completion(
                HindsightRecallOutcome(
                    used: false,
                    snippets: [],
                    hits: 0,
                    latencyMs: ms,
                    httpStatus: httpStatus,
                    errorKind: errorKind
                )
            )
        }

        guard cfg.enabled else {
            finishFailure(errorKind: "disabled")
            return
        }
        guard !cleanQuery.isEmpty else {
            finishFailure(errorKind: "empty_query")
            return
        }
        guard let url = cfg.recallURL else {
            finishFailure(errorKind: "invalid_url")
            return
        }

        let effectiveTimeout = max(0.2, min(10.0, timeoutSeconds ?? cfg.timeoutSeconds))
        let body = Self.buildRecallRequestBody(query: cleanQuery, maxTokens: maxTokens)
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            finishFailure(errorKind: "encode_error")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = effectiveTimeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = cfg.apiToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = httpBody

        transport(req, effectiveTimeout) { data, http, error in
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            if let err = error as NSError? {
                let kind = (err.code == NSURLErrorTimedOut) ? "timeout" : "network_error"
                completion(HindsightRecallOutcome(used: false, latencyMs: ms, errorKind: kind))
                return
            }
            guard let http else {
                completion(HindsightRecallOutcome(used: false, latencyMs: ms, errorKind: "invalid_response"))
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
                completion(HindsightRecallOutcome(used: false, latencyMs: ms, httpStatus: http.statusCode, errorKind: kind))
                return
            }
            guard let data,
                  let snippets = Self.parseSanitizedSnippets(from: data, maxSnippets: maxSnippets) else {
                completion(HindsightRecallOutcome(used: false, latencyMs: ms, httpStatus: http.statusCode, errorKind: "parse_error"))
                return
            }
            if snippets.isEmpty {
                completion(HindsightRecallOutcome(used: false, snippets: [], hits: 0, latencyMs: ms, httpStatus: http.statusCode, errorKind: "empty_results"))
                return
            }
            completion(
                HindsightRecallOutcome(
                    used: true,
                    snippets: snippets,
                    hits: snippets.count,
                    latencyMs: ms,
                    httpStatus: http.statusCode,
                    errorKind: nil
                )
            )
        }
    }
}
