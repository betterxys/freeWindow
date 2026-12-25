import Foundation

/// Sanitized snapshot of a focus segment safe to send to external LLM endpoints.
/// Never carries raw URLs, secrets, emails, home paths, or long numeric identifiers.
public struct TaskSegmentSnapshot: Codable, Equatable {
    public let appSeconds: [String: Int]
    public let windowTitleKeywords: [String]
    public let durationSeconds: Int
    public let fallbackTaskTag: String

    public init(
        appSeconds: [String: Int],
        windowTitleKeywords: [String] = [],
        durationSeconds: Int,
        fallbackTaskTag: String = "常规专注"
    ) {
        var cleanedApps: [String: Int] = [:]
        for (rawApp, secs) in appSeconds where secs > 0 {
            let safeApp = PhaseStats.sanitizeAppName(rawApp)
            cleanedApps[safeApp, default: 0] += secs
        }
        self.appSeconds = cleanedApps
        self.windowTitleKeywords = Self.extractSanitizedKeywords(from: windowTitleKeywords)
        self.durationSeconds = max(0, durationSeconds)
        self.fallbackTaskTag = PhaseStats.sanitizeTaskTag(fallbackTaskTag)
    }

    public static func fromRawWindowTitles(
        appSeconds: [String: Int],
        rawWindowTitles: [String],
        durationSeconds: Int,
        fallbackTaskTag: String = "常规专注"
    ) -> TaskSegmentSnapshot {
        TaskSegmentSnapshot(
            appSeconds: appSeconds,
            windowTitleKeywords: rawWindowTitles,
            durationSeconds: durationSeconds,
            fallbackTaskTag: fallbackTaskTag
        )
    }

    /// Top apps sorted by duration descending (sanitized app names only).
    public func topApps(limit: Int = 5) -> [(name: String, minutes: Int)] {
        appSeconds
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map { ($0.key, max(1, Int(round(Double($0.value) / 60.0)))) }
    }

    public func compactAppSecondsJSON(limit: Int = 8) -> String {
        let top = appSeconds
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(limit)
        var dict: [String: Int] = [:]
        for (k, v) in top {
            dict[k, default: 0] += v
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public func sanitizedPromptSummary() -> String {
        let mins = max(1, Int(round(Double(durationSeconds) / 60.0)))
        let appsLine = topApps(limit: 5)
            .map { "\($0.name): \($0.minutes)m" }
            .joined(separator: ", ")
        let keywordsLine = windowTitleKeywords.prefix(8).joined(separator: " / ")
        return """
        专注时长: \(mins)分钟
        应用分布: \(appsLine.isEmpty ? "无" : appsLine)
        脱敏标题关键词: \(keywordsLine.isEmpty ? "无" : keywordsLine)
        """
    }

    /// Strictly redacts secrets, URLs, emails, local home directory paths, and long numeric IDs.
    public static func sanitizeTitleSegment(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var cleaned = trimmed
        let redactionPatterns: [(String, String)] = [
            (#"sk-[A-Za-z0-9_\-]{8,}"#, " "),
            (#"Bearer\s+[A-Za-z0-9_\-\.]+"#, " "),
            (#"gh[pousr]_[A-Za-z0-9_]{10,}"#, " "),
            (#"xox[baprs]-[A-Za-z0-9\-]+"#, " "),
            (#"https?://\S+"#, " "),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, " "),
            (#"/(?:Users|home)/[^/\s]+/?"#, " "),
            (#"[A-Za-z0-9_\-]{32,}"#, " "),
            (#"\b\d{8,}\b"#, " "),
        ]
        for (pattern, replacement) in redactionPatterns {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func extractSanitizedKeywords(
        from rawTitles: [String],
        maxKeywords: Int = 10,
        maxKeywordLength: Int = 20
    ) -> [String] {
        let stopWords: Set<String> = [
            "new tab", "新标签页", "untitled", "无标题", "about:blank",
            "google chrome", "chrome", "safari", "arc", "firefox", "edge",
            "cursor", "xcode", "visual studio code", "vs code", "finder", "访达",
            "desktop", "桌面", "settings", "设置", "preferences", "偏好设置",
            "redacted", "url", "email", "unknownapp", "loading", "加载中",
        ]

        var results: [String] = []
        var seenLower: Set<String> = []

        for raw in rawTitles {
            let safe = sanitizeTitleSegment(raw)
            guard !safe.isEmpty else { continue }
            let splitUnified = safe
                .replacingOccurrences(of: " — ", with: "\n")
                .replacingOccurrences(of: " - ", with: "\n")
                .replacingOccurrences(of: " | ", with: "\n")
                .replacingOccurrences(of: " · ", with: "\n")
                .replacingOccurrences(of: "｜", with: "\n")
                .replacingOccurrences(of: "—", with: "\n")
                .replacingOccurrences(of: "/", with: "\n")

            for part in splitUnified.split(whereSeparator: \.isNewline) {
                let token = part
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                guard token.count >= 2 else { continue }
                let lower = token.lowercased()
                if stopWords.contains(lower) { continue }
                if token.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) { continue }
                let clipped = String(token.prefix(maxKeywordLength))
                let clippedKey = clipped.lowercased()
                if seenLower.insert(clippedKey).inserted {
                    results.append(clipped)
                    if results.count >= maxKeywords {
                        return results
                    }
                }
            }
        }
        return results
    }
}

public struct AutoTaskTagResult: Equatable {
    public let tag: String
    public let usedAI: Bool
    public let source: String
    public let latencyMs: Int
    public let httpStatus: Int?
    public let errorKind: String?
    public let model: String

    public init(
        tag: String,
        usedAI: Bool,
        source: String,
        latencyMs: Int,
        httpStatus: Int? = nil,
        errorKind: String? = nil,
        model: String
    ) {
        self.tag = tag
        self.usedAI = usedAI
        self.source = source
        self.latencyMs = latencyMs
        self.httpStatus = httpStatus
        self.errorKind = errorKind
        self.model = model
    }

    /// Standard payload for `auto_task_tagged` JSONL event.
    public func logPayload(for snapshot: TaskSegmentSnapshot) -> [String: String] {
        var dict: [String: String] = [
            "tag": tag,
            "source": source,
            "used_ai": usedAI ? "true" : "false",
            "duration_s": String(snapshot.durationSeconds),
            "latency_ms": String(latencyMs),
            "model": model,
            "app_seconds": snapshot.compactAppSecondsJSON(),
        ]
        if let httpStatus {
            dict["http_status"] = String(httpStatus)
        }
        if let errorKind, !errorKind.isEmpty {
            dict["error_kind"] = errorKind
        }
        return dict
    }

    /// Standard payload for `feature_exposed` telemetry event.
    public func telemetryPayload(trigger: String = "focus_segment_end") -> [String: String] {
        [
            "feature": "auto_task_tagger",
            "trigger": trigger,
            "context": "source=\(source);tag=\(tag);used_ai=\(usedAI ? "true" : "false")",
        ]
    }
}

/// Zero-input automatic task tagger backed by OpenAIChatRequestBuilder (<=8s hard timeout, hy4 no_think)
/// with deterministic local heuristic fallback so tagging never fails or returns empty.
public enum AutoTaskTagger {
    public static let maxTagLength = 12
    public static let defaultTimeoutSeconds: TimeInterval = 8.0

    public static let systemPrompt =
        "你是极简中文任务打标器。根据脱敏的应用时长和窗口标题关键词，只输出1个具体简洁的中文任务标签（2到12字，如：摄像头功耗优化、文档评审、双屏布局调试）。不要引号、不要解释、不要句号、不要输出「常规专注」。"

    public static func buildTagRequestPayload(
        snapshot: TaskSegmentSnapshot,
        model: String
    ) -> [String: Any] {
        OpenAIChatRequestBuilder.buildAdvicePayload(
            model: model,
            systemPrompt: systemPrompt,
            userContent: snapshot.sanitizedPromptSummary(),
            temperature: 0.2,
            maxTokens: 48
        )
    }

    /// Cleans and normalizes raw LLM text into a <=12-char tag, falling back when invalid/generic.
    public static func parseTagResponse(_ rawContent: String, fallback: String) -> String {
        let safeFallback = normalizeFallback(fallback)
        let lines = rawContent
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var candidate = lines.first else {
            return safeFallback
        }

        // Remove common markdown/prefix wrappers
        let prefixes = [
            "任务标签：", "任务标签:", "标签：", "标签:",
            "任务：", "任务:", "tag:", "Tag:", "TAG:",
            "- ", "• ", "* ",
        ]
        for prefix in prefixes {
            if candidate.hasPrefix(prefix) {
                candidate = String(candidate.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        candidate = candidate
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip wrapping brackets/quotes repeatedly
        let wrapPairs: [(Character, Character)] = [
            ("「", "」"), ("『", "』"), ("【", "】"), ("《", "》"),
            ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"),
            ("(", ")"), ("（", "）"),
        ]
        var changed = true
        while changed && candidate.count >= 2 {
            changed = false
            for (open, close) in wrapPairs {
                if candidate.first == open && candidate.last == close {
                    candidate = String(candidate.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }

        // Drop trailing commentary after punctuation like "。" / "，" / ";"
        if let cutIdx = candidate.firstIndex(where: { "。；;！!？?\n".contains($0) }) {
            candidate = String(candidate[..<cutIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        candidate = TaskSegmentSnapshot.sanitizeTitleSegment(candidate)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?。，；：！？、\"'「」『』【】《》"))
        candidate = candidate.trimmingCharacters(in: trimSet)

        let rejected: Set<String> = [
            "", "无", "未知", "其他", "常规专注", "专注", "工作", "任务",
            "n/a", "none", "null", "unknown", "focus", "general",
        ]
        if candidate.count < 2 || rejected.contains(candidate.lowercased()) {
            return safeFallback
        }

        let clipped = clipToMaxLength(candidate)
        return clipped.count >= 2 ? clipped : safeFallback
    }

    public static func parseTagFromCompletionJSON(_ data: Data, fallback: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let msg = first["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            return nil
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return parseTagResponse(trimmed, fallback: fallback)
    }

    /// Deterministic local heuristic tagger. Guaranteed non-empty and <= 12 characters.
    public static func heuristicTag(for snapshot: TaskSegmentSnapshot) -> String {
        let joinedKeywords = snapshot.windowTitleKeywords.joined(separator: " ")
        let joinedLower = joinedKeywords.lowercased()
        let topAppName = snapshot.topApps(limit: 1).first?.name ?? ""
        let topAppLower = topAppName.lowercased()
        let combinedLower = "\(joinedLower) \(topAppLower)"

        // 1. High-signal domain rules from sanitized keywords
        let domainRules: [(patterns: [String], tag: String)] = [
            (["摄像头", "功耗", "camera", "posture", "坐姿"], combinedLower.contains("功耗") || combinedLower.contains("power") ? "摄像头功耗优化" : "坐姿检测调试"),
            (["rhythm", "节律", "nightly", "复盘", "evolution"], "节律与复盘优化"),
            (["评审", "review", "pull request", "merge request", "code review"], (combinedLower.contains("文档") || combinedLower.contains("prd") || combinedLower.contains("doc")) ? "文档评审" : "代码评审"),
            (["单测", "测试", "unittest", "xctest", "pytest", "playwright", "e2e"], "测试与回归验证"),
            (["设计", "原型", "视觉", "figma", "sketch", "wireframe"], "界面视觉设计"),
            (["方案", "需求", "规划", "prd", "iwiki", "wiki", "plan", "roadmap"], "方案文档撰写"),
            (["数据", "指标", "看板", "报表", "sql", "spark", "starrocks", "wedata", "excel"], "数据分析排查"),
            (["双屏", "窗口", "布局", "layout", "switcher", "hotkey", "热键"], "窗口布局开发"),
            (["部署", "运维", "发布", "docker", "k8s", "launchd", "ci/cd"], "脚本与部署维护"),
            (["会议", "例会", "站会", "同步", "meeting", "standup", "huddle"], "会议沟通协作"),
            (["邮件", "mail", "outlook", "gmail", "inbox"], "邮件处理跟进"),
        ]
        for rule in domainRules {
            if rule.patterns.contains(where: { combinedLower.contains($0) }) {
                return clipToMaxLength(rule.tag)
            }
        }

        // 2. If there is a concise Chinese keyword in sanitized window titles, promote it cleanly
        if let chineseKeyword = firstMeaningfulChineseKeyword(in: snapshot.windowTitleKeywords) {
            return clipToMaxLength(chineseKeyword)
        }

        // 3. Classify by dominant application
        if isIDEApp(topAppLower) {
            if let proj = firstProjectKeyword(in: snapshot.windowTitleKeywords) {
                let candidate = "\(proj)开发"
                if candidate.count <= maxTagLength {
                    return candidate
                }
            }
            return "代码开发调试"
        }
        if isTerminalApp(topAppLower) {
            return "终端脚本调试"
        }
        if isDocsApp(topAppLower) {
            return "文档撰写整理"
        }
        if isSpreadsheetOrSlidesApp(topAppLower) {
            return "表格与汇报制作"
        }
        if isDesignApp(topAppLower) {
            return "界面视觉设计"
        }
        if isMeetingApp(topAppLower) {
            return "会议沟通协作"
        }
        if isIMApp(topAppLower) {
            return "沟通协作跟进"
        }
        if isReaderApp(topAppLower) {
            return "资料研读整理"
        }
        if isBrowserApp(topAppLower) {
            if combinedLower.contains("github") || combinedLower.contains("gitlab") || combinedLower.contains("commit") {
                return "代码仓库查阅"
            }
            if combinedLower.contains("doc") || combinedLower.contains("guide") || combinedLower.contains("api") {
                return "技术文档查阅"
            }
            return "资料调研阅读"
        }

        // 4. Safe fallback guaranteed non-empty and <= 12 chars
        let fallback = normalizeFallback(snapshot.fallbackTaskTag)
        if fallback != "常规专注" {
            return fallback
        }
        return topAppName.isEmpty ? "深度专注工作" : "常规专注"
    }

    public static func tagSegment(
        snapshot: TaskSegmentSnapshot,
        config: AppConfig,
        apiKey: String? = nil,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        callbackQueue: DispatchQueue = .main,
        session: URLSession? = nil,
        completion: @escaping (AutoTaskTagResult) -> Void
    ) {
        let resolvedKey = (apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? config.openAIApiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        tagSegment(
            snapshot: snapshot,
            baseURL: config.openAIBaseURL,
            model: config.openAIModel,
            apiKey: resolvedKey,
            timeoutSeconds: timeoutSeconds,
            callbackQueue: callbackQueue,
            session: session,
            completion: completion
        )
    }

    public static func tagSegment(
        snapshot: TaskSegmentSnapshot,
        baseURL: String,
        model: String,
        apiKey: String?,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        callbackQueue: DispatchQueue = .main,
        session: URLSession? = nil,
        completion: @escaping (AutoTaskTagResult) -> Void
    ) {
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gpt-4o-mini" : model
        let clampedTimeout = min(defaultTimeoutSeconds, max(1.0, timeoutSeconds))
        let fallbackTag = heuristicTag(for: snapshot)
        let startedAt = Date()

        func finishFallback(httpStatus: Int? = nil, errorKind: String) {
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let result = AutoTaskTagResult(
                tag: fallbackTag,
                usedAI: false,
                source: "heuristic",
                latencyMs: ms,
                httpStatus: httpStatus,
                errorKind: errorKind,
                model: effectiveModel
            )
            callbackQueue.async { completion(result) }
        }

        guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            finishFallback(errorKind: "no_api_key")
            return
        }

        let trimmedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmedBase)/chat/completions"),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            finishFallback(errorKind: "invalid_url")
            return
        }

        let body = buildTagRequestPayload(snapshot: snapshot, model: effectiveModel)
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            finishFallback(errorKind: "encode_error")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = clampedTimeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = httpBody

        let ownsSession = (session == nil)
        let activeSession: URLSession
        if let provided = session {
            activeSession = provided
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = clampedTimeout
            cfg.timeoutIntervalForResource = clampedTimeout
            activeSession = URLSession(configuration: cfg)
        }

        activeSession.dataTask(with: req) { data, response, error in
            defer {
                if ownsSession {
                    activeSession.finishTasksAndInvalidate()
                }
            }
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
                  let parsed = parseTagFromCompletionJSON(data, fallback: fallbackTag) else {
                finishFallback(httpStatus: http.statusCode, errorKind: "parse_or_empty")
                return
            }
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let result = AutoTaskTagResult(
                tag: parsed,
                usedAI: true,
                source: "ai",
                latencyMs: ms,
                httpStatus: http.statusCode,
                errorKind: nil,
                model: effectiveModel
            )
            callbackQueue.async { completion(result) }
        }.resume()
    }

    // MARK: - Private helpers

    private static func normalizeFallback(_ raw: String) -> String {
        let safe = PhaseStats.sanitizeTaskTag(raw)
        let clipped = clipToMaxLength(safe)
        return clipped.isEmpty ? "常规专注" : clipped
    }

    private static func clipToMaxLength(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxTagLength else { return trimmed }
        let clipped = String(trimmed.prefix(maxTagLength))
        return clipped.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    private static func firstMeaningfulChineseKeyword(in keywords: [String]) -> String? {
        for kw in keywords {
            let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
            if containsCJK(trimmed) && trimmed.count >= 2 {
                return trimmed
            }
        }
        return nil
    }

    private static func firstProjectKeyword(in keywords: [String]) -> String? {
        for kw in keywords {
            let cleaned = kw.trimmingCharacters(in: .whitespacesAndNewlines)
            // Pick concise identifier-like project names (avoid file names with dots/extensions)
            if cleaned.count >= 2 && cleaned.count <= 10 && !cleaned.contains(".") && !cleaned.contains(" ") {
                return cleaned
            }
        }
        return nil
    }

    private static func isIDEApp(_ lower: String) -> Bool {
        ["cursor", "xcode", "visual studio code", "vs code", "code", "intellij", "pycharm", "goland", "webstorm", "clion", "zed", "neovim", "vim", "sublime", "android studio"].contains { lower.contains($0) }
    }

    private static func isTerminalApp(_ lower: String) -> Bool {
        ["terminal", "终端", "iterm", "warp", "alacritty", "kitty", "ghostty", "hyper"].contains { lower.contains($0) }
    }

    private static func isDocsApp(_ lower: String) -> Bool {
        ["notion", "obsidian", "typora", "bear", "pages", "word", "wps", "notes", "备忘录", "craft", "logseq", "ulysses"].contains { lower.contains($0) }
    }

    private static func isSpreadsheetOrSlidesApp(_ lower: String) -> Bool {
        ["excel", "numbers", "keynote", "powerpoint", "sheets", "slides"].contains { lower.contains($0) }
    }

    private static func isDesignApp(_ lower: String) -> Bool {
        ["figma", "sketch", "pixelmator", "photoshop", "illustrator", "canva", "principle", "framer"].contains { lower.contains($0) }
    }

    private static func isMeetingApp(_ lower: String) -> Bool {
        ["tencentmeeting", "腾讯会议", "zoom", "webex", "facetime", "teams", "meet"].contains { lower.contains($0) }
    }

    private static func isIMApp(_ lower: String) -> Bool {
        ["wecom", "wework", "企业微信", "slack", "feishu", "飞书", "lark", "dingtalk", "钉钉", "wechat", "微信", "messages", "信息", "mail", "邮件", "outlook"].contains { lower.contains($0) }
    }

    private static func isReaderApp(_ lower: String) -> Bool {
        ["preview", "预览", "books", "kindle", "pdf", "readwise", "zotero"].contains { lower.contains($0) }
    }

    private static func isBrowserApp(_ lower: String) -> Bool {
        ["chrome", "safari", "arc", "firefox", "edge", "brave", "opera", "dia"].contains { lower.contains($0) }
    }
}

// MARK: - Cross-Day Personal Rhythm Memory Store

public struct RhythmInterruptSource: Codable, Equatable {
    public let source: String
    public let count: Int
    public let peakHours: [Int]

    public init(source: String, count: Int, peakHours: [Int] = []) {
        self.source = source
        self.count = count
        self.peakHours = peakHours
    }

    enum CodingKeys: String, CodingKey {
        case source
        case count
        case peakHours = "peak_hours"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.source = (try? c.decode(String.self, forKey: .source)) ?? "unknown"
        self.count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        self.peakHours = (try? c.decode([Int].self, forKey: .peakHours)) ?? []
    }
}

public struct RhythmProjectBillItem: Codable, Equatable {
    public let tag: String
    public let minutes: Double
    public let sessions: Int
    public let sharePct: Double

    public init(tag: String, minutes: Double, sessions: Int, sharePct: Double) {
        self.tag = tag
        self.minutes = minutes
        self.sessions = sessions
        self.sharePct = sharePct
    }

    enum CodingKeys: String, CodingKey {
        case tag
        case minutes
        case sessions
        case sharePct = "share_pct"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tag = (try? c.decode(String.self, forKey: .tag)) ?? "常规专注"
        self.minutes = (try? c.decode(Double.self, forKey: .minutes)) ?? 0
        self.sessions = (try? c.decode(Int.self, forKey: .sessions)) ?? 0
        self.sharePct = (try? c.decode(Double.self, forKey: .sharePct)) ?? 0
    }
}

public struct RhythmMemorySnapshot: Codable, Equatable {
    public let schemaVersion: Int
    public let generatedAt: String
    public let windowDays: Int
    public let daysAnalyzed: Int
    public let morningTip: String
    public let targetHighInterruptHours: [Int]
    public let bestFocusHours: [Int]
    public let postureRiskHours: [Int]
    public let topInterruptSources: [RhythmInterruptSource]
    public let projectTimeBill: [RhythmProjectBillItem]
    public let usedAI: Bool

    public init(
        schemaVersion: Int = 1,
        generatedAt: String = "",
        windowDays: Int = 14,
        daysAnalyzed: Int = 0,
        morningTip: String = "",
        targetHighInterruptHours: [Int] = [],
        bestFocusHours: [Int] = [],
        postureRiskHours: [Int] = [],
        topInterruptSources: [RhythmInterruptSource] = [],
        projectTimeBill: [RhythmProjectBillItem] = [],
        usedAI: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.windowDays = windowDays
        self.daysAnalyzed = daysAnalyzed
        self.morningTip = morningTip
        self.targetHighInterruptHours = targetHighInterruptHours
        self.bestFocusHours = bestFocusHours
        self.postureRiskHours = postureRiskHours
        self.topInterruptSources = topInterruptSources
        self.projectTimeBill = projectTimeBill
        self.usedAI = usedAI
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case generatedAt = "generated_at"
        case windowDays = "window_days"
        case daysAnalyzed = "days_analyzed"
        case morningTip = "morning_tip"
        case targetHighInterruptHours = "target_high_interrupt_hours"
        case bestFocusHours = "best_focus_hours"
        case postureRiskHours = "posture_risk_hours"
        case topInterruptSources = "top_interrupt_sources"
        case projectTimeBill = "project_time_bill"
        case usedAI = "used_ai"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        self.generatedAt = (try? c.decode(String.self, forKey: .generatedAt)) ?? ""
        self.windowDays = (try? c.decode(Int.self, forKey: .windowDays)) ?? 14
        self.daysAnalyzed = (try? c.decode(Int.self, forKey: .daysAnalyzed)) ?? 0
        self.morningTip = (try? c.decode(String.self, forKey: .morningTip)) ?? ""
        self.targetHighInterruptHours = (try? c.decode([Int].self, forKey: .targetHighInterruptHours)) ?? []
        self.bestFocusHours = (try? c.decode([Int].self, forKey: .bestFocusHours)) ?? []
        self.postureRiskHours = (try? c.decode([Int].self, forKey: .postureRiskHours)) ?? []
        self.topInterruptSources = (try? c.decode([RhythmInterruptSource].self, forKey: .topInterruptSources)) ?? []
        self.projectTimeBill = (try? c.decode([RhythmProjectBillItem].self, forKey: .projectTimeBill)) ?? []
        self.usedAI = (try? c.decode(Bool.self, forKey: .usedAI)) ?? false
    }
}

public struct MorningRhythmTipDelivery: Equatable {
    public let dayKey: String
    public let tip: String
    public let targetHighInterruptHours: [Int]
    public let bestFocusHours: [Int]
    public let generatedAt: String
    public let telemetryEvent: String
    public let telemetryPayload: [String: String]

    public init(
        dayKey: String,
        tip: String,
        targetHighInterruptHours: [Int],
        bestFocusHours: [Int],
        generatedAt: String,
        telemetryEvent: String = "feature_exposed",
        telemetryPayload: [String: String]
    ) {
        self.dayKey = dayKey
        self.tip = tip
        self.targetHighInterruptHours = targetHighInterruptHours
        self.bestFocusHours = bestFocusHours
        self.generatedAt = generatedAt
        self.telemetryEvent = telemetryEvent
        self.telemetryPayload = telemetryPayload
    }
}

private struct RhythmMemoryExposureState: Codable {
    var lastShownDayKey: String
    var shownAtISO: String
    var recentShownDayKeys: [String]?
}

/// Reads ~/.freewindow/rhythm-memory.json and ensures the daily morning strategy tip
/// is delivered at most once per calendar day (persisted across app restarts).
public final class RhythmMemoryStore {
    public static var defaultMemoryURL: URL {
        AppConfigStore.defaultDirectory.appendingPathComponent("rhythm-memory.json")
    }

    public static var defaultStateURL: URL {
        AppConfigStore.defaultDirectory.appendingPathComponent("rhythm-memory-state.json")
    }

    public let memoryURL: URL
    public let stateURL: URL
    private let timeZone: TimeZone
    private let lock = NSLock()
    private var cachedShownDayKeys: Set<String> = []
    private var loadedStateFromDisk = false

    public init(
        memoryURL: URL = defaultMemoryURL,
        stateURL: URL = defaultStateURL,
        timeZone: TimeZone = .current
    ) {
        self.memoryURL = memoryURL
        self.stateURL = stateURL
        self.timeZone = timeZone
    }

    public func loadMemory() -> RhythmMemorySnapshot? {
        guard let data = try? Data(contentsOf: memoryURL),
              let snapshot = try? JSONDecoder().decode(RhythmMemorySnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    public func dayKey(for date: Date = Date()) -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    public func hasShownMorningTip(for date: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isAlreadyShownLocked(dayKey: dayKey(for: date))
    }

    /// Returns today's morning rhythm tip with `morning_rhythm_tip` telemetry metadata at most once per day.
    public func morningTipForToday(
        date: Date = Date(),
        markShown: Bool = true
    ) -> MorningRhythmTipDelivery? {
        lock.lock()
        defer { lock.unlock() }

        let todayKey = dayKey(for: date)
        if isAlreadyShownLocked(dayKey: todayKey) {
            return nil
        }

        guard let memory = loadMemory() else {
            return nil
        }
        let cleanedTip = memory.morningTip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTip.isEmpty else {
            return nil
        }

        let targetHoursStr = memory.targetHighInterruptHours
            .sorted()
            .map(String.init)
            .joined(separator: ",")
        let bestHoursStr = memory.bestFocusHours
            .sorted()
            .map(String.init)
            .joined(separator: ",")

        var contextParts = ["day=\(todayKey)", "window_days=\(memory.windowDays)"]
        if !targetHoursStr.isEmpty {
            contextParts.append("target_hours=\(targetHoursStr)")
        }
        if !bestHoursStr.isEmpty {
            contextParts.append("best_hours=\(bestHoursStr)")
        }

        let payload: [String: String] = [
            "feature": "morning_rhythm_tip",
            "trigger": "first_work_start",
            "context": contextParts.joined(separator: ";"),
            "day": todayKey,
            "target_high_interrupt_hours": targetHoursStr,
            "best_focus_hours": bestHoursStr,
            "memory_generated_at": memory.generatedAt,
            "used_ai": memory.usedAI ? "true" : "false",
        ]

        if markShown {
            cachedShownDayKeys.insert(todayKey)
            persistShownStateLocked(dayKey: todayKey, date: date)
        }

        return MorningRhythmTipDelivery(
            dayKey: todayKey,
            tip: cleanedTip,
            targetHighInterruptHours: memory.targetHighInterruptHours,
            bestFocusHours: memory.bestFocusHours,
            generatedAt: memory.generatedAt,
            telemetryEvent: "feature_exposed",
            telemetryPayload: payload
        )
    }

    private func isAlreadyShownLocked(dayKey: String) -> Bool {
        if cachedShownDayKeys.contains(dayKey) {
            return true
        }
        if !loadedStateFromDisk {
            loadedStateFromDisk = true
            if let data = try? Data(contentsOf: stateURL),
               let state = try? JSONDecoder().decode(RhythmMemoryExposureState.self, from: data) {
                if !state.lastShownDayKey.isEmpty {
                    cachedShownDayKeys.insert(state.lastShownDayKey)
                }
                for key in state.recentShownDayKeys ?? [] where !key.isEmpty {
                    cachedShownDayKeys.insert(key)
                }
            }
        }
        return cachedShownDayKeys.contains(dayKey)
    }

    private func persistShownStateLocked(dayKey: String, date: Date) {
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let recent = Array(cachedShownDayKeys.sorted().suffix(14))
        let state = RhythmMemoryExposureState(
            lastShownDayKey: dayKey,
            shownAtISO: iso.string(from: date),
            recentShownDayKeys: recent
        )

        let dir = stateURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: stateURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        }
    }
}
