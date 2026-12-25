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

    public init(
        idleSeconds: TimeInterval = 0,
        cameraEnabled: Bool = false,
        cameraFacePresent: Bool = false,
        audioInputInUse: Bool = false,
        screenShareActive: Bool = false,
        frontmostMeetingApp: Bool = false,
        manualDND: Bool = false
    ) {
        self.idleSeconds = idleSeconds
        self.cameraEnabled = cameraEnabled
        self.cameraFacePresent = cameraFacePresent
        self.audioInputInUse = audioInputInUse
        self.screenShareActive = screenShareActive
        self.frontmostMeetingApp = frontmostMeetingApp
        self.manualDND = manualDND
    }

    /// Meeting detection strictly uses live active signals (NEVER background process presence).
    public var isMeetingActive: Bool {
        audioInputInUse || screenShareActive || frontmostMeetingApp
    }

    /// Keyboard/mouse is ALWAYS primary; camera only positively supplements presence when idle.
    public func isUserPresent(idlePauseThreshold: TimeInterval) -> Bool {
        let keyboardMouseActive = idleSeconds < idlePauseThreshold
        if keyboardMouseActive { return true }
        return cameraEnabled && cameraFacePresent
    }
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

    public init(
        workSeconds: TimeInterval = 45 * 60,
        shortBreakSeconds: TimeInterval = 5 * 60,
        longBreakSeconds: TimeInterval = 15 * 60,
        cyclesBeforeLongBreak: Int = 4,
        preBreakWarningSeconds: TimeInterval = 15,
        snoozeSeconds: TimeInterval = 15 * 60,
        idlePauseThresholdSeconds: TimeInterval = 60,
        naturalBreakResetSeconds: TimeInterval = 5 * 60
    ) {
        self.workSeconds = workSeconds
        self.shortBreakSeconds = shortBreakSeconds
        self.longBreakSeconds = longBreakSeconds
        self.cyclesBeforeLongBreak = max(1, cyclesBeforeLongBreak)
        self.preBreakWarningSeconds = preBreakWarningSeconds
        self.snoozeSeconds = snoozeSeconds
        self.idlePauseThresholdSeconds = idlePauseThresholdSeconds
        self.naturalBreakResetSeconds = naturalBreakResetSeconds
    }
}

public enum AutoPomodoroEvent: Equatable {
    case enteredPreBreakWarning(remainingSeconds: Int)
    case startedBreak(isLongBreak: Bool, durationSeconds: Int)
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
    private var currentDayKey: String?

    public init(settings: AutoPomodoroSettings = AutoPomodoroSettings()) {
        self.settings = settings
        self.currentWorkTarget = settings.workSeconds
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

    public var workRemaining: TimeInterval {
        max(0, currentWorkTarget - workElapsed)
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
                events.append(.autoResetAfterNaturalBreak(pausedSeconds: totalPaused))
            }
            pausedDuration = 0
            phase = .working
            events.append(.resumedWorking)
        }

        workElapsed += dt
        let rem = workRemaining

        if rem <= 0 {
            startBreak(events: &events)
        } else if rem <= settings.preBreakWarningSeconds {
            if phase != .preBreakWarning {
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
        phase = .working
        return [.escapedBreak(remainingSeconds: rem)]
    }

    /// Force start a break immediately (e.g., manual test or user clicks "立即休息").
    @discardableResult
    public func forceStartBreakNow() -> [AutoPomodoroEvent] {
        var events: [AutoPomodoroEvent] = []
        startBreak(events: &events)
        return events
    }

    private func startBreak(events: inout [AutoPomodoroEvent]) {
        let nextCycle = completedCycles + 1
        let isLong = (nextCycle % settings.cyclesBeforeLongBreak == 0)
        isCurrentBreakLong = isLong
        breakRemaining = isLong ? settings.longBreakSeconds : settings.shortBreakSeconds
        phase = .breaking
        events.append(.startedBreak(isLongBreak: isLong, durationSeconds: Int(breakRemaining)))
    }

    private func finishBreak(events: inout [AutoPomodoroEvent]) {
        completedCycles += 1
        breakRemaining = 0
        workElapsed = 0
        currentWorkTarget = settings.workSeconds
        pausedDuration = 0
        phase = .working
        events.append(.breakCompleted(completedCycles: completedCycles))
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
