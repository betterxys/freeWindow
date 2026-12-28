import Foundation

public enum FlowState: String, Codable, Equatable {
    case deepFlow = "deep_flow"
    case steady = "steady"
    case drifting = "drifting"
}

public enum NaturalBreakpointReason: String, Codable, Equatable {
    case switchedPrimaryApp = "switched_primary_app"
    case inputPause = "input_pause"
    case leftCreativeApp = "left_creative_app"
}

public enum DriftNudgeFeedbackOutcome: String, Codable, Equatable {
    case acted = "acted"
    case ignored = "ignored"
}

public struct DriftNudge: Equatable {
    public let message: String
    public let exposedAt: TimeInterval
    public let consecutiveIgnoresBefore: Int
    public let cooldownSeconds: TimeInterval

    public init(
        message: String,
        exposedAt: TimeInterval,
        consecutiveIgnoresBefore: Int,
        cooldownSeconds: TimeInterval
    ) {
        self.message = message
        self.exposedAt = exposedAt
        self.consecutiveIgnoresBefore = consecutiveIgnoresBefore
        self.cooldownSeconds = cooldownSeconds
    }
}

public struct DriftNudgeFeedback: Equatable {
    public let outcome: DriftNudgeFeedbackOutcome
    public let latencySeconds: TimeInterval
    public let consecutiveIgnores: Int
    public let nextCooldownSeconds: TimeInterval

    public init(
        outcome: DriftNudgeFeedbackOutcome,
        latencySeconds: TimeInterval,
        consecutiveIgnores: Int,
        nextCooldownSeconds: TimeInterval
    ) {
        self.outcome = outcome
        self.latencySeconds = latencySeconds
        self.consecutiveIgnores = consecutiveIgnores
        self.nextCooldownSeconds = nextCooldownSeconds
    }
}

public struct FlowDetectorConfig: Codable, Equatable {
    public var slidingWindowSeconds: TimeInterval
    public var deepFlowScoreThreshold: Int
    public var driftingScoreThreshold: Int
    public var deepFlowMinDwellSeconds: TimeInterval
    public var naturalBreakpointIdleSeconds: TimeInterval
    public var driftSustainedThresholdSeconds: TimeInterval
    public var driftBaseCooldownSeconds: TimeInterval
    public var driftMaxCooldownSeconds: TimeInterval
    public var driftFeedbackWindowSeconds: TimeInterval
    public var driftRecoveryMinDwellSeconds: TimeInterval

    public init(
        slidingWindowSeconds: TimeInterval = 180,
        deepFlowScoreThreshold: Int = 75,
        driftingScoreThreshold: Int = 35,
        deepFlowMinDwellSeconds: TimeInterval = 120,
        naturalBreakpointIdleSeconds: TimeInterval = 8,
        driftSustainedThresholdSeconds: TimeInterval = 180,
        driftBaseCooldownSeconds: TimeInterval = 900,
        driftMaxCooldownSeconds: TimeInterval = 7200,
        driftFeedbackWindowSeconds: TimeInterval = 60,
        driftRecoveryMinDwellSeconds: TimeInterval = 30
    ) {
        self.slidingWindowSeconds = max(10, slidingWindowSeconds)
        self.deepFlowScoreThreshold = max(1, min(100, deepFlowScoreThreshold))
        self.driftingScoreThreshold = max(0, min(self.deepFlowScoreThreshold - 1, driftingScoreThreshold))
        self.deepFlowMinDwellSeconds = max(0, deepFlowMinDwellSeconds)
        self.naturalBreakpointIdleSeconds = max(1, naturalBreakpointIdleSeconds)
        self.driftSustainedThresholdSeconds = max(1, driftSustainedThresholdSeconds)
        self.driftBaseCooldownSeconds = max(1, driftBaseCooldownSeconds)
        self.driftMaxCooldownSeconds = max(self.driftBaseCooldownSeconds, driftMaxCooldownSeconds)
        self.driftFeedbackWindowSeconds = max(1, driftFeedbackWindowSeconds)
        self.driftRecoveryMinDwellSeconds = max(1, min(self.driftFeedbackWindowSeconds, driftRecoveryMinDwellSeconds))
    }
}

public struct FlowSignalInput: Equatable {
    public var frontmostAppName: String
    public var frontmostBundleId: String?
    public var appSwitchesInWindow: Int
    public var crossScreenSwitchesInWindow: Int
    public var idleSeconds: TimeInterval
    public var isDeepCreativeApp: Bool
    public var primaryAppDwellSeconds: TimeInterval

    public init(
        frontmostAppName: String,
        frontmostBundleId: String? = nil,
        appSwitchesInWindow: Int = 0,
        crossScreenSwitchesInWindow: Int = 0,
        idleSeconds: TimeInterval = 0,
        isDeepCreativeApp: Bool? = nil,
        primaryAppDwellSeconds: TimeInterval = 0
    ) {
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleId = frontmostBundleId
        self.appSwitchesInWindow = max(0, appSwitchesInWindow)
        self.crossScreenSwitchesInWindow = max(0, crossScreenSwitchesInWindow)
        self.idleSeconds = max(0, idleSeconds)
        self.isDeepCreativeApp = isDeepCreativeApp ?? DeepCreativeAppClassifier.isDeepCreativeApp(
            appName: frontmostAppName,
            bundleId: frontmostBundleId
        )
        self.primaryAppDwellSeconds = max(0, primaryAppDwellSeconds)
    }
}

public struct FlowScoreResult: Equatable {
    public let state: FlowState
    public let flowScore: Int

    public init(state: FlowState, flowScore: Int) {
        self.state = state
        self.flowScore = flowScore
    }
}

public struct FlowAssessment: Equatable {
    public let state: FlowState
    public let flowScore: Int
    public let isDeepFlow: Bool
    public let isDeepCreativeApp: Bool
    public let appSwitchesInWindow: Int
    public let crossScreenSwitchesInWindow: Int
    public let primaryAppName: String
    public let primaryAppDwellSeconds: TimeInterval
    public let hasNaturalBreakpoint: Bool
    public let naturalBreakpointReason: NaturalBreakpointReason?
    public let driftNudge: DriftNudge?
    public let driftFeedback: DriftNudgeFeedback?
    public let isDriftNudgeExempt: Bool

    public init(
        state: FlowState,
        flowScore: Int,
        isDeepCreativeApp: Bool,
        appSwitchesInWindow: Int,
        crossScreenSwitchesInWindow: Int,
        primaryAppName: String,
        primaryAppDwellSeconds: TimeInterval,
        hasNaturalBreakpoint: Bool,
        naturalBreakpointReason: NaturalBreakpointReason?,
        driftNudge: DriftNudge?,
        driftFeedback: DriftNudgeFeedback?,
        isDriftNudgeExempt: Bool = false
    ) {
        self.state = state
        self.flowScore = flowScore
        self.isDeepFlow = (state == .deepFlow)
        self.isDeepCreativeApp = isDeepCreativeApp
        self.appSwitchesInWindow = appSwitchesInWindow
        self.crossScreenSwitchesInWindow = crossScreenSwitchesInWindow
        self.primaryAppName = primaryAppName
        self.primaryAppDwellSeconds = primaryAppDwellSeconds
        self.hasNaturalBreakpoint = hasNaturalBreakpoint
        self.naturalBreakpointReason = naturalBreakpointReason
        self.driftNudge = driftNudge
        self.driftFeedback = driftFeedback
        self.isDriftNudgeExempt = isDriftNudgeExempt
    }
}

public enum DeepCreativeAppClassifier {
    private static let aiCollaborationBundlePrefixes: [String] = [
        "com.openai.chat",                   // ChatGPT Desktop
        "com.openai.codex",                  // Codex Desktop
        "com.anthropic.claudefordesktop",    // Claude Desktop
        "ai.perplexity.",                    // Perplexity Desktop
        "com.exafunction.windsurf",          // Windsurf
        "com.codeium.windsurf",              // Windsurf (Codeium bundle)
        "com.xai.grok",                      // Grok Build / Grok Desktop
        "com.grok.",                         // Grok Build variants
        "com.todesktop.230313mzl4w4u92",     // Cursor
        "com.cursor.",                       // Cursor variants
    ]

    private static let aiCollaborationNameKeywords: [String] = [
        "chatgpt",
        "grok build",
        "grok",
        "claude",
        "codex",
        "perplexity",
        "cursor",
        "windsurf",
    ]

    private static let creativeBundlePrefixes: [String] = [
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.cursor.",
        "com.exafunction.windsurf",
        "com.codeium.windsurf",
        "com.openai.chat",
        "com.openai.codex",
        "com.anthropic.claudefordesktop",
        "ai.perplexity.",
        "com.xai.grok",
        "com.grok.",
        "dev.zed.zed",
        "com.jetbrains.",
        "com.sublimetext.",
        "com.panic.nova",
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.github.wez.wezterm",
        "md.obsidian",
        "notion.id",
        "abnerworks.typora",
        "net.shinyfrog.bear",
        "com.ulyssesapp.",
        "pro.writer.mac",
        "com.logseq.",
        "com.lukilabs.lukiapp", // Craft
        "com.figma.desktop",
        "com.bohemiancoding.sketch3",
        "com.apple.iwork.",
        "com.apple.notes",
        "com.microsoft.word",
        "com.microsoft.powerpoint",
        "com.microsoft.excel",
        "com.linear"
    ]

    private static let creativeNameKeywords: [String] = [
        "cursor",
        "windsurf",
        "chatgpt",
        "grok build",
        "grok",
        "claude",
        "codex",
        "perplexity",
        "xcode",
        "visual studio code",
        "vscode",
        "code - insiders",
        "zed",
        "intellij",
        "pycharm",
        "webstorm",
        "goland",
        "clion",
        "rustrover",
        "android studio",
        "datagrip",
        "rider",
        "phpstorm",
        "rubymine",
        "sublime text",
        "neovim",
        "macvim",
        "emacs",
        "nova",
        "terminal",
        "终端",
        "iterm",
        "warp",
        "ghostty",
        "alacritty",
        "kitty",
        "wezterm",
        "obsidian",
        "notion",
        "typora",
        "bear",
        "ulysses",
        "ia writer",
        "logseq",
        "craft",
        "pages",
        "keynote",
        "numbers",
        "microsoft word",
        "microsoft powerpoint",
        "microsoft excel",
        "figma",
        "sketch",
        "blender",
        "final cut",
        "logic pro",
        "davinci resolve",
        "备忘录",
        "notes"
    ]

    public static func normalizeAppName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unknown" : trimmed
    }

    public static func isAICollaborationApp(appName: String, bundleId: String? = nil) -> Bool {
        if let bid = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            if aiCollaborationBundlePrefixes.contains(where: { bid.hasPrefix($0) }) {
                return true
            }
        }
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerName.isEmpty else { return false }
        return aiCollaborationNameKeywords.contains(where: { lowerName.contains($0) })
    }

    public static func isDeepCreativeApp(appName: String, bundleId: String? = nil) -> Bool {
        if isAICollaborationApp(appName: appName, bundleId: bundleId) {
            return true
        }
        if let bid = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            if creativeBundlePrefixes.contains(where: { bid.hasPrefix($0) }) {
                return true
            }
        }
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerName.isEmpty else { return false }
        if lowerName == "code" { return true }
        return creativeNameKeywords.contains(where: { lowerName.contains($0) })
    }
}

/// Lightweight flow-state, natural-breakpoint, and drift-nudge backoff engine.
/// Designed to run on the 1s main tick without blocking or external I/O.
public final class FlowStateDetector {
    public var config: FlowDetectorConfig

    private var appSwitchTimestamps: [TimeInterval] = []
    private var crossScreenSwitchTimestamps: [TimeInterval] = []
    private var currentPrimaryApp: String?
    private var primaryAppEnteredAt: TimeInterval?

    private var lastDeepFlowApp: String?
    private var lastDeepFlowAt: TimeInterval = -.infinity
    public private(set) var graceAnchorApp: String?

    private var driftingSince: TimeInterval?
    public private(set) var consecutiveDriftIgnores: Int = 0
    public private(set) var currentDriftCooldownSeconds: TimeInterval
    private var nextAllowedDriftNudgeAt: TimeInterval = -.infinity

    private struct PendingDriftNudge {
        let exposedAt: TimeInterval
        var recoveryApp: String?
        var recoveryAppSince: TimeInterval?
    }
    private var pendingDriftNudge: PendingDriftNudge?

    public init(config: FlowDetectorConfig = FlowDetectorConfig()) {
        self.config = config
        self.currentDriftCooldownSeconds = config.driftBaseCooldownSeconds
    }

    // MARK: - Pure Functions

    /// Pure score and state calculation from a single behavioral snapshot.
    public static func evaluateSnapshot(
        _ input: FlowSignalInput,
        config: FlowDetectorConfig = FlowDetectorConfig(),
        enforceMinDwellForDeepFlow: Bool = false
    ) -> FlowScoreResult {
        var score = 55

        if input.isDeepCreativeApp {
            score += 15
        }

        if input.isDeepCreativeApp {
            if input.primaryAppDwellSeconds >= 300 {
                score += 20
            } else if input.primaryAppDwellSeconds >= config.deepFlowMinDwellSeconds {
                score += 15
            } else if input.primaryAppDwellSeconds >= 60 {
                score += 8
            } else if input.primaryAppDwellSeconds >= 30 {
                score += 4
            }
        } else {
            if input.primaryAppDwellSeconds >= 300 {
                score += 8
            } else if input.primaryAppDwellSeconds >= 120 {
                score += 5
            }
        }

        if input.appSwitchesInWindow <= 1 && input.crossScreenSwitchesInWindow <= 1 && input.idleSeconds < config.naturalBreakpointIdleSeconds {
            score += 5
        }

        if input.appSwitchesInWindow >= 2 {
            score -= min(45, (input.appSwitchesInWindow - 1) * 5)
        }

        if input.crossScreenSwitchesInWindow >= 2 {
            score -= min(36, (input.crossScreenSwitchesInWindow - 1) * 6)
        }

        if input.idleSeconds < config.naturalBreakpointIdleSeconds {
            score += 5
        } else if input.idleSeconds < 30 {
            score -= 10
        } else if input.idleSeconds < 60 {
            score -= 20
        } else {
            score -= 30
        }

        let meetsDeepFlowPrerequisites =
            input.isDeepCreativeApp
            && input.idleSeconds < config.naturalBreakpointIdleSeconds
            && (!enforceMinDwellForDeepFlow || input.primaryAppDwellSeconds >= config.deepFlowMinDwellSeconds)

        if !meetsDeepFlowPrerequisites {
            score = min(score, config.deepFlowScoreThreshold - 1)
        }

        let clamped = max(0, min(100, score))
        let state: FlowState
        if clamped >= config.deepFlowScoreThreshold {
            state = .deepFlow
        } else if clamped <= config.driftingScoreThreshold {
            state = .drifting
        } else {
            state = .steady
        }
        return FlowScoreResult(state: state, flowScore: clamped)
    }

    /// Pure natural breakpoint check during flow grace.
    public static func detectNaturalBreakpoint(
        anchorApp: String?,
        currentApp: String,
        idleSeconds: TimeInterval,
        isDeepCreativeApp: Bool,
        idleThreshold: TimeInterval = 8
    ) -> NaturalBreakpointReason? {
        if !isDeepCreativeApp {
            return .leftCreativeApp
        }
        if let anchor = anchorApp {
            let normAnchor = DeepCreativeAppClassifier.normalizeAppName(anchor)
            let normCurrent = DeepCreativeAppClassifier.normalizeAppName(currentApp)
            if normAnchor != normCurrent {
                return .switchedPrimaryApp
            }
        }
        if idleSeconds >= idleThreshold {
            return .inputPause
        }
        return nil
    }

    // MARK: - Stateful Observation & Controls

    /// Record a cross-screen window switch event (e.g., from WindowSwitchCoordinator.onCrossScreenSwitch).
    public func recordCrossScreenSwitch(at now: TimeInterval) {
        crossScreenSwitchTimestamps.append(now)
        pruneWindows(now: now)
    }

    /// Explicitly anchor the primary app when entering flow grace.
    public func beginGraceAnchor(appName: String? = nil) {
        if let explicit = appName {
            graceAnchorApp = DeepCreativeAppClassifier.normalizeAppName(explicit)
        } else {
            graceAnchorApp = currentPrimaryApp ?? lastDeepFlowApp
        }
    }

    /// Clear grace anchor after leaving flow grace or starting a break.
    public func resetGraceAnchor() {
        graceAnchorApp = nil
    }

    /// Reset transient session tracking (e.g., after break completes or natural reset) while preserving drift backoff.
    public func resetFocusSession() {
        appSwitchTimestamps.removeAll()
        crossScreenSwitchTimestamps.removeAll()
        currentPrimaryApp = nil
        primaryAppEnteredAt = nil
        lastDeepFlowApp = nil
        lastDeepFlowAt = -.infinity
        graceAnchorApp = nil
        driftingSince = nil
        pendingDriftNudge = nil
    }

    /// Observe live behavioral signals (typically called on the 1s main tick).
    @discardableResult
    public func observe(
        now: TimeInterval,
        frontmostAppName: String,
        frontmostBundleId: String? = nil,
        idleSeconds: TimeInterval,
        isDeepCreativeApp: Bool? = nil,
        inFlowGrace: Bool = false,
        isActiveWork: Bool = true,
        isExemptFromDriftNudge: Bool = false
    ) -> FlowAssessment {
        let normalizedApp = DeepCreativeAppClassifier.normalizeAppName(frontmostAppName)
        let creative = isDeepCreativeApp ?? DeepCreativeAppClassifier.isDeepCreativeApp(
            appName: normalizedApp,
            bundleId: frontmostBundleId
        )

        if let prevApp = currentPrimaryApp {
            if prevApp != normalizedApp {
                appSwitchTimestamps.append(now)
                currentPrimaryApp = normalizedApp
                primaryAppEnteredAt = now
            }
        } else {
            currentPrimaryApp = normalizedApp
            primaryAppEnteredAt = now
        }

        pruneWindows(now: now)
        let dwellSeconds = max(0, now - (primaryAppEnteredAt ?? now))
        let appSwitches = appSwitchTimestamps.count
        let crossSwitches = crossScreenSwitchTimestamps.count

        let signalInput = FlowSignalInput(
            frontmostAppName: normalizedApp,
            frontmostBundleId: frontmostBundleId,
            appSwitchesInWindow: appSwitches,
            crossScreenSwitchesInWindow: crossSwitches,
            idleSeconds: idleSeconds,
            isDeepCreativeApp: creative,
            primaryAppDwellSeconds: dwellSeconds
        )

        let scoreResult = Self.evaluateSnapshot(
            signalInput,
            config: config,
            enforceMinDwellForDeepFlow: true
        )

        if scoreResult.state == .deepFlow {
            lastDeepFlowApp = normalizedApp
            lastDeepFlowAt = now
        }

        // Natural breakpoint check when in flow grace
        var breakpointReason: NaturalBreakpointReason?
        if inFlowGrace {
            if graceAnchorApp == nil {
                if let recentDeepApp = lastDeepFlowApp, (now - lastDeepFlowAt) <= 10 {
                    graceAnchorApp = recentDeepApp
                } else {
                    graceAnchorApp = normalizedApp
                }
            }
            breakpointReason = Self.detectNaturalBreakpoint(
                anchorApp: graceAnchorApp,
                currentApp: normalizedApp,
                idleSeconds: idleSeconds,
                isDeepCreativeApp: creative,
                idleThreshold: config.naturalBreakpointIdleSeconds
            )
        } else {
            graceAnchorApp = nil
        }

        // Evaluate pending drift nudge feedback (60s window)
        var emittedFeedback: DriftNudgeFeedback?
        if var pending = pendingDriftNudge {
            if idleSeconds < 60 {
                if pending.recoveryApp != normalizedApp {
                    pending.recoveryApp = normalizedApp
                    pending.recoveryAppSince = now
                } else if pending.recoveryAppSince == nil {
                    pending.recoveryAppSince = now
                }
            } else {
                pending.recoveryApp = nil
                pending.recoveryAppSince = nil
            }
            pendingDriftNudge = pending

            let elapsedSinceExposure = now - pending.exposedAt
            if elapsedSinceExposure >= config.driftFeedbackWindowSeconds {
                let singleAppDwell: TimeInterval
                if let since = pending.recoveryAppSince, idleSeconds < 60 {
                    singleAppDwell = max(0, now - since)
                } else {
                    singleAppDwell = 0
                }

                if singleAppDwell >= config.driftRecoveryMinDwellSeconds {
                    let recoveryLatency = max(0, (pending.recoveryAppSince ?? pending.exposedAt) - pending.exposedAt)
                    emittedFeedback = resolvePendingDriftNudge(outcome: .acted, latencySeconds: recoveryLatency, exposedAt: pending.exposedAt)
                } else {
                    emittedFeedback = resolvePendingDriftNudge(outcome: .ignored, latencySeconds: elapsedSinceExposure, exposedAt: pending.exposedAt)
                }
            }
        }

        // Drift nudge trigger with sustained threshold & exponential backoff
        var emittedNudge: DriftNudge?
        if isActiveWork && !inFlowGrace && !isExemptFromDriftNudge {
            if scoreResult.state == .drifting {
                if driftingSince == nil {
                    driftingSince = now
                }
                let sustained = now - (driftingSince ?? now)
                if sustained >= config.driftSustainedThresholdSeconds
                    && pendingDriftNudge == nil
                    && now >= nextAllowedDriftNudgeAt {
                    let message = Self.makeDriftNudgeMessage(
                        appSwitches: appSwitches,
                        crossScreenSwitches: crossSwitches
                    )
                    let nudge = DriftNudge(
                        message: message,
                        exposedAt: now,
                        consecutiveIgnoresBefore: consecutiveDriftIgnores,
                        cooldownSeconds: currentDriftCooldownSeconds
                    )
                    pendingDriftNudge = PendingDriftNudge(
                        exposedAt: now,
                        recoveryApp: normalizedApp,
                        recoveryAppSince: idleSeconds < 60 ? now : nil
                    )
                    nextAllowedDriftNudgeAt = now + currentDriftCooldownSeconds
                    driftingSince = nil
                    emittedNudge = nudge
                }
            } else {
                driftingSince = nil
            }
        } else {
            driftingSince = nil
        }

        return FlowAssessment(
            state: scoreResult.state,
            flowScore: scoreResult.flowScore,
            isDeepCreativeApp: creative,
            appSwitchesInWindow: appSwitches,
            crossScreenSwitchesInWindow: crossSwitches,
            primaryAppName: normalizedApp,
            primaryAppDwellSeconds: dwellSeconds,
            hasNaturalBreakpoint: breakpointReason != nil,
            naturalBreakpointReason: breakpointReason,
            driftNudge: emittedNudge,
            driftFeedback: emittedFeedback,
            isDriftNudgeExempt: isExemptFromDriftNudge
        )
    }

    /// Explicit dismissal feedback (e.g. user closes the drift nudge bubble early) -> counts as ignored and doubles cooldown.
    @discardableResult
    public func recordDriftNudgeDismissed(at now: TimeInterval) -> DriftNudgeFeedback? {
        guard let pending = pendingDriftNudge else { return nil }
        return resolvePendingDriftNudge(
            outcome: .ignored,
            latencySeconds: max(0, now - pending.exposedAt),
            exposedAt: pending.exposedAt
        )
    }

    /// Explicit positive feedback (e.g. user clicks focus CTA on drift nudge) -> resets ignore backoff.
    @discardableResult
    public func recordDriftNudgeActed(at now: TimeInterval) -> DriftNudgeFeedback? {
        guard let pending = pendingDriftNudge else { return nil }
        return resolvePendingDriftNudge(
            outcome: .acted,
            latencySeconds: max(0, now - pending.exposedAt),
            exposedAt: pending.exposedAt
        )
    }

    // MARK: - Helpers

    private func resolvePendingDriftNudge(
        outcome: DriftNudgeFeedbackOutcome,
        latencySeconds: TimeInterval,
        exposedAt: TimeInterval
    ) -> DriftNudgeFeedback {
        pendingDriftNudge = nil
        switch outcome {
        case .acted:
            consecutiveDriftIgnores = 0
            currentDriftCooldownSeconds = config.driftBaseCooldownSeconds
        case .ignored:
            consecutiveDriftIgnores += 1
            let multiplier = pow(2.0, Double(consecutiveDriftIgnores))
            currentDriftCooldownSeconds = min(
                config.driftMaxCooldownSeconds,
                config.driftBaseCooldownSeconds * multiplier
            )
        }
        nextAllowedDriftNudgeAt = exposedAt + currentDriftCooldownSeconds
        return DriftNudgeFeedback(
            outcome: outcome,
            latencySeconds: latencySeconds,
            consecutiveIgnores: consecutiveDriftIgnores,
            nextCooldownSeconds: currentDriftCooldownSeconds
        )
    }

    private func pruneWindows(now: TimeInterval) {
        let cutoff = now - config.slidingWindowSeconds
        appSwitchTimestamps.removeAll { $0 < cutoff }
        crossScreenSwitchTimestamps.removeAll { $0 < cutoff }
    }

    private static func makeDriftNudgeMessage(appSwitches: Int, crossScreenSwitches: Int) -> String {
        if crossScreenSwitches >= 4 && crossScreenSwitches >= appSwitches / 2 {
            return "刚刚跨屏切得有点密，选定一个主屏窗口稳住 5 分钟试试？"
        }
        return "刚刚切窗口节奏有点散，回到一个主应用先推进一小步吧"
    }
}
