import Foundation

/// Deterministic task-mapping rule priority tier.
/// Strict precedence: Git repo root > project directory > URL/domain > app name + window title keyword.
public enum TaskRuleMatchKind: String, Codable, CaseIterable, Sendable {
    case gitRepoRoot = "git_repo_root"
    case projectDirectory = "project_directory"
    case urlDomain = "url_domain"
    case appTitleKeyword = "app_title_keyword"

    /// Higher priority wins unconditionally.
    public var priority: Int {
        switch self {
        case .gitRepoRoot: return 400
        case .projectDirectory: return 300
        case .urlDomain: return 200
        case .appTitleKeyword: return 100
        }
    }

    public var displayLabel: String {
        switch self {
        case .gitRepoRoot: return "Git 仓库"
        case .projectDirectory: return "项目目录"
        case .urlDomain: return "URL / 域名"
        case .appTitleKeyword: return "应用 + 标题词"
        }
    }
}

/// Persisted deterministic rule mapping a local workspace/window signal to a task.
/// Stored in `~/.freewindow/task-rules.json` with `0600` permissions.
/// Never stores API keys, tokens, URL query strings, or raw `/Users/<name>/` prefixes.
public struct DeterministicTaskRule: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: TaskRuleMatchKind
    /// Normalized pattern:
    /// - `.gitRepoRoot` / `.projectDirectory`: sanitized path (`~/src/foo` or `/opt/foo`)
    /// - `.urlDomain`: lowercased host or host/path-prefix without query/fragment (`github.com/owner/repo`)
    /// - `.appTitleKeyword`: sanitized window title keyword (>= 2 chars)
    public var pattern: String
    /// Required for `.appTitleKeyword` so generic apps (e.g. Chrome) never create overly broad dead rules.
    public var appName: String?
    public var targetTaskID: String?
    public var targetTaskTag: String
    public var targetTaskTitle: String
    public var targetProject: String?
    public var createdAtISO: String
    public var updatedAtISO: String
    public var hitCount: Int
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        kind: TaskRuleMatchKind,
        pattern: String,
        appName: String? = nil,
        targetTaskID: String? = nil,
        targetTaskTag: String,
        targetTaskTitle: String? = nil,
        targetProject: String? = nil,
        createdAtISO: String? = nil,
        updatedAtISO: String? = nil,
        hitCount: Int = 0,
        enabled: Bool = true
    ) {
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let cleanedTitle = Self.sanitizeTargetTitle(targetTaskTitle ?? targetTaskTag)
        let cleanedTag = Self.sanitizeTargetTag(targetTaskTag.isEmpty ? cleanedTitle : targetTaskTag)
        self.id = id
        self.kind = kind
        self.pattern = Self.normalizePattern(pattern, kind: kind)
        self.appName = appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? appName?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        self.targetTaskID = targetTaskID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? targetTaskID?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        self.targetTaskTag = cleanedTag
        self.targetTaskTitle = cleanedTitle
        self.targetProject = targetProject?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? targetProject?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        self.createdAtISO = createdAtISO ?? nowISO
        self.updatedAtISO = updatedAtISO ?? nowISO
        self.hitCount = max(0, hitCount)
        self.enabled = enabled
    }

    /// Human-readable one-line rule summary for UI checkboxes and rule lists.
    public var ruleConditionDescription: String {
        switch kind {
        case .gitRepoRoot:
            return "Git 仓库 \(pattern)"
        case .projectDirectory:
            return "目录 \(pattern)"
        case .urlDomain:
            return "域名 \(pattern)"
        case .appTitleKeyword:
            if let app = appName, !app.isEmpty {
                return "\(app) · 「\(pattern)」"
            }
            return "标题词 「\(pattern)」"
        }
    }

    public var isValid: Bool {
        guard !pattern.isEmpty, !targetTaskTag.isEmpty else { return false }
        if kind == .appTitleKeyword {
            guard let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !app.isEmpty,
                  pattern.count >= 2 else {
                return false
            }
        }
        return true
    }

    public static func sanitizeTargetTitle(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 64 { return cleaned }
        return String(cleaned.prefix(64))
    }

    public static func sanitizeTargetTag(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 24 { return cleaned }
        return String(cleaned.prefix(24))
    }

    public static func normalizePathPattern(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("file://"), let url = URL(string: s) {
            s = url.standardizedFileURL.path
        }
        // Normalize `/Users/<user>/...` or `/home/<user>/...` into `~/...` so usernames are never persisted.
        if let regex = try? NSRegularExpression(pattern: #"^/(?:Users|home)/[^/]+(?:/(.*))?$"#, options: [.caseInsensitive]) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            if let match = regex.firstMatch(in: s, options: [], range: range) {
                if match.numberOfRanges >= 2, let restRange = Range(match.range(at: 1), in: s), !s[restRange].isEmpty {
                    s = "~/" + String(s[restRange])
                } else {
                    s = "~"
                }
            }
        }
        // Collapse duplicate slashes and trim trailing slash (except root `/`).
        while s.contains("//") {
            s = s.replacingOccurrences(of: "//", with: "/")
        }
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    public static func normalizeURLDomainPattern(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        // Strip query string and fragment immediately to never persist tokens/secrets.
        if let qIdx = s.firstIndex(of: "?") { s = String(s[..<qIdx]) }
        if let hIdx = s.firstIndex(of: "#") { s = String(s[..<hIdx]) }
        if let url = URL(string: s.contains("://") ? s : "https://\(s)"), let host = url.host, !host.isEmpty {
            let lowerHost = host.lowercased()
            let cleanPath = url.path
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // Keep at most 2 safe path segments (e.g. github.com/owner/repo) to avoid over-specific URLs.
            let segments = cleanPath
                .split(separator: "/")
                .prefix(2)
                .map { String($0) }
                .filter { !$0.isEmpty && $0.count <= 48 && !$0.lowercased().contains("token") && !$0.lowercased().contains("secret") }
            if segments.isEmpty {
                return lowerHost
            }
            return "\(lowerHost)/\(segments.joined(separator: "/"))".lowercased()
        }
        return s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public static func normalizePattern(_ raw: String, kind: TaskRuleMatchKind) -> String {
        switch kind {
        case .gitRepoRoot, .projectDirectory:
            return normalizePathPattern(raw)
        case .urlDomain:
            return normalizeURLDomainPattern(raw)
        case .appTitleKeyword:
            let cleaned = TaskSegmentSnapshot.sanitizeTitleSegment(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count <= 48 { return cleaned }
            return String(cleaned.prefix(48))
        }
    }
}

/// Sanitized runtime signal extracted from the active window/segment for deterministic rule matching.
public struct WorkspaceRuleSignal: Equatable, Sendable {
    public var gitRepoRoots: [String]
    public var projectDirectories: [String]
    public var urlDomains: [String]
    public var workspaceNames: [String]
    public var appName: String?
    public var appNames: [String]
    public var windowTitles: [String]

    public init(
        gitRepoRoots: [String] = [],
        projectDirectories: [String] = [],
        urlDomains: [String] = [],
        workspaceNames: [String] = [],
        appName: String? = nil,
        appNames: [String] = [],
        windowTitles: [String] = []
    ) {
        self.gitRepoRoots = gitRepoRoots
            .map { DeterministicTaskRule.normalizePathPattern($0) }
            .filter { !$0.isEmpty }
        self.projectDirectories = projectDirectories
            .map { DeterministicTaskRule.normalizePathPattern($0) }
            .filter { !$0.isEmpty }
        self.urlDomains = urlDomains
            .map { DeterministicTaskRule.normalizeURLDomainPattern($0) }
            .filter { !$0.isEmpty }
        self.workspaceNames = workspaceNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appName = (trimmedApp?.isEmpty == false) ? trimmedApp : nil
        var allApps = appNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let app = self.appName, !allApps.contains(where: { $0.caseInsensitiveCompare(app) == .orderedSame }) {
            allApps.insert(app, at: 0)
        }
        self.appNames = allApps
        self.windowTitles = windowTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var isEmpty: Bool {
        gitRepoRoots.isEmpty &&
            projectDirectories.isEmpty &&
            urlDomains.isEmpty &&
            workspaceNames.isEmpty &&
            (appName == nil || windowTitles.isEmpty)
    }

    /// Primary human-readable label for the current active workspace context (for UI display).
    public var primaryContextLabel: String? {
        if let repo = gitRepoRoots.first, !repo.isEmpty {
            return (repo as NSString).lastPathComponent
        }
        if let ws = workspaceNames.first, !ws.isEmpty {
            return ws
        }
        if let dir = projectDirectories.first, !dir.isEmpty {
            return (dir as NSString).lastPathComponent
        }
        if let domain = urlDomains.first, !domain.isEmpty {
            return domain
        }
        if let app = appName, let title = windowTitles.first, !title.isEmpty {
            let short = title.count > 24 ? String(title.prefix(24)) : title
            return "\(app) · \(short)"
        }
        return nil
    }
}

/// Extracts rich, sanitized workspace signals (Git repo root, project directory, URL/domain,
/// app + title keyword) without exposing `/Users/<username>` or query secrets.
public enum WorkspaceRuleSignalExtractor {
    private static let browserKeywords = [
        "chrome", "safari", "arc", "firefox", "edge", "brave", "opera", "vivaldi", "orion", "dia", "comet", "zen"
    ]

    public static func extract(
        appName: String,
        windowTitle: String?,
        documentPath: String?,
        fileManager: FileManager = .default
    ) -> WorkspaceRuleSignal {
        var gitRoots: [String] = []
        var projectDirs: [String] = []
        var urlDomains: [String] = []
        var workspaceNames: [String] = []
        var titles: [String] = []

        if let docPath = documentPath?.trimmingCharacters(in: .whitespacesAndNewlines), !docPath.isEmpty {
            if docPath.lowercased().hasPrefix("http://") || docPath.lowercased().hasPrefix("https://") {
                let norm = DeterministicTaskRule.normalizeURLDomainPattern(docPath)
                if !norm.isEmpty { urlDomains.append(norm) }
            } else {
                let resolved = resolveLocalPaths(docPath, fileManager: fileManager)
                if let repoRoot = resolved.gitRepoRoot {
                    gitRoots.append(repoRoot)
                    let name = (repoRoot as NSString).lastPathComponent
                    if let safe = WorkspaceContextExtractor.sanitizeWorkspaceToken(name) {
                        workspaceNames.append(safe)
                    }
                }
                if let projDir = resolved.projectDirectory {
                    projectDirs.append(projDir)
                }
            }
        }

        if let rawTitle = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty {
            // Check for embedded local repo path (e.g. `~/src/freewindow-next` or `/Users/x/src/freewindow-next`)
            if let embeddedPath = extractEmbeddedLocalPath(rawTitle) {
                let norm = DeterministicTaskRule.normalizePathPattern(embeddedPath)
                if gitRoots.isEmpty {
                    // Check if embedded path has .git on disk (read-only)
                    let expanded = (embeddedPath as NSString).expandingTildeInPath
                    if fileManager.fileExists(atPath: (expanded as NSString).appendingPathComponent(".git")) {
                        gitRoots.append(norm)
                    } else {
                        projectDirs.append(norm)
                    }
                }
            }

            // Check for embedded URL / domain in browser or general title
            if let domain = extractDomainFromText(rawTitle, appName: appName) {
                if !urlDomains.contains(domain) {
                    urlDomains.append(domain)
                }
            }

            if let ws = WorkspaceContextExtractor.extractWorkspaceName(
                appName: appName,
                windowTitle: rawTitle,
                documentPath: documentPath,
                fileManager: fileManager
            ), !workspaceNames.contains(where: { $0.caseInsensitiveCompare(ws) == .orderedSame }) {
                workspaceNames.append(ws)
            }

            let sanitizedTitle = sanitizeTitleForRuleMatching(rawTitle, appName: appName)
            if !sanitizedTitle.isEmpty {
                titles.append(sanitizedTitle)
            }
        }

        return WorkspaceRuleSignal(
            gitRepoRoots: gitRoots,
            projectDirectories: projectDirs,
            urlDomains: urlDomains,
            workspaceNames: workspaceNames,
            appName: appName,
            appNames: [appName],
            windowTitles: titles
        )
    }

    /// Resolves a local file URL or POSIX path into sanitized `gitRepoRoot` (`~/...`) and `projectDirectory`.
    public static func resolveLocalPaths(
        _ rawPath: String,
        fileManager: FileManager = .default
    ) -> (gitRepoRoot: String?, projectDirectory: String?) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        let fileURL: URL
        if trimmed.lowercased().hasPrefix("file://"), let parsed = URL(string: trimmed) {
            fileURL = parsed
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            fileURL = URL(fileURLWithPath: expanded)
        } else {
            return (nil, nil)
        }

        var isDir: ObjCBool = false
        var current = fileURL.standardizedFileURL
        if fileManager.fileExists(atPath: current.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                current = current.deletingLastPathComponent()
            }
        } else if !current.pathExtension.isEmpty {
            current = current.deletingLastPathComponent()
        }

        let directoryNorm = DeterministicTaskRule.normalizePathPattern(current.path)

        var walker = current
        for _ in 0..<10 {
            let curPath = walker.path
            if curPath == "/" || curPath.isEmpty { break }
            let gitEntry = walker.appendingPathComponent(".git").path
            if fileManager.fileExists(atPath: gitEntry) {
                let repoNorm = DeterministicTaskRule.normalizePathPattern(curPath)
                return (repoNorm, directoryNorm)
            }
            let parent = walker.deletingLastPathComponent()
            if parent.path == curPath { break }
            walker = parent
        }

        return (nil, directoryNorm)
    }

    public static func extractEmbeddedLocalPath(_ text: String) -> String? {
        let pattern = #"(?:~|/(?:Users|home)/[^/\s]+)/(?:src|opt|projects|repos|workspace|workspaces|code)/[A-Za-z0-9._\-\u4E00-\u9FFF]+(?:/[A-Za-z0-9._\-\u4E00-\u9FFF]+)*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let r = Range(match.range, in: text) else {
            return nil
        }
        return String(text[r])
    }

    public static func extractDomainFromText(_ text: String, appName: String) -> String? {
        // Explicit URL first
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s\)\]\">]+"#, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, options: [], range: range),
               let r = Range(match.range, in: text) {
                let norm = DeterministicTaskRule.normalizeURLDomainPattern(String(text[r]))
                if !norm.isEmpty { return norm }
            }
        }

        // Bare domain (e.g. `github.com/betterxys/freeWindow` or `xy.woa.com`)
        let lowerApp = appName.lowercased()
        let isBrowser = browserKeywords.contains { lowerApp.contains($0) }
        if isBrowser || text.contains(".com") || text.contains(".woa.") || text.contains(".io") || text.contains(".dev") || text.contains(".org") || text.contains(".net") {
            let domainPattern = #"\b([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+\.(?:com|org|net|io|dev|ai|cn|app|co|gg|me|xyz|woa\.com|tencent\.com)(?:/[A-Za-z0-9._-]+){0,2})\b"#
            if let regex = try? NSRegularExpression(pattern: domainPattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                if let match = regex.firstMatch(in: text, options: [], range: range),
                   let r = Range(match.range(at: 1), in: text) {
                    let norm = DeterministicTaskRule.normalizeURLDomainPattern(String(text[r]))
                    if !norm.isEmpty { return norm }
                }
            }
        }
        return nil
    }

    public static func sanitizeTitleForRuleMatching(_ rawTitle: String, appName: String) -> String {
        let stripped = BreakContextSanitizer.stripAppSuffix(title: rawTitle, appName: appName)
        let safe = TaskSegmentSnapshot.sanitizeTitleSegment(stripped)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return safe
    }

    /// Picks a concise, non-generic keyword from a window title for `.appTitleKeyword` rule suggestions.
    public static func extractBestTitleKeyword(from rawTitle: String, appName: String) -> String? {
        let safe = sanitizeTitleForRuleMatching(rawTitle, appName: appName)
        guard !safe.isEmpty else { return nil }
        let unified = safe
            .replacingOccurrences(of: " — ", with: "\n")
            .replacingOccurrences(of: " - ", with: "\n")
            .replacingOccurrences(of: " – ", with: "\n")
            .replacingOccurrences(of: " | ", with: "\n")
            .replacingOccurrences(of: " · ", with: "\n")
        let segments = unified
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 40 }
        let genericNoise: Set<String> = [
            "new tab", "新标签页", "无标题", "untitled", "inbox", "home", "dashboard", "settings", "偏好设置"
        ]
        for seg in segments {
            let lower = seg.lowercased()
            if !genericNoise.contains(lower) && lower != appName.lowercased() {
                return seg
            }
        }
        return safe.count >= 2 ? String(safe.prefix(36)) : nil
    }
}

/// Result of matching a deterministic rule against a runtime workspace signal.
public struct DeterministicTaskRuleMatch: Equatable, Sendable {
    public let rule: DeterministicTaskRule
    public let matchedSignal: String

    public init(rule: DeterministicTaskRule, matchedSignal: String) {
        self.rule = rule
        self.matchedSignal = matchedSignal
    }
}

/// Evaluates deterministic task rules in strict priority order:
/// 1. Git repository root path
/// 2. Project directory path
/// 3. URL / domain
/// 4. App name + window title keyword
public enum DeterministicTaskRuleMatcher {
    public static func match(
        rules: [DeterministicTaskRule],
        signal: WorkspaceRuleSignal
    ) -> DeterministicTaskRuleMatch? {
        let enabledRules = rules.filter { $0.enabled && $0.isValid }
        guard !enabledRules.isEmpty else { return nil }

        // Sort strictly by tier priority desc, then specificity (longer pattern first), then newest updatedAtISO, then stable ID.
        let ordered = enabledRules.sorted { lhs, rhs in
            if lhs.kind.priority != rhs.kind.priority {
                return lhs.kind.priority > rhs.kind.priority
            }
            if lhs.pattern.count != rhs.pattern.count {
                return lhs.pattern.count > rhs.pattern.count
            }
            if lhs.updatedAtISO != rhs.updatedAtISO {
                return lhs.updatedAtISO > rhs.updatedAtISO
            }
            return lhs.id < rhs.id
        }

        for rule in ordered {
            if let matchedSignal = matches(rule: rule, signal: signal) {
                return DeterministicTaskRuleMatch(rule: rule, matchedSignal: matchedSignal)
            }
        }
        return nil
    }

    private static func matches(rule: DeterministicTaskRule, signal: WorkspaceRuleSignal) -> String? {
        let patternLower = rule.pattern.lowercased()
        switch rule.kind {
        case .gitRepoRoot:
            for repo in signal.gitRepoRoots {
                if pathMatches(candidatePath: repo, rulePath: rule.pattern) {
                    return repo
                }
            }
            // Fallback: if we only have workspace folder name (e.g. from window title without full AXDocument),
            // match against the lastPathComponent of the Git repo root.
            let repoName = (rule.pattern as NSString).lastPathComponent.lowercased()
            if repoName.count >= 2 {
                for ws in signal.workspaceNames where ws.lowercased() == repoName {
                    return ws
                }
            }
            return nil

        case .projectDirectory:
            for dir in signal.projectDirectories {
                if pathMatches(candidatePath: dir, rulePath: rule.pattern) {
                    return dir
                }
            }
            for repo in signal.gitRepoRoots {
                if pathMatches(candidatePath: repo, rulePath: rule.pattern) {
                    return repo
                }
            }
            return nil

        case .urlDomain:
            for domain in signal.urlDomains {
                if urlDomainMatches(candidateDomain: domain, rulePattern: patternLower) {
                    return domain
                }
            }
            // Also inspect window titles for host/path substring match
            for title in signal.windowTitles {
                let lowerTitle = title.lowercased()
                if lowerTitle.contains(patternLower) {
                    return patternLower
                }
            }
            return nil

        case .appTitleKeyword:
            guard let ruleApp = rule.appName?.lowercased(), !ruleApp.isEmpty else { return nil }
            let appMatched = signal.appNames.contains { app in
                let lower = app.lowercased()
                return lower == ruleApp || lower.contains(ruleApp) || ruleApp.contains(lower)
            }
            guard appMatched else { return nil }
            for title in signal.windowTitles {
                if title.lowercased().contains(patternLower) {
                    return "\(rule.appName ?? ""):\(rule.pattern)"
                }
            }
            for ws in signal.workspaceNames {
                if ws.lowercased().contains(patternLower) {
                    return "\(rule.appName ?? ""):\(ws)"
                }
            }
            return nil
        }
    }

    private static func pathMatches(candidatePath: String, rulePath: String) -> Bool {
        let cand = DeterministicTaskRule.normalizePathPattern(candidatePath).lowercased()
        let rule = DeterministicTaskRule.normalizePathPattern(rulePath).lowercased()
        guard !cand.isEmpty, !rule.isEmpty else { return false }
        if cand == rule { return true }
        return cand.hasPrefix(rule + "/")
    }

    private static func urlDomainMatches(candidateDomain: String, rulePattern: String) -> Bool {
        let cand = DeterministicTaskRule.normalizeURLDomainPattern(candidateDomain).lowercased()
        let rule = DeterministicTaskRule.normalizeURLDomainPattern(rulePattern).lowercased()
        guard !cand.isEmpty, !rule.isEmpty else { return false }
        if cand == rule { return true }
        // Rule has path prefix (e.g. github.com/owner/repo)
        if rule.contains("/") {
            return cand.hasPrefix(rule + "/")
        }
        // Rule is host-only (e.g. github.com or woa.com): allow exact host, host/path, or subdomain.host
        let candHost = cand.split(separator: "/").first.map(String.init) ?? cand
        if candHost == rule { return true }
        return candHost.hasSuffix("." + rule)
    }

    /// Suggests the single strongest deterministic rule that can be learned from the current workspace context.
    /// Returns `nil` if there is no reliable signal (prevents persisting generic app-only dead rules).
    public static func suggestRule(
        from signal: WorkspaceRuleSignal,
        targetTaskID: String?,
        targetTaskTitle: String,
        targetTaskTag: String? = nil,
        targetProject: String? = nil
    ) -> DeterministicTaskRule? {
        let cleanedTitle = DeterministicTaskRule.sanitizeTargetTitle(targetTaskTitle)
        guard !cleanedTitle.isEmpty else { return nil }
        let tag = DeterministicTaskRule.sanitizeTargetTag(targetTaskTag ?? cleanedTitle)

        if let repo = signal.gitRepoRoots.first, !repo.isEmpty {
            return DeterministicTaskRule(
                kind: .gitRepoRoot,
                pattern: repo,
                targetTaskID: targetTaskID,
                targetTaskTag: tag,
                targetTaskTitle: cleanedTitle,
                targetProject: targetProject
            )
        }
        if let dir = signal.projectDirectories.first, !dir.isEmpty {
            return DeterministicTaskRule(
                kind: .projectDirectory,
                pattern: dir,
                targetTaskID: targetTaskID,
                targetTaskTag: tag,
                targetTaskTitle: cleanedTitle,
                targetProject: targetProject
            )
        }
        if let domain = signal.urlDomains.first, !domain.isEmpty {
            return DeterministicTaskRule(
                kind: .urlDomain,
                pattern: domain,
                targetTaskID: targetTaskID,
                targetTaskTag: tag,
                targetTaskTitle: cleanedTitle,
                targetProject: targetProject
            )
        }
        if let app = signal.appName, !app.isEmpty {
            if let ws = signal.workspaceNames.first, ws.count >= 2 {
                return DeterministicTaskRule(
                    kind: .appTitleKeyword,
                    pattern: ws,
                    appName: app,
                    targetTaskID: targetTaskID,
                    targetTaskTag: tag,
                    targetTaskTitle: cleanedTitle,
                    targetProject: targetProject
                )
            }
            if let rawTitle = signal.windowTitles.first,
               let keyword = WorkspaceRuleSignalExtractor.extractBestTitleKeyword(from: rawTitle, appName: app) {
                return DeterministicTaskRule(
                    kind: .appTitleKeyword,
                    pattern: keyword,
                    appName: app,
                    targetTaskID: targetTaskID,
                    targetTaskTag: tag,
                    targetTaskTitle: cleanedTitle,
                    targetProject: targetProject
                )
            }
        }
        return nil
    }
}

/// On-disk container for `~/.freewindow/task-rules.json` (`0600`).
public struct TaskRulesDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var updatedAtISO: String
    public var rules: [DeterministicTaskRule]

    public init(
        schemaVersion: Int = 1,
        updatedAtISO: String = ISO8601DateFormatter().string(from: Date()),
        rules: [DeterministicTaskRule] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAtISO = updatedAtISO
        self.rules = rules
    }
}

/// Thread-safe local deterministic rule store (`~/.freewindow/task-rules.json`, strict `0600` permissions).
public final class TaskRulesStore {
    public let fileURL: URL
    private let lock = NSLock()
    private let fileManager: FileManager

    public init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let dir = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".freewindow", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("task-rules.json")
        }
    }

    public func loadRules() -> [DeterministicTaskRule] {
        lock.lock()
        defer { lock.unlock() }
        return loadDocumentLocked().rules
    }

    public func match(signal: WorkspaceRuleSignal) -> DeterministicTaskRuleMatch? {
        let rules = loadRules()
        return DeterministicTaskRuleMatcher.match(rules: rules, signal: signal)
    }

    /// Upserts a rule by `(kind, normalized pattern, normalized appName)`.
    /// Updates existing rule's target in place instead of creating duplicates.
    @discardableResult
    public func upsert(_ rule: DeterministicTaskRule, now: Date = Date()) -> DeterministicTaskRule? {
        guard rule.isValid else { return nil }
        lock.lock()
        defer { lock.unlock() }

        var doc = loadDocumentLocked()
        let nowISO = ISO8601DateFormatter().string(from: now)
        let normPattern = rule.pattern.lowercased()
        let normApp = rule.appName?.lowercased() ?? ""

        if let idx = doc.rules.firstIndex(where: {
            $0.kind == rule.kind &&
                $0.pattern.lowercased() == normPattern &&
                ($0.appName?.lowercased() ?? "") == normApp
        }) {
            var existing = doc.rules[idx]
            existing.targetTaskID = rule.targetTaskID
            existing.targetTaskTag = rule.targetTaskTag
            existing.targetTaskTitle = rule.targetTaskTitle
            existing.targetProject = rule.targetProject
            existing.enabled = rule.enabled
            existing.updatedAtISO = nowISO
            doc.rules[idx] = existing
            doc.updatedAtISO = nowISO
            saveDocumentLocked(doc)
            return existing
        } else {
            var inserted = rule
            inserted.createdAtISO = nowISO
            inserted.updatedAtISO = nowISO
            doc.rules.insert(inserted, at: 0)
            // Keep store bounded and fast (max 200 rules)
            if doc.rules.count > 200 {
                doc.rules = Array(doc.rules.prefix(200))
            }
            doc.updatedAtISO = nowISO
            saveDocumentLocked(doc)
            return inserted
        }
    }

    /// Deletes a deterministic rule by ID. Returns true if removed.
    @discardableResult
    public func delete(id: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var doc = loadDocumentLocked()
        let before = doc.rules.count
        doc.rules.removeAll { $0.id == id }
        guard doc.rules.count != before else { return false }
        doc.updatedAtISO = ISO8601DateFormatter().string(from: now)
        saveDocumentLocked(doc)
        return true
    }

    /// Increments `hitCount` for a matched rule.
    public func recordHit(id: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        var doc = loadDocumentLocked()
        guard let idx = doc.rules.firstIndex(where: { $0.id == id }) else { return }
        doc.rules[idx].hitCount += 1
        doc.rules[idx].updatedAtISO = ISO8601DateFormatter().string(from: now)
        doc.updatedAtISO = ISO8601DateFormatter().string(from: now)
        saveDocumentLocked(doc)
    }

    private func loadDocumentLocked() -> TaskRulesDocument {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let doc = try? JSONDecoder().decode(TaskRulesDocument.self, from: data) else {
            return TaskRulesDocument()
        }
        return doc
    }

    private func saveDocumentLocked(_ doc: TaskRulesDocument) {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(doc) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
