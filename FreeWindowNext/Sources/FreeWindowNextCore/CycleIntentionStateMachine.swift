import Foundation

public enum StandbyDismissReason: String, Codable, Equatable {
    case inactivityTimeout = "inactivity_timeout"
    case meetingPaused = "meeting_paused"
    case awayPaused = "away_paused"
    case dndPaused = "dnd_paused"
    case screenAsleepOrLocked = "screen_asleep_or_locked"
}

public enum CycleIntentionGateState: Equatable {
    case disabled
    case idle
    case awaitingSelection(presentedAt: TimeInterval, candidates: [IntentionCandidate])
    case standbyDismissed(dismissedAt: TimeInterval, reason: StandbyDismissReason)
    case locked(LockedCycleIntention)
}

public struct CycleIntentionGateConfig: Codable, Equatable {
    public var enabled: Bool
    public var maxSelections: Int
    public var inactivityTimeoutSeconds: TimeInterval
    public var resumeIdleThresholdSeconds: TimeInterval

    public init(
        enabled: Bool = true,
        maxSelections: Int = 2,
        inactivityTimeoutSeconds: TimeInterval = 90,
        resumeIdleThresholdSeconds: TimeInterval = 5
    ) {
        self.enabled = enabled
        self.maxSelections = max(1, min(2, maxSelections))
        self.inactivityTimeoutSeconds = max(10, inactivityTimeoutSeconds)
        self.resumeIdleThresholdSeconds = max(1, resumeIdleThresholdSeconds)
    }
}

public struct CycleIntentionTickSignals: Equatable {
    public let now: TimeInterval
    public let pomodoroPhase: AutoPomodoroPhase
    public let workElapsed: TimeInterval
    public let isMeetingActive: Bool
    public let isManualDND: Bool
    public let isScreenAsleepOrLocked: Bool
    public let isUserPresent: Bool
    public let idleSeconds: TimeInterval
    public let isBreakOverlayPresented: Bool
    public let isCommsMode: Bool
    public let currentHour: Int

    public init(
        now: TimeInterval,
        pomodoroPhase: AutoPomodoroPhase,
        workElapsed: TimeInterval,
        isMeetingActive: Bool = false,
        isManualDND: Bool = false,
        isScreenAsleepOrLocked: Bool = false,
        isUserPresent: Bool = true,
        idleSeconds: TimeInterval = 0,
        isBreakOverlayPresented: Bool = false,
        isCommsMode: Bool = false,
        currentHour: Int = 10
    ) {
        self.now = now
        self.pomodoroPhase = pomodoroPhase
        self.workElapsed = max(0, workElapsed)
        self.isMeetingActive = isMeetingActive
        self.isManualDND = isManualDND
        self.isScreenAsleepOrLocked = isScreenAsleepOrLocked
        self.isUserPresent = isUserPresent
        self.idleSeconds = max(0, idleSeconds)
        self.isBreakOverlayPresented = isBreakOverlayPresented
        self.isCommsMode = isCommsMode
        self.currentHour = ((currentHour % 24) + 24) % 24
    }

    public static let awayIdleThresholdSeconds: TimeInterval = 30.0

    /// True only when user is actively at the desk (idle < 30s), awake, not in meeting/DND/break/post-break buffer/comms mode,
    /// and ready to start a fresh deep-focus cycle.
    public var isEligibleToPresentOverlay: Bool {
        !isMeetingActive
            && !isManualDND
            && !isScreenAsleepOrLocked
            && isUserPresent
            && idleSeconds < Self.awayIdleThresholdSeconds
            && !isBreakOverlayPresented
            && !isCommsMode
            && pomodoroPhase == .working
    }
}

public enum CycleIntentionAction: Equatable {
    case presentOverlay(candidates: [IntentionCandidate], trigger: String)
    case dismissOverlay(reason: String)
    case startPomodoroWithIntention(LockedCycleIntention)
    case logEvent(event: String, taskTag: String, payload: [String: String])
}

public enum CycleIntentionAlignment: String, Codable, Equatable {
    case aligned = "aligned"
    case partial = "partial"
    case deviated = "deviated"
    case unplanned = "unplanned"
}

public struct CycleIntentionOutcomeSummary: Equatable {
    public let decisionKind: IntentionDecisionKind
    public let alignment: CycleIntentionAlignment
    public let workElapsedSeconds: Int
    public let lockedLabels: [String]
    public let actualTag: String
    public let driftCount: Int
    public let driftSeconds: Int

    public init(
        decisionKind: IntentionDecisionKind,
        alignment: CycleIntentionAlignment,
        workElapsedSeconds: Int,
        lockedLabels: [String],
        actualTag: String,
        driftCount: Int,
        driftSeconds: Int
    ) {
        self.decisionKind = decisionKind
        self.alignment = alignment
        self.workElapsedSeconds = max(0, workElapsedSeconds)
        self.lockedLabels = lockedLabels
        self.actualTag = actualTag
        self.driftCount = max(0, driftCount)
        self.driftSeconds = max(0, driftSeconds)
    }

    public func logPayload() -> [String: String] {
        [
            "decision_kind": decisionKind.rawValue,
            "alignment": alignment.rawValue,
            "work_elapsed_s": String(workElapsedSeconds),
            "locked_labels": lockedLabels.joined(separator: ","),
            "actual_tag": PhaseStats.sanitizeTaskTag(actualTag),
            "drift_count": String(driftCount),
            "drift_seconds": String(driftSeconds),
        ]
    }
}

/// Pure, testable state machine for the `every_cycle_overlay` opening focus gate.
/// Guarantees:
/// - Timer pauses before user selects 1-2 tasks or clicks "都不准 / 跳过" on a fresh cycle (`workElapsed == 0`).
/// - Never pops during meetings, away state, DND, or screen sleep/lock.
/// - Auto-dismisses after 90s of inactivity into non-deadlocking standby, reopening when user resumes activity or taps pet.
public final class CycleIntentionStateMachine {
    public private(set) var config: CycleIntentionGateConfig
    public private(set) var state: CycleIntentionGateState
    public private(set) var currentOverlayMode: ProactiveOverlayMode?
    public private(set) var lastLockedIntention: LockedCycleIntention?
    private var suspendedLockedIntention: LockedCycleIntention?
    private var lastInteractionAt: TimeInterval = 0
    private var sawIdleAfterTimeoutDismiss: Bool = false
    private var pendingNewCycleTrigger: String = "fresh_cycle"

    public init(config: CycleIntentionGateConfig = CycleIntentionGateConfig()) {
        self.config = config
        self.state = config.enabled ? .idle : .disabled
    }

    public var lockedIntention: LockedCycleIntention? {
        if case .locked(let intention) = state {
            return intention
        }
        return nil
    }

    public var hasSuspendedLockedIntention: Bool {
        suspendedLockedIntention != nil
    }

    /// Best known currently active concrete focus intention, including while the board is temporarily open mid-cycle.
    public var currentActiveFocusIntention: LockedCycleIntention? {
        if let active = lockedIntention, active.hasConcreteFocus {
            return active
        }
        if let suspended = suspendedLockedIntention, suspended.hasConcreteFocus {
            return suspended
        }
        if let last = lastLockedIntention, last.hasConcreteFocus {
            return last
        }
        return nil
    }

    public var activeCandidates: [IntentionCandidate] {
        if case .awaitingSelection(_, let candidates) = state {
            return candidates
        }
        return []
    }

    /// Clears `lastLockedIntention` (and `.locked` state if currently locked on the same task)
    /// when the user archives, completes, or snoozes the active focus task.
    @discardableResult
    public func clearLockedFocusIfMatching(taskID: String, title: String, shortLabel: String) -> Bool {
        let normID = TaskTriageState.normalizeKey(taskID)
        let normTitle = TaskTriageState.normalizeTitleKey(title)
        let normShort = TaskTriageState.normalizeTitleKey(shortLabel)

        func matches(_ intention: LockedCycleIntention?) -> Bool {
            guard let intention else { return false }
            if let primary = intention.selectedCandidates.first {
                let pID = TaskTriageState.normalizeKey(primary.taskID ?? primary.id)
                let pTitle = TaskTriageState.normalizeTitleKey(primary.title)
                let pShort = TaskTriageState.normalizeTitleKey(primary.shortLabel)
                if pID == normID || (!normTitle.isEmpty && (pTitle == normTitle || pShort == normTitle))
                    || (!normShort.isEmpty && (pTitle == normShort || pShort == normShort)) {
                    return true
                }
            }
            if let custom = intention.customGoalText, !custom.isEmpty {
                let cNorm = TaskTriageState.normalizeTitleKey(custom)
                if cNorm == normTitle || cNorm == normShort || normID == "custom:\(cNorm)" {
                    return true
                }
            }
            return false
        }

        var cleared = false
        if matches(lastLockedIntention) {
            lastLockedIntention = nil
            cleared = true
        }
        if matches(suspendedLockedIntention) {
            suspendedLockedIntention = nil
            cleared = true
        }
        if case .locked(let current) = state, matches(current) {
            state = config.enabled ? .idle : .disabled
            cleared = true
        }
        return cleared
    }

    /// Restores locked focus state when an Undo reverts a triage action on the active focus.
    public func restoreLockedFocus(
        previousLocked: LockedCycleIntention?,
        previousLastLocked: LockedCycleIntention?
    ) {
        self.lastLockedIntention = previousLastLocked
        if let previousLocked {
            switch state {
            case .idle:
                self.state = .locked(previousLocked)
            case .awaitingSelection:
                self.suspendedLockedIntention = previousLocked
            default:
                break
            }
        }
    }

    public var isOverlayPresented: Bool {
        if case .awaitingSelection = state {
            return true
        }
        return false
    }

    public var isAwaitingOrStandby: Bool {
        switch state {
        case .awaitingSelection, .standbyDismissed:
            return true
        case .disabled, .idle, .locked:
            return false
        }
    }

    /// True when the Pomodoro timer must pause at `workElapsed == 0` waiting for the user's opening decision.
    public func shouldPausePomodoroTick(
        workElapsed: TimeInterval,
        pomodoroPhase: AutoPomodoroPhase
    ) -> Bool {
        guard config.enabled else { return false }
        guard workElapsed <= 0.001 else { return false }
        guard pomodoroPhase == .working else { return false }
        switch state {
        case .idle, .awaitingSelection, .standbyDismissed:
            return true
        case .disabled, .locked:
            return false
        }
    }

    /// True when a fresh cycle (`workElapsed == 0`) still awaits an opening decision before focus seconds may
    /// accumulate, including ticks transitioning from `.pausedAway`/`.pausedMeeting`/`.pausedDND`/`.postBreakBuffer`
    /// into `.working` or while screen unlock settles.
    public func shouldHoldWorkClockAtCycleStart(
        workElapsed: TimeInterval,
        pomodoroPhase: AutoPomodoroPhase
    ) -> Bool {
        guard config.enabled else { return false }
        guard workElapsed <= 0.001 else { return false }
        switch pomodoroPhase {
        case .working, .pausedAway, .pausedMeeting, .pausedDND, .postBreakBuffer:
            break
        case .preBreakWarning, .breaking:
            return false
        }
        switch state {
        case .idle, .awaitingSelection, .standbyDismissed:
            return true
        case .disabled, .locked:
            return false
        }
    }

    /// Toggle feature on/off dynamically (config or menu bar).
    @discardableResult
    public func setEnabled(_ enabled: Bool) -> [CycleIntentionAction] {
        guard config.enabled != enabled else { return [] }
        config.enabled = enabled
        if !enabled {
            let wasShown = isOverlayPresented
            suspendedLockedIntention = nil
            state = .disabled
            if wasShown {
                return [.dismissOverlay(reason: "disabled_by_user")]
            }
            return []
        } else {
            suspendedLockedIntention = nil
            state = .idle
            pendingNewCycleTrigger = "enabled_by_user"
            return []
        }
    }

    /// Marks the start of a fresh focus cycle (app launch, break completed, natural break reset, or break escape).
    public func beginNewCycle(trigger: String = "fresh_cycle") {
        if case .locked(let existing) = state, existing.hasConcreteFocus {
            lastLockedIntention = existing
        }
        suspendedLockedIntention = nil
        pendingNewCycleTrigger = trigger
        sawIdleAfterTimeoutDismiss = false
        currentOverlayMode = nil
        guard config.enabled else {
            state = .disabled
            return
        }
        state = .idle
    }

    /// Updates active candidates in-place while overlay is presented (e.g. after inline triage, add, edit, reorder, or Undo).
    public func updateActiveCandidates(_ candidates: [IntentionCandidate], at now: TimeInterval) {
        if case .awaitingSelection(let presentedAt, _) = state {
            state = .awaitingSelection(presentedAt: presentedAt, candidates: candidates)
            lastInteractionAt = max(lastInteractionAt, now)
        }
    }

    /// Directly locks a concrete active task for silent auto-continuation (no overlay interruption).
    @discardableResult
    public func autoContinueSilently(
        candidate: IntentionCandidate,
        at now: TimeInterval,
        trigger: String = "auto_continue_no_change",
        fallbackTaskTag: String = "常规专注"
    ) -> [CycleIntentionAction] {
        let locked = LockedCycleIntention(
            decisionKind: .selected,
            selectedCandidates: [candidate],
            customGoalText: nil,
            lockedAt: now
        )
        state = .locked(locked)
        lastLockedIntention = locked
        suspendedLockedIntention = nil
        currentOverlayMode = nil
        let taskTag = locked.primaryTaskTag ?? PhaseStats.sanitizeTaskTag(fallbackTaskTag)
        return [
            .startPomodoroWithIntention(locked),
            .logEvent(
                event: "cycle_intention_auto_continued",
                taskTag: taskTag,
                payload: [
                    "trigger": trigger,
                    "continued_id": candidate.id,
                    "continued_label": candidate.shortLabel,
                    "reason": "no_workspace_change_or_high_priority_insert",
                ]
            ),
        ]
    }

    /// Smart Per-Cycle tick evaluation:
    /// - Daily first cycle -> Morning Priority & Order Planner (Top 5-8 candidates + morning rhythm tip)
    /// - Subsequent cycle with workspace change / high-priority insert / missing active task -> Proactive Change Card
    /// - Subsequent cycle with no change -> Silent auto-continuation (no overlay, zero interruption)
    /// Preserves all safety gates (meeting, away, DND, screen lock, break overlay) and 90s anti-deadlock timeout.
    @discardableResult
    public func evaluateProactiveTick(
        signals: CycleIntentionTickSignals,
        fallbackTaskTag: String = "常规专注",
        decisionProvider: () -> ProactiveCycleDecision
    ) -> [CycleIntentionAction] {
        guard config.enabled else {
            state = .disabled
            return []
        }

        func applyDecision(_ decision: ProactiveCycleDecision, trigger: String) -> [CycleIntentionAction] {
            switch decision {
            case let .presentMorningPlanner(candidates, rhythmTip, _):
                currentOverlayMode = .morningPlanner(rhythmTip: rhythmTip)
                return presentSelectionOverlay(
                    now: signals.now,
                    hour: signals.currentHour,
                    trigger: "morning_planner_\(trigger)",
                    fallbackTaskTag: fallbackTaskTag,
                    candidates: candidates
                )
            case let .presentCycleChangePrompt(reasons, candidates, currentActiveTask, _):
                currentOverlayMode = .cycleChangePrompt(reasons: reasons, currentActiveTask: currentActiveTask)
                let reasonKeys = reasons.map(\.telemetryReasonKey).joined(separator: ",")
                return presentSelectionOverlay(
                    now: signals.now,
                    hour: signals.currentHour,
                    trigger: "change_prompt:\(reasonKeys)",
                    fallbackTaskTag: fallbackTaskTag,
                    candidates: candidates
                )
            case let .autoContinueSilently(activeTask):
                return autoContinueSilently(
                    candidate: activeTask,
                    at: signals.now,
                    trigger: "auto_continue_\(trigger)",
                    fallbackTaskTag: fallbackTaskTag
                )
            }
        }

        switch state {
        case .disabled:
            state = .idle
            return []

        case .locked:
            return []

        case .idle:
            guard signals.workElapsed <= 0.001, signals.isEligibleToPresentOverlay else {
                return []
            }
            return applyDecision(decisionProvider(), trigger: pendingNewCycleTrigger)

        case .awaitingSelection(let presentedAt, _):
            if let interruptReason = interruptReason(for: signals) {
                state = .standbyDismissed(dismissedAt: signals.now, reason: interruptReason)
                sawIdleAfterTimeoutDismiss = false
                return [.dismissOverlay(reason: interruptReason.rawValue)]
            }
            let idleBase = max(presentedAt, lastInteractionAt)
            if (signals.now - idleBase) >= config.inactivityTimeoutSeconds {
                state = .standbyDismissed(dismissedAt: signals.now, reason: .inactivityTimeout)
                sawIdleAfterTimeoutDismiss = signals.idleSeconds >= config.resumeIdleThresholdSeconds
                return [.dismissOverlay(reason: StandbyDismissReason.inactivityTimeout.rawValue)]
            }
            return []

        case .standbyDismissed(_, let reason):
            guard signals.workElapsed <= 0.001 else {
                return []
            }
            if !signals.isEligibleToPresentOverlay {
                if reason == .inactivityTimeout && signals.idleSeconds >= config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = true
                }
                return []
            }
            switch reason {
            case .meetingPaused, .awayPaused, .dndPaused, .screenAsleepOrLocked:
                return applyDecision(decisionProvider(), trigger: "resumed_from_\(reason.rawValue)")
            case .inactivityTimeout:
                if signals.idleSeconds >= config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = true
                    return []
                }
                if sawIdleAfterTimeoutDismiss && signals.idleSeconds < config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = false
                    return applyDecision(decisionProvider(), trigger: "resumed_after_timeout")
                }
                return []
            }
        }
    }

    /// Manually opens the Morning Priority & Order Planner anytime (from PetHUD double-click/menu, MenuBar, QuickSwitcher, or hotkey).
    @discardableResult
    public func requestMorningPlannerManually(
        signals: CycleIntentionTickSignals,
        candidates: [IntentionCandidate],
        rhythmTip: String?,
        fallbackTaskTag: String = "常规专注"
    ) -> [CycleIntentionAction] {
        guard !signals.isBreakOverlayPresented && !signals.isScreenAsleepOrLocked else {
            return []
        }
        if case .locked(let existing) = state {
            suspendedLockedIntention = existing
        }
        currentOverlayMode = .morningPlanner(rhythmTip: rhythmTip)
        return presentSelectionOverlay(
            now: signals.now,
            hour: signals.currentHour,
            trigger: "manual_morning_planner",
            fallbackTaskTag: fallbackTaskTag,
            candidates: candidates
        )
    }

    /// Smoothly dismisses an open task board overlay via toggle (e.g. second PetHUD double-click).
    /// Restores the previously locked focus intact when opened mid-cycle; falls back to skip semantics on an unlocked fresh cycle.
    @discardableResult
    public func dismissOverlayByToggle(
        at now: TimeInterval,
        hour: Int,
        fallbackTaskTag: String = "常规专注",
        feedbackStore: IntentionFeedbackStore? = nil
    ) -> [CycleIntentionAction] {
        guard case .awaitingSelection = state else {
            return []
        }
        if let restored = suspendedLockedIntention {
            suspendedLockedIntention = nil
            currentOverlayMode = nil
            state = .locked(restored)
            return [.dismissOverlay(reason: "manual_toggle_close")]
        }
        currentOverlayMode = nil
        return skipSelection(
            reason: "manual_toggle_close",
            at: now,
            hour: hour,
            fallbackTaskTag: fallbackTaskTag,
            feedbackStore: feedbackStore
        )
    }

    /// Resets the 90s inactivity timeout when user interacts with the overlay (clicks card, presses keys, types).
    public func recordUserInteraction(at now: TimeInterval) {
        if case .awaitingSelection = state {
            lastInteractionAt = max(lastInteractionAt, now)
        }
    }

    /// Enforces the 1–2 selection cap when toggling candidate cards.
    public func toggleSelection(
        candidateID: String,
        currentSelectedIDs: [String]
    ) -> (selectedIDs: [String], rejectedBecauseFull: Bool) {
        var next = currentSelectedIDs
        if let idx = next.firstIndex(of: candidateID) {
            next.remove(at: idx)
            return (next, false)
        }
        if next.count >= config.maxSelections {
            return (next, true)
        }
        next.append(candidateID)
        return (next, false)
    }

    /// Evaluates live tick signals to present, timeout-dismiss, interrupt-dismiss, or reopen from standby.
    @discardableResult
    public func evaluateTick(
        signals: CycleIntentionTickSignals,
        fallbackTaskTag: String = "常规专注",
        candidatesProvider: () -> [IntentionCandidate]
    ) -> [CycleIntentionAction] {
        guard config.enabled else {
            state = .disabled
            return []
        }

        switch state {
        case .disabled:
            state = .idle
            return []

        case .locked:
            return []

        case .idle:
            // Only pop on a genuinely fresh cycle (workElapsed == 0) when user is seated and free.
            guard signals.workElapsed <= 0.001, signals.isEligibleToPresentOverlay else {
                return []
            }
            return presentSelectionOverlay(
                now: signals.now,
                hour: signals.currentHour,
                trigger: pendingNewCycleTrigger,
                fallbackTaskTag: fallbackTaskTag,
                candidates: candidatesProvider()
            )

        case .awaitingSelection(let presentedAt, _):
            // Immediately dismiss to non-deadlocking standby if meeting / away / DND / sleep occurs
            if let interruptReason = interruptReason(for: signals) {
                state = .standbyDismissed(dismissedAt: signals.now, reason: interruptReason)
                sawIdleAfterTimeoutDismiss = false
                return [.dismissOverlay(reason: interruptReason.rawValue)]
            }
            // Auto-dismiss after 90s of no interaction so user is never deadlocked if they walked away
            let idleBase = max(presentedAt, lastInteractionAt)
            if (signals.now - idleBase) >= config.inactivityTimeoutSeconds {
                state = .standbyDismissed(dismissedAt: signals.now, reason: .inactivityTimeout)
                sawIdleAfterTimeoutDismiss = signals.idleSeconds >= config.resumeIdleThresholdSeconds
                return [.dismissOverlay(reason: StandbyDismissReason.inactivityTimeout.rawValue)]
            }
            return []

        case .standbyDismissed(_, let reason):
            guard signals.workElapsed <= 0.001 else {
                return []
            }
            if !signals.isEligibleToPresentOverlay {
                if reason == .inactivityTimeout && signals.idleSeconds >= config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = true
                }
                return []
            }
            switch reason {
            case .meetingPaused, .awayPaused, .dndPaused, .screenAsleepOrLocked:
                // User returned to desk / meeting ended -> present cleanly now that they are ready to start
                return presentSelectionOverlay(
                    now: signals.now,
                    hour: signals.currentHour,
                    trigger: "resumed_from_\(reason.rawValue)",
                    fallbackTaskTag: fallbackTaskTag,
                    candidates: candidatesProvider()
                )
            case .inactivityTimeout:
                // Avoid re-popping 1 second after timeout while user is still ignoring it;
                // once they pause/walk away (>= resumeIdleThreshold) and move mouse/keyboard again, reopen automatically.
                if signals.idleSeconds >= config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = true
                    return []
                }
                if sawIdleAfterTimeoutDismiss && signals.idleSeconds < config.resumeIdleThresholdSeconds {
                    sawIdleAfterTimeoutDismiss = false
                    return presentSelectionOverlay(
                        now: signals.now,
                        hour: signals.currentHour,
                        trigger: "resumed_after_timeout",
                        fallbackTaskTag: fallbackTaskTag,
                        candidates: candidatesProvider()
                    )
                }
                return []
            }
        }
    }

    /// Explicit reopen requested by user tapping the PetHUD or menu item.
    @discardableResult
    public func requestReopen(
        signals: CycleIntentionTickSignals,
        fallbackTaskTag: String = "常规专注",
        candidatesProvider: () -> [IntentionCandidate]
    ) -> [CycleIntentionAction] {
        guard config.enabled else { return [] }
        guard !signals.isMeetingActive && !signals.isBreakOverlayPresented && !signals.isScreenAsleepOrLocked else {
            return []
        }
        if case .awaitingSelection = state {
            recordUserInteraction(at: signals.now)
            return []
        }
        return presentSelectionOverlay(
            now: signals.now,
            hour: signals.currentHour,
            trigger: "manual_reopen",
            fallbackTaskTag: fallbackTaskTag,
            candidates: candidatesProvider()
        )
    }

    /// Confirms 1–2 selected focus candidates, records feedback, and unlocks the Pomodoro timer.
    @discardableResult
    public func confirmSelection(
        candidateIDs: [String],
        at now: TimeInterval,
        hour: Int,
        fallbackTaskTag: String = "常规专注",
        feedbackStore: IntentionFeedbackStore? = nil
    ) -> [CycleIntentionAction] {
        guard case .awaitingSelection(let presentedAt, let candidates) = state else {
            return []
        }
        var uniqueIDs: [String] = []
        for id in candidateIDs where !uniqueIDs.contains(id) {
            uniqueIDs.append(id)
            if uniqueIDs.count >= config.maxSelections { break }
        }
        let picked = uniqueIDs.compactMap { id -> IntentionCandidate? in
            if let exact = candidates.first(where: { $0.id == id }) {
                return exact
            }
            let norm = TaskTriageState.normalizeKey(id)
            return candidates.first(where: {
                TaskTriageState.normalizeKey($0.taskID ?? $0.id) == norm
            })
        }
        guard !picked.isEmpty else {
            return []
        }

        let ranks = picked.compactMap { cand in
            candidates.firstIndex(where: { $0.id == cand.id }).map { String($0 + 1) }
        }
        let latency = max(0, now - presentedAt)
        let locked = LockedCycleIntention(
            decisionKind: .selected,
            selectedCandidates: picked,
            customGoalText: nil,
            lockedAt: now
        )
        state = .locked(locked)
        lastLockedIntention = locked
        suspendedLockedIntention = nil
        currentOverlayMode = nil
        feedbackStore?.recordSelection(selected: picked, shown: candidates, hour: hour, now: Date(timeIntervalSince1970: now))

        let taskTag = locked.primaryTaskTag ?? PhaseStats.sanitizeTaskTag(fallbackTaskTag)
        return [
            .dismissOverlay(reason: "selected"),
            .startPomodoroWithIntention(locked),
            .logEvent(
                event: "cycle_intention_selected",
                taskTag: taskTag,
                payload: [
                    "selected_count": String(picked.count),
                    "selected_ids": picked.map(\.id).joined(separator: ","),
                    "selected_labels": picked.map(\.shortLabel).joined(separator: ","),
                    "selected_ranks": ranks.joined(separator: ","),
                    "shown_ids": candidates.map(\.id).joined(separator: ","),
                    "latency_s": FeatureTelemetry.formatSeconds(latency),
                    "hour": String(((hour % 24) + 24) % 24),
                ]
            ),
        ]
    }

    /// Directly switches the active focus task to `candidate` (e.g. from row-level "切换/开始" or footer primary button).
    /// Always clears any `suspendedLockedIntention` so closing the board can never restore the old task over the new selection,
    /// and never silently no-ops if `activeCandidates` had a different ID representation after an inline refresh.
    @discardableResult
    public func switchFocus(
        to candidate: IntentionCandidate,
        at now: TimeInterval,
        hour: Int,
        fallbackTaskTag: String = "常规专注",
        feedbackStore: IntentionFeedbackStore? = nil
    ) -> [CycleIntentionAction] {
        let shown: [IntentionCandidate]
        let latency: TimeInterval
        if case let .awaitingSelection(presentedAt, candidates) = state {
            shown = candidates
            latency = max(0, now - presentedAt)
        } else {
            shown = [candidate]
            latency = 0
        }
        let wasMidCycleSwitch = (suspendedLockedIntention?.hasConcreteFocus ?? false)
            || (lockedIntention?.hasConcreteFocus ?? false)
        let locked = LockedCycleIntention(
            decisionKind: .selected,
            selectedCandidates: [candidate],
            customGoalText: nil,
            lockedAt: now
        )
        state = .locked(locked)
        lastLockedIntention = locked
        suspendedLockedIntention = nil
        currentOverlayMode = nil
        feedbackStore?.recordSelection(selected: [candidate], shown: shown, hour: hour, now: Date(timeIntervalSince1970: now))

        let taskTag = locked.primaryTaskTag ?? PhaseStats.sanitizeTaskTag(fallbackTaskTag)
        let rankStr = shown.firstIndex(where: { $0.id == candidate.id }).map { String($0 + 1) } ?? "1"
        return [
            .dismissOverlay(reason: wasMidCycleSwitch ? "switched" : "selected"),
            .startPomodoroWithIntention(locked),
            .logEvent(
                event: wasMidCycleSwitch ? "cycle_intention_switched" : "cycle_intention_selected",
                taskTag: taskTag,
                payload: [
                    "selected_count": "1",
                    "selected_ids": candidate.id,
                    "selected_labels": candidate.shortLabel,
                    "selected_ranks": rankStr,
                    "shown_ids": shown.map(\.id).joined(separator: ","),
                    "latency_s": FeatureTelemetry.formatSeconds(latency),
                    "hour": String(((hour % 24) + 24) % 24),
                ]
            ),
        ]
    }

    /// Submits "都不准 / 做别的" negative feedback (with optional 1-line actual goal) and unlocks the Pomodoro timer.
    @discardableResult
    public func submitRejection(
        customGoal: String?,
        at now: TimeInterval,
        hour: Int,
        fallbackTaskTag: String = "常规专注",
        feedbackStore: IntentionFeedbackStore? = nil
    ) -> [CycleIntentionAction] {
        guard case .awaitingSelection(let presentedAt, let candidates) = state else {
            return []
        }
        let cleanedGoal = customGoal.flatMap {
            let s = MemoryHubContextLoader.sanitizeShortText($0, maxLength: 36)
            return s.isEmpty ? nil : s
        }
        let latency = max(0, now - presentedAt)
        let locked = LockedCycleIntention(
            decisionKind: .rejected,
            selectedCandidates: [],
            customGoalText: cleanedGoal,
            lockedAt: now
        )
        state = .locked(locked)
        suspendedLockedIntention = nil
        feedbackStore?.recordRejection(shown: candidates, customGoal: cleanedGoal, hour: hour, now: Date(timeIntervalSince1970: now))

        let customLabel = locked.primaryTaskTag ?? ""
        let taskTag = locked.primaryTaskTag ?? PhaseStats.sanitizeTaskTag(fallbackTaskTag)
        return [
            .dismissOverlay(reason: "rejected"),
            .startPomodoroWithIntention(locked),
            .logEvent(
                event: "cycle_intention_rejected",
                taskTag: taskTag,
                payload: [
                    "has_custom_goal": cleanedGoal != nil ? "true" : "false",
                    "custom_label": customLabel,
                    "shown_ids": candidates.map(\.id).joined(separator: ","),
                    "shown_labels": candidates.map(\.shortLabel).joined(separator: ","),
                    "latency_s": FeatureTelemetry.formatSeconds(latency),
                    "hour": String(((hour % 24) + 24) % 24),
                ]
            ),
        ]
    }

    /// Skips opening selection (Esc or Skip button) and starts the Pomodoro timer immediately.
    @discardableResult
    public func skipSelection(
        reason: String = "user_skip",
        at now: TimeInterval,
        hour: Int,
        fallbackTaskTag: String = "常规专注",
        feedbackStore: IntentionFeedbackStore? = nil
    ) -> [CycleIntentionAction] {
        guard case .awaitingSelection(let presentedAt, let candidates) = state else {
            return []
        }
        let latency = max(0, now - presentedAt)
        let locked = LockedCycleIntention(
            decisionKind: .skipped,
            selectedCandidates: [],
            customGoalText: nil,
            lockedAt: now
        )
        state = .locked(locked)
        suspendedLockedIntention = nil
        feedbackStore?.recordSkip(shown: candidates, now: Date(timeIntervalSince1970: now))

        return [
            .dismissOverlay(reason: "skipped"),
            .startPomodoroWithIntention(locked),
            .logEvent(
                event: "cycle_intention_skipped",
                taskTag: PhaseStats.sanitizeTaskTag(fallbackTaskTag),
                payload: [
                    "reason": FeatureTelemetry.sanitizeField(reason, fallback: "user_skip", maxLength: 32),
                    "shown_ids": candidates.map(\.id).joined(separator: ","),
                    "latency_s": FeatureTelemetry.formatSeconds(latency),
                    "hour": String(((hour % 24) + 24) % 24),
                ]
            ),
        ]
    }

    /// Summarizes plan-vs-actual alignment when a cycle finishes (break started or natural reset).
    public func completeCycle(
        actualElapsedSeconds: Int,
        actualTag: String,
        actualCanonicalTaskID: String? = nil,
        driftCount: Int = 0,
        driftSeconds: Int = 0
    ) -> CycleIntentionOutcomeSummary? {
        guard case .locked(let locked) = state else {
            return nil
        }

        let cleanActualTag = PhaseStats.sanitizeTaskTag(actualTag)
        let alignment = evaluateAlignment(
            locked: locked,
            actualTag: cleanActualTag,
            actualCanonicalTaskID: actualCanonicalTaskID,
            workElapsedSeconds: actualElapsedSeconds,
            driftSeconds: driftSeconds
        )
        return CycleIntentionOutcomeSummary(
            decisionKind: locked.decisionKind,
            alignment: alignment,
            workElapsedSeconds: actualElapsedSeconds,
            lockedLabels: locked.lockedLabels,
            actualTag: cleanActualTag,
            driftCount: driftCount,
            driftSeconds: driftSeconds
        )
    }

    // MARK: - Private helpers

    private func presentSelectionOverlay(
        now: TimeInterval,
        hour: Int,
        trigger: String,
        fallbackTaskTag: String,
        candidates: [IntentionCandidate]
    ) -> [CycleIntentionAction] {
        state = .awaitingSelection(presentedAt: now, candidates: candidates)
        lastInteractionAt = now
        return [
            .presentOverlay(candidates: candidates, trigger: trigger),
            .logEvent(
                event: "cycle_intention_shown",
                taskTag: PhaseStats.sanitizeTaskTag(fallbackTaskTag),
                payload: [
                    "candidate_count": String(candidates.count),
                    "candidate_ids": candidates.map(\.id).joined(separator: ","),
                    "candidate_labels": candidates.map(\.shortLabel).joined(separator: ","),
                    "trigger": FeatureTelemetry.sanitizeField(trigger, fallback: "fresh_cycle", maxLength: 32),
                    "hour": String(((hour % 24) + 24) % 24),
                ]
            ),
        ]
    }

    private func interruptReason(for signals: CycleIntentionTickSignals) -> StandbyDismissReason? {
        if signals.isScreenAsleepOrLocked { return .screenAsleepOrLocked }
        if signals.isManualDND || signals.pomodoroPhase == .pausedDND { return .dndPaused }
        if signals.isMeetingActive || signals.pomodoroPhase == .pausedMeeting { return .meetingPaused }
        if !signals.isUserPresent || signals.pomodoroPhase == .pausedAway { return .awayPaused }
        return nil
    }

    private func evaluateAlignment(
        locked: LockedCycleIntention,
        actualTag: String,
        actualCanonicalTaskID: String?,
        workElapsedSeconds: Int,
        driftSeconds: Int
    ) -> CycleIntentionAlignment {
        guard locked.hasConcreteFocus else {
            return .unplanned
        }

        let normActual = MemoryHubTaskMatcher.normalize(actualTag)
        var tagMatches = false

        if let actualCID = actualCanonicalTaskID?.trimmingCharacters(in: .whitespacesAndNewlines), !actualCID.isEmpty {
            if locked.selectedCandidates.contains(where: { $0.taskID?.caseInsensitiveCompare(actualCID) == .orderedSame }) {
                tagMatches = true
            }
        }
        if !tagMatches && normActual.count >= 2 {
            for label in locked.lockedLabels {
                let normLabel = MemoryHubTaskMatcher.normalize(label)
                if normLabel.count >= 2 && (normActual == normLabel || normActual.contains(normLabel) || normLabel.contains(normActual)) {
                    tagMatches = true
                    break
                }
            }
        }

        let driftRatio = workElapsedSeconds > 0 ? Double(driftSeconds) / Double(workElapsedSeconds) : 0.0
        if tagMatches && driftRatio < 0.25 {
            return .aligned
        }
        if tagMatches || driftRatio < 0.35 {
            return .partial
        }
        return .deviated
    }
}
