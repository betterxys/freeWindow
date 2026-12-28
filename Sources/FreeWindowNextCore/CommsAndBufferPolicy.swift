import Foundation

/// Reason why the adaptive post-break inbox buffer ended and transitioned out.
public enum PostBreakBufferEndReason: String, Codable, Equatable, Sendable {
    case returnedToWork = "returned_to_work"
    case timeout = "timeout"
    case manualSkip = "manual_skip"
    case interrupted = "interrupted"
    case naturalBreakReset = "natural_break_reset"
}

/// Substate of active screen work: deep focus vs. full-day communication/inbox handling.
/// Both substates advance the eye-care screen-time clock; only `.deepFocus` feeds main task tagging and drift nudges.
public enum WorkSubstate: String, Codable, Equatable, Sendable {
    case deepFocus = "deep_focus"
    case comms = "comms"
}

/// Classifier identifying communication / inbox / calendar applications (Chinese & English names + common bundle IDs)
/// as well as non-comms primary work applications.
public enum CommsAppClassifier {
    private static let commsBundlePrefixes: [String] = [
        "com.tencent.weworkmac",
        "com.tencent.wework",
        "com.tencent.xinwechat",
        "com.tencent.wechat",
        "com.tencent.qq",
        "com.tinyspeck.slackmacgap",
        "com.apple.mail",
        "com.apple.mobilesms",
        "com.apple.ichat",
        "com.apple.ical",
        "com.microsoft.outlook",
        "com.microsoft.teams",
        "com.bytedance.feishu",
        "com.electron.lark",
        "com.larksuite.",
        "com.alibaba.dingtalkmac",
        "com.laiwang.dingtalk",
        "ru.keepcoder.telegram",
        "org.telegram.desktop",
        "com.hnc.discord",
        "net.whatsapp.whatsapp",
        "com.readdle.smartemail",
        "org.mozilla.thunderbird",
        "com.mimestream.mimestream",
        "com.flexibits.fantastical",
        "com.cron.electron",
        "com.superhuman.electron",
        "com.foxmail.",
    ]

    private static let commsNameKeywords: [String] = [
        "wecom",
        "wework",
        "企业微信",
        "wechat",
        "微信",
        "slack",
        "mail",
        "邮件",
        "outlook",
        "feishu",
        "飞书",
        "lark",
        "dingtalk",
        "钉钉",
        "calendar",
        "日历",
        "fantastical",
        "telegram",
        "discord",
        "whatsapp",
        "messages",
        "信息",
        "spark",
        "thunderbird",
        "mimestream",
        "superhuman",
        "foxmail",
        "网易邮箱",
    ]

    private static let systemNeutralBundlePrefixes: [String] = [
        "com.freewindow.next",
        "com.apple.loginwindow",
        "com.apple.spotlight",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.screensaver",
    ]

    private static let systemNeutralNames: Set<String> = [
        "",
        "unknown",
        "unknownapp",
        "freewindownext",
        "loginwindow",
        "spotlight",
        "聚焦",
        "control center",
        "控制中心",
        "notification center",
        "通知中心",
        "dock",
        "程序坞",
    ]

    public static func isCommsApp(appName: String, bundleId: String? = nil) -> Bool {
        if let bid = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            if commsBundlePrefixes.contains(where: { bid.hasPrefix($0) || bid.contains($0) }) {
                return true
            }
        }
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerName.isEmpty else { return false }
        if lowerName == "qq" { return true }
        return commsNameKeywords.contains(where: { lowerName.contains($0) })
    }

    /// Returns true when the foreground application is a non-communication work app
    /// (e.g., IDE, editor, terminal, docs, design tool, browser), excluding comms apps and macOS system shells.
    public static func isNonCommsWorkApp(appName: String, bundleId: String? = nil) -> Bool {
        if isCommsApp(appName: appName, bundleId: bundleId) {
            return false
        }
        if let bid = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            if systemNeutralBundlePrefixes.contains(where: { bid.hasPrefix($0) }) {
                return false
            }
        }
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if systemNeutralNames.contains(lowerName) {
            return false
        }
        if DeepCreativeAppClassifier.isDeepCreativeApp(appName: appName, bundleId: bundleId) {
            return true
        }
        return true
    }
}

public struct CommsModeConfig: Codable, Equatable, Sendable {
    /// Continuous dwell in communication apps required to switch into `.comms` substate (default 120s / 2 min).
    public var enterThresholdSeconds: TimeInterval
    /// Continuous dwell back in non-communication primary work apps required to return to `.deepFocus` (default 60s / 1 min).
    public var exitThresholdSeconds: TimeInterval
    /// HID idle threshold above which dwell counters pause instead of falsely accumulating.
    public var idleResetThresholdSeconds: TimeInterval

    public init(
        enterThresholdSeconds: TimeInterval = 120,
        exitThresholdSeconds: TimeInterval = 60,
        idleResetThresholdSeconds: TimeInterval = 60
    ) {
        self.enterThresholdSeconds = max(1, enterThresholdSeconds)
        self.exitThresholdSeconds = max(1, exitThresholdSeconds)
        self.idleResetThresholdSeconds = max(5, idleResetThresholdSeconds)
    }
}

public enum CommsModeTransition: Equatable, Sendable {
    case entered(
        appName: String,
        enteredAt: TimeInterval,
        dwellSeconds: Int,
        preTriggerAppSeconds: [String: Int]
    )
    case exited(
        primaryAppName: String,
        durationSeconds: Int,
        commsAppSeconds: [String: Int],
        reason: String
    )
}

public struct CommsObservationResult: Equatable, Sendable {
    public let substate: WorkSubstate
    public let isCommsApp: Bool
    public let isNonCommsWorkApp: Bool
    public let shouldExemptDriftNudge: Bool
    public let shouldExcludeFromFocusTagging: Bool
    public let transition: CommsModeTransition?

    public init(
        substate: WorkSubstate,
        isCommsApp: Bool,
        isNonCommsWorkApp: Bool,
        shouldExemptDriftNudge: Bool,
        shouldExcludeFromFocusTagging: Bool,
        transition: CommsModeTransition?
    ) {
        self.substate = substate
        self.isCommsApp = isCommsApp
        self.isNonCommsWorkApp = isNonCommsWorkApp
        self.shouldExemptDriftNudge = shouldExemptDriftNudge
        self.shouldExcludeFromFocusTagging = shouldExcludeFromFocusTagging
        self.transition = transition
    }
}

/// Full-day communication/inbox mode classifier with hysteresis:
/// - Enters `.comms` after continuous >= 120s in communication apps during active work.
/// - Exempts drift nudges and isolates comms duration (`commsSeconds`) from main deep-focus task tagging.
/// - Exits smoothly back to `.deepFocus` after continuous >= 60s in non-comms primary work apps.
/// - Never pauses or relaxes the 45m eye-care screen-time clock.
public final class CommsModeDetector {
    public var config: CommsModeConfig
    public private(set) var substate: WorkSubstate = .deepFocus
    public private(set) var commsDwellSeconds: TimeInterval = 0
    public private(set) var nonCommsDwellSeconds: TimeInterval = 0
    public private(set) var currentSessionCommsSeconds: TimeInterval = 0
    public private(set) var totalCommsSecondsInCycle: Int = 0

    private var lastObservedAt: TimeInterval?
    private var pendingCommsTotalSeconds: TimeInterval = 0
    private var pendingCommsAppSeconds: [String: TimeInterval] = [:]
    private var activeSessionCommsAppSeconds: [String: TimeInterval] = [:]

    public init(config: CommsModeConfig = CommsModeConfig()) {
        self.config = config
    }

    public var isInCommsMode: Bool {
        substate == .comms
    }

    public var currentSessionAppSeconds: [String: Int] {
        Self.roundedAppSeconds(activeSessionCommsAppSeconds)
    }

    /// Observe live foreground app and HID idle signals on the 1s tick.
    @discardableResult
    public func observe(
        now: TimeInterval,
        frontmostAppName: String,
        frontmostBundleId: String? = nil,
        idleSeconds: TimeInterval = 0,
        isActiveWorkPhase: Bool = true
    ) -> CommsObservationResult {
        let dt: TimeInterval
        if let prev = lastObservedAt, now >= prev {
            dt = now - prev
        } else {
            dt = 0
        }
        lastObservedAt = now

        let safeApp = PhaseStats.sanitizeAppName(frontmostAppName)
        let isComms = CommsAppClassifier.isCommsApp(appName: frontmostAppName, bundleId: frontmostBundleId)
        let isWork = CommsAppClassifier.isNonCommsWorkApp(appName: frontmostAppName, bundleId: frontmostBundleId)
        let isUserActive = idleSeconds < config.idleResetThresholdSeconds

        if !isActiveWorkPhase {
            let transition = forceExitIfNeeded(reason: "phase_changed")
            resetPendingOnly()
            return CommsObservationResult(
                substate: substate,
                isCommsApp: isComms,
                isNonCommsWorkApp: isWork,
                shouldExemptDriftNudge: false,
                shouldExcludeFromFocusTagging: false,
                transition: transition
            )
        }

        var emittedTransition: CommsModeTransition? = nil

        switch substate {
        case .deepFocus:
            if isComms && isUserActive {
                commsDwellSeconds += dt
                pendingCommsTotalSeconds += dt
                if dt > 0 {
                    pendingCommsAppSeconds[safeApp, default: 0] += dt
                }
                if commsDwellSeconds >= config.enterThresholdSeconds {
                    substate = .comms
                    nonCommsDwellSeconds = 0
                    let preApps = Self.roundedAppSeconds(pendingCommsAppSeconds)
                    currentSessionCommsSeconds = pendingCommsTotalSeconds
                    activeSessionCommsAppSeconds = pendingCommsAppSeconds
                    if activeSessionCommsAppSeconds.isEmpty {
                        activeSessionCommsAppSeconds[safeApp] = max(1, commsDwellSeconds)
                    }
                    pendingCommsTotalSeconds = 0
                    pendingCommsAppSeconds.removeAll()
                    let dominant = Self.dominantAppName(in: activeSessionCommsAppSeconds, fallback: safeApp)
                    emittedTransition = .entered(
                        appName: dominant,
                        enteredAt: now,
                        dwellSeconds: Int(round(commsDwellSeconds)),
                        preTriggerAppSeconds: preApps
                    )
                }
            } else if !isComms {
                resetPendingOnly()
            }

        case .comms:
            if isComms && isUserActive {
                nonCommsDwellSeconds = 0
                currentSessionCommsSeconds += dt
                if dt > 0 {
                    activeSessionCommsAppSeconds[safeApp, default: 0] += dt
                }
            } else if isWork && isUserActive {
                nonCommsDwellSeconds += dt
                if nonCommsDwellSeconds >= config.exitThresholdSeconds {
                    emittedTransition = finalizeExit(reason: "returned_to_work")
                }
            }
        }

        return CommsObservationResult(
            substate: substate,
            isCommsApp: isComms,
            isNonCommsWorkApp: isWork,
            shouldExemptDriftNudge: substate == .comms,
            shouldExcludeFromFocusTagging: substate == .comms,
            transition: emittedTransition
        )
    }

    /// Cleanly flushes an active `.comms` session when a focus cycle ends, pauses, or app terminates.
    @discardableResult
    public func forceExitIfNeeded(reason: String) -> CommsModeTransition? {
        guard substate == .comms else {
            resetPendingOnly()
            return nil
        }
        return finalizeExit(reason: reason)
    }

    /// Resets per-cycle counters after a break completes or natural break reset occurs.
    public func resetForNewCycle() {
        substate = .deepFocus
        commsDwellSeconds = 0
        nonCommsDwellSeconds = 0
        currentSessionCommsSeconds = 0
        totalCommsSecondsInCycle = 0
        lastObservedAt = nil
        pendingCommsTotalSeconds = 0
        pendingCommsAppSeconds.removeAll()
        activeSessionCommsAppSeconds.removeAll()
    }

    /// Serializes a `[String: Int]` comms app distribution into compact sorted-key JSON.
    public static func compactAppSecondsJSON(_ appSeconds: [String: Int], limit: Int = 8) -> String {
        let top = appSeconds
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
        var dict: [String: Int] = [:]
        for (k, v) in top {
            dict[PhaseStats.sanitizeAppName(k), default: 0] += v
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    // MARK: - Helpers

    private func finalizeExit(reason: String) -> CommsModeTransition {
        let durInt = max(1, Int(round(currentSessionCommsSeconds)))
        let appInts = Self.roundedAppSeconds(activeSessionCommsAppSeconds)
        let primaryApp = Self.dominantAppName(in: activeSessionCommsAppSeconds, fallback: "Comms")
        totalCommsSecondsInCycle += durInt

        substate = .deepFocus
        commsDwellSeconds = 0
        nonCommsDwellSeconds = 0
        currentSessionCommsSeconds = 0
        pendingCommsTotalSeconds = 0
        pendingCommsAppSeconds.removeAll()
        activeSessionCommsAppSeconds.removeAll()

        return .exited(
            primaryAppName: primaryApp,
            durationSeconds: durInt,
            commsAppSeconds: appInts,
            reason: reason
        )
    }

    private func resetPendingOnly() {
        commsDwellSeconds = 0
        pendingCommsTotalSeconds = 0
        pendingCommsAppSeconds.removeAll()
    }

    private static func roundedAppSeconds(_ raw: [String: TimeInterval]) -> [String: Int] {
        var result: [String: Int] = [:]
        for (app, secs) in raw {
            let r = Int(round(secs))
            if r > 0 {
                result[app, default: 0] += r
            }
        }
        return result
    }

    private static func dominantAppName(in raw: [String: TimeInterval], fallback: String) -> String {
        let sorted = raw.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        if let first = sorted.first, first.value > 0 {
            return first.key
        }
        return fallback
    }
}
