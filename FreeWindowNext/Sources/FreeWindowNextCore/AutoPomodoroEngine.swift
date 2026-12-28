import Foundation

public enum AutoPomodoroPhase: String, Codable, Equatable {
    case working
    case preBreakWarning
    case breaking
    case pausedAway
    case pausedMeeting
    case pausedDND
}

public struct PresenceSnapshot: Equatable {
    public var idleSeconds: TimeInterval
    public var cameraEnabled: Bool
    public var cameraFacePresent: Bool
    public var audioInputInUse: Bool
    public var screenShareActive: Bool
    public var frontmostMeetingApp: Bool
    public var manualDND: Bool
    /// Optional per-tick flow override. When nil, AutoPomodoroEngine uses values set via `updateFlowSignals(...)`.
    public var isDeepFlow: Bool?
    public var hasNaturalBreakpoint: Bool?
    /// True when the user is actively speaking into a voice dictation / IME process so long dictation
    /// (>60s without HID events while camera is released) does not falsely trigger `paused_away`.
    public var voiceDictationActive: Bool

    public init(
        idleSeconds: TimeInterval = 0,
        cameraEnabled: Bool = false,
        cameraFacePresent: Bool = false,
        audioInputInUse: Bool = false,
        screenShareActive: Bool = false,
        frontmostMeetingApp: Bool = false,
        manualDND: Bool = false,
        isDeepFlow: Bool? = nil,
        hasNaturalBreakpoint: Bool? = nil,
        voiceDictationActive: Bool = false
    ) {
        self.idleSeconds = idleSeconds
        self.cameraEnabled = cameraEnabled
        self.cameraFacePresent = cameraFacePresent
        self.audioInputInUse = audioInputInUse
        self.screenShareActive = screenShareActive
        self.frontmostMeetingApp = frontmostMeetingApp
        self.manualDND = manualDND
        self.isDeepFlow = isDeepFlow
        self.hasNaturalBreakpoint = hasNaturalBreakpoint
        self.voiceDictationActive = voiceDictationActive
    }

    /// Meeting detection strictly uses live active signals (NEVER background process presence).
    public var isMeetingActive: Bool {
        audioInputInUse || screenShareActive || frontmostMeetingApp
    }

    /// Keyboard/mouse is ALWAYS primary; active voice dictation & camera positively supplement presence when idle.
    public func isUserPresent(idlePauseThreshold: TimeInterval) -> Bool {
        let keyboardMouseActive = idleSeconds < idlePauseThreshold
        if keyboardMouseActive { return true }
        if voiceDictationActive { return true }
        return cameraEnabled && cameraFacePresent
    }
}

public enum FlowBreakTriggerReason: String, Codable, Equatable {
    case scheduled = "scheduled"
    case naturalBreakpoint = "natural_breakpoint"
    case flowGraceHardCap = "flow_grace_hard_cap"
    case manual = "manual"
}

public struct AutoPomodoroSettings: Codable, Equatable {
    public var workSeconds: TimeInterval
    public var shortBreakSeconds: TimeInterval
    public var longBreakSeconds: TimeInterval
    public var cyclesBeforeLongBreak: Int
    public var preBreakWarningSeconds: TimeInterval
    public var snoozeSeconds: TimeInterval
    public var idlePauseThresholdSeconds: TimeInterval
    public var naturalBreakResetSeconds: TimeInterval
    public var enableFlowNaturalBreak: Bool
    public var maxFlowGraceSeconds: TimeInterval

    public init(
        workSeconds: TimeInterval = 45 * 60,
        shortBreakSeconds: TimeInterval = 5 * 60,
        longBreakSeconds: TimeInterval = 15 * 60,
        cyclesBeforeLongBreak: Int = 4,
        preBreakWarningSeconds: TimeInterval = 15,
        snoozeSeconds: TimeInterval = 15 * 60,
        idlePauseThresholdSeconds: TimeInterval = 60,
        naturalBreakResetSeconds: TimeInterval = 5 * 60,
        enableFlowNaturalBreak: Bool = true,
        maxFlowGraceSeconds: TimeInterval = 600
    ) {
        self.workSeconds = workSeconds
        self.shortBreakSeconds = shortBreakSeconds
        self.longBreakSeconds = longBreakSeconds
        self.cyclesBeforeLongBreak = max(1, cyclesBeforeLongBreak)
        self.preBreakWarningSeconds = preBreakWarningSeconds
        self.snoozeSeconds = snoozeSeconds
        self.idlePauseThresholdSeconds = idlePauseThresholdSeconds
        self.naturalBreakResetSeconds = naturalBreakResetSeconds
        self.enableFlowNaturalBreak = enableFlowNaturalBreak
        self.maxFlowGraceSeconds = max(0, maxFlowGraceSeconds)
    }

    enum CodingKeys: String, CodingKey {
        case workSeconds
        case shortBreakSeconds
        case longBreakSeconds
        case cyclesBeforeLongBreak
        case preBreakWarningSeconds
        case snoozeSeconds
        case idlePauseThresholdSeconds
        case naturalBreakResetSeconds
        case enableFlowNaturalBreak
        case maxFlowGraceSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AutoPomodoroSettings()
        self.workSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .workSeconds) ?? defaults.workSeconds
        self.shortBreakSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .shortBreakSeconds) ?? defaults.shortBreakSeconds
        self.longBreakSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .longBreakSeconds) ?? defaults.longBreakSeconds
        self.cyclesBeforeLongBreak = max(1, try c.decodeIfPresent(Int.self, forKey: .cyclesBeforeLongBreak) ?? defaults.cyclesBeforeLongBreak)
        self.preBreakWarningSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .preBreakWarningSeconds) ?? defaults.preBreakWarningSeconds
        self.snoozeSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .snoozeSeconds) ?? defaults.snoozeSeconds
        self.idlePauseThresholdSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .idlePauseThresholdSeconds) ?? defaults.idlePauseThresholdSeconds
        self.naturalBreakResetSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .naturalBreakResetSeconds) ?? defaults.naturalBreakResetSeconds
        self.enableFlowNaturalBreak = try c.decodeIfPresent(Bool.self, forKey: .enableFlowNaturalBreak) ?? defaults.enableFlowNaturalBreak
        self.maxFlowGraceSeconds = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .maxFlowGraceSeconds) ?? defaults.maxFlowGraceSeconds)
    }
}

public enum AutoPomodoroEvent: Equatable {
    case enteredPreBreakWarning(remainingSeconds: Int)
    case enteredFlowGrace(extraCapSeconds: Int)
    case startedBreak(isLongBreak: Bool, durationSeconds: Int)
    case startedBreakFromFlowGrace(reason: FlowBreakTriggerReason, graceUsedSeconds: Int)
    case breakCompleted(completedCycles: Int)
    case pausedForMeeting
    case pausedAway
    case pausedDND
    case resumedWorking
    case autoResetAfterNaturalBreak(pausedSeconds: Int)
    case snoozedFromWarning(addedSeconds: Int)
    case escapedBreak(remainingSeconds: Int)
}

public final class AutoPomodoroEngine {
    public var settings: AutoPomodoroSettings
    public private(set) var phase: AutoPomodoroPhase = .working
    public private(set) var workElapsed: TimeInterval = 0
    public private(set) var currentWorkTarget: TimeInterval
    public private(set) var breakRemaining: TimeInterval = 0
    public private(set) var isCurrentBreakLong: Bool = false
    public private(set) var completedCycles: Int = 0
    public private(set) var pausedDuration: TimeInterval = 0
    public private(set) var lastTickWallTime: TimeInterval?
    public private(set) var lastResetWorkElapsed: TimeInterval = 0
    public private(set) var isInFlowGrace: Bool = false
    public private(set) var flowGraceHardCapTarget: TimeInterval = 0
    public private(set) var lastBreakReason: FlowBreakTriggerReason = .scheduled
    public private(set) var lastFlowGraceUsedSeconds: TimeInterval = 0
    private var flowGraceConsumedInCycle: Bool = false
    private var storedIsDeepFlow: Bool = false
    private var storedHasNaturalBreakpoint: Bool = false
    private var currentDayKey: String?

    public init(settings: AutoPomodoroSettings = AutoPomodoroSettings()) {
        self.settings = settings
        self.currentWorkTarget = settings.workSeconds
    }

    /// Update persistent flow signals used when `PresenceSnapshot` leaves `isDeepFlow` / `hasNaturalBreakpoint` nil.
    public func updateFlowSignals(isDeepFlow: Bool, hasNaturalBreakpoint: Bool) {
        self.storedIsDeepFlow = isDeepFlow
        self.storedHasNaturalBreakpoint = hasNaturalBreakpoint
    }

    /// Convenience wiring helper to feed a `FlowAssessment` directly into the pomodoro engine.
    public func updateFlowSignals(from assessment: FlowAssessment) {
        updateFlowSignals(
            isDeepFlow: assessment.isDeepFlow,
            hasNaturalBreakpoint: assessment.hasNaturalBreakpoint
        )
    }

    /// Update pomodoro settings live and synchronize currentWorkTarget for active/paused non-breaking cycles.
    public func updateSettings(_ newSettings: AutoPomodoroSettings) {
        let oldWorkSeconds = settings.workSeconds
        self.settings = newSettings
        guard phase != .breaking else { return }
        if currentWorkTarget <= oldWorkSeconds {
            currentWorkTarget = newSettings.workSeconds
        } else {
            // Preserve remaining snooze extension relative to updated work duration if already snoozed
            let extra = max(0, currentWorkTarget - oldWorkSeconds)
            currentWorkTarget = newSettings.workSeconds + extra
        }
        if isInFlowGrace {
            if !newSettings.enableFlowNaturalBreak || newSettings.maxFlowGraceSeconds <= 0 {
                isInFlowGrace = false
                flowGraceHardCapTarget = 0
            } else {
                flowGraceHardCapTarget = currentWorkTarget + newSettings.maxFlowGraceSeconds
            }
            return
        }
        // Avoid abrupt break without 15s warning if user shortened workMinutes below current elapsed
        let safeCeiling = max(0, currentWorkTarget - newSettings.preBreakWarningSeconds - 1)
        if workElapsed > safeCeiling && phase == .working {
            workElapsed = safeCeiling
        }
    }

    /// Reset daily completed cycles counter across local midnight. Returns true if a rollover occurred.
    @discardableResult
    public func resetDailyCyclesIfNeeded(dayKey: String) -> Bool {
        guard let prev = currentDayKey else {
            currentDayKey = dayKey
            return false
        }
        guard prev != dayKey else { return false }
        currentDayKey = dayKey
        completedCycles = 0
        return true
    }

    public var flowGraceElapsed: TimeInterval {
        isInFlowGrace ? max(0, workElapsed - currentWorkTarget) : 0
    }

    public var flowGraceRemaining: TimeInterval {
        isInFlowGrace ? max(0, flowGraceHardCapTarget - workElapsed) : 0
    }

    public var activeWorkTarget: TimeInterval {
        isInFlowGrace ? flowGraceHardCapTarget : currentWorkTarget
    }

    public var workRemaining: TimeInterval {
        max(0, activeWorkTarget - workElapsed)
    }

    public var displayRemainingSeconds: Int {
        switch phase {
        case .breaking:
            return max(0, Int(ceil(breakRemaining)))
        case .working, .preBreakWarning, .pausedAway, .pausedMeeting, .pausedDND:
            return max(0, Int(ceil(workRemaining)))
        }
    }

    /// Wall-clock tick. Handles normal 1s ticks AND Mac sleep/lock wake jumps cleanly.
    @discardableResult
    public func tick(nowWallTime: TimeInterval, signals: PresenceSnapshot) -> [AutoPomodoroEvent] {
        let dt: TimeInterval
        if let prev = lastTickWallTime {
            dt = max(0, nowWallTime - prev)
        } else {
            dt = 0
        }
        lastTickWallTime = nowWallTime

        var events: [AutoPomodoroEvent] = []

        // 1. Handle sleep/wake or large wall-clock jump cleanly (B2)
        if dt >= settings.naturalBreakResetSeconds {
            if phase == .breaking {
                breakRemaining = max(0, breakRemaining - dt)
                if breakRemaining <= 0 {
                    finishBreak(events: &events)
                }
                return events
            } else {
                // Slept/locked >= 5 minutes: natural break achieved, reset cycle cleanly
                let prevPhase = phase
                let hadWork = workElapsed > 0
                lastResetWorkElapsed = workElapsed
                workElapsed = 0
                currentWorkTarget = settings.workSeconds
                pausedDuration = 0
                resetFlowGraceState(resetCycleFlag: true)
                if hadWork {
                    events.append(.autoResetAfterNaturalBreak(pausedSeconds: Int(dt)))
                }
                let nextPhase: AutoPomodoroPhase
                if signals.manualDND {
                    nextPhase = .pausedDND
                } else if signals.isMeetingActive {
                    nextPhase = .pausedMeeting
                } else if !signals.isUserPresent(idlePauseThreshold: settings.idlePauseThresholdSeconds) {
                    nextPhase = .pausedAway
                } else {
                    nextPhase = .working
                }
                phase = nextPhase
                if nextPhase != prevPhase {
                    switch nextPhase {
                    case .pausedDND: events.append(.pausedDND)
                    case .pausedMeeting: events.append(.pausedForMeeting)
                    case .pausedAway: events.append(.pausedAway)
                    case .working: events.append(.resumedWorking)
                    case .preBreakWarning, .breaking: break
                    }
                }
                return events
            }
        }

        // 2. If currently in forced break
        if phase == .breaking {
            breakRemaining = max(0, breakRemaining - dt)
            if breakRemaining <= 0 {
                finishBreak(events: &events)
            }
            return events
        }

        // 3. Priority check: Manual DND -> Meeting -> Presence
        if signals.manualDND {
            if phase != .pausedDND {
                phase = .pausedDND
                pausedDuration = 0
                events.append(.pausedDND)
            } else {
                pausedDuration += dt
            }
            return events
        }

        if signals.isMeetingActive {
            if phase != .pausedMeeting {
                phase = .pausedMeeting
                pausedDuration = 0
                events.append(.pausedForMeeting)
            } else {
                pausedDuration += dt
            }
            return events
        }

        let present = signals.isUserPresent(idlePauseThreshold: settings.idlePauseThresholdSeconds)
        if !present {
            if phase != .pausedAway {
                let wasWorking = (phase == .working || phase == .preBreakWarning)
                phase = .pausedAway
                if !signals.cameraEnabled && wasWorking {
                    // Roll back the idle tail that elapsed before threshold triggered, and credit true idle duration
                    let rollback = min(workElapsed, min(signals.idleSeconds, settings.idlePauseThresholdSeconds))
                    workElapsed = max(0, workElapsed - rollback)
                    pausedDuration = max(dt, signals.idleSeconds)
                } else if !signals.cameraEnabled {
                    pausedDuration = max(dt, signals.idleSeconds)
                } else {
                    pausedDuration = dt
                }
                events.append(.pausedAway)
            } else {
                pausedDuration += dt
            }
            if pausedDuration >= settings.naturalBreakResetSeconds && workElapsed > 0 {
                let totalPaused = Int(pausedDuration)
                lastResetWorkElapsed = workElapsed
                workElapsed = 0
                currentWorkTarget = settings.workSeconds
                pausedDuration = 0
                resetFlowGraceState(resetCycleFlag: true)
                events.append(.autoResetAfterNaturalBreak(pausedSeconds: totalPaused))
            }
            return events
        }

        // 4. User is present and not in meeting / DND -> resume or continue working
        if phase == .pausedAway || phase == .pausedMeeting || phase == .pausedDND {
            // ONLY true away pause counts as a natural break; meetings/DND preserve workElapsed!
            if phase == .pausedAway && pausedDuration >= settings.naturalBreakResetSeconds && workElapsed > 0 {
                let totalPaused = Int(pausedDuration)
                lastResetWorkElapsed = workElapsed
                workElapsed = 0
                currentWorkTarget = settings.workSeconds
                resetFlowGraceState(resetCycleFlag: true)
                events.append(.autoResetAfterNaturalBreak(pausedSeconds: totalPaused))
            }
            pausedDuration = 0
            phase = .working
            events.append(.resumedWorking)
        }

        workElapsed += dt

        let effectiveIsDeepFlow = signals.isDeepFlow ?? storedIsDeepFlow
        let effectiveHasNaturalBreakpoint = signals.hasNaturalBreakpoint ?? storedHasNaturalBreakpoint

        if isInFlowGrace {
            if effectiveHasNaturalBreakpoint {
                startBreakFromFlowGrace(reason: .naturalBreakpoint, events: &events)
            } else if workElapsed >= flowGraceHardCapTarget {
                startBreakFromFlowGrace(reason: .flowGraceHardCap, events: &events)
            } else {
                let capRemaining = max(0, flowGraceHardCapTarget - workElapsed)
                if capRemaining <= settings.preBreakWarningSeconds {
                    if phase != .preBreakWarning {
                        phase = .preBreakWarning
                        events.append(.enteredPreBreakWarning(remainingSeconds: Int(ceil(capRemaining))))
                    }
                } else if phase != .working {
                    phase = .working
                }
            }
            return events
        }

        let rem = max(0, currentWorkTarget - workElapsed)
        let canEnterFlowGrace =
            settings.enableFlowNaturalBreak
            && settings.maxFlowGraceSeconds > 0
            && !flowGraceConsumedInCycle
            && effectiveIsDeepFlow

        if rem <= 0 {
            if canEnterFlowGrace && !effectiveHasNaturalBreakpoint {
                isInFlowGrace = true
                flowGraceConsumedInCycle = true
                flowGraceHardCapTarget = currentWorkTarget + settings.maxFlowGraceSeconds
                phase = .working
                events.append(.enteredFlowGrace(extraCapSeconds: Int(round(settings.maxFlowGraceSeconds))))
                if workElapsed >= flowGraceHardCapTarget {
                    startBreakFromFlowGrace(reason: .flowGraceHardCap, events: &events)
                }
            } else {
                startBreak(reason: .scheduled, graceUsed: 0, events: &events)
            }
        } else if rem <= settings.preBreakWarningSeconds {
            if canEnterFlowGrace {
                // Suppress premature 15s popup when user is in deep flow and eligible for natural-breakpoint grace
                if phase != .working {
                    phase = .working
                }
            } else if phase != .preBreakWarning {
                phase = .preBreakWarning
                events.append(.enteredPreBreakWarning(remainingSeconds: Int(ceil(rem))))
            }
        } else if phase != .working {
            phase = .working
        }

        return events
    }

    /// Triggered by 1-click "正忙/开会，推迟 15 分钟" during 15s pre-break warning (or work phase).
    @discardableResult
    public func snooze15Minutes() -> [AutoPomodoroEvent] {
        guard phase == .preBreakWarning || phase == .working else { return [] }
        resetFlowGraceState(resetCycleFlag: false)
        currentWorkTarget = workElapsed + settings.snoozeSeconds
        phase = .working
        return [.snoozedFromWarning(addedSeconds: Int(settings.snoozeSeconds))]
    }

    /// Triggered by zero-deadlock escape (hold Esc 3s or hold button 2s) during forced break.
    @discardableResult
    public func escapeBreak() -> [AutoPomodoroEvent] {
        guard phase == .breaking else { return [] }
        let rem = Int(ceil(breakRemaining))
        breakRemaining = 0
        workElapsed = 0
        currentWorkTarget = settings.workSeconds
        pausedDuration = 0
        resetFlowGraceState(resetCycleFlag: true)
        phase = .working
        return [.escapedBreak(remainingSeconds: rem)]
    }

    /// Force start a break immediately (e.g., manual test or user clicks "立即休息").
    @discardableResult
    public func forceStartBreakNow() -> [AutoPomodoroEvent] {
        var events: [AutoPomodoroEvent] = []
        resetFlowGraceState(resetCycleFlag: true)
        startBreak(reason: .manual, graceUsed: 0, events: &events)
        return events
    }

    private func startBreakFromFlowGrace(reason: FlowBreakTriggerReason, events: inout [AutoPomodoroEvent]) {
        let graceUsed = max(0, workElapsed - currentWorkTarget)
        resetFlowGraceState(resetCycleFlag: true)
        startBreak(reason: reason, graceUsed: graceUsed, events: &events)
    }

    private func startBreak(reason: FlowBreakTriggerReason, graceUsed: TimeInterval, events: inout [AutoPomodoroEvent]) {
        let nextCycle = completedCycles + 1
        let isLong = (nextCycle % settings.cyclesBeforeLongBreak == 0)
        isCurrentBreakLong = isLong
        breakRemaining = isLong ? settings.longBreakSeconds : settings.shortBreakSeconds
        lastBreakReason = reason
        lastFlowGraceUsedSeconds = graceUsed
        phase = .breaking
        events.append(.startedBreak(isLongBreak: isLong, durationSeconds: Int(breakRemaining)))
        if reason == .naturalBreakpoint || reason == .flowGraceHardCap {
            events.append(.startedBreakFromFlowGrace(reason: reason, graceUsedSeconds: Int(round(graceUsed))))
        }
    }

    private func finishBreak(events: inout [AutoPomodoroEvent]) {
        completedCycles += 1
        breakRemaining = 0
        workElapsed = 0
        currentWorkTarget = settings.workSeconds
        pausedDuration = 0
        resetFlowGraceState(resetCycleFlag: true)
        phase = .working
        events.append(.breakCompleted(completedCycles: completedCycles))
    }

    private func resetFlowGraceState(resetCycleFlag: Bool) {
        isInFlowGrace = false
        flowGraceHardCapTarget = 0
        if resetCycleFlag {
            flowGraceConsumedInCycle = false
        }
    }
}

/// Optional conservative detector for rapid meaningless cross-screen thrashing.
public final class CrossScreenThrashDetector {
    private var timestamps: [TimeInterval] = []
    public var windowSeconds: TimeInterval
    public var thresholdCount: Int
    public var cooldownSeconds: TimeInterval
    private var lastAlertTime: TimeInterval = -.infinity

    public init(windowSeconds: TimeInterval = 45, thresholdCount: Int = 10, cooldownSeconds: TimeInterval = 600) {
        self.windowSeconds = windowSeconds
        self.thresholdCount = thresholdCount
        self.cooldownSeconds = cooldownSeconds
    }

    public func recordCrossScreenSwitch(at now: TimeInterval) -> Bool {
        timestamps.append(now)
        timestamps.removeAll { now - $0 > windowSeconds }
        if timestamps.count >= thresholdCount && (now - lastAlertTime) >= cooldownSeconds {
            lastAlertTime = now
            timestamps.removeAll()
            return true
        }
        return false
    }
}
