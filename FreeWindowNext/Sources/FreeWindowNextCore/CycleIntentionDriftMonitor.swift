import Foundation

public enum DriftAppCategory: String, Codable, Equatable {
    case ide = "ide"
    case terminal = "terminal"
    case docs = "docs"
    case design = "design"
    case data = "data"
    case browser = "browser"
    case communication = "communication"
    case entertainment = "entertainment"
    case systemUtility = "system_utility"
    case other = "other"
}

public struct CycleIntentionDriftConfig: Codable, Equatable {
    public var driftThresholdSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval
    public var shortSwitchGraceSeconds: TimeInterval

    public init(
        driftThresholdSeconds: TimeInterval = 180,
        cooldownSeconds: TimeInterval = 600,
        shortSwitchGraceSeconds: TimeInterval = 25
    ) {
        self.driftThresholdSeconds = max(10, driftThresholdSeconds)
        self.cooldownSeconds = max(30, cooldownSeconds)
        self.shortSwitchGraceSeconds = max(0, shortSwitchGraceSeconds)
    }
}

public struct DriftObservationSample: Equatable {
    public let now: TimeInterval
    public let appName: String
    public let bundleID: String
    public let sanitizedWindowTitle: String?
    public let workspaceName: String?
    public let isActiveWork: Bool
    public let isMeetingActive: Bool
    public let isCommsMode: Bool
    public let idleSeconds: TimeInterval

    public init(
        now: TimeInterval,
        appName: String,
        bundleID: String = "",
        sanitizedWindowTitle: String? = nil,
        workspaceName: String? = nil,
        isActiveWork: Bool = true,
        isMeetingActive: Bool = false,
        isCommsMode: Bool = false,
        idleSeconds: TimeInterval = 0
    ) {
        self.now = now
        self.appName = PhaseStats.sanitizeAppName(appName)
        self.bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sanitizedWindowTitle = sanitizedWindowTitle.flatMap {
            let s = BreakContextSanitizer.sanitizeWindowTitle($0)
            return s.isEmpty ? nil : s
        }
        self.workspaceName = workspaceName.flatMap { WorkspaceContextExtractor.sanitizeWorkspaceToken($0) }
        self.isActiveWork = isActiveWork
        self.isMeetingActive = isMeetingActive
        self.isCommsMode = isCommsMode
        self.idleSeconds = max(0, idleSeconds)
    }
}

public enum IntentionAlignmentVerdict: Equatable {
    case aligned(reason: String)
    case auxiliary(reason: String)
    case drifting(reason: String, category: DriftAppCategory)
    case neutral
}

public struct CycleIntentionDriftEvent: Equatable {
    public let driftSeconds: Int
    public let reason: String
    public let category: DriftAppCategory
    public let frontAppCategory: DriftAppCategory
    public let lockedLabels: [String]
    public let timestamp: TimeInterval

    public init(
        driftSeconds: Int,
        reason: String,
        category: DriftAppCategory,
        frontAppCategory: DriftAppCategory,
        lockedLabels: [String],
        timestamp: TimeInterval
    ) {
        self.driftSeconds = max(0, driftSeconds)
        self.reason = reason
        self.category = category
        self.frontAppCategory = frontAppCategory
        self.lockedLabels = lockedLabels
        self.timestamp = timestamp
    }

    /// Strictly sanitized payload for `cycle_intention_drift` JSONL logging (never logs raw titles or URLs).
    public func logPayload() -> [String: String] {
        [
            "drift_seconds": String(driftSeconds),
            "reason": FeatureTelemetry.sanitizeField(reason, fallback: "off_focus", maxLength: 32),
            "category": category.rawValue,
            "front_app_category": frontAppCategory.rawValue,
            "locked_count": String(lockedLabels.count),
            "locked_labels": lockedLabels.joined(separator: ","),
        ]
    }
}

public struct CycleIntentionDriftState: Equatable {
    public let isDrifting: Bool
    public let continuousDriftSeconds: TimeInterval
    public let driftSubtitle: String?
    public let emittedEvent: CycleIntentionDriftEvent?
    public let verdict: IntentionAlignmentVerdict

    public init(
        isDrifting: Bool,
        continuousDriftSeconds: TimeInterval,
        driftSubtitle: String?,
        emittedEvent: CycleIntentionDriftEvent?,
        verdict: IntentionAlignmentVerdict
    ) {
        self.isDrifting = isDrifting
        self.continuousDriftSeconds = max(0, continuousDriftSeconds)
        self.driftSubtitle = driftSubtitle
        self.emittedEvent = emittedEvent
        self.verdict = verdict
    }
}

/// Lightweight real-time alignment detector comparing foreground app category, sanitized window keywords,
/// and workspace name against the locked 1–2 cycle focus tasks.
/// Never pops interrupting windows—exposes gentle PetHUD micro-hint state and sanitized drift events with cooldown.
public final class CycleIntentionDriftMonitor {
    public var config: CycleIntentionDriftConfig
    public private(set) var lockedIntention: LockedCycleIntention?
    public private(set) var isDrifting: Bool = false
    public private(set) var continuousDriftSeconds: TimeInterval = 0
    public private(set) var totalDriftEventsInCycle: Int = 0
    public private(set) var totalDriftSecondsInCycle: TimeInterval = 0

    private var lockedProfile: LockedFocusProfile?
    private var lastObserveAt: TimeInterval?
    private var lastEventEmittedAt: TimeInterval = -.infinity
    private var nonAlignedStreakSeconds: TimeInterval = 0
    private var nonDriftRecoverySeconds: TimeInterval = 0
    private static let auxiliaryRecoveryResetSeconds: TimeInterval = 30

    public init(config: CycleIntentionDriftConfig = CycleIntentionDriftConfig()) {
        self.config = config
    }

    public func setLockedIntention(_ intention: LockedCycleIntention?) {
        reset()
        self.lockedIntention = intention
        if let intention, intention.hasConcreteFocus {
            self.lockedProfile = LockedFocusProfile(from: intention)
        } else {
            self.lockedProfile = nil
        }
    }

    public func reset() {
        isDrifting = false
        continuousDriftSeconds = 0
        totalDriftEventsInCycle = 0
        totalDriftSecondsInCycle = 0
        lastObserveAt = nil
        lastEventEmittedAt = -.infinity
        nonAlignedStreakSeconds = 0
        nonDriftRecoverySeconds = 0
    }

    @discardableResult
    public func observe(_ sample: DriftObservationSample) -> CycleIntentionDriftState {
        let dt: TimeInterval
        if let prev = lastObserveAt {
            dt = max(0, min(15.0, sample.now - prev))
        } else {
            dt = 0
        }
        lastObserveAt = sample.now

        guard let intention = lockedIntention,
              intention.hasConcreteFocus,
              let profile = lockedProfile else {
            isDrifting = false
            continuousDriftSeconds = 0
            return CycleIntentionDriftState(
                isDrifting: false,
                continuousDriftSeconds: 0,
                driftSubtitle: nil,
                emittedEvent: nil,
                verdict: .neutral
            )
        }

        // Respect full-day communication mode: suppress drift micro-hint & pause drift accumulation
        if sample.isCommsMode {
            isDrifting = false
            nonAlignedStreakSeconds = 0
            return CycleIntentionDriftState(
                isDrifting: false,
                continuousDriftSeconds: continuousDriftSeconds,
                driftSubtitle: nil,
                emittedEvent: nil,
                verdict: .neutral
            )
        }

        // Pause drift accumulation when inactive, in meeting, or idle
        guard sample.isActiveWork, !sample.isMeetingActive, sample.idleSeconds < 60 else {
            return CycleIntentionDriftState(
                isDrifting: isDrifting,
                continuousDriftSeconds: continuousDriftSeconds,
                driftSubtitle: isDrifting ? makeSubtitle(for: intention) : nil,
                emittedEvent: nil,
                verdict: .neutral
            )
        }

        let verdict = Self.evaluateAlignment(sample: sample, profile: profile)
        var emittedEvent: CycleIntentionDriftEvent?

        switch verdict {
        case .aligned:
            // Returning to locked focus immediately restores calm state
            isDrifting = false
            continuousDriftSeconds = 0
            nonAlignedStreakSeconds = 0
            nonDriftRecoverySeconds = 0

        case .auxiliary, .neutral:
            // Brief helper switches do not reset an in-progress distraction streak, but staying on
            // non-distracting work tools continuously (>= 30s) cleanly clears stale drift instead of sticking forever.
            nonAlignedStreakSeconds = 0
            nonDriftRecoverySeconds += dt
            if nonDriftRecoverySeconds >= Self.auxiliaryRecoveryResetSeconds {
                isDrifting = false
                continuousDriftSeconds = 0
            }

        case .drifting(let reason, let category):
            nonDriftRecoverySeconds = 0
            nonAlignedStreakSeconds += dt
            if nonAlignedStreakSeconds > config.shortSwitchGraceSeconds {
                let effectiveDt = (continuousDriftSeconds == 0)
                    ? nonAlignedStreakSeconds
                    : dt
                continuousDriftSeconds += effectiveDt
                totalDriftSecondsInCycle += dt
            }

            if continuousDriftSeconds >= config.driftThresholdSeconds {
                isDrifting = true
                if (sample.now - lastEventEmittedAt) >= config.cooldownSeconds {
                    lastEventEmittedAt = sample.now
                    totalDriftEventsInCycle += 1
                    let appCat = Self.classifyApp(appName: sample.appName, bundleID: sample.bundleID)
                    emittedEvent = CycleIntentionDriftEvent(
                        driftSeconds: Int(round(continuousDriftSeconds)),
                        reason: reason,
                        category: category,
                        frontAppCategory: appCat,
                        lockedLabels: intention.lockedLabels,
                        timestamp: sample.now
                    )
                }
            }
        }

        return CycleIntentionDriftState(
            isDrifting: isDrifting,
            continuousDriftSeconds: continuousDriftSeconds,
            driftSubtitle: isDrifting ? makeSubtitle(for: intention) : nil,
            emittedEvent: emittedEvent,
            verdict: verdict
        )
    }

    // MARK: - Pure Alignment Evaluation

    public static func classifyApp(appName: String, bundleID: String = "") -> DriftAppCategory {
        let lowerApp = appName.lowercased()
        let lowerBundle = bundleID.lowercased()

        if lowerBundle.contains("freewindow") || lowerApp.contains("freewindow") {
            return .systemUtility
        }
        let utilKeywords = [
            "finder", "访达", "spotlight", "raycast", "alfred", "1password", "keychain",
            "system settings", "系统设置", "system preferences", "calculator", "计算器",
            "screenshot", "截屏", "preview", "预览", "dictionary", "词典", "bob", "easydict",
            "activity monitor", "活动监视器", "cleanmymac", "bartender"
        ]
        if utilKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .systemUtility
        }

        let ideKeywords = [
            "cursor", "xcode", "visual studio code", "vscode", "intellij", "pycharm",
            "goland", "webstorm", "clion", "zed", "android studio", "sublime", "neovim", "vim",
            "grok build", "grokbuild", "codex", "windsurf", "trae", "antigravity", "claude code"
        ]
        if lowerApp == "code" || ideKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .ide
        }

        let termKeywords = ["terminal", "终端", "iterm", "warp", "ghostty", "kitty", "alacritty", "wezterm", "hyper"]
        if termKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .terminal
        }

        let designKeywords = ["figma", "sketch", "pixelmator", "photoshop", "illustrator", "blender", "framer", "canva"]
        if designKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .design
        }

        let dataKeywords = ["excel", "numbers", "tableau", "datagrip", "dbeaver", "sequel", "tableplus"]
        if dataKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .data
        }

        let docsKeywords = [
            "notion", "obsidian", "typora", "bear", "pages", "word", "wps",
            "notes", "备忘录", "craft", "logseq", "ulysses", "keynote", "powerpoint", "linear",
            "chatgpt", "claude", "deepseek", "kimi", "yuanbao", "元宝", "perplexity"
        ]
        if docsKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .docs
        }

        let entertainmentKeywords = [
            "bilibili", "哔哩哔哩", "douyin", "抖音", "youtube", "netflix", "spotify",
            "music", "音乐", "steam", "twitter", "weibo", "微博", "xiaohongshu", "小红书",
            "tv", "播客", "podcasts", "games"
        ]
        if entertainmentKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .entertainment
        }

        let commKeywords = [
            "wechat", "微信", "wecom", "wework", "企业微信", "slack", "feishu", "飞书",
            "lark", "dingtalk", "钉钉", "messages", "信息", "mail", "邮件", "outlook",
            "telegram", "discord", "qq"
        ]
        if commKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .communication
        }

        let browserKeywords = ["chrome", "safari", "arc", "firefox", "edge", "brave", "opera", "dia", "orion"]
        if browserKeywords.contains(where: { lowerApp.contains($0) || lowerBundle.contains($0) }) {
            return .browser
        }

        return .other
    }

    private static let distractionTitlePatterns: [String] = [
        "bilibili", "哔哩哔哩", "youtube", "抖音", "douyin", "小红书", "xiaohongshu",
        "微博", "weibo", "知乎", "zhihu", "淘宝", "taobao", "京东", "jd.com", "拼多多",
        "豆瓣", "netflix", "twitch", "reddit", "twitter", "x.com", "虎扑", "nga", "v2ex", "热搜", "摸鱼"
    ]

    private static let techReferenceTitlePatterns: [String] = [
        "github", "gitlab", "pull request", "merge request", "documentation", "docs",
        "apple developer", "stackoverflow", "swift", "python", "iwiki", "confluence", "jira", "tapd", "linear"
    ]

    private static func evaluateAlignment(
        sample: DriftObservationSample,
        profile: LockedFocusProfile
    ) -> IntentionAlignmentVerdict {
        let appCategory = classifyApp(appName: sample.appName, bundleID: sample.bundleID)
        if appCategory == .systemUtility {
            return .auxiliary(reason: "system_utility")
        }

        let titleLower = (sample.sanitizedWindowTitle ?? "").lowercased()
        let normTitle = MemoryHubTaskMatcher.normalize(sample.sanitizedWindowTitle ?? "")
        let normWS = sample.workspaceName.map { MemoryHubTaskMatcher.normalize($0) }

        // 1. Direct workspace match against locked tasks
        if let ws = normWS, ws.count >= 3 {
            if profile.matchesToken(ws) {
                return .aligned(reason: "workspace_match")
            }
        }

        // 2. Direct sanitized title keyword match against locked tasks
        if normTitle.count >= 2 && profile.matchesText(normTitle) {
            return .aligned(reason: "title_keyword_match")
        }

        // 3. Explicit entertainment app or distraction browser site
        if appCategory == .entertainment {
            return .drifting(reason: "entertainment_app", category: .entertainment)
        }
        if !titleLower.isEmpty && distractionTitlePatterns.contains(where: { titleLower.contains($0) }) {
            return .drifting(reason: "distraction_site", category: .entertainment)
        }

        // 4. Switched to a clearly unrelated code workspace/repo when locked task has explicit workspace/project identity
        if let ws = normWS, ws.count >= 3, profile.hasExplicitProjectAnchor, !profile.matchesToken(ws) {
            return .drifting(reason: "unrelated_workspace", category: appCategory)
        }

        // 5. Communication / IM apps when locked focus is NOT communication-related
        if appCategory == .communication && !profile.allowsCommunication {
            return .drifting(reason: "off_focus_communication", category: .communication)
        }

        // 6. Browser technical reference stays auxiliary/aligned for coding/docs tasks
        if appCategory == .browser {
            if !titleLower.isEmpty && techReferenceTitlePatterns.contains(where: { titleLower.contains($0) }) {
                return .auxiliary(reason: "reference_browsing")
            }
            // Generic browser tab without distraction or match stays neutral/auxiliary to prevent false alarms
            return .auxiliary(reason: "browser_neutral")
        }

        // 7. Same work category (IDE / Terminal / Docs / Design / Data) matches inferred focus domain
        if profile.expectedCategories.contains(appCategory) {
            return .aligned(reason: "category_match")
        }

        // Terminal is always a reasonable helper for coding/data tasks
        if appCategory == .terminal && (profile.expectedCategories.contains(.ide) || profile.expectedCategories.contains(.data)) {
            return .auxiliary(reason: "dev_helper_terminal")
        }

        // Docs are reasonable helper for engineering/design tasks
        if appCategory == .docs && (profile.expectedCategories.contains(.ide) || profile.expectedCategories.contains(.design)) {
            return .auxiliary(reason: "reference_docs")
        }

        if appCategory == .other {
            return .neutral
        }

        return .drifting(reason: "app_category_mismatch", category: appCategory)
    }

    private func makeSubtitle(for intention: LockedCycleIntention) -> String {
        if let label = intention.lockedLabels.first {
            return "略偏离 · 回「\(label)」"
        }
        return "略偏离本轮焦点"
    }
}

// MARK: - Locked Focus Keyword & Domain Profile

private struct LockedFocusProfile {
    let normalizedTokens: Set<String>
    let expectedCategories: Set<DriftAppCategory>
    let allowsCommunication: Bool
    let hasExplicitProjectAnchor: Bool

    private static let stopWords: Set<String> = [
        "任务", "项目", "优化", "开发", "推进", "整理", "排查", "完成", "问题",
        "需求", "工作", "处理", "功能", "模块", "系统", "常规专注", "焦点任务",
        "task", "work", "fix", "feat", "update", "project", "phase"
    ]

    init(from intention: LockedCycleIntention) {
        var rawTexts: [String] = []
        var projectAnchor = false

        for cand in intention.selectedCandidates {
            rawTexts.append(cand.title)
            rawTexts.append(cand.shortLabel)
            if let proj = cand.project, !proj.isEmpty {
                rawTexts.append(proj)
                projectAnchor = true
            }
            if let ns = cand.nextStep, !ns.isEmpty {
                rawTexts.append(ns)
            }
            for alias in cand.aliases {
                rawTexts.append(alias)
                if alias.count >= 3 {
                    projectAnchor = true
                }
            }
        }
        if let custom = intention.customGoalText, !custom.isEmpty {
            rawTexts.append(custom)
        }

        var tokens: Set<String> = []
        for text in rawTexts {
            let normFull = MemoryHubTaskMatcher.normalize(text)
            if normFull.count >= 3 && !Self.stopWords.contains(normFull) {
                tokens.insert(normFull)
            }
            let separated = text.replacingOccurrences(
                of: #"[^A-Za-z0-9\u4E00-\u9FFF]+"#,
                with: " ",
                options: .regularExpression
            )
            for part in separated.split(separator: " ") {
                let norm = MemoryHubTaskMatcher.normalize(String(part))
                if norm.count >= 2 && !Self.stopWords.contains(norm) {
                    tokens.insert(norm)
                }
            }
        }
        self.normalizedTokens = tokens
        self.hasExplicitProjectAnchor = projectAnchor

        let combinedLower = rawTexts.joined(separator: " ").lowercased()
        var categories: Set<DriftAppCategory> = []

        if Self.containsAny(combinedLower, ["代码", "开发", "调试", "架构", "单测", "测试", "bug", "pr", "git", "swift", "python", "api", "脚本", "cli", "重构", "算法", "窗口", "布局", "freewindow", "编译", "构建", "实现"]) {
            categories.insert(.ide)
            categories.insert(.terminal)
        }
        if Self.containsAny(combinedLower, ["文档", "方案", "prd", "评审", "总结", "复盘", "wiki", "iwiki", "汇报", "ppt", "规划", "写作", "口径", "笔记", "周报", "报告"]) {
            categories.insert(.docs)
            categories.insert(.browser)
        }
        if Self.containsAny(combinedLower, ["设计", "原型", "视觉", "figma", "ui", "ux", "交互", "图标"]) {
            categories.insert(.design)
        }
        if Self.containsAny(combinedLower, ["数据", "指标", "sql", "看板", "报表", "excel", "评测", "分析", "实验"]) {
            categories.insert(.data)
            categories.insert(.ide)
            categories.insert(.browser)
        }
        let commAllowed = Self.containsAny(combinedLower, ["沟通", "同步", "对接", "回复", "邮件", "会议", "答疑", "企微", "微信", "slack", "飞书", "协作", "跟进"])
        if commAllowed {
            categories.insert(.communication)
        }

        if categories.isEmpty {
            // Default creative work set when goal domain is generic
            categories = [.ide, .terminal, .docs, .design, .data]
        }

        self.expectedCategories = categories
        self.allowsCommunication = commAllowed
    }

    func matchesToken(_ normToken: String) -> Bool {
        guard normToken.count >= 2 else { return false }
        if normalizedTokens.contains(normToken) { return true }
        return normalizedTokens.contains { tok in
            tok.count >= 3 && (tok.contains(normToken) || normToken.contains(tok))
        }
    }

    func matchesText(_ normText: String) -> Bool {
        guard normText.count >= 2 else { return false }
        return normalizedTokens.contains { tok in
            tok.count >= 2 && normText.contains(tok)
        }
    }

    private static func containsAny(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains { text.contains($0) }
    }
}
