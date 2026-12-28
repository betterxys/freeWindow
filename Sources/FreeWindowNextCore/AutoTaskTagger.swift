import Foundation

/// Sanitized snapshot of a focus segment safe to send to external LLM endpoints.
/// Never carries raw URLs, secrets, emails, home paths, or long numeric identifiers.
public struct TaskSegmentSnapshot: Codable, Equatable {
    public let appSeconds: [String: Int]
    public let windowTitleKeywords: [String]
    public let weightedTitleKeywords: [String: Int]
    public let workspaceNames: [String]
    public let memoryHubCandidates: [MemoryHubTaskCandidate]
    public let gitRepoRoots: [String]
    public let projectDirectories: [String]
    public let urlDomains: [String]
    public let deterministicRules: [DeterministicTaskRule]
    public let durationSeconds: Int
    public let fallbackTaskTag: String

    public init(
        appSeconds: [String: Int],
        windowTitleKeywords: [String] = [],
        weightedTitleKeywords: [String: Int] = [:],
        workspaceNames: [String] = [],
        memoryHubCandidates: [MemoryHubTaskCandidate] = [],
        gitRepoRoots: [String] = [],
        projectDirectories: [String] = [],
        urlDomains: [String] = [],
        deterministicRules: [DeterministicTaskRule] = [],
        durationSeconds: Int,
        fallbackTaskTag: String = "常规专注"
    ) {
        var cleanedApps: [String: Int] = [:]
        for (rawApp, secs) in appSeconds where secs > 0 {
            let safeApp = PhaseStats.sanitizeAppName(rawApp)
            cleanedApps[safeApp, default: 0] += secs
        }
        self.appSeconds = cleanedApps

        if !weightedTitleKeywords.isEmpty {
            let extracted = Self.extractWeightedKeywords(from: weightedTitleKeywords)
            self.weightedTitleKeywords = extracted.weights
            self.windowTitleKeywords = extracted.ordered
        } else {
            let ordered = Self.extractSanitizedKeywords(from: windowTitleKeywords)
            self.windowTitleKeywords = ordered
            var unitWeights: [String: Int] = [:]
            for kw in ordered {
                unitWeights[kw] = 1
            }
            self.weightedTitleKeywords = unitWeights
        }

        var cleanedWorkspaces: [String] = []
        var seenWS: Set<String> = []
        for rawWS in workspaceNames {
            if let safe = WorkspaceContextExtractor.sanitizeWorkspaceToken(rawWS),
               seenWS.insert(safe.lowercased()).inserted {
                cleanedWorkspaces.append(safe)
                if cleanedWorkspaces.count >= 5 { break }
            }
        }
        self.workspaceNames = cleanedWorkspaces
        self.memoryHubCandidates = Array(memoryHubCandidates.prefix(30))
        self.gitRepoRoots = gitRepoRoots
            .map { DeterministicTaskRule.normalizePathPattern($0) }
            .filter { !$0.isEmpty }
        self.projectDirectories = projectDirectories
            .map { DeterministicTaskRule.normalizePathPattern($0) }
            .filter { !$0.isEmpty }
        self.urlDomains = urlDomains
            .map { DeterministicTaskRule.normalizeURLDomainPattern($0) }
            .filter { !$0.isEmpty }
        self.deterministicRules = deterministicRules
        self.durationSeconds = max(0, durationSeconds)
        self.fallbackTaskTag = PhaseStats.sanitizeTaskTag(fallbackTaskTag)
    }

    public func workspaceRuleSignal() -> WorkspaceRuleSignal {
        let topApps = topApps(limit: 5).map(\.name)
        return WorkspaceRuleSignal(
            gitRepoRoots: gitRepoRoots,
            projectDirectories: projectDirectories,
            urlDomains: urlDomains,
            workspaceNames: workspaceNames,
            appName: topApps.first,
            appNames: topApps,
            windowTitles: windowTitleKeywords
        )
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

    public static func fromWeightedSamples(
        appSeconds: [String: Int],
        titleWeights: [String: Int],
        workspaceNames: [String] = [],
        durationSeconds: Int,
        fallbackTaskTag: String = "常规专注",
        memoryHubCandidates: [MemoryHubTaskCandidate] = [],
        gitRepoRoots: [String] = [],
        projectDirectories: [String] = [],
        urlDomains: [String] = [],
        deterministicRules: [DeterministicTaskRule] = []
    ) -> TaskSegmentSnapshot {
        TaskSegmentSnapshot(
            appSeconds: appSeconds,
            windowTitleKeywords: [],
            weightedTitleKeywords: titleWeights,
            workspaceNames: workspaceNames,
            memoryHubCandidates: memoryHubCandidates,
            gitRepoRoots: gitRepoRoots,
            projectDirectories: projectDirectories,
            urlDomains: urlDomains,
            deterministicRules: deterministicRules,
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
        var lines: [String] = [
            "专注时长: \(mins)分钟",
            "应用分布: \(appsLine.isEmpty ? "无" : appsLine)",
        ]
        if !workspaceNames.isEmpty {
            lines.append("脱敏工作区/仓库名: \(workspaceNames.prefix(4).joined(separator: ", "))")
        }
        lines.append("脱敏标题关键词(按停留权重排序): \(keywordsLine.isEmpty ? "无" : keywordsLine)")
        if !memoryHubCandidates.isEmpty {
            let candidateLines = memoryHubCandidates
                .prefix(20)
                .map { "- \($0.promptLine())" }
                .joined(separator: "\n")
            lines.append("权威活跃任务候选(优先匹配其中之一，确实无关则留空task_id):\n\(candidateLines)")
        }
        return lines.joined(separator: "\n")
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
            "cursor", "windsurf", "xcode", "visual studio code", "vs code", "finder", "访达",
            "chatgpt", "grok build", "grok", "claude", "codex", "perplexity",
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
    public static func extractWeightedKeywords(
        from titleWeights: [String: Int],
        maxKeywords: Int = 10,
        maxKeywordLength: Int = 20
    ) -> (ordered: [String], weights: [String: Int]) {
        var scoreByLower: [String: Int] = [:]
        var displayByLower: [String: String] = [:]

        for (rawTitle, rawWeight) in titleWeights where rawWeight > 0 {
            let kws = extractSanitizedKeywords(
                from: [rawTitle],
                maxKeywords: 8,
                maxKeywordLength: maxKeywordLength
            )
            for kw in kws {
                let lower = kw.lowercased()
                scoreByLower[lower, default: 0] += rawWeight
                if displayByLower[lower] == nil {
                    displayByLower[lower] = kw
                }
            }
        }

        let ranked = scoreByLower
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return (displayByLower[lhs.key] ?? lhs.key) < (displayByLower[rhs.key] ?? rhs.key)
            }
            .prefix(maxKeywords)

        var ordered: [String] = []
        var weights: [String: Int] = [:]
        for (lower, score) in ranked {
            let display = displayByLower[lower] ?? lower
            ordered.append(display)
            weights[display] = score
        }
        return (ordered, weights)
    }
}

public struct AutoTaskTagResult: Equatable {
    public let tag: String
    public let usedAI: Bool
    public let source: String
    public let latencyMs: Int
    public let httpStatus: Int?
    public let errorKind: String?
    public let urlErrorCode: String?
    public let model: String
    public let canonicalTaskID: String?
    public let canonicalTaskTitle: String?
    public let canonicalProject: String?
    public let tagMatchSource: String

    public init(
        tag: String,
        usedAI: Bool,
        source: String,
        latencyMs: Int,
        httpStatus: Int? = nil,
        errorKind: String? = nil,
        urlErrorCode: String? = nil,
        model: String,
        canonicalTaskID: String? = nil,
        canonicalTaskTitle: String? = nil,
        canonicalProject: String? = nil,
        tagMatchSource: String? = nil
    ) {
        self.tag = tag
        self.usedAI = usedAI
        self.source = source
        self.latencyMs = latencyMs
        self.httpStatus = httpStatus
        self.errorKind = errorKind
        self.urlErrorCode = urlErrorCode
        self.model = model
        self.canonicalTaskID = canonicalTaskID
        self.canonicalTaskTitle = canonicalTaskTitle
        self.canonicalProject = canonicalProject
        if let explicit = tagMatchSource, !explicit.isEmpty {
            self.tagMatchSource = explicit
        } else if canonicalTaskID != nil {
            self.tagMatchSource = usedAI ? "memory_hub_ai" : "memory_hub_heuristic"
        } else {
            self.tagMatchSource = usedAI ? "free_text_ai" : "heuristic"
        }
    }

    /// Standard payload for `auto_task_tagged` JSONL event.
    public func logPayload(
        for snapshot: TaskSegmentSnapshot,
        segmentID: String? = nil,
        isInterim: Bool? = nil,
        trigger: String? = nil
    ) -> [String: String] {
        var dict: [String: String] = [
            "tag": tag,
            "source": source,
            "tag_match_source": tagMatchSource,
            "used_ai": usedAI ? "true" : "false",
            "duration_s": String(snapshot.durationSeconds),
            "latency_ms": String(latencyMs),
            "model": model,
            "app_seconds": snapshot.compactAppSecondsJSON(),
        ]
        if let segmentID, !segmentID.isEmpty {
            dict["segment_id"] = segmentID
        }
        if let isInterim {
            dict["is_interim"] = isInterim ? "true" : "false"
        }
        if let trigger, !trigger.isEmpty {
            dict["trigger"] = trigger
        }
        if let canonicalTaskID, !canonicalTaskID.isEmpty {
            dict["canonical_task_id"] = canonicalTaskID
        }
        if let canonicalTaskTitle, !canonicalTaskTitle.isEmpty {
            dict["canonical_task_title"] = canonicalTaskTitle
        }
        if let canonicalProject, !canonicalProject.isEmpty {
            dict["canonical_project"] = canonicalProject
        }
        if !snapshot.workspaceNames.isEmpty {
            dict["workspaces"] = snapshot.workspaceNames.prefix(3).joined(separator: ",")
        }
        if let httpStatus {
            dict["http_status"] = String(httpStatus)
        }
        if let errorKind, !errorKind.isEmpty {
            dict["error_kind"] = errorKind
        }
        if let urlErrorCode, !urlErrorCode.isEmpty {
            dict["url_error_code"] = urlErrorCode
        }
        return dict
    }

    /// Standard payload for `feature_exposed` telemetry event.
    public func telemetryPayload(trigger: String = "focus_segment_end") -> [String: String] {
        var ctx = "source=\(source);tag=\(tag);used_ai=\(usedAI ? "true" : "false");match=\(tagMatchSource)"
        if let canonicalTaskID, !canonicalTaskID.isEmpty {
            ctx += ";canonical_id=\(canonicalTaskID)"
        }
        return [
            "feature": "auto_task_tagger",
            "trigger": trigger,
            "context": ctx,
        ]
    }
}

public struct HeuristicTagOutcome: Equatable {
    public let tag: String
    public let canonicalTask: MemoryHubTaskCandidate?
    public let matchSource: String
    public let matchedRule: DeterministicTaskRule?

    public init(
        tag: String,
        canonicalTask: MemoryHubTaskCandidate? = nil,
        matchSource: String = "heuristic",
        matchedRule: DeterministicTaskRule? = nil
    ) {
        self.tag = tag
        self.canonicalTask = canonicalTask
        self.matchSource = matchSource
        self.matchedRule = matchedRule
    }
}

/// Zero-input automatic task tagger backed by OpenAIChatRequestBuilder (<=8s hard timeout, hy4 no_think)
/// with Memory Hub canonical task alignment and deterministic local heuristic fallback.
public enum AutoTaskTagger {
    public static let maxTagLength = 12
    public static let defaultTimeoutSeconds: TimeInterval = 8.0

    public static let systemPrompt =
        "你是极简中文任务打标器。根据脱敏的应用时长和窗口标题关键词，只输出1个具体简洁的中文任务标签（2到12字，如：摄像头功耗优化、文档评审、双屏布局调试）。不要引号、不要解释、不要句号、不要输出「常规专注」。"

    public static let canonicalAwareSystemPrompt =
        "你是极简中文任务归类与打标器。根据脱敏的应用时长、工作区/仓库名、按停留权重排序的标题关键词，以及权威活跃任务候选列表，优先将本段工作对齐到最贴切的候选任务 ID；若确实不属于任何候选任务，则 task_id 填 null 并输出 1 个具体简洁的中文标签（2到12字，不要输出「常规专注」）。只输出合法 JSON：{\"tag\":\"<=12字中文显示名\",\"task_id\":\"候选ID或null\"}，不要解释、不要 Markdown 代码块。"

    public static func buildTagRequestPayload(
        snapshot: TaskSegmentSnapshot,
        model: String
    ) -> [String: Any] {
        let hasCandidates = !snapshot.memoryHubCandidates.isEmpty
        return OpenAIChatRequestBuilder.buildAdvicePayload(
            model: model,
            systemPrompt: hasCandidates ? canonicalAwareSystemPrompt : systemPrompt,
            userContent: snapshot.sanitizedPromptSummary(),
            temperature: 0.2,
            maxTokens: hasCandidates ? 96 : 48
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

    public static func parseCanonicalTagFromCompletionJSON(
        _ data: Data,
        snapshot: TaskSegmentSnapshot,
        fallback: HeuristicTagOutcome
    ) -> HeuristicTagOutcome? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let msg = first["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            return nil
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return parseCanonicalTagResponse(trimmed, candidates: snapshot.memoryHubCandidates, fallback: fallback)
    }

    public static func parseCanonicalTagResponse(
        _ rawContent: String,
        candidates: [MemoryHubTaskCandidate],
        fallback: HeuristicTagOutcome
    ) -> HeuristicTagOutcome {
        let stripped = stripMarkdownFence(rawContent)
        var parsedJSONObj: [String: Any]?
        if let d = stripped.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            parsedJSONObj = obj
        } else if let s = stripped.firstIndex(of: "{"),
                  let e = stripped.lastIndex(of: "}"),
                  s < e,
                  let d = String(stripped[s...e]).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            parsedJSONObj = obj
        }

        if let obj = parsedJSONObj {
            let rawID = (obj["task_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let matched = (!rawID.isEmpty && rawID.lowercased() != "null" && rawID.lowercased() != "none")
                ? MemoryHubTaskMatcher.findByID(rawID, in: candidates)
                : nil
            let rawTag = (obj["tag"] as? String) ?? ""
            if let matched {
                let displayTag = parseTagResponse(rawTag, fallback: matched.compactDisplayTag(maxLength: maxTagLength))
                return HeuristicTagOutcome(tag: displayTag, canonicalTask: matched, matchSource: "memory_hub_ai")
            }
            let tag = parseTagResponse(rawTag, fallback: fallback.tag)
            return HeuristicTagOutcome(tag: tag, canonicalTask: nil, matchSource: "free_text_ai")
        }

        // Plain-text response compatibility (non-JSON model output)
        let parsedTag = parseTagResponse(stripped, fallback: fallback.tag)
        if !candidates.isEmpty,
           let direct = MemoryHubTaskMatcher.findByID(parsedTag, in: candidates) {
            return HeuristicTagOutcome(
                tag: direct.compactDisplayTag(maxLength: maxTagLength),
                canonicalTask: direct,
                matchSource: "memory_hub_ai"
            )
        }
        return HeuristicTagOutcome(tag: parsedTag, canonicalTask: nil, matchSource: "free_text_ai")
    }

    /// Deterministic local heuristic tagger with Memory Hub canonical alignment first.
    /// Guaranteed non-empty and <= 12 characters.
    public static func heuristicTag(for snapshot: TaskSegmentSnapshot) -> String {
        heuristicTagOutcome(for: snapshot).tag
    }

    public static func heuristicTagOutcome(for snapshot: TaskSegmentSnapshot) -> HeuristicTagOutcome {
        // -1. Highest priority: local deterministic task rules (outranks MemoryHub heuristics AND hy4 LLM inference).
        if !snapshot.deterministicRules.isEmpty,
           let ruleMatch = DeterministicTaskRuleMatcher.match(
               rules: snapshot.deterministicRules,
               signal: snapshot.workspaceRuleSignal()
           ) {
            let linkedCanonical: MemoryHubTaskCandidate? = {
                if let targetID = ruleMatch.rule.targetTaskID {
                    return MemoryHubTaskMatcher.findByID(targetID, in: snapshot.memoryHubCandidates)
                }
                return nil
            }()
            return HeuristicTagOutcome(
                tag: clipToMaxLength(ruleMatch.rule.targetTaskTag),
                canonicalTask: linkedCanonical,
                matchSource: "deterministic_rule:\(ruleMatch.rule.kind.rawValue)",
                matchedRule: ruleMatch.rule
            )
        }

        // 0. Priority: align to an active Memory Hub canonical task via workspace/aliases/weighted keywords
        if !snapshot.memoryHubCandidates.isEmpty,
           let matched = MemoryHubTaskMatcher.match(
               candidates: snapshot.memoryHubCandidates,
               workspaceNames: snapshot.workspaceNames,
               weightedKeywords: snapshot.weightedTitleKeywords,
               fallbackKeywords: snapshot.windowTitleKeywords
           ) {
            return HeuristicTagOutcome(
                tag: matched.candidate.compactDisplayTag(maxLength: maxTagLength),
                canonicalTask: matched.candidate,
                matchSource: "memory_hub_heuristic"
            )
        }

        let joinedKeywords = (snapshot.workspaceNames + snapshot.windowTitleKeywords).joined(separator: " ")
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
                return HeuristicTagOutcome(tag: clipToMaxLength(rule.tag), matchSource: "heuristic")
            }
        }

        // 2. If there is a concise Chinese keyword in sanitized window titles, promote it cleanly
        if let chineseKeyword = firstMeaningfulChineseKeyword(in: snapshot.windowTitleKeywords) {
            return HeuristicTagOutcome(tag: clipToMaxLength(chineseKeyword), matchSource: "heuristic")
        }

        // 3. Classify by dominant application (prefer sanitized workspace/repo name when present)
        if isIDEApp(topAppLower) {
            if let ws = snapshot.workspaceNames.first {
                let candidate = "\(ws)开发"
                if candidate.count <= maxTagLength {
                    return HeuristicTagOutcome(tag: candidate, matchSource: "heuristic")
                }
                return HeuristicTagOutcome(tag: clipToMaxLength(ws), matchSource: "heuristic")
            }
            if let proj = firstProjectKeyword(in: snapshot.windowTitleKeywords) {
                let candidate = "\(proj)开发"
                if candidate.count <= maxTagLength {
                    return HeuristicTagOutcome(tag: candidate, matchSource: "heuristic")
                }
            }
            return HeuristicTagOutcome(tag: "代码开发调试", matchSource: "heuristic")
        }
        if isTerminalApp(topAppLower) {
            if let ws = snapshot.workspaceNames.first {
                let candidate = "\(ws)调试"
                if candidate.count <= maxTagLength {
                    return HeuristicTagOutcome(tag: candidate, matchSource: "heuristic")
                }
            }
            return HeuristicTagOutcome(tag: "终端脚本调试", matchSource: "heuristic")
        }
        if isAICollaborationApp(topAppLower) {
            if let ws = snapshot.workspaceNames.first {
                let candidate = "\(ws)协作"
                if candidate.count <= maxTagLength {
                    return HeuristicTagOutcome(tag: candidate, matchSource: "heuristic")
                }
                return HeuristicTagOutcome(tag: clipToMaxLength(ws), matchSource: "heuristic")
            }
            if combinedLower.contains("架构") || combinedLower.contains("方案") || combinedLower.contains("实验") || combinedLower.contains("设计") {
                return HeuristicTagOutcome(tag: "AI方案协作", matchSource: "heuristic")
            }
            return HeuristicTagOutcome(tag: "AI深度协作", matchSource: "heuristic")
        }
        if isDocsApp(topAppLower) {
            return HeuristicTagOutcome(tag: "文档撰写整理", matchSource: "heuristic")
        }
        if isSpreadsheetOrSlidesApp(topAppLower) {
            return HeuristicTagOutcome(tag: "表格与汇报制作", matchSource: "heuristic")
        }
        if isDesignApp(topAppLower) {
            return HeuristicTagOutcome(tag: "界面视觉设计", matchSource: "heuristic")
        }
        if isMeetingApp(topAppLower) {
            return HeuristicTagOutcome(tag: "会议沟通协作", matchSource: "heuristic")
        }
        if isIMApp(topAppLower) {
            return HeuristicTagOutcome(tag: "沟通协作跟进", matchSource: "heuristic")
        }
        if isReaderApp(topAppLower) {
            return HeuristicTagOutcome(tag: "资料研读整理", matchSource: "heuristic")
        }
        if isBrowserApp(topAppLower) {
            if combinedLower.contains("github") || combinedLower.contains("gitlab") || combinedLower.contains("commit") {
                return HeuristicTagOutcome(tag: "代码仓库查阅", matchSource: "heuristic")
            }
            if combinedLower.contains("doc") || combinedLower.contains("guide") || combinedLower.contains("api") {
                return HeuristicTagOutcome(tag: "技术文档查阅", matchSource: "heuristic")
            }
            return HeuristicTagOutcome(tag: "资料调研阅读", matchSource: "heuristic")
        }

        // 4. Safe fallback guaranteed non-empty and <= 12 chars
        let fallback = normalizeFallback(snapshot.fallbackTaskTag)
        if fallback != "常规专注" {
            return HeuristicTagOutcome(tag: fallback, matchSource: "heuristic")
        }
        return HeuristicTagOutcome(tag: topAppName.isEmpty ? "深度专注工作" : "常规专注", matchSource: "heuristic")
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
        let fallbackOutcome = heuristicTagOutcome(for: snapshot)
        let startedAt = Date()

        // Deterministic rule short-circuit: strictly higher priority than LLM (`hy4`) inference.
        if let rule = fallbackOutcome.matchedRule {
            let result = AutoTaskTagResult(
                tag: fallbackOutcome.tag,
                usedAI: false,
                source: "deterministic_rule",
                latencyMs: 0,
                httpStatus: nil,
                errorKind: nil,
                urlErrorCode: nil,
                model: effectiveModel,
                canonicalTaskID: rule.targetTaskID ?? fallbackOutcome.canonicalTask?.id,
                canonicalTaskTitle: rule.targetTaskTitle,
                canonicalProject: rule.targetProject ?? fallbackOutcome.canonicalTask?.project,
                tagMatchSource: fallbackOutcome.matchSource
            )
            callbackQueue.async { completion(result) }
            return
        }

        func finishFallback(httpStatus: Int? = nil, errorKind: String, urlErrorCode: String? = nil) {
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let result = AutoTaskTagResult(
                tag: fallbackOutcome.tag,
                usedAI: false,
                source: "heuristic",
                latencyMs: ms,
                httpStatus: httpStatus,
                errorKind: errorKind,
                urlErrorCode: urlErrorCode,
                model: effectiveModel,
                canonicalTaskID: fallbackOutcome.canonicalTask?.id,
                canonicalTaskTitle: fallbackOutcome.canonicalTask?.title,
                canonicalProject: fallbackOutcome.canonicalTask?.project,
                tagMatchSource: fallbackOutcome.matchSource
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

        DirectHTTPTransport.perform(
            request: req,
            timeout: clampedTimeout,
            bypassProxy: DirectHTTPPolicy.shouldBypassProxy(for: url),
            session: session
        ) { data, http, error in
            if let error {
                let classified = DirectHTTPErrorClassifier.classify(error)
                finishFallback(errorKind: classified.errorKind, urlErrorCode: classified.telemetryCode)
                return
            }
            guard let http else {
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
                  let parsed = parseCanonicalTagFromCompletionJSON(data, snapshot: snapshot, fallback: fallbackOutcome) else {
                finishFallback(httpStatus: http.statusCode, errorKind: "parse_or_empty")
                return
            }
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let result = AutoTaskTagResult(
                tag: parsed.tag,
                usedAI: true,
                source: "ai",
                latencyMs: ms,
                httpStatus: http.statusCode,
                errorKind: nil,
                urlErrorCode: nil,
                model: effectiveModel,
                canonicalTaskID: parsed.canonicalTask?.id,
                canonicalTaskTitle: parsed.canonicalTask?.title,
                canonicalProject: parsed.canonicalTask?.project,
                tagMatchSource: parsed.matchSource
            )
            callbackQueue.async { completion(result) }
        }
    }

    // MARK: - Private helpers

    private static func stripMarkdownFence(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let newlineIdx = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: newlineIdx)...])
            }
            if s.hasSuffix("```") {
                s = String(s.dropLast(3))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeFallback(_ raw: String) -> String {
        let safe = PhaseStats.sanitizeTaskTag(raw)
        let clipped = clipToMaxLength(safe)
        return clipped.isEmpty ? "常规专注" : clipped
    }

    private static func clipToMaxLength(_ text: String) -> String {
        MemoryHubTaskCandidate.abbreviateAtSemanticBoundary(text, maxLength: maxTagLength)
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
        ["cursor", "windsurf", "xcode", "visual studio code", "vs code", "code", "intellij", "pycharm", "goland", "webstorm", "clion", "zed", "neovim", "vim", "sublime", "android studio"].contains { lower.contains($0) }
    }

    private static func isAICollaborationApp(_ lower: String) -> Bool {
        ["chatgpt", "grok build", "grok", "claude", "codex", "perplexity"].contains { lower.contains($0) }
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

/// Ticket binding one automatic task-tagging invocation to a specific focus segment & generation.
public struct FocusSegmentTagTicket: Equatable {
    public let segmentID: String
    public let generation: UInt64
    public let isInterim: Bool
    public let trigger: String
    public let elapsedSeconds: Int

    public init(
        segmentID: String,
        generation: UInt64,
        isInterim: Bool,
        trigger: String,
        elapsedSeconds: Int
    ) {
        self.segmentID = segmentID
        self.generation = generation
        self.isInterim = isInterim
        self.trigger = trigger
        self.elapsedSeconds = max(0, elapsedSeconds)
    }
}

/// Thread-safe scheduler for mid-focus silent incremental auto-tagging + per-segment deduplication IDs.
/// - First incremental tag triggers once effective focus reaches `initialThresholdSeconds` (default 600s / 10m).
/// - Subsequent silent refreshes trigger every `refreshIntervalSeconds` (default 900s / 15m).
/// - Re-entrancy lock guarantees at most one in-flight mid-focus tagging request at any time.
/// - Segment rotation increments `generation` and mints a new `segmentID` so stale async callbacks
///   from a previous focus segment can never overwrite the new segment's UI or bill.
public final class MidFocusAutoTagScheduler {
    public static let defaultInitialThresholdSeconds: TimeInterval = 600.0
    public static let defaultRefreshIntervalSeconds: TimeInterval = 900.0
    public static let defaultTaskTag = "常规专注"

    public let initialThresholdSeconds: TimeInterval
    public let refreshIntervalSeconds: TimeInterval

    private let lock = NSLock()
    private var segmentIDValue: String
    private var generationValue: UInt64 = 1
    private var lastInterimTriggeredElapsed: TimeInterval? = nil
    private var isInterimInFlightValue: Bool = false

    public init(
        initialThresholdSeconds: TimeInterval = MidFocusAutoTagScheduler.defaultInitialThresholdSeconds,
        refreshIntervalSeconds: TimeInterval = MidFocusAutoTagScheduler.defaultRefreshIntervalSeconds,
        initialSegmentID: String? = nil
    ) {
        self.initialThresholdSeconds = max(1.0, initialThresholdSeconds)
        self.refreshIntervalSeconds = max(1.0, refreshIntervalSeconds)
        if let initialSegmentID, !initialSegmentID.isEmpty {
            self.segmentIDValue = initialSegmentID
        } else {
            self.segmentIDValue = Self.makeSegmentID()
        }
    }

    public var currentSegmentID: String {
        lock.lock()
        defer { lock.unlock() }
        return segmentIDValue
    }

    public var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    public var isInterimInFlight: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInterimInFlightValue
    }

    /// Attempts to claim a mid-focus incremental tagging ticket. Returns `nil` when below threshold,
    /// not in active work, within refresh cooldown, or when another interim request is already in flight.
    public func tryBeginMidFocusTagging(
        workElapsed: TimeInterval,
        isActiveWorkPhase: Bool
    ) -> FocusSegmentTagTicket? {
        guard isActiveWorkPhase, workElapsed >= initialThresholdSeconds else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }

        if isInterimInFlightValue {
            return nil
        }
        if let lastElapsed = lastInterimTriggeredElapsed {
            guard (workElapsed - lastElapsed) >= refreshIntervalSeconds else {
                return nil
            }
        }
        isInterimInFlightValue = true
        lastInterimTriggeredElapsed = workElapsed
        return FocusSegmentTagTicket(
            segmentID: segmentIDValue,
            generation: generationValue,
            isInterim: true,
            trigger: "mid_focus_periodic",
            elapsedSeconds: Int(round(workElapsed))
        )
    }

    /// Issues a final (`isInterim = false`) ticket for the current focus segment before rotation.
    public func beginFinalSegmentTagging(
        durationSeconds: Int,
        trigger: String
    ) -> FocusSegmentTagTicket {
        lock.lock()
        defer { lock.unlock() }
        return FocusSegmentTagTicket(
            segmentID: segmentIDValue,
            generation: generationValue,
            isInterim: false,
            trigger: trigger,
            elapsedSeconds: max(0, durationSeconds)
        )
    }

    /// Releases the in-flight interim lock once the async request completes (if still on same generation).
    public func finishTagging(ticket: FocusSegmentTagTicket) {
        lock.lock()
        defer { lock.unlock() }
        if ticket.isInterim && ticket.generation == generationValue {
            isInterimInFlightValue = false
        }
    }

    public func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == generationValue
    }

    /// Starts a fresh focus segment with a new `segmentID`, incremented `generation`, and reset interim state.
    @discardableResult
    public func resetForNewSegment(explicitSegmentID: String? = nil) -> String {
        lock.lock()
        defer { lock.unlock() }
        generationValue &+= 1
        if let explicitSegmentID, !explicitSegmentID.isEmpty {
            segmentIDValue = explicitSegmentID
        } else {
            segmentIDValue = Self.makeSegmentID()
        }
        lastInterimTriggeredElapsed = nil
        isInterimInFlightValue = false
        return segmentIDValue
    }

    /// Restores auto-tag provenance from persisted `AppConfig` when `lastAutoTaskTag == currentTaskTag` (non-empty).
    public static func restoredAutoAdoptedTag(from config: AppConfig) -> String? {
        config.effectiveLastAutoTaskTag
    }

    /// Manual-tag & cycle-intention protection: auto-tagging may only overwrite UI/config when the user has NOT
    /// locked an opening focus target for the current cycle and the current tag is either default `"常规专注"`
    /// or matches the last auto-adopted tag (in-memory or restored from `AppConfig.lastAutoTaskTag`).
    public static func canRefreshAutoTag(
        currentTag: String,
        lastAutoAdoptedTag: String?,
        hasLockedCycleIntention: Bool = false
    ) -> Bool {
        if hasLockedCycleIntention {
            return false
        }
        let cur = currentTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if cur.isEmpty || cur == defaultTaskTag {
            return true
        }
        if let lastAuto = lastAutoAdoptedTag?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lastAuto.isEmpty,
           lastAuto == cur {
            return true
        }
        return false
    }

    public static func canRefreshAutoTag(
        config: AppConfig,
        inMemoryLastAutoTag: String? = nil,
        hasLockedCycleIntention: Bool = false
    ) -> Bool {
        let effectiveLastAuto = inMemoryLastAutoTag ?? restoredAutoAdoptedTag(from: config)
        return canRefreshAutoTag(
            currentTag: config.currentTaskTag,
            lastAutoAdoptedTag: effectiveLastAuto,
            hasLockedCycleIntention: hasLockedCycleIntention
        )
    }

    public static func shouldAutoAdoptTag(
        currentTag: String,
        lastAutoAdoptedTag: String?,
        newTag: String,
        hasLockedCycleIntention: Bool = false
    ) -> Bool {
        guard canRefreshAutoTag(
            currentTag: currentTag,
            lastAutoAdoptedTag: lastAutoAdoptedTag,
            hasLockedCycleIntention: hasLockedCycleIntention
        ) else {
            return false
        }
        let cleanNew = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCur = currentTag.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cleanNew.isEmpty && cleanNew != cleanCur
    }

    private static func makeSegmentID() -> String {
        "seg-\(UUID().uuidString.prefix(12).lowercased())"
    }
}

