import AppKit
import Foundation
import FreeWindowNextCore

/// Modular runtime coordinator bridging `CycleIntentionRecommender`, `CycleIntentionStateMachine`,
/// `CycleIntentionDriftMonitor`, `CycleIntentionOverlayController`, and `IntentionFeedbackStore`.
/// Keeps `AppDelegate` integration minimal and cleanly isolated.
final class CycleIntentionCoordinator {
    private let memoryHubLoader: MemoryHubContextLoader
    private let rhythmMemoryStore: RhythmMemoryStore
    private let feedbackStore: IntentionFeedbackStore
    private let logger: EventLogger
    private let stateMachine: CycleIntentionStateMachine
    private let driftMonitor: CycleIntentionDriftMonitor
    private let overlayController: CycleIntentionOverlayController

    var fallbackTaskTagProvider: () -> String = { "常规专注" }
    var activeWorkspaceProvider: () -> String? = { nil }
    var recentWorkspacesProvider: () -> [String] = { [] }
    var onIntentionLocked: ((LockedCycleIntention) -> Void)?
    var onDriftStateChanged: ((CycleIntentionDriftState) -> Void)?
    var onGateVisibilityChanged: (() -> Void)?

    init(
        enabled: Bool,
        memoryHubLoader: MemoryHubContextLoader,
        rhythmMemoryStore: RhythmMemoryStore,
        logger: EventLogger,
        feedbackStore: IntentionFeedbackStore = IntentionFeedbackStore()
    ) {
        self.memoryHubLoader = memoryHubLoader
        self.rhythmMemoryStore = rhythmMemoryStore
        self.logger = logger
        self.feedbackStore = feedbackStore
        self.stateMachine = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: enabled))
        self.driftMonitor = CycleIntentionDriftMonitor()
        self.overlayController = CycleIntentionOverlayController()

        wireOverlayCallbacks()
    }

    var isEnabled: Bool { stateMachine.config.enabled }
    var isOverlayPresented: Bool { overlayController.isVisible || stateMachine.isOverlayPresented }
    var isAwaitingOrStandby: Bool { stateMachine.isAwaitingOrStandby }
    var lockedIntention: LockedCycleIntention? { stateMachine.lockedIntention }
    var hasActiveUserLockedFocus: Bool { stateMachine.lockedIntention?.hasConcreteFocus ?? false }
    var currentDriftState: (isDrifting: Bool, subtitle: String?) {
        let sub = (driftMonitor.isDrifting ? lockedIntention?.lockedLabels.first.map { "略偏离 · 回「\($0)」" } ?? "略偏离本轮焦点" : nil)
        return (driftMonitor.isDrifting, sub)
    }

    func shouldPausePomodoroTick(workElapsed: TimeInterval, pomodoroPhase: AutoPomodoroPhase) -> Bool {
        stateMachine.shouldPausePomodoroTick(workElapsed: workElapsed, pomodoroPhase: pomodoroPhase)
    }

    func shouldHoldWorkClockAtCycleStart(workElapsed: TimeInterval, pomodoroPhase: AutoPomodoroPhase) -> Bool {
        stateMachine.shouldHoldWorkClockAtCycleStart(workElapsed: workElapsed, pomodoroPhase: pomodoroPhase)
    }

    func setEnabled(_ enabled: Bool) {
        let actions = stateMachine.setEnabled(enabled)
        if !enabled {
            driftMonitor.setLockedIntention(nil)
        }
        apply(actions)
        onGateVisibilityChanged?()
    }

    func beginNewCycle(trigger: String) {
        driftMonitor.setLockedIntention(nil)
        stateMachine.beginNewCycle(trigger: trigger)
        onDriftStateChanged?(
            CycleIntentionDriftState(
                isDrifting: false,
                continuousDriftSeconds: 0,
                driftSubtitle: nil,
                emittedEvent: nil,
                verdict: .neutral
            )
        )
    }

    func evaluateTick(
        nowDate: Date,
        pomodoroPhase: AutoPomodoroPhase,
        workElapsed: TimeInterval,
        isMeetingActive: Bool,
        isManualDND: Bool,
        isScreenAsleepOrLocked: Bool,
        isUserPresent: Bool,
        idleSeconds: TimeInterval,
        isBreakOverlayPresented: Bool
    ) {
        let hour = Calendar.current.component(.hour, from: nowDate)
        let signals = CycleIntentionTickSignals(
            now: nowDate.timeIntervalSince1970,
            pomodoroPhase: pomodoroPhase,
            workElapsed: workElapsed,
            isMeetingActive: isMeetingActive,
            isManualDND: isManualDND,
            isScreenAsleepOrLocked: isScreenAsleepOrLocked,
            isUserPresent: isUserPresent,
            idleSeconds: idleSeconds,
            isBreakOverlayPresented: isBreakOverlayPresented,
            currentHour: hour
        )
        let actions = stateMachine.evaluateTick(
            signals: signals,
            fallbackTaskTag: fallbackTaskTagProvider(),
            candidatesProvider: { [weak self] in
                self?.buildCandidates(nowDate: nowDate) ?? []
            }
        )
        if !actions.isEmpty {
            apply(actions)
            onGateVisibilityChanged?()
        }
    }

    func requestManualOpen(
        nowDate: Date,
        pomodoroPhase: AutoPomodoroPhase,
        workElapsed: TimeInterval,
        isMeetingActive: Bool,
        isManualDND: Bool,
        isScreenAsleepOrLocked: Bool,
        isUserPresent: Bool,
        idleSeconds: TimeInterval,
        isBreakOverlayPresented: Bool
    ) {
        let hour = Calendar.current.component(.hour, from: nowDate)
        let signals = CycleIntentionTickSignals(
            now: nowDate.timeIntervalSince1970,
            pomodoroPhase: pomodoroPhase,
            workElapsed: workElapsed,
            isMeetingActive: isMeetingActive,
            isManualDND: isManualDND,
            isScreenAsleepOrLocked: isScreenAsleepOrLocked,
            isUserPresent: isUserPresent,
            idleSeconds: idleSeconds,
            isBreakOverlayPresented: isBreakOverlayPresented,
            currentHour: hour
        )
        let actions = stateMachine.requestReopen(
            signals: signals,
            fallbackTaskTag: fallbackTaskTagProvider(),
            candidatesProvider: { [weak self] in
                self?.buildCandidates(nowDate: nowDate) ?? []
            }
        )
        if !actions.isEmpty {
            apply(actions)
            onGateVisibilityChanged?()
        }
    }

    func observeForegroundForDrift(
        nowWall: TimeInterval,
        appName: String,
        bundleID: String,
        sanitizedTitle: String?,
        workspaceName: String?,
        isActiveWork: Bool,
        isMeetingActive: Bool,
        isCommsMode: Bool = false,
        idleSeconds: TimeInterval
    ) {
        let sample = DriftObservationSample(
            now: nowWall,
            appName: appName,
            bundleID: bundleID,
            sanitizedWindowTitle: sanitizedTitle,
            workspaceName: workspaceName,
            isActiveWork: isActiveWork,
            isMeetingActive: isMeetingActive,
            isCommsMode: isCommsMode,
            idleSeconds: idleSeconds
        )
        let state = driftMonitor.observe(sample)
        if let driftEvent = state.emittedEvent {
            logger.log(
                event: "cycle_intention_drift",
                taskTag: lockedIntention?.primaryTaskTag ?? fallbackTaskTagProvider(),
                payload: driftEvent.logPayload(),
                now: Date(timeIntervalSince1970: nowWall)
            )
        }
        onDriftStateChanged?(state)
    }

    func finalizeCycleOutcome(
        actualElapsedSeconds: Int,
        actualTag: String,
        actualCanonicalTaskID: String? = nil,
        now: Date = Date()
    ) {
        guard let summary = stateMachine.completeCycle(
            actualElapsedSeconds: actualElapsedSeconds,
            actualTag: actualTag,
            actualCanonicalTaskID: actualCanonicalTaskID,
            driftCount: driftMonitor.totalDriftEventsInCycle,
            driftSeconds: Int(round(driftMonitor.totalDriftSecondsInCycle))
        ) else {
            return
        }
        logger.log(
            event: "cycle_intention_outcome",
            taskTag: lockedIntention?.primaryTaskTag ?? actualTag,
            payload: summary.logPayload(),
            now: now
        )
    }

    func dismissOverlayImmediately() {
        overlayController.dismiss()
    }

    // MARK: - Private wiring

    private func wireOverlayCallbacks() {
        overlayController.onUserInteraction = { [weak self] in
            self?.stateMachine.recordUserInteraction(at: Date().timeIntervalSince1970)
        }
        overlayController.onSelectionConfirmed = { [weak self] selectedIDs in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let actions = self.stateMachine.confirmSelection(
                candidateIDs: selectedIDs,
                at: nowDate.timeIntervalSince1970,
                hour: hour,
                fallbackTaskTag: self.fallbackTaskTagProvider(),
                feedbackStore: self.feedbackStore
            )
            self.apply(actions)
            self.onGateVisibilityChanged?()
        }
        overlayController.onRejectionSubmitted = { [weak self] customGoal in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let actions = self.stateMachine.submitRejection(
                customGoal: customGoal,
                at: nowDate.timeIntervalSince1970,
                hour: hour,
                fallbackTaskTag: self.fallbackTaskTagProvider(),
                feedbackStore: self.feedbackStore
            )
            self.apply(actions)
            self.onGateVisibilityChanged?()
        }
        overlayController.onSkipped = { [weak self] in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let actions = self.stateMachine.skipSelection(
                reason: "user_skip",
                at: nowDate.timeIntervalSince1970,
                hour: hour,
                fallbackTaskTag: self.fallbackTaskTagProvider(),
                feedbackStore: self.feedbackStore
            )
            self.apply(actions)
            self.onGateVisibilityChanged?()
        }
    }

    private func buildCandidates(nowDate: Date) -> [IntentionCandidate] {
        let tasks = memoryHubLoader.loadActiveTasks(limit: 30, referenceDate: nowDate)
        let recentHistory = RecentFocusLogReader.load(
            logsDirectory: logger.logsDirectory,
            referenceDate: nowDate,
            lookbackDays: 5
        )
        let rhythm = rhythmMemoryStore.loadMemory()
        let feedback = feedbackStore.load()
        let hour = Calendar.current.component(.hour, from: nowDate)

        let ctx = CycleIntentionRecommendationContext(
            memoryHubTasks: tasks,
            recentHistory: recentHistory,
            rhythmMemory: rhythm,
            feedbackProfile: feedback,
            currentHour: hour,
            activeWorkspaceName: activeWorkspaceProvider(),
            recentWorkspaceNames: recentWorkspacesProvider(),
            currentTaskTag: fallbackTaskTagProvider(),
            referenceDate: nowDate
        )
        return CycleIntentionRecommender.recommend(context: ctx)
    }

    private func apply(_ actions: [CycleIntentionAction]) {
        let now = Date()
        for action in actions {
            switch action {
            case .presentOverlay(let candidates, _):
                feedbackStore.recordShown(candidates: candidates, now: now)
                overlayController.present(candidates: candidates)
            case .dismissOverlay:
                overlayController.dismiss()
            case .startPomodoroWithIntention(let locked):
                driftMonitor.setLockedIntention(locked)
                onIntentionLocked?(locked)
            case .logEvent(let event, let taskTag, let payload):
                logger.log(event: event, taskTag: taskTag, payload: payload, now: now)
            }
        }
    }
}
