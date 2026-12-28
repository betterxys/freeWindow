import Foundation

/// Active task candidate read-only loaded from Memory Hub (`state/tasks.json`).
public struct MemoryHubTaskCandidate: Codable, Equatable {
    public let id: String
    public let title: String
    public let project: String
    public let projectKey: String
    public let status: String
    public let nextStep: String?
    public let aliases: [String]
    public let updatedAt: String
    public let personalFocus: String?
    public let priority: String?

    public init(
        id: String,
        title: String,
        project: String = "",
        projectKey: String = "",
        status: String = "OPEN",
        nextStep: String? = nil,
        aliases: [String] = [],
        updatedAt: String = "",
        personalFocus: String? = nil,
        priority: String? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = MemoryHubContextLoader.sanitizeShortText(title, maxLength: 60)
        let cleanProject = MemoryHubContextLoader.sanitizeShortText(project, maxLength: 32)
        let cleanProjectKey = MemoryHubContextLoader.sanitizeShortText(projectKey, maxLength: 32)
        self.project = cleanProject.isEmpty ? cleanProjectKey : cleanProject
        self.projectKey = cleanProjectKey.isEmpty ? cleanProject : cleanProjectKey
        self.status = status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let ns = nextStep {
            let cleaned = MemoryHubContextLoader.sanitizeShortText(ns, maxLength: 80)
            self.nextStep = cleaned.isEmpty ? nil : cleaned
        } else {
            self.nextStep = nil
        }
        self.aliases = aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.updatedAt = updatedAt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFocus = personalFocus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.personalFocus = (cleanFocus?.isEmpty == false) ? cleanFocus : nil
        let cleanPriority = priority?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.priority = (cleanPriority?.isEmpty == false) ? cleanPriority : nil
    }

    /// Compact <=12-char display tag suitable for FreeWindowNext UI & PetHUD.
    /// Truncates strictly at semantic word boundaries (Chinese/English via `CFStringTokenizer`)
    /// so titles like `"Agent 高打断用户个性化实验"` become `"Agent 高打断用户"` instead of `"Agent 高打断用户个"`.
    public func compactDisplayTag(maxLength: Int = 12) -> String {
        let candidateTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidateTitle.isEmpty {
            let abbreviated = Self.abbreviateAtSemanticBoundary(candidateTitle, maxLength: maxLength)
            if abbreviated.count >= 2 {
                return abbreviated
            }
        }
        let proj = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !proj.isEmpty {
            return Self.abbreviateAtSemanticBoundary(proj, maxLength: maxLength)
        }
        return String(id.prefix(maxLength))
    }

    private static let trailingConnectorTokens: Set<String> = [
        "与", "和", "的", "及", "或", "在", "对", "为", "中", "以", "把", "被", "让", "由", "向",
        "and", "or", "of", "for", "to", "in", "on", "with", "the", "a", "an",
    ]

    /// Abbreviates `raw` to at most `maxLength` characters along semantic word boundaries
    /// (preserving natural spacing between English/Chinese tokens and stripping dangling connectors).
    public static func abbreviateAtSemanticBoundary(_ raw: String, maxLength: Int = 12) -> String {
        let collapsed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        guard maxLength > 0 else { return "" }
        if collapsed.count <= maxLength {
            return collapsed
        }

        let nsText = collapsed as NSString
        let cfText = collapsed as CFString
        let fullRange = CFRange(location: 0, length: nsText.length)
        let locale = Locale(identifier: "zh_CN") as CFLocale

        var tokens: [(text: String, range: NSRange)] = []
        if let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            cfText,
            fullRange,
            kCFStringTokenizerUnitWord,
            locale
        ) {
            var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            while tokenType != [] {
                let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if r.location != kCFNotFound, r.length > 0 {
                    let nsRange = NSRange(location: r.location, length: r.length)
                    let tokenText = nsText.substring(with: nsRange)
                    tokens.append((tokenText, nsRange))
                }
                tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            }
        }

        var selected: [(text: String, range: NSRange)] = []
        if !tokens.isEmpty {
            for token in tokens {
                let candidateEnd = token.range.location + token.range.length
                let candidateSlice = nsText.substring(to: candidateEnd)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if candidateSlice.count <= maxLength {
                    selected.append(token)
                } else {
                    break
                }
            }

            // Drop trailing dangling 1-word connectors (e.g. "与", "和", "的", "and") if we still have >=2 chars.
            while selected.count > 1,
                  let last = selected.last,
                  trailingConnectorTokens.contains(last.text.lowercased()) {
                selected.removeLast()
            }

            if let last = selected.last {
                let endLoc = last.range.location + last.range.length
                let assembled = nsText.substring(to: endLoc)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if assembled.count >= 2 && assembled.count <= maxLength {
                    return assembled
                }
            }
        }

        // Fallback when the very first token itself exceeds `maxLength` (e.g. a long CamelCase identifier).
        let hardClipped = String(collapsed.prefix(maxLength))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return hardClipped.isEmpty ? String(collapsed.prefix(maxLength)) : hardClipped
    }

    public func promptLine() -> String {
        var parts = [id]
        if !project.isEmpty {
            parts.append("[\(project)]")
        }
        parts.append(title)
        return parts.joined(separator: " ")
    }
}

public struct MemoryHubTaskMatch: Equatable {
    public let candidate: MemoryHubTaskCandidate
    public let score: Double
    public let reason: String

    public init(candidate: MemoryHubTaskCandidate, score: Double, reason: String) {
        self.candidate = candidate
        self.score = score
        self.reason = reason
    }
}

/// Strictly read-only loader for Memory Hub's local `state/tasks.json` and optional `task_rules.json`.
/// Never writes to Memory Hub; silently returns an empty array on missing file, permission denial, or malformed JSON.
public final class MemoryHubContextLoader {
    public static let tasksPathEnvKey = "FREEWINDOW_MEMORY_HUB_TASKS_PATH"
    public static let defaultLimit = 30

    private static let terminalStatuses: Set<String> = [
        "CLOSED", "CANCELLED", "CANCELED", "COMPLETED", "ARCHIVED", "DONE"
    ]

    public static var defaultTasksFileURL: URL {
        if let envPath = ProcessInfo.processInfo.environment[tasksPathEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return URL(fileURLWithPath: (envPath as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MemoryHub/state/tasks.json")
    }

    public let tasksFileURL: URL
    private let rulesFileURLs: [URL]?

    public init(tasksFileURL: URL = defaultTasksFileURL, rulesFileURLs: [URL]? = nil) {
        self.tasksFileURL = tasksFileURL
        self.rulesFileURLs = rulesFileURLs
    }

    /// Loads active Memory Hub tasks sorted by personal_focus priority then recency.
    public func loadActiveTasks(limit: Int = defaultLimit, referenceDay: String? = nil) -> [MemoryHubTaskCandidate] {
        guard limit > 0,
              FileManager.default.isReadableFile(atPath: tasksFileURL.path),
              let data = try? Data(contentsOf: tasksFileURL),
              let rawRoot = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let dayKey = referenceDay ?? Self.todayDayKey()
        let focusRules = loadFocusRules(referenceDay: dayKey)

        var rawItems: [(key: String, dict: [String: Any])] = []
        if let dict = rawRoot as? [String: Any] {
            for (k, v) in dict {
                if let item = v as? [String: Any] {
                    rawItems.append((k, item))
                }
            }
        } else if let arr = rawRoot as? [[String: Any]] {
            for item in arr {
                let k = (item["id"] as? String) ?? ""
                rawItems.append((k, item))
            }
        } else {
            return []
        }

        var candidates: [MemoryHubTaskCandidate] = []
        candidates.reserveCapacity(min(rawItems.count, limit * 2))

        for (mapKey, item) in rawItems {
            let taskID = ((item["id"] as? String) ?? mapKey).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !taskID.isEmpty, !rawTitle.isEmpty else { continue }

            let status = ((item["status"] as? String) ?? "OPEN").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if Self.terminalStatuses.contains(status) { continue }
            if let closedOn = item["closed_on"] as? String, !closedOn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            let inlineFocus = (item["personal_focus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let ruleFocus = Self.resolveFocusStatus(taskID: taskID, title: rawTitle, rules: focusRules)
            let effectiveFocus = (inlineFocus?.isEmpty == false) ? inlineFocus : ruleFocus
            if effectiveFocus == "excluded" {
                continue
            }

            let projectKey = (item["project"] as? String) ?? ""
            let projectLabel = (item["project_label"] as? String) ?? ""
            let nextStep = item["next_step"] as? String
            let aliases = (item["aliases"] as? [Any])?.compactMap { $0 as? String } ?? []
            let updatedAt = ((item["updated_at"] as? String) ?? (item["source_day"] as? String) ?? (item["first_seen"] as? String) ?? "")
            let priority = (item["priority"] as? String)

            candidates.append(
                MemoryHubTaskCandidate(
                    id: taskID,
                    title: rawTitle,
                    project: projectLabel.isEmpty ? projectKey : projectLabel,
                    projectKey: projectKey,
                    status: status,
                    nextStep: nextStep,
                    aliases: aliases,
                    updatedAt: updatedAt,
                    personalFocus: effectiveFocus,
                    priority: priority
                )
            )
        }

        candidates.sort { lhs, rhs in
            let lPriority = (lhs.personalFocus == "priority") ? 1 : 0
            let rPriority = (rhs.personalFocus == "priority") ? 1 : 0
            if lPriority != rPriority { return lPriority > rPriority }
            let lBlocked = (lhs.status == "BLOCKED") ? 1 : 0
            let rBlocked = (rhs.status == "BLOCKED") ? 1 : 0
            if lBlocked != rBlocked { return lBlocked > rBlocked }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }

        return Array(candidates.prefix(limit))
    }

    public static func sanitizeShortText(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        let redacted = BreakContextSanitizer.redactSensitivePatterns(collapsed)
        if redacted.count <= maxLength {
            return redacted
        }
        return BreakContextSanitizer.truncate(redacted, maxLength: maxLength)
    }

    // MARK: - Focus rules (read-only mirror of MemoryHub task_rules.json)

    private struct FocusRule {
        let status: String
        let ids: Set<String>
        let matchTerms: [String]
        let effectiveOn: String
        let expiresOn: String
    }

    private func discoveredRulesURLs() -> [URL] {
        if let explicit = rulesFileURLs {
            return explicit
        }
        // Standard MemoryHub layout: <root>/state/tasks.json
        let stateDir = tasksFileURL.deletingLastPathComponent()
        let rootDir = stateDir.deletingLastPathComponent()
        return [
            rootDir.appendingPathComponent("app/memory_hub/task_rules.json"),
            rootDir.appendingPathComponent("config/task-rules.json"),
        ]
    }

    private func loadFocusRules(referenceDay: String) -> [FocusRule] {
        var rules: [FocusRule] = []
        for url in discoveredRulesURLs() {
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let focusArr = obj["focus"] as? [[String: Any]] else {
                continue
            }
            for row in focusArr {
                guard let rawStatus = row["status"] as? String else { continue }
                let status = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !status.isEmpty else { continue }
                let eff = (row["effective_on"] as? String) ?? ""
                let exp = (row["expires_on"] as? String) ?? "9999-12-31"
                if !eff.isEmpty && referenceDay < eff { continue }
                if !exp.isEmpty && referenceDay > exp { continue }
                let ids = Set((row["ids"] as? [Any])?.compactMap { $0 as? String } ?? [])
                let matchTerms = ((row["match"] as? [Any])?.compactMap { $0 as? String } ?? [])
                    .map { MemoryHubTaskMatcher.normalize($0) }
                    .filter { !$0.isEmpty }
                rules.append(FocusRule(status: status, ids: ids, matchTerms: matchTerms, effectiveOn: eff, expiresOn: exp))
            }
        }
        return rules
    }

    private static func resolveFocusStatus(taskID: String, title: String, rules: [FocusRule]) -> String? {
        guard !rules.isEmpty else { return nil }
        let normTitle = MemoryHubTaskMatcher.normalize(title)
        for rule in rules.reversed() {
            if rule.ids.contains(taskID) {
                return rule.status
            }
            if !normTitle.isEmpty && rule.matchTerms.contains(where: { normTitle.contains($0) }) {
                return rule.status
            }
        }
        return nil
    }

    private static func todayDayKey() -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }
}

/// Deterministic local matcher mapping sanitized work-segment signals to Memory Hub canonical tasks.
public enum MemoryHubTaskMatcher {
    private static let genericSignalStopWords: Set<String> = [
        "cursor", "windsurf", "xcode", "code", "chrome", "safari", "terminal", "iterm",
        "chatgpt", "grokbuild", "grok", "claude", "codex", "perplexity",
        "work", "task", "issue", "project", "doc", "docs", "test", "tests",
        "main", "index", "readme", "config", "json", "swift", "python",
        "文档", "任务", "项目", "问题", "测试", "评审", "开发", "调试", "讨论", "常规专注",
    ]

    public static func normalize(_ raw: String) -> String {
        raw.precomposedStringWithCompatibilityMapping
            .lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || isCJK($0) }
            .map(String.init)
            .joined()
    }

    public static func match(
        candidates: [MemoryHubTaskCandidate],
        workspaceNames: [String],
        weightedKeywords: [String: Int],
        fallbackKeywords: [String] = [],
        minimumScore: Double = 4.0
    ) -> MemoryHubTaskMatch? {
        guard !candidates.isEmpty else { return nil }

        let normWorkspaces = workspaceNames
            .map { normalize($0) }
            .filter { $0.count >= 3 && !genericSignalStopWords.contains($0) }

        var kwList: [(norm: String, weight: Double)] = []
        var seenKW: Set<String> = []
        let sortedWeighted = weightedKeywords.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        for (raw, w) in sortedWeighted {
            let norm = normalize(raw)
            guard norm.count >= 2, !genericSignalStopWords.contains(norm) else { continue }
            if seenKW.insert(norm).inserted {
                let scaled = min(3.0, max(1.0, Double(w) / 10.0))
                kwList.append((norm, scaled))
            }
        }
        for raw in fallbackKeywords {
            let norm = normalize(raw)
            guard norm.count >= 2, !genericSignalStopWords.contains(norm) else { continue }
            if seenKW.insert(norm).inserted {
                kwList.append((norm, 1.0))
            }
        }

        guard !normWorkspaces.isEmpty || !kwList.isEmpty else { return nil }

        var bestMatch: MemoryHubTaskMatch?

        for candidate in candidates {
            let normID = normalize(candidate.id)
            let normTitle = normalize(candidate.title)
            let normProject = normalize(candidate.project)
            let normProjectKey = normalize(candidate.projectKey)
            let normAliases = candidate.aliases.map { normalize($0) }.filter { $0.count >= 3 }
            let idTokens = extractSignificantTokens(candidate.id)
            let titleTokens = extractSignificantTokens(candidate.title)

            var score: Double = 0
            var reasons: [String] = []

            // 1. Workspace / Git repo signals (highest precision)
            for ws in normWorkspaces {
                if !normID.isEmpty && (ws == normID || normID.contains(ws)) && ws.count >= 4 {
                    score += 8.0
                    reasons.append("workspace_id")
                } else if normAliases.contains(where: { $0 == ws || $0.contains(ws) || ws.contains($0) }) {
                    score += 7.5
                    reasons.append("workspace_alias")
                } else if (!normProjectKey.isEmpty && normProjectKey.count >= 3 && (ws == normProjectKey || ws.contains(normProjectKey) || normProjectKey.contains(ws)))
                       || (!normProject.isEmpty && normProject.count >= 3 && (ws == normProject || ws.contains(normProject) || normProject.contains(ws))) {
                    score += 6.0
                    reasons.append("workspace_project")
                } else if !normTitle.isEmpty && normTitle.contains(ws) && ws.count >= 4 {
                    score += 6.5
                    reasons.append("workspace_title")
                }
            }

            // 2. Weighted title keywords
            for (kw, weight) in kwList {
                if !normID.isEmpty && kw == normID {
                    score += 10.0 * weight
                    reasons.append("exact_id")
                    continue
                }
                if normAliases.contains(kw) {
                    score += 8.0 * weight
                    reasons.append("exact_alias")
                    continue
                }
                if !normTitle.isEmpty && kw.count >= 3 && (normTitle.contains(kw) || (kw.count >= 5 && kw.contains(normTitle) && normTitle.count >= 4)) {
                    score += (kw.count >= 4 ? 5.0 : 3.5) * weight
                    reasons.append("title_hit")
                    continue
                }
                if (!normProject.isEmpty && normProject.count >= 3 && (kw == normProject || kw.contains(normProject) || normProject.contains(kw)))
                    || (!normProjectKey.isEmpty && normProjectKey.count >= 3 && (kw == normProjectKey || kw.contains(normProjectKey) || normProjectKey.contains(kw))) {
                    score += 4.5 * weight
                    reasons.append("project_hit")
                    continue
                }
                if titleTokens.contains(kw) && kw.count >= 3 {
                    score += 3.0 * weight
                    reasons.append("title_token")
                } else if idTokens.contains(kw) && kw.count >= 4 {
                    score += 3.5 * weight
                    reasons.append("id_token")
                }
            }

            if score > 0 && candidate.personalFocus == "priority" {
                score += 0.75
            }

            guard score >= minimumScore else { continue }
            if bestMatch == nil || score > bestMatch!.score || (score == bestMatch!.score && candidate.updatedAt > bestMatch!.candidate.updatedAt) {
                bestMatch = MemoryHubTaskMatch(
                    candidate: candidate,
                    score: score,
                    reason: reasons.first ?? "keyword_match"
                )
            }
        }

        return bestMatch
    }

    public static func findByID(_ id: String, in candidates: [MemoryHubTaskCandidate]) -> MemoryHubTaskCandidate? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = candidates.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        let normTarget = normalize(trimmed)
        return candidates.first { cand in
            normalize(cand.id) == normTarget
                || cand.aliases.contains(where: { normalize($0) == normTarget })
        }
    }

    private static func extractSignificantTokens(_ text: String) -> Set<String> {
        let separated = text.replacingOccurrences(of: #"[^A-Za-z0-9\u4E00-\u9FFF]+"#, with: " ", options: .regularExpression)
        var out: Set<String> = []
        for part in separated.split(separator: " ") {
            let norm = normalize(String(part))
            if norm.count >= 3 && !genericSignalStopWords.contains(norm) {
                out.insert(norm)
            }
        }
        return out
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }
}

/// Extracts sanitized workspace or Git repository names from foreground IDE / Terminal context
/// without ever retaining raw home directories, absolute paths, or secrets.
public enum WorkspaceContextExtractor {
    private static let ignoredDirectoryNames: Set<String> = [
        "users", "home", "src", "opt", "code", "workspace", "workspaces", "projects", "repos",
        "desktop", "documents", "downloads", "library", "applications", "tmp", "var", "etc",
        "bin", "sbin", "usr", "private", "volumes", "sources", "scripts", "tests", "dist", "build",
        "zsh", "bash", "sh", "fish", "tmux", "vim", "nvim", "node", "python", "python3",
        "cursor", "windsurf", "xcode", "visual studio code", "vs code", "terminal", "iterm", "iterm2", "warp", "ghostty",
        "chatgpt", "grok build", "grok", "claude", "codex", "perplexity",
    ]

    /// Extracts a single sanitized workspace / repo name from an optional AXDocument path/URL and window title.
    public static func extractWorkspaceName(
        appName: String,
        windowTitle: String?,
        documentPath: String? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        if let docPath = documentPath, let repo = extractFromDocumentPath(docPath, fileManager: fileManager) {
            return repo
        }
        if let title = windowTitle, let ws = extractFromWindowTitle(title, appName: appName) {
            return ws
        }
        return nil
    }

    /// Resolves a local file URL or POSIX path to its Git root folder name or conventional repo folder name.
    /// Never returns usernames or full paths.
    public static func extractFromDocumentPath(
        _ rawPath: String,
        fileManager: FileManager = .default
    ) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fileURL: URL
        if trimmed.lowercased().hasPrefix("file://"), let parsed = URL(string: trimmed) {
            fileURL = parsed
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            fileURL = URL(fileURLWithPath: expanded)
        } else {
            return nil
        }

        let path = fileURL.standardizedFileURL.path
        guard !path.isEmpty else { return nil }

        // 1. Walk up to locate a local `.git` entry (read-only metadata check only).
        var isDir: ObjCBool = false
        var current = fileURL.standardizedFileURL
        if fileManager.fileExists(atPath: current.path, isDirectory: &isDir) && !isDir.boolValue {
            current = current.deletingLastPathComponent()
        } else if !current.pathExtension.isEmpty {
            current = current.deletingLastPathComponent()
        }

        for _ in 0..<8 {
            let curPath = current.path
            if curPath == "/" || curPath.isEmpty { break }
            let gitEntry = current.appendingPathComponent(".git").path
            if fileManager.fileExists(atPath: gitEntry) {
                if let safe = sanitizeWorkspaceToken(current.lastPathComponent) {
                    return safe
                }
                break
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == curPath { break }
            current = parent
        }

        // 2. Fallback to conventional `/src/<repo>`, `/opt/<repo>`, `/projects/<repo>`, `/repos/<repo>`.
        let components = fileURL.standardizedFileURL.pathComponents.filter { $0 != "/" }
        let containerAnchors: Set<String> = ["src", "opt", "projects", "repos", "workspace", "workspaces", "code"]
        for idx in 0..<(components.count - 1) {
            if containerAnchors.contains(components[idx].lowercased()) {
                if let safe = sanitizeWorkspaceToken(components[idx + 1]) {
                    return safe
                }
            }
        }
        return nil
    }

    /// Parses common IDE / Terminal window title patterns (e.g., `File.swift — freewindow-next — Cursor`,
    /// `freewindow-next — zsh`, `~/src/freewindow-next`).
    public static func extractFromWindowTitle(_ rawTitle: String, appName: String) -> String? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Check embedded path hint like `~/src/freewindow-next` or `/Users/x/src/freewindow-next` before redaction strips it
        if let pathMatch = extractRepoFromEmbeddedPath(trimmed) {
            return pathMatch
        }

        let appLower = appName.lowercased()
        let isDevTool = isDevOrTerminalApp(appLower)
        guard isDevTool else { return nil }

        let safeTitle = TaskSegmentSnapshot.sanitizeTitleSegment(trimmed)
        let stripped = BreakContextSanitizer.stripAppSuffix(title: safeTitle, appName: appName)
        guard !stripped.isEmpty else { return nil }

        let unified = stripped
            .replacingOccurrences(of: " — ", with: "\n")
            .replacingOccurrences(of: " - ", with: "\n")
            .replacingOccurrences(of: " – ", with: "\n")
            .replacingOccurrences(of: " | ", with: "\n")
            .replacingOccurrences(of: " · ", with: "\n")
        let segments = unified
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !segments.isEmpty else { return nil }

        // In Cursor / VS Code / Xcode, the workspace/project name is typically the trailing segment
        // (after stripping `- Cursor`), whereas the leading segment is often the active file (`Foo.swift`).
        for seg in segments.reversed() {
            if let ws = sanitizeWorkspaceToken(seg) {
                return ws
            }
        }
        return nil
    }

    private static func extractRepoFromEmbeddedPath(_ text: String) -> String? {
        let pattern = #"(?:~|/(?:Users|home)/[^/\s]+)/(?:src|opt|projects|repos|workspace|workspaces|code)/([A-Za-z0-9._\-\u4E00-\u9FFF]{2,40})"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return sanitizeWorkspaceToken(String(text[r]))
    }

    public static func sanitizeWorkspaceToken(_ raw: String) -> String? {
        let cleaned = TaskSegmentSnapshot.sanitizeTitleSegment(raw)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]()（）「」\"'•●*")))
        guard cleaned.count >= 2, cleaned.count <= 32 else { return nil }
        let lower = cleaned.lowercased()
        if ignoredDirectoryNames.contains(lower) { return nil }
        // Avoid file names with common source/doc extensions (e.g. AppDelegate.swift, nightly_review.py)
        let codeExtensions = [".swift", ".py", ".ts", ".tsx", ".js", ".jsx", ".json", ".md", ".yml", ".yaml", ".toml", ".sh", ".go", ".rs", ".java", ".kt", ".cpp", ".c", ".h", ".html", ".css", ".sql", ".txt", ".log", ".jsonl", ".plist", ".xcodeproj", ".xcworkspace"]
        if codeExtensions.contains(where: { lower.hasSuffix($0) }) {
            return nil
        }
        if cleaned.contains("/") || cleaned.contains(" ") || cleaned.contains(":") || cleaned.contains("@") {
            return nil
        }
        if cleaned.allSatisfy({ $0.isNumber || $0.isPunctuation }) {
            return nil
        }
        return cleaned
    }

    private static func isDevOrTerminalApp(_ lower: String) -> Bool {
        let keywords = [
            "cursor", "windsurf", "xcode", "visual studio code", "vs code", "code",
            "intellij", "pycharm", "goland", "webstorm", "clion", "zed",
            "terminal", "终端", "iterm", "warp", "alacritty", "kitty", "ghostty", "hyper",
            "chatgpt", "grok build", "grok", "claude", "codex", "perplexity",
        ]
        return keywords.contains { lower.contains($0) }
    }
}
