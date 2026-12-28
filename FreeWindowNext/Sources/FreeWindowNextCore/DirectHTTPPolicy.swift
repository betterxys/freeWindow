import Foundation

/// Sanitized classification of a Swift transport / URLSession error suitable for JSONL logs.
/// Never carries URLs, headers, API keys, or localized descriptions that might leak host/path details.
public struct DirectHTTPErrorClassification: Equatable {
    /// Coarse error category (`"timeout"` or `"network_error"`) for backward-compatible dashboards.
    public let errorKind: String
    /// Specific sanitized error code (e.g. `"timedOut"`, `"secureConnectionFailed"`, `"cannotFindHost"`).
    public let urlErrorCode: String
    /// Optional underlying CFStream / SecureTransport code (e.g. `-9836` for `errSSLBadProtocolVersion`).
    public let cfStreamErrorCode: Int?

    public init(errorKind: String, urlErrorCode: String, cfStreamErrorCode: Int? = nil) {
        self.errorKind = errorKind
        self.urlErrorCode = urlErrorCode
        self.cfStreamErrorCode = cfStreamErrorCode
    }

    /// Compact telemetry string combining `urlErrorCode` and optional CFStream code (e.g. `"secureConnectionFailed(cf_-9836)"`).
    public var telemetryCode: String {
        if let cf = cfStreamErrorCode {
            return "\(urlErrorCode)(cf_\(cf))"
        }
        return urlErrorCode
    }
}

/// Classifies `URLError` / `NSError` instances into sanitized telemetry codes and decides
/// when to fall back from `URLSession` to system-signed `/usr/bin/curl`.
public enum DirectHTTPErrorClassifier {
    public static func classify(_ error: Error) -> DirectHTTPErrorClassification {
        let nsErr = error as NSError
        let cfCode = extractCFStreamErrorCode(from: nsErr)

        if nsErr.domain == NSURLErrorDomain {
            let codeName = urlErrorCodeName(nsErr.code)
            let kind = (nsErr.code == NSURLErrorTimedOut) ? "timeout" : "network_error"
            return DirectHTTPErrorClassification(
                errorKind: kind,
                urlErrorCode: codeName,
                cfStreamErrorCode: cfCode
            )
        }

        let safeDomain = nsErr.domain
            .replacingOccurrences(of: #"[^A-Za-z0-9_.]"#, with: "_", options: .regularExpression)
            .prefix(32)
        let domainPart = safeDomain.isEmpty ? "unknown" : String(safeDomain)
        return DirectHTTPErrorClassification(
            errorKind: "network_error",
            urlErrorCode: "\(domainPart)_\(nsErr.code)",
            cfStreamErrorCode: cfCode
        )
    }

    /// Maps `NSURLError*` integer codes to concise, readable, sanitized telemetry names.
    public static func urlErrorCodeName(_ code: Int) -> String {
        switch code {
        case NSURLErrorTimedOut:
            return "timedOut"
        case NSURLErrorCannotFindHost:
            return "cannotFindHost"
        case NSURLErrorCannotConnectToHost:
            return "cannotConnectToHost"
        case NSURLErrorNetworkConnectionLost:
            return "networkConnectionLost"
        case NSURLErrorDNSLookupFailed:
            return "dnsLookupFailed"
        case NSURLErrorNotConnectedToInternet:
            return "notConnectedToInternet"
        case NSURLErrorSecureConnectionFailed:
            return "secureConnectionFailed"
        case NSURLErrorServerCertificateHasBadDate:
            return "serverCertificateHasBadDate"
        case NSURLErrorServerCertificateUntrusted:
            return "serverCertificateUntrusted"
        case NSURLErrorServerCertificateHasUnknownRoot:
            return "serverCertificateHasUnknownRoot"
        case NSURLErrorServerCertificateNotYetValid:
            return "serverCertificateNotYetValid"
        case NSURLErrorClientCertificateRejected:
            return "clientCertificateRejected"
        case NSURLErrorClientCertificateRequired:
            return "clientCertificateRequired"
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "appTransportSecurityRequiresSecureConnection"
        case NSURLErrorCancelled:
            return "cancelled"
        case NSURLErrorBadServerResponse:
            return "badServerResponse"
        case NSURLErrorZeroByteResource:
            return "zeroByteResource"
        case NSURLErrorCannotLoadFromNetwork:
            return "cannotLoadFromNetwork"
        case NSURLErrorInternationalRoamingOff:
            return "internationalRoamingOff"
        case NSURLErrorDataNotAllowed:
            return "dataNotAllowed"
        default:
            return "url_error_\(code)"
        }
    }

    /// Detects corporate Zero-Trust Network Extension (e.g. Tencent iOA `NGNAppProxyEx`) TLS rejection of
    /// locally compiled / ad-hoc signed binaries, where the transparent proxy writes plaintext HTTP 403
    /// onto port 443 and BoringSSL fails with `NSURLErrorSecureConnectionFailed (-1200)` + `errSSLBadProtocolVersion (-9836)`.
    public static func shouldFallbackToSystemCurl(error: Error, for url: URL?) -> Bool {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty,
              !DirectHTTPPolicy.isLoopbackHost(host) else {
            return false
        }

        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain else {
            return false
        }

        let cfCode = extractCFStreamErrorCode(from: nsErr)
        if nsErr.code == NSURLErrorSecureConnectionFailed {
            // `-9836` (errSSLBadProtocolVersion) / `-9806` (errSSLClosedAbort) / `-9847` (errSSLRecordOverflow)
            // or any secureConnectionFailed on an intranet direct-bypass host (`*.woa.com`).
            if cfCode == -9836 || cfCode == -9806 || cfCode == -9847 || DirectHTTPPolicy.shouldBypassProxy(for: url) {
                return true
            }
        }
        if DirectHTTPPolicy.shouldBypassProxy(for: url) && (
            nsErr.code == NSURLErrorServerCertificateUntrusted
                || nsErr.code == NSURLErrorServerCertificateHasUnknownRoot
                || nsErr.code == NSURLErrorAppTransportSecurityRequiresSecureConnection
        ) {
            return true
        }
        return false
    }

    public static func extractCFStreamErrorCode(from error: NSError) -> Int? {
        if let num = error.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber {
            return num.intValue
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            if let num = underlying.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber {
                return num.intValue
            }
            if let num = underlying.userInfo["_kCFNetworkCFStreamSSLErrorOriginalValue"] as? NSNumber {
                return num.intValue
            }
        }
        return nil
    }
}

/// Direct-connect URLSession helper that explicitly bypasses macOS system proxies for localhost and `*.woa.com`.
public enum DirectHTTPPolicy {
    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]"
    }

    public static func shouldBypassProxy(for url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return false }
        if isLoopbackHost(host) {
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
            // Empirically verified via URLSessionTaskMetrics on macOS: empty dict `[:]` genuinely
            // disables system HTTP/HTTPS proxies (`isProxyConnection == false`).
            cfg.connectionProxyDictionary = [:]
        }
        return cfg
    }
}

/// Shared direct HTTP transport for FreeWindowNext Swift clients.
/// Uses `URLSession` with `DirectHTTPPolicy` by default, and transparently falls back to Apple-signed
/// `/usr/bin/curl` (passing headers via an ephemeral `0600` config file, never in argv) when a corporate
/// Zero-Trust Network Extension rejects ad-hoc signed binaries during TLS handshake (`-1200 / -9836`).
public enum DirectHTTPTransport {
    public typealias CurlExecutor = (
        _ request: URLRequest,
        _ timeout: TimeInterval,
        _ bypassProxy: Bool,
        _ completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> Void

    private static let cacheLock = NSLock()
    private static var curlFallbackHosts: Set<String> = []
    private static let curlQueue = DispatchQueue(label: "com.freewindow.next.direct-http-curl", qos: .utility, attributes: .concurrent)
    private static let statusMarker = "\n__FW_CURL_HTTP_STATUS__:"

    public static func resetFallbackHostCache() {
        cacheLock.lock()
        curlFallbackHosts.removeAll()
        cacheLock.unlock()
    }

    public static func isHostUsingCurlFallback(_ host: String) -> Bool {
        let key = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return curlFallbackHosts.contains(key)
    }

    private static func markHostForCurlFallback(_ host: String) {
        let key = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        cacheLock.lock()
        curlFallbackHosts.insert(key)
        cacheLock.unlock()
    }

    public static func perform(
        request: URLRequest,
        timeout: TimeInterval,
        bypassProxy: Bool? = nil,
        session: URLSession? = nil,
        curlExecutor: CurlExecutor? = nil,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) {
        let effectiveBypass = bypassProxy ?? DirectHTTPPolicy.shouldBypassProxy(for: request.url)

        // Respect explicitly injected mock/custom URLSession in unit tests.
        if let providedSession = session {
            providedSession.dataTask(with: request) { data, response, error in
                completion(data, response as? HTTPURLResponse, error)
            }.resume()
            return
        }

        let execCurl = curlExecutor ?? Self.executeViaSystemCurl
        if let url = request.url,
           url.scheme?.lowercased() == "https",
           let host = url.host?.lowercased(),
           !DirectHTTPPolicy.isLoopbackHost(host),
           isHostUsingCurlFallback(host) {
            execCurl(request, timeout, effectiveBypass, completion)
            return
        }

        let cfg = DirectHTTPPolicy.makeSessionConfiguration(timeout: timeout, bypassProxy: effectiveBypass)
        let ephemeralSession = URLSession(configuration: cfg)
        ephemeralSession.dataTask(with: request) { data, response, error in
            defer { ephemeralSession.finishTasksAndInvalidate() }
            if let error, DirectHTTPErrorClassifier.shouldFallbackToSystemCurl(error: error, for: request.url) {
                if let host = request.url?.host {
                    markHostForCurlFallback(host)
                }
                execCurl(request, timeout, effectiveBypass, completion)
                return
            }
            completion(data, response as? HTTPURLResponse, error)
        }.resume()
    }

    /// Escapes a string value for a `curl -K` config file double-quoted parameter.
    public static func escapeCurlConfigValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    /// Builds sanitized curl `-K` config contents so Authorization headers never appear in `ps` argv.
    public static func buildCurlConfigContent(for request: URLRequest) -> String? {
        guard let urlString = request.url?.absoluteString, !urlString.isEmpty else {
            return nil
        }
        var lines: [String] = []
        lines.append("url = \"\(escapeCurlConfigValue(urlString))\"")
        let method = (request.httpMethod ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        lines.append("request = \"\(escapeCurlConfigValue(method))\"")
        if let headers = request.allHTTPHeaderFields {
            for key in headers.keys.sorted() {
                if let value = headers[key] {
                    lines.append("header = \"\(escapeCurlConfigValue("\(key): \(value)"))\"")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func parseCurlStdoutWithStatusMarker(_ rawData: Data) -> (body: Data, statusCode: Int)? {
        guard let markerData = statusMarker.data(using: .utf8),
              let range = rawData.range(of: markerData, options: .backwards) else {
            return nil
        }
        let body = rawData.subdata(in: 0..<range.lowerBound)
        let statusSlice = rawData.subdata(in: range.upperBound..<rawData.count)
        guard let statusText = String(data: statusSlice, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let code = Int(statusText),
              code >= 100 && code <= 599 else {
            return nil
        }
        return (body, code)
    }

    public static func mapCurlExitCodeToURLError(_ exitCode: Int32) -> URLError {
        switch exitCode {
        case 6:
            return URLError(.cannotFindHost)
        case 7:
            return URLError(.cannotConnectToHost)
        case 28:
            return URLError(.timedOut)
        case 35, 51, 53, 54, 58, 59, 60, 66, 77, 80, 83, 90, 91:
            return URLError(.secureConnectionFailed)
        case 52, 55, 56:
            return URLError(.networkConnectionLost)
        default:
            return URLError(.cannotLoadFromNetwork)
        }
    }

    public static func executeViaSystemCurl(
        request: URLRequest,
        timeout: TimeInterval,
        bypassProxy: Bool,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) {
        let curlPath = "/usr/bin/curl"
        guard let url = request.url,
              FileManager.default.isExecutableFile(atPath: curlPath),
              let configContent = buildCurlConfigContent(for: request) else {
            completion(nil, nil, URLError(.cannotLoadFromNetwork))
            return
        }

        let clampedTimeout = max(0.5, min(60.0, timeout))
        let connectTimeout = min(5.0, clampedTimeout)

        curlQueue.async {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("fw-curl-\(UUID().uuidString).cfg")
            guard let cfgData = configContent.data(using: .utf8),
                  FileManager.default.createFile(
                    atPath: tempURL.path,
                    contents: cfgData,
                    attributes: [.posixPermissions: 0o600]
                  ) else {
                completion(nil, nil, URLError(.cannotLoadFromNetwork))
                return
            }
            defer {
                try? Data().write(to: tempURL, options: .atomic)
                try? FileManager.default.removeItem(at: tempURL)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: curlPath)

            var args: [String] = [
                "--silent",
                "--show-error",
                "--disable",
                "--max-time", String(format: "%.2f", clampedTimeout),
                "--connect-timeout", String(format: "%.2f", connectTimeout),
                "--config", tempURL.path,
                "--write-out", statusMarker + "%{http_code}",
            ]
            if bypassProxy {
                args.append(contentsOf: ["--noproxy", "*"])
            }
            let hasBody = (request.httpBody != nil && !(request.httpBody?.isEmpty ?? true))
            if hasBody {
                args.append(contentsOf: ["--data-binary", "@-"])
            }
            process.arguments = args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            var stdinPipe: Pipe?
            if hasBody {
                let pipe = Pipe()
                process.standardInput = pipe
                stdinPipe = pipe
            }

            do {
                try process.run()
            } catch {
                completion(nil, nil, URLError(.cannotLoadFromNetwork))
                return
            }

            if let body = request.httpBody, let inPipe = stdinPipe {
                let writeHandle = inPipe.fileHandleForWriting
                writeHandle.write(body)
                try? writeHandle.close()
            }

            // Read stdout & stderr concurrently to avoid pipe buffer deadlocks on large responses.
            let ioGroup = DispatchGroup()
            var stdoutData = Data()
            ioGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }
            ioGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            process.waitUntilExit()
            ioGroup.wait()

            guard process.terminationStatus == 0 else {
                completion(nil, nil, mapCurlExitCodeToURLError(process.terminationStatus))
                return
            }

            guard let parsed = parseCurlStdoutWithStatusMarker(stdoutData),
                  let httpResp = HTTPURLResponse(
                    url: url,
                    statusCode: parsed.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                  ) else {
                completion(nil, nil, URLError(.badServerResponse))
                return
            }

            completion(parsed.body, httpResp, nil)
        }
    }
}
