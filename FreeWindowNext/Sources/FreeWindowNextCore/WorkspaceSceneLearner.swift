import Foundation

public enum WorkspaceScreenRole: String, Codable, Equatable, Hashable, CaseIterable {
    case primary
    case secondary

    public static func parseStrict(_ raw: String) -> WorkspaceScreenRole? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "primary":
            return .primary
        case "secondary":
            return .secondary
        default:
            return nil
        }
    }

    /// Resolves `primary` / `secondary` against connected displays.
    /// Returns `nil` when requesting `.secondary` in a single-display setup.
    public func resolveDisplay(in displays: [DisplayInfo]) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        let sorted = WindowGeometry.sortLeftToRight(displays)
        let primaryDisplay = sorted.first(where: { $0.isMain }) ?? sorted[0]
        switch self {
        case .primary:
            return primaryDisplay
        case .secondary:
            guard sorted.count >= 2 else { return nil }
            if let nonMain = sorted.first(where: { $0.id != primaryDisplay.id }) {
                return nonMain
            }
            return sorted[1]
        }
    }

    public static func role(for displayId: String, in displays: [DisplayInfo]) -> WorkspaceScreenRole {
        let sorted = WindowGeometry.sortLeftToRight(displays)
        let primaryId = (sorted.first(where: { $0.isMain }) ?? sorted.first)?.id
        return displayId == primaryId ? .primary : .secondary
    }

    public static func leftDisplayRole(in displays: [DisplayInfo]) -> WorkspaceScreenRole {
        let sorted = WindowGeometry.sortLeftToRight(displays)
        guard let first = sorted.first else { return .primary }
        return role(for: first.id, in: sorted)
    }

    public static func rightDisplayRole(in displays: [DisplayInfo]) -> WorkspaceScreenRole {
        let sorted = WindowGeometry.sortLeftToRight(displays)
        guard sorted.count >= 2, let last = sorted.last else { return .secondary }
        return role(for: last.id, in: sorted)
    }
}

public enum WorkspaceScreenRegion: String, Codable, Equatable, Hashable, CaseIterable {
    case full
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf

    public static func parseStrict(_ raw: String) -> WorkspaceScreenRegion? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "full":
            return .full
        case "leftHalf":
            return .leftHalf
        case "rightHalf":
            return .rightHalf
        case "topHalf":
            return .topHalf
        case "bottomHalf":
            return .bottomHalf
        default:
            return nil
        }
    }

    public var chineseLabel: String {
        switch self {
        case .full: return "全屏"
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .topHalf: return "上半屏"
        case .bottomHalf: return "下半屏"
        }
    }

    public func targetRect(
        in visibleFrame: WMRect,
        windowFrame: WMRect? = nil,
        isResizable: Bool = true
    ) -> WMRect {
        let desired: WMRect
        switch self {
        case .full:
            desired = visibleFrame
        case .leftHalf:
            desired = WMRect(x: visibleFrame.x, y: visibleFrame.y, w: visibleFrame.w / 2, h: visibleFrame.h)
        case .rightHalf:
            let half = visibleFrame.w / 2
            desired = WMRect(x: visibleFrame.x + half, y: visibleFrame.y, w: visibleFrame.w - half, h: visibleFrame.h)
        case .topHalf:
            desired = WMRect(x: visibleFrame.x, y: visibleFrame.y, w: visibleFrame.w, h: visibleFrame.h / 2)
        case .bottomHalf:
            let half = visibleFrame.h / 2
            desired = WMRect(x: visibleFrame.x, y: visibleFrame.y + half, w: visibleFrame.w, h: visibleFrame.h - half)
        }
        guard !isResizable, let wf = windowFrame else {
            return WindowGeometry.clamp(desired, to: visibleFrame)
        }
        let centered = WMRect(
            x: desired.x + (desired.w - wf.w) / 2,
            y: desired.y + (desired.h - wf.h) / 2,
            w: wf.w,
            h: wf.h
        )
        return WindowGeometry.clamp(centered, to: visibleFrame)
    }

    public static func infer(windowFrame: WMRect, in visibleFrame: WMRect) -> WorkspaceScreenRegion {
        guard visibleFrame.w > 0, visibleFrame.h > 0 else { return .full }
        let relW = Double(windowFrame.w) / Double(visibleFrame.w)
        let relH = Double(windowFrame.h) / Double(visibleFrame.h)
        let relCenterX = Double(windowFrame.centerX - visibleFrame.x) / Double(visibleFrame.w)
        let relCenterY = Double(windowFrame.centerY - visibleFrame.y) / Double(visibleFrame.h)

        if relW >= 0.72 && relH >= 0.72 {
            return .full
        }
        if relW <= 0.62 && relH >= 0.62 {
            return relCenterX <= 0.5 ? .leftHalf : .rightHalf
        }
        if relH <= 0.62 && relW >= 0.62 {
            return relCenterY <= 0.5 ? .topHalf : .bottomHalf
        }
        if abs(relCenterX - 0.5) >= abs(relCenterY - 0.5) && abs(relCenterX - 0.5) >= 0.14 {
            return relCenterX < 0.5 ? .leftHalf : .rightHalf
        }
        if abs(relCenterY - 0.5) >= 0.14 {
            return relCenterY < 0.5 ? .topHalf : .bottomHalf
        }
        return .full
    }
}

public enum WorkspaceSanitizer {
    public static func sanitizeWindowTitle(_ raw: String, maxLength: Int = 48) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cleaned = trimmed
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9_\-\.]+"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
            .replacingOccurrences(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, with: "[EMAIL]", options: .regularExpression)
            .replacingOccurrences(of: #"/Users/[^\s/]+(/[^\s]*)?"#, with: "[PATH]", options: .regularExpression)
        return String(cleaned.prefix(maxLength))
    }

    public static func normalizeAppKey(_ appName: String) -> String {
        appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct WorkspaceLiveWindow: Codable, Equatable, Hashable {
    public let id: String
    public let appName: String
    public let bundleId: String
    public let title: String
    public let frame: WMRect
    public let displayId: String
    public let isFullScreen: Bool
    public let isResizable: Bool

    public init(
        id: String,
        appName: String,
        bundleId: String = "",
        title: String = "",
        frame: WMRect,
        displayId: String,
        isFullScreen: Bool = false,
        isResizable: Bool = true
    ) {
        self.id = id
        self.appName = appName
        self.bundleId = bundleId
        self.title = title
        self.frame = frame
        self.displayId = displayId
        self.isFullScreen = isFullScreen
        self.isResizable = isResizable
    }
}

public struct WorkspaceWindowPlacement: Codable, Equatable, Hashable {
    public let appName: String
    public let windowTitleHint: String?
    public let screen: WorkspaceScreenRole
    public let region: WorkspaceScreenRegion

    public init(
        appName: String,
        windowTitleHint: String? = nil,
        screen: WorkspaceScreenRole,
        region: WorkspaceScreenRegion
    ) {
        self.appName = appName
        let hint = windowTitleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.windowTitleHint = (hint?.isEmpty == false) ? hint : nil
        self.screen = screen
        self.region = region
    }
}

public struct WorkspaceLayoutAction: Codable, Equatable, Hashable {
    public let appName: String
    public let windowTitleHint: String?
    public let screen: WorkspaceScreenRole
    public let region: WorkspaceScreenRegion

    public init(
        appName: String,
        windowTitleHint: String? = nil,
        screen: WorkspaceScreenRole,
        region: WorkspaceScreenRegion
    ) {
        self.appName = appName
        let hint = windowTitleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.windowTitleHint = (hint?.isEmpty == false) ? hint : nil
        self.screen = screen
        self.region = region
    }
}

public struct WorkspaceScenePreset: Codable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var anchorApps: [String]
    public var placements: [WorkspaceWindowPlacement]
    public var observationCount: Int
    public var appliedCount: Int
    public var consecutiveIgnoreCount: Int
    public var lastSeenAtISO: String
    public var lastNudgedAtISO: String?

    public init(
        id: String,
        name: String,
        anchorApps: [String],
        placements: [WorkspaceWindowPlacement],
        observationCount: Int = 1,
        appliedCount: Int = 0,
        consecutiveIgnoreCount: Int = 0,
        lastSeenAtISO: String,
        lastNudgedAtISO: String? = nil
    ) {
        self.id = id
        self.name = name
        self.anchorApps = anchorApps
        self.placements = placements
        self.observationCount = observationCount
        self.appliedCount = appliedCount
        self.consecutiveIgnoreCount = consecutiveIgnoreCount
        self.lastSeenAtISO = lastSeenAtISO
        self.lastNudgedAtISO = lastNudgedAtISO
    }

    public func isAutoNudgeMuted(maxIgnoreBeforeMute: Int = 3) -> Bool {
        consecutiveIgnoreCount >= maxIgnoreBeforeMute
    }
}

public struct WorkspaceSceneObservation: Codable, Equatable {
    public let presetId: String
    public let recordedAtISO: String
    public let placements: [WorkspaceWindowPlacement]

    public init(presetId: String, recordedAtISO: String, placements: [WorkspaceWindowPlacement]) {
        self.presetId = presetId
        self.recordedAtISO = recordedAtISO
        self.placements = placements
    }
}

public struct WorkspaceSceneStoreState: Codable, Equatable {
    public var version: Int
    public var presets: [WorkspaceScenePreset]
    public var recentObservations: [WorkspaceSceneObservation]

    public init(
        version: Int = 1,
        presets: [WorkspaceScenePreset] = [],
        recentObservations: [WorkspaceSceneObservation] = []
    ) {
        self.version = version
        self.presets = presets
        self.recentObservations = recentObservations
    }
}

public struct WorkspaceSceneNudge: Equatable {
    public let preset: WorkspaceScenePreset
    public let reason: String
    public let overlapRatio: Double
    public let driftedWindowCount: Int
    public let message: String

    public init(
        preset: WorkspaceScenePreset,
        reason: String,
        overlapRatio: Double,
        driftedWindowCount: Int,
        message: String
    ) {
        self.preset = preset
        self.reason = reason
        self.overlapRatio = overlapRatio
        self.driftedWindowCount = driftedWindowCount
        self.message = message
    }
}

public enum WorkspaceLayoutPlanSource: String, Codable, Equatable {
    case localPreset
    case localRule
    case aiValidated
}

public struct WorkspaceLayoutPlan: Equatable {
    public let source: WorkspaceLayoutPlanSource
    public let summary: String
    public let actions: [WorkspaceLayoutAction]
    public let rejectedActionCount: Int
    public let matchedPresetId: String?

    public init(
        source: WorkspaceLayoutPlanSource,
        summary: String,
        actions: [WorkspaceLayoutAction],
        rejectedActionCount: Int = 0,
        matchedPresetId: String? = nil
    ) {
        self.source = source
        self.summary = summary
        self.actions = actions
        self.rejectedActionCount = rejectedActionCount
        self.matchedPresetId = matchedPresetId
    }
}

public struct WorkspaceNLPrompt: Equatable {
    public let systemPrompt: String
    public let userContent: String
}

public enum WorkspaceOverrideOutcome: Equatable {
    case overridden(feature: String, movedAppName: String, withinSeconds: Double)
    case retained(feature: String, elapsedSeconds: Double)
}

/// Pure 30-second post-layout manual drag/resize detector for `feature_overridden` telemetry.
public final class WorkspaceOverrideTracker {
    public struct TrackedSession: Equatable {
        public let feature: String
        public let appliedAt: TimeInterval
        public let expectedFrames: [String: WMRect]
        public let appNamesByWindowId: [String: String]
    }

    public let windowDurationSeconds: TimeInterval
    public let tolerancePx: Int
    private(set) public var activeSession: TrackedSession?

    public init(windowDurationSeconds: TimeInterval = 30.0, tolerancePx: Int = 48) {
        self.windowDurationSeconds = windowDurationSeconds
        self.tolerancePx = tolerancePx
    }

    public func beginTracking(
        feature: String,
        appliedAt: TimeInterval,
        expectedFrames: [String: WMRect],
        appNamesByWindowId: [String: String]
    ) {
        guard !expectedFrames.isEmpty else {
            activeSession = nil
            return
        }
        activeSession = TrackedSession(
            feature: feature,
            appliedAt: appliedAt,
            expectedFrames: expectedFrames,
            appNamesByWindowId: appNamesByWindowId
        )
    }

    public func cancel() {
        activeSession = nil
    }

    public func evaluate(currentFrames: [String: WMRect], now: TimeInterval) -> WorkspaceOverrideOutcome? {
        guard let session = activeSession else { return nil }
        let elapsed = max(0, now - session.appliedAt)

        for (winId, expected) in session.expectedFrames {
            guard let actual = currentFrames[winId] else { continue }
            let dx = abs(actual.x - expected.x)
            let dy = abs(actual.y - expected.y)
            let dw = abs(actual.w - expected.w)
            let dh = abs(actual.h - expected.h)
            if dx > tolerancePx || dy > tolerancePx || dw > tolerancePx || dh > tolerancePx {
                let app = session.appNamesByWindowId[winId] ?? "Unknown"
                activeSession = nil
                return .overridden(feature: session.feature, movedAppName: app, withinSeconds: elapsed)
            }
        }

        if elapsed >= windowDurationSeconds {
            activeSession = nil
            return .retained(feature: session.feature, elapsedSeconds: elapsed)
        }
        return nil
    }
}

/// Shared QuickSwitcher fuzzy matching and natural-language layout intent detection.
public enum WorkspaceQuickSwitcherIntent {
    public static let layoutKeywords: [String] = [
        "布局", "左屏", "右屏", "副屏", "主屏", "外接屏", "另一屏",
        "并排", "归位", "整理", "分屏", "排布", "上半屏", "下半屏",
        "左半屏", "右半屏", "双屏", "放左", "放右", "放到", "移到", "挪到"
    ]

    public static func normalizedNaturalLanguageQuery(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix(">") || trimmed.hasPrefix("＞") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    public static func hasExplicitPrefix(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix(">") || trimmed.hasPrefix("＞")
    }

    /// Returns true when the input is an explicit `>` command OR contains layout keywords without direct window matches.
    public static func isNaturalLanguageLayoutQuery(_ raw: String, matchedWindowCount: Int) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if hasExplicitPrefix(trimmed) {
            return !normalizedNaturalLanguageQuery(trimmed).isEmpty
        }
        guard matchedWindowCount == 0 else { return false }
        return layoutKeywords.contains { trimmed.localizedCaseInsensitiveContains($0) }
    }

    /// Scores a window against a search query; higher is better, `nil` means no match.
    public static func fuzzyScore(query rawQuery: String, appName: String, title: String) -> Int? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return 0 }
        let app = appName.lowercased()
        let win = title.lowercased()

        if app == query { return 1000 }
        if app.hasPrefix(query) { return 850 - min(100, app.count - query.count) }
        if app.contains(query) { return 700 - min(100, app.count - query.count) }
        if win.hasPrefix(query) { return 550 }
        if win.contains(query) { return 420 }

        if let subApp = subsequenceScore(query: query, target: app) {
            return 300 + subApp
        }
        if let subWin = subsequenceScore(query: query, target: win) {
            return 150 + subWin
        }
        return nil
    }

    private static func subsequenceScore(query: String, target: String) -> Int? {
        guard !query.isEmpty, !target.isEmpty else { return nil }
        var qIdx = query.startIndex
        var consecutive = 0
        var bonus = 0
        for ch in target {
            if ch == query[qIdx] {
                consecutive += 1
                bonus += consecutive * 4
                qIdx = query.index(after: qIdx)
                if qIdx == query.endIndex {
                    return min(120, bonus)
                }
            } else {
                consecutive = 0
            }
        }
        return nil
    }
}

/// Clusters recurring dual-screen window layouts, emits restrained alignment nudges with 3-ignore backoff,
/// and parses/strictly validates natural-language layout instructions.
public final class WorkspaceSceneLearner {
    public static var defaultStorageURL: URL {
        AppConfigStore.defaultDirectory.appendingPathComponent("workspace-scenes.json")
    }

    public let storageURL: URL
    public let minClusterObservations: Int
    public let maxIgnoreBeforeMute: Int
    public let nudgeCooldownSeconds: TimeInterval
    public let overlapTriggerRatio: Double
    public let maxCleanSnapshotOverlapRatio: Double

    private let lock = NSLock()
    private var state: WorkspaceSceneStoreState
    private let isoFormatter: ISO8601DateFormatter

    private static let ideAliases = [
        "cursor", "xcode", "visual studio code", "code", "intellij", "pycharm",
        "webstorm", "goland", "android studio", "zed", "sublime text", "nova", "trae", "windsurf"
    ]
    private static let browserAliases = [
        "google chrome", "chrome", "safari", "arc", "firefox", "microsoft edge", "edge", "brave", "dia", "orion"
    ]
    private static let docAliases = [
        "notion", "obsidian", "preview", "预览", "bear", "craft", "typora", "pages",
        "microsoft word", "word", "wps", "feishu", "飞书", "lark", "notes", "备忘录"
    ]
    private static let terminalAliases = [
        "terminal", "终端", "iterm2", "iterm", "warp", "ghostty", "alacritty", "wezterm", "kitty"
    ]
    private static let chatAliases = [
        "企业微信", "wecom", "wechat", "微信", "slack", "feishu", "飞书", "钉钉", "dingtalk", "discord", "telegram"
    ]
    private static let musicAliases = [
        "spotify", "music", "音乐", "qqmusic", "qq音乐", "neteasemusic", "网易云音乐"
    ]

    public init(
        storageURL: URL = WorkspaceSceneLearner.defaultStorageURL,
        minClusterObservations: Int = 3,
        maxIgnoreBeforeMute: Int = 3,
        nudgeCooldownSeconds: TimeInterval = 1800,
        overlapTriggerRatio: Double = 0.35,
        maxCleanSnapshotOverlapRatio: Double = 0.45
    ) {
        self.storageURL = storageURL
        self.minClusterObservations = max(1, minClusterObservations)
        self.maxIgnoreBeforeMute = max(1, maxIgnoreBeforeMute)
        self.nudgeCooldownSeconds = max(0, nudgeCooldownSeconds)
        self.overlapTriggerRatio = overlapTriggerRatio
        self.maxCleanSnapshotOverlapRatio = maxCleanSnapshotOverlapRatio

        let fmt = ISO8601DateFormatter()
        fmt.timeZone = TimeZone.current
        fmt.formatOptions = [.withInternetDateTime]
        self.isoFormatter = fmt
        self.state = Self.loadState(from: storageURL)
    }

    public func reload() {
        lock.lock()
        defer { lock.unlock() }
        state = Self.loadState(from: storageURL)
    }

    public func allPresets() -> [WorkspaceScenePreset] {
        lock.lock()
        defer { lock.unlock() }
        return state.presets.sorted {
            if $0.observationCount != $1.observationCount {
                return $0.observationCount > $1.observationCount
            }
            return $0.lastSeenAtISO > $1.lastSeenAtISO
        }
    }

    public func learnedPresets(minObservations: Int? = nil) -> [WorkspaceScenePreset] {
        let threshold = minObservations ?? minClusterObservations
        return allPresets().filter { $0.observationCount >= threshold }
    }

    /// Computes maximum pairwise overlap ratio (`intersection / min(areaA, areaB)`) among windows on the same display.
    public static func maxIntraDisplayOverlapRatio(
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> Double {
        let valid = windows.filter { !$0.isFullScreen }
        guard valid.count >= 2 else { return 0.0 }
        var grouped: [String: [WorkspaceLiveWindow]] = [:]
        for w in valid {
            let dId: String
            if displays.contains(where: { $0.id == w.displayId }) {
                dId = w.displayId
            } else if let idx = WindowGeometry.displayIndex(for: w.frame, in: displays) {
                dId = displays[idx].id
            } else {
                dId = w.displayId
            }
            grouped[dId, default: []].append(w)
        }
        var maxRatio = 0.0
        for (_, group) in grouped where group.count >= 2 {
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    let ratio = pairwiseOverlapRatio(group[i].frame, group[j].frame)
                    if ratio > maxRatio {
                        maxRatio = ratio
                    }
                }
            }
        }
        return maxRatio
    }

    public static func pairwiseOverlapRatio(_ a: WMRect, _ b: WMRect) -> Double {
        let areaA = max(0, a.w) * max(0, a.h)
        let areaB = max(0, b.w) * max(0, b.h)
        let minArea = min(areaA, areaB)
        guard minArea > 0 else { return 0.0 }
        let interW = max(0, min(a.maxX, b.maxX) - max(a.x, b.x))
        let interH = max(0, min(a.maxY, b.maxY) - max(a.y, b.y))
        let interArea = interW * interH
        return Double(interArea) / Double(minArea)
    }

    /// Records a dual-screen window snapshot and updates frequency-clustered presets on disk.
    @discardableResult
    public func recordSnapshot(
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo],
        now: Date = Date()
    ) -> WorkspaceScenePreset? {
        guard displays.count >= 2 else { return nil }
        let standard = windows.filter { !$0.isFullScreen }
        guard standard.count >= 2 else { return nil }

        // Avoid polluting templates with messy/heavily stacked piles
        let overlap = Self.maxIntraDisplayOverlapRatio(windows: standard, displays: displays)
        guard overlap < maxCleanSnapshotOverlapRatio else { return nil }

        // Deduplicate by normalized appName (keep frontmost/first window per app, up to 4 primary apps)
        var seenApps = Set<String>()
        var representative: [WorkspaceLiveWindow] = []
        for w in standard {
            let key = WorkspaceSanitizer.normalizeAppKey(w.appName)
            guard !key.isEmpty, !seenApps.contains(key) else { continue }
            seenApps.insert(key)
            representative.append(w)
            if representative.count >= 4 { break }
        }
        guard representative.count >= 2 else { return nil }

        var placements: [WorkspaceWindowPlacement] = []
        var rolesUsed = Set<WorkspaceScreenRole>()
        for w in representative {
            guard let display = resolveLiveDisplay(for: w, in: displays) else { continue }
            let role = WorkspaceScreenRole.role(for: display.id, in: displays)
            let region = WorkspaceScreenRegion.infer(windowFrame: w.frame, in: display.visibleFrame)
            rolesUsed.insert(role)
            placements.append(WorkspaceWindowPlacement(
                appName: PhaseStats.sanitizeAppName(w.appName),
                windowTitleHint: nil,
                screen: role,
                region: region
            ))
        }
        // Must genuinely span dual screens to qualify as a dual-screen scene template
        guard placements.count >= 2, rolesUsed.count >= 2 else { return nil }

        let sortedAnchors = placements.map(\.appName).sorted {
            WorkspaceSanitizer.normalizeAppKey($0) < WorkspaceSanitizer.normalizeAppKey($1)
        }
        let presetId = sortedAnchors.map { WorkspaceSanitizer.normalizeAppKey($0) }.joined(separator: "+")
        let nowISO = isoFormatter.string(from: now)

        lock.lock()
        defer { lock.unlock() }

        state.recentObservations.append(WorkspaceSceneObservation(
            presetId: presetId,
            recordedAtISO: nowISO,
            placements: placements
        ))
        if state.recentObservations.count > 80 {
            state.recentObservations.removeFirst(state.recentObservations.count - 80)
        }

        let consensusPlacements = computeConsensusPlacements(presetId: presetId, fallback: placements)
        let updated: WorkspaceScenePreset
        if let idx = state.presets.firstIndex(where: { $0.id == presetId }) {
            state.presets[idx].observationCount += 1
            state.presets[idx].placements = consensusPlacements
            state.presets[idx].lastSeenAtISO = nowISO
            updated = state.presets[idx]
        } else {
            let preset = WorkspaceScenePreset(
                id: presetId,
                name: Self.inferSceneName(for: sortedAnchors),
                anchorApps: sortedAnchors,
                placements: consensusPlacements,
                observationCount: 1,
                appliedCount: 0,
                consecutiveIgnoreCount: 0,
                lastSeenAtISO: nowISO,
                lastNudgedAtISO: nil
            )
            state.presets.append(preset)
            updated = preset
        }

        if state.presets.count > 24 {
            state.presets.sort {
                if $0.observationCount != $1.observationCount { return $0.observationCount > $1.observationCount }
                return $0.lastSeenAtISO > $1.lastSeenAtISO
            }
            state.presets = Array(state.presets.prefix(24))
        }

        try? persistLocked()
        return updated
    }

    /// Evaluates whether the current dual-screen workspace should receive a restrained one-click alignment nudge.
    public func evaluateNudge(
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo],
        now: Date = Date()
    ) -> WorkspaceSceneNudge? {
        guard displays.count >= 2 else { return nil }
        let standard = windows.filter { !$0.isFullScreen }
        guard standard.count >= 2 else { return nil }

        let openAppKeys = Set(standard.map { WorkspaceSanitizer.normalizeAppKey($0.appName) })
        let overlap = Self.maxIntraDisplayOverlapRatio(windows: standard, displays: displays)

        lock.lock()
        let candidates = state.presets
            .filter {
                $0.observationCount >= minClusterObservations
                    && !$0.isAutoNudgeMuted(maxIgnoreBeforeMute: maxIgnoreBeforeMute)
            }
            .sorted {
                if $0.observationCount != $1.observationCount { return $0.observationCount > $1.observationCount }
                return $0.lastSeenAtISO > $1.lastSeenAtISO
            }
        lock.unlock()

        for preset in candidates {
            guard !isInCooldown(preset: preset, now: now) else { continue }
            let anchorKeys = preset.anchorApps.map { WorkspaceSanitizer.normalizeAppKey($0) }
            guard anchorKeys.count >= 2 else { continue }
            let matchedAnchors = anchorKeys.filter { openAppKeys.contains($0) }
            guard matchedAnchors.count == anchorKeys.count else { continue }

            var driftedCount = 0
            for placement in preset.placements {
                let targetKey = WorkspaceSanitizer.normalizeAppKey(placement.appName)
                guard let live = standard.first(where: { WorkspaceSanitizer.normalizeAppKey($0.appName) == targetKey }),
                      let display = resolveLiveDisplay(for: live, in: displays) else {
                    continue
                }
                let actualRole = WorkspaceScreenRole.role(for: display.id, in: displays)
                let actualRegion = WorkspaceScreenRegion.infer(windowFrame: live.frame, in: display.visibleFrame)
                if actualRole != placement.screen || actualRegion != placement.region {
                    driftedCount += 1
                }
            }

            let hasOverlap = overlap >= overlapTriggerRatio
            let hasMeaningfulDrift = driftedCount >= max(1, (preset.placements.count + 1) / 2)
            guard hasOverlap || hasMeaningfulDrift else { continue }

            let reason = hasOverlap ? "overlap" : "drifted"
            let detail = hasOverlap ? "窗口有重叠" : "窗口偏离常用双屏位置"
            let msg = "检测到「\(preset.name)」\(detail)，要一键归位吗？"

            markNudged(presetId: preset.id, now: now)
            return WorkspaceSceneNudge(
                preset: preset,
                reason: reason,
                overlapRatio: overlap,
                driftedWindowCount: driftedCount,
                message: msg
            )
        }
        return nil
    }

    public func recordNudgeIgnored(presetId: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = state.presets.firstIndex(where: { $0.id == presetId }) else { return }
        state.presets[idx].consecutiveIgnoreCount += 1
        state.presets[idx].lastNudgedAtISO = isoFormatter.string(from: now)
        try? persistLocked()
    }

    public func recordNudgeAccepted(presetId: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = state.presets.firstIndex(where: { $0.id == presetId }) else { return }
        state.presets[idx].consecutiveIgnoreCount = 0
        state.presets[idx].appliedCount += 1
        state.presets[idx].lastSeenAtISO = isoFormatter.string(from: now)
        try? persistLocked()
    }

    public func preset(id: String) -> WorkspaceScenePreset? {
        lock.lock()
        defer { lock.unlock() }
        return state.presets.first(where: { $0.id == id })
    }

    /// Builds a sanitized structured JSON prompt for `hy4` (`no_think`).
    public func buildNaturalLanguagePrompt(
        query: String,
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> WorkspaceNLPrompt {
        let sortedDisplays = WindowGeometry.sortLeftToRight(displays)
        let leftRole = WorkspaceScreenRole.leftDisplayRole(in: sortedDisplays)
        let rightRole = WorkspaceScreenRole.rightDisplayRole(in: sortedDisplays)

        let displayLines: [String] = sortedDisplays.enumerated().map { idx, d in
            let role = WorkspaceScreenRole.role(for: d.id, in: sortedDisplays)
            let side = sortedDisplays.count >= 2 ? (idx == 0 ? "左屏" : "右屏") : "单屏"
            return "- \(role.rawValue) (\(side), \(PhaseStats.sanitizeAppName(d.name)), \(d.visibleFrame.w)x\(d.visibleFrame.h))"
        }

        let liveLines: [String] = windows.filter { !$0.isFullScreen }.prefix(16).map { w in
            let safeApp = PhaseStats.sanitizeAppName(w.appName)
            let safeTitle = WorkspaceSanitizer.sanitizeWindowTitle(w.title, maxLength: 36)
            let disp = resolveLiveDisplay(for: w, in: sortedDisplays)
            let role = disp.map { WorkspaceScreenRole.role(for: $0.id, in: sortedDisplays).rawValue } ?? "primary"
            let region = disp.map { WorkspaceScreenRegion.infer(windowFrame: w.frame, in: $0.visibleFrame).rawValue } ?? "full"
            return "- appName=\"\(safeApp)\" title=\"\(safeTitle)\" current=\(role)/\(region)"
        }

        let presetNames = learnedPresets().prefix(5).map(\.name).joined(separator: "、")
        let safeQuery = WorkspaceSanitizer.sanitizeWindowTitle(query, maxLength: 100)

        let systemPrompt = """
        你是 macOS 双屏窗口编排规划器。只输出严格 JSON，不要输出 Markdown 或额外解释。
        规则：
        1. actions 中每个 appName 必须严格来自下方「在线窗口列表」，禁止编造未打开的应用。
        2. screen 只能是 "primary" 或 "secondary"（若仅单屏则只能用 "primary"）。
        3. region 只能是 "full" | "leftHalf" | "rightHalf" | "topHalf" | "bottomHalf"。
        4. 每个在线窗口最多排布一次；若无需移动某窗口则不要包含它。
        5. 输出格式：{"summary":"不超过24字中文说明","actions":[{"appName":"...","windowTitleHint":null,"screen":"primary","region":"full"}]}
        """

        let userContent = """
        显示器列表（左屏=\(leftRole.rawValue)，右屏=\(rightRole.rawValue)）：
        \(displayLines.isEmpty ? "- primary" : displayLines.joined(separator: "\n"))

        在线窗口列表：
        \(liveLines.isEmpty ? "- 无可用标准窗口" : liveLines.joined(separator: "\n"))

        已学习常用场景：\(presetNames.isEmpty ? "无" : presetNames)
        用户指令：\(safeQuery)
        """

        return WorkspaceNLPrompt(systemPrompt: systemPrompt, userContent: userContent)
    }

    /// Strictly parses and validates an LLM JSON layout response against real live windows & displays.
    public func parseAndValidateAIResponse(
        _ rawContent: String,
        liveWindows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> WorkspaceLayoutPlan? {
        guard let jsonString = Self.extractJSONObject(from: rawContent),
              let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawActions = obj["actions"] as? [[String: Any]] else {
            return nil
        }

        let summaryRaw = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var candidateActions: [WorkspaceLayoutAction] = []
        var rejected = 0

        for item in rawActions {
            guard let rawApp = (item["appName"] as? String ?? item["app_name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawApp.isEmpty,
                  let rawScreen = (item["screen"] as? String ?? item["targetScreen"] as? String),
                  let screen = WorkspaceScreenRole.parseStrict(rawScreen),
                  let rawRegion = (item["region"] as? String),
                  let region = WorkspaceScreenRegion.parseStrict(rawRegion) else {
                rejected += 1
                continue
            }
            let titleHint = (item["windowTitleHint"] as? String ?? item["window_title_hint"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            candidateActions.append(WorkspaceLayoutAction(
                appName: rawApp,
                windowTitleHint: (titleHint?.isEmpty == false) ? titleHint : nil,
                screen: screen,
                region: region
            ))
        }

        let (validated, extraRejected) = validateActions(
            candidateActions,
            liveWindows: liveWindows,
            displays: displays
        )
        let totalRejected = rejected + extraRejected
        guard !validated.isEmpty else { return nil }

        let summary = summaryRaw.isEmpty ? Self.summarizeActions(validated) : String(summaryRaw.prefix(36))
        return WorkspaceLayoutPlan(
            source: .aiValidated,
            summary: summary,
            actions: validated,
            rejectedActionCount: totalRejected,
            matchedPresetId: nil
        )
    }

    /// Validates a list of layout actions strictly against live non-fullscreen windows and connected displays.
    public func validateActions(
        _ actions: [WorkspaceLayoutAction],
        liveWindows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> (valid: [WorkspaceLayoutAction], rejectedCount: Int) {
        var remaining = liveWindows.filter { !$0.isFullScreen }
        var valid: [WorkspaceLayoutAction] = []
        var rejected = 0

        for action in actions {
            guard action.screen.resolveDisplay(in: displays) != nil else {
                rejected += 1
                continue
            }
            guard let matchedIdx = matchWindowIndex(
                appName: action.appName,
                titleHint: action.windowTitleHint,
                in: remaining
            ) else {
                rejected += 1
                continue
            }
            let matched = remaining.remove(at: matchedIdx)
            valid.append(WorkspaceLayoutAction(
                appName: matched.appName,
                windowTitleHint: action.windowTitleHint,
                screen: action.screen,
                region: action.region
            ))
        }

        return (valid, rejected)
    }

    /// Local fast-path natural-language layout parser for common Chinese commands (0ms, works offline).
    public func parseLocalNaturalLanguagePlan(
        query rawQuery: String,
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> WorkspaceLayoutPlan? {
        let query = WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery(rawQuery)
        guard !query.isEmpty, !displays.isEmpty else { return nil }
        let standard = windows.filter { !$0.isFullScreen }
        guard !standard.isEmpty else { return nil }

        // 1. Direct match against a learned preset by name or "归位"/"整理"
        if let presetPlan = matchLearnedPreset(query: query, windows: standard, displays: displays) {
            return presetPlan
        }

        let leftRole = WorkspaceScreenRole.leftDisplayRole(in: displays)
        let rightRole = displays.count >= 2 ? WorkspaceScreenRole.rightDisplayRole(in: displays) : .primary

        // 2. Built-in scene shortcuts ("写代码布局", "开发布局", "文档布局", "阅读布局")
        if query.contains("写代码") || query.contains("开发布局") || query.contains("编码布局") || query.contains("编程布局") {
            var remaining = standard
            var actions: [WorkspaceLayoutAction] = []
            if let ide = takeWindow(matchingAliases: Self.ideAliases, from: &remaining) {
                actions.append(WorkspaceLayoutAction(appName: ide.appName, screen: leftRole, region: .full))
            }
            if displays.count >= 2 {
                if let browser = takeWindow(matchingAliases: Self.browserAliases, from: &remaining)
                    ?? takeWindow(matchingAliases: Self.docAliases, from: &remaining)
                    ?? takeWindow(matchingAliases: Self.terminalAliases, from: &remaining) {
                    actions.append(WorkspaceLayoutAction(appName: browser.appName, screen: rightRole, region: .full))
                }
            } else if let second = takeWindow(matchingAliases: Self.terminalAliases, from: &remaining)
                        ?? takeWindow(matchingAliases: Self.browserAliases, from: &remaining),
                      let first = actions.first {
                actions = [
                    WorkspaceLayoutAction(appName: first.appName, screen: .primary, region: .leftHalf),
                    WorkspaceLayoutAction(appName: second.appName, screen: .primary, region: .rightHalf)
                ]
            }
            let (valid, rejected) = validateActions(actions, liveWindows: standard, displays: displays)
            if !valid.isEmpty {
                return WorkspaceLayoutPlan(
                    source: .localRule,
                    summary: "写代码布局：\(Self.summarizeActions(valid))",
                    actions: valid,
                    rejectedActionCount: rejected
                )
            }
        }

        if query.contains("阅读布局") || query.contains("文档布局") || query.contains("写文档") {
            var remaining = standard
            var actions: [WorkspaceLayoutAction] = []
            if let doc = takeDocWindow(from: &remaining) {
                actions.append(WorkspaceLayoutAction(appName: doc.appName, screen: leftRole, region: .full))
            }
            if displays.count >= 2,
               let ref = takeWindow(matchingAliases: Self.browserAliases, from: &remaining)
                ?? takeWindow(matchingAliases: Self.chatAliases, from: &remaining) {
                actions.append(WorkspaceLayoutAction(appName: ref.appName, screen: rightRole, region: .full))
            }
            let (valid, rejected) = validateActions(actions, liveWindows: standard, displays: displays)
            if !valid.isEmpty {
                return WorkspaceLayoutPlan(
                    source: .localRule,
                    summary: "文档布局：\(Self.summarizeActions(valid))",
                    actions: valid,
                    rejectedActionCount: rejected
                )
            }
        }

        // 3. Side-by-side ("A 和 B 并排")
        if query.contains("并排") || query.contains("分屏") {
            let targetScreen = extractScreenRole(from: query, displays: displays) ?? .primary
            var remaining = standard
            var picked: [WorkspaceLiveWindow] = []
            let segments = query.components(separatedBy: CharacterSet(charactersIn: "和与跟、,，+"))
            for seg in segments {
                if let win = takeWindow(forQuerySegment: seg, from: &remaining) {
                    picked.append(win)
                    if picked.count == 2 { break }
                }
            }
            if picked.count < 2 && standard.count >= 2 && segments.count <= 1 {
                picked = Array(standard.prefix(2))
            }
            if picked.count == 2 {
                let actions = [
                    WorkspaceLayoutAction(appName: picked[0].appName, screen: targetScreen, region: .leftHalf),
                    WorkspaceLayoutAction(appName: picked[1].appName, screen: targetScreen, region: .rightHalf)
                ]
                let (valid, rejected) = validateActions(actions, liveWindows: standard, displays: displays)
                if valid.count == 2 {
                    return WorkspaceLayoutPlan(
                        source: .localRule,
                        summary: "\(picked[0].appName) 与 \(picked[1].appName) 左右并排",
                        actions: valid,
                        rejectedActionCount: rejected
                    )
                }
            }
        }

        // 4. Multi-clause dual-screen instructions: e.g. "左屏代码右屏文档", "主屏 Cursor，副屏 Chrome", "把浏览器放右屏"
        let clauses = splitLayoutClauses(query)
        var remaining = standard
        var parsedActions: [WorkspaceLayoutAction] = []

        for clause in clauses {
            let explicitScreen = extractScreenRole(from: clause, displays: displays)
            let explicitRegion = extractRegion(from: clause)
            guard explicitScreen != nil || explicitRegion != nil else { continue }
            guard let win = takeWindow(forQuerySegment: clause, from: &remaining) else { continue }

            let screen: WorkspaceScreenRole
            if let s = explicitScreen {
                screen = s
            } else if let curDisplay = resolveLiveDisplay(for: win, in: displays) {
                screen = WorkspaceScreenRole.role(for: curDisplay.id, in: displays)
            } else {
                screen = .primary
            }
            let region = explicitRegion ?? .full
            parsedActions.append(WorkspaceLayoutAction(
                appName: win.appName,
                windowTitleHint: nil,
                screen: screen,
                region: region
            ))
        }

        let (valid, rejected) = validateActions(parsedActions, liveWindows: standard, displays: displays)
        guard !valid.isEmpty else { return nil }
        return WorkspaceLayoutPlan(
            source: .localRule,
            summary: Self.summarizeActions(valid),
            actions: valid,
            rejectedActionCount: rejected
        )
    }

    // MARK: - Private Helpers

    private func matchLearnedPreset(
        query: String,
        windows: [WorkspaceLiveWindow],
        displays: [DisplayInfo]
    ) -> WorkspaceLayoutPlan? {
        let presets = learnedPresets()
        guard !presets.isEmpty else { return nil }

        let openKeys = Set(windows.map { WorkspaceSanitizer.normalizeAppKey($0.appName) })

        // Explicit name match first
        if let named = presets.first(where: {
            query.localizedCaseInsensitiveContains($0.name) || $0.name.localizedCaseInsensitiveContains(query)
        }) {
            let actions = named.placements.map {
                WorkspaceLayoutAction(appName: $0.appName, windowTitleHint: $0.windowTitleHint, screen: $0.screen, region: $0.region)
            }
            let (valid, rejected) = validateActions(actions, liveWindows: windows, displays: displays)
            if !valid.isEmpty {
                return WorkspaceLayoutPlan(
                    source: .localPreset,
                    summary: "应用常用场景「\(named.name)」",
                    actions: valid,
                    rejectedActionCount: rejected,
                    matchedPresetId: named.id
                )
            }
        }

        // Generic "归位" / "整理" / "恢复布局" picks the highest-overlap learned preset
        if query.contains("归位") || query.contains("整理") || query.contains("常用布局") || query.contains("恢复布局") {
            let best = presets
                .map { preset -> (preset: WorkspaceScenePreset, hits: Int) in
                    let hits = preset.anchorApps.filter { openKeys.contains(WorkspaceSanitizer.normalizeAppKey($0)) }.count
                    return (preset, hits)
                }
                .filter { $0.hits >= 2 }
                .sorted {
                    if $0.hits != $1.hits { return $0.hits > $1.hits }
                    return $0.preset.observationCount > $1.preset.observationCount
                }
                .first?.preset

            if let best {
                let actions = best.placements.map {
                    WorkspaceLayoutAction(appName: $0.appName, windowTitleHint: $0.windowTitleHint, screen: $0.screen, region: $0.region)
                }
                let (valid, rejected) = validateActions(actions, liveWindows: windows, displays: displays)
                if !valid.isEmpty {
                    return WorkspaceLayoutPlan(
                        source: .localPreset,
                        summary: "一键归位「\(best.name)」",
                        actions: valid,
                        rejectedActionCount: rejected,
                        matchedPresetId: best.id
                    )
                }
            }
        }
        return nil
    }

    private func splitLayoutClauses(_ query: String) -> [String] {
        let screenMarkers = ["左屏", "右屏", "主屏", "副屏", "外接屏", "另一屏"]
        let regionMarkers = ["左半屏", "右半屏", "上半屏", "下半屏"]
        let hasScreenMarker = screenMarkers.contains { query.contains($0) }
        let activeMarkers = hasScreenMarker ? screenMarkers : regionMarkers

        var working = query
        for m in activeMarkers {
            working = working.replacingOccurrences(of: m, with: "|\(m)")
        }
        let rawParts = working.components(separatedBy: CharacterSet(charactersIn: "|，,；;。\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Re-merge fragments like "把浏览器放" + "右屏下半屏" when a verb precedes a marker token
        var merged: [String] = []
        for part in rawParts {
            let startsWithMarker = activeMarkers.contains { part.hasPrefix($0) }
            if startsWithMarker,
               let prev = merged.last,
               !activeMarkers.contains(where: { prev.contains($0) }) {
                merged[merged.count - 1] = prev + part
            } else {
                merged.append(part)
            }
        }
        return merged.isEmpty ? [query] : merged
    }

    private func extractScreenRole(from text: String, displays: [DisplayInfo]) -> WorkspaceScreenRole? {
        if text.contains("左屏") {
            return WorkspaceScreenRole.leftDisplayRole(in: displays)
        }
        if text.contains("右屏") {
            return WorkspaceScreenRole.rightDisplayRole(in: displays)
        }
        if text.contains("副屏") || text.contains("外接屏") || text.contains("另一屏") || text.contains("屏2") {
            return .secondary
        }
        if text.contains("主屏") || text.contains("屏1") {
            return .primary
        }
        return nil
    }

    private func extractRegion(from text: String) -> WorkspaceScreenRegion? {
        if text.contains("左半屏") || text.contains("左半") || text.contains("放左边") {
            return .leftHalf
        }
        if text.contains("右半屏") || text.contains("右半") || text.contains("放右边") {
            return .rightHalf
        }
        if text.contains("上半屏") || text.contains("上半") {
            return .topHalf
        }
        if text.contains("下半屏") || text.contains("下半") {
            return .bottomHalf
        }
        if text.contains("全屏") || text.contains("最大化") || text.contains("铺满") {
            return .full
        }
        return nil
    }

    private func takeWindow(forQuerySegment segment: String, from pool: inout [WorkspaceLiveWindow]) -> WorkspaceLiveWindow? {
        let lower = segment.lowercased()

        // Direct appName mention first (prefer longest matching appName)
        let directCandidates = pool.enumerated()
            .filter { _, w in
                let key = WorkspaceSanitizer.normalizeAppKey(w.appName)
                return !key.isEmpty && lower.contains(key)
            }
            .sorted { $0.element.appName.count > $1.element.appName.count }
        if let first = directCandidates.first {
            return pool.remove(at: first.offset)
        }

        // Category aliases
        if lower.contains("代码") || lower.contains("编辑器") || lower.contains("ide") || lower.contains("编程") {
            if let w = takeWindow(matchingAliases: Self.ideAliases, from: &pool) { return w }
        }
        if lower.contains("浏览器") || lower.contains("网页") {
            if let w = takeWindow(matchingAliases: Self.browserAliases, from: &pool) { return w }
        }
        if lower.contains("文档") || lower.contains("笔记") || lower.contains("阅读") || lower.contains("pdf") {
            if let w = takeDocWindow(from: &pool) { return w }
        }
        if lower.contains("终端") || lower.contains("命令行") || lower.contains("控制台") {
            if let w = takeWindow(matchingAliases: Self.terminalAliases, from: &pool) { return w }
        }
        if lower.contains("聊天") || lower.contains("消息") || lower.contains("沟通") || lower.contains("企微") || lower.contains("微信") {
            if let w = takeWindow(matchingAliases: Self.chatAliases, from: &pool) { return w }
        }
        if lower.contains("音乐") || lower.contains("播放") {
            if let w = takeWindow(matchingAliases: Self.musicAliases, from: &pool) { return w }
        }

        // Short word fallback against appName tokens (e.g. "Chrome" matching "Google Chrome")
        for (idx, w) in pool.enumerated() {
            let parts = w.appName.lowercased().split(separator: " ").map(String.init).filter { $0.count >= 3 }
            if parts.contains(where: { lower.contains($0) }) {
                return pool.remove(at: idx)
            }
        }
        return nil
    }

    private func takeDocWindow(from pool: inout [WorkspaceLiveWindow]) -> WorkspaceLiveWindow? {
        if let dedicated = takeWindow(matchingAliases: Self.docAliases, from: &pool) {
            return dedicated
        }
        // Fallback: browser tab titled with doc/wiki/notion/pdf/github
        let docTitleHints = ["文档", "doc", "wiki", "notion", "pdf", "readme", "prd", "iwiki"]
        if let idx = pool.firstIndex(where: { w in
            let appKey = WorkspaceSanitizer.normalizeAppKey(w.appName)
            let isBrowser = Self.browserAliases.contains { appKey.contains($0) }
            let titleLower = w.title.lowercased()
            return isBrowser && docTitleHints.contains { titleLower.contains($0) }
        }) {
            return pool.remove(at: idx)
        }
        return nil
    }

    private func takeWindow(matchingAliases aliases: [String], from pool: inout [WorkspaceLiveWindow]) -> WorkspaceLiveWindow? {
        if let idx = pool.firstIndex(where: { w in
            let key = WorkspaceSanitizer.normalizeAppKey(w.appName)
            return aliases.contains { alias in
                key == alias || key.contains(alias)
            }
        }) {
            return pool.remove(at: idx)
        }
        return nil
    }

    private func matchWindowIndex(
        appName: String,
        titleHint: String?,
        in pool: [WorkspaceLiveWindow]
    ) -> Int? {
        let targetKey = WorkspaceSanitizer.normalizeAppKey(appName)
        guard !targetKey.isEmpty else { return nil }

        let sameAppIndices = pool.indices.filter {
            WorkspaceSanitizer.normalizeAppKey(pool[$0].appName) == targetKey
        }
        guard !sameAppIndices.isEmpty else { return nil }

        if let hint = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            return sameAppIndices.first { idx in
                pool[idx].title.localizedCaseInsensitiveContains(hint)
            }
        }
        return sameAppIndices.first
    }

    private func resolveLiveDisplay(for window: WorkspaceLiveWindow, in displays: [DisplayInfo]) -> DisplayInfo? {
        if let byId = displays.first(where: { $0.id == window.displayId }) {
            return byId
        }
        if let idx = WindowGeometry.displayIndex(for: window.frame, in: displays) {
            return displays[idx]
        }
        return displays.first
    }

    private func isInCooldown(preset: WorkspaceScenePreset, now: Date) -> Bool {
        guard nudgeCooldownSeconds > 0,
              let iso = preset.lastNudgedAtISO,
              let last = isoFormatter.date(from: iso) else {
            return false
        }
        return now.timeIntervalSince(last) < nudgeCooldownSeconds
    }

    private func markNudged(presetId: String, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = state.presets.firstIndex(where: { $0.id == presetId }) else { return }
        state.presets[idx].lastNudgedAtISO = isoFormatter.string(from: now)
        try? persistLocked()
    }

    private func computeConsensusPlacements(
        presetId: String,
        fallback: [WorkspaceWindowPlacement]
    ) -> [WorkspaceWindowPlacement] {
        let matching = state.recentObservations.filter { $0.presetId == presetId }
        guard !matching.isEmpty else { return fallback }

        struct VoteKey: Hashable {
            let screen: WorkspaceScreenRole
            let region: WorkspaceScreenRegion
        }
        var votesByApp: [String: [VoteKey: Int]] = [:]
        var canonicalName: [String: String] = [:]
        for obs in matching {
            for p in obs.placements {
                let key = WorkspaceSanitizer.normalizeAppKey(p.appName)
                canonicalName[key] = p.appName
                votesByApp[key, default: [:]][VoteKey(screen: p.screen, region: p.region), default: 0] += 1
            }
        }

        let sortedKeys = votesByApp.keys.sorted()
        var out: [WorkspaceWindowPlacement] = []
        for appKey in sortedKeys {
            guard let counts = votesByApp[appKey],
                  let best = counts.max(by: { a, b in
                      if a.value != b.value { return a.value < b.value }
                      return a.key.screen.rawValue > b.key.screen.rawValue
                  })?.key,
                  let name = canonicalName[appKey] else {
                continue
            }
            out.append(WorkspaceWindowPlacement(appName: name, screen: best.screen, region: best.region))
        }
        return out.isEmpty ? fallback : out
    }

    private static func inferSceneName(for anchorApps: [String]) -> String {
        let keys = anchorApps.map { normalizeAppKey($0) }
        let hasIDE = keys.contains { k in ideAliases.contains { k.contains($0) } }
        let hasBrowser = keys.contains { k in browserAliases.contains { k.contains($0) } }
        let hasDoc = keys.contains { k in docAliases.contains { k.contains($0) } }
        let hasTerminal = keys.contains { k in terminalAliases.contains { k.contains($0) } }

        if hasIDE && (hasBrowser || hasTerminal || hasDoc) {
            return "写代码布局"
        }
        if hasDoc && hasBrowser {
            return "文档阅读布局"
        }
        let head = anchorApps.prefix(2).joined(separator: " + ")
        return "\(head) 双屏"
    }

    private static func normalizeAppKey(_ raw: String) -> String {
        WorkspaceSanitizer.normalizeAppKey(raw)
    }

    private static func summarizeActions(_ actions: [WorkspaceLayoutAction]) -> String {
        actions.prefix(3).map { act in
            let s = act.screen == .primary ? "主屏" : "副屏"
            let r = act.region == .full ? "" : act.region.chineseLabel
            return "\(s)\(r) \(act.appName)"
        }.joined(separator: "，")
    }

    private static func extractJSONObject(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return trimmed
        }
        guard let firstBrace = trimmed.firstIndex(of: "{"),
              let lastBrace = trimmed.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            return nil
        }
        return String(trimmed[firstBrace...lastBrace])
    }

    private static func loadState(from url: URL) -> WorkspaceSceneStoreState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WorkspaceSceneStoreState.self, from: data) else {
            return WorkspaceSceneStoreState()
        }
        return decoded
    }

    private func persistLocked() throws {
        let dir = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: storageURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }
}
