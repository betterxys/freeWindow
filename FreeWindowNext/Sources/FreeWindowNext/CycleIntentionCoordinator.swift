import AppKit
import Foundation
import FreeWindowNextCore

/// Runtime coordinator bridging `ProactiveCyclePlanner`, `TaskTriageStore`, `TaskRulesStore`,
/// `CycleIntentionStateMachine`, `CycleIntentionDriftMonitor`, `CycleIntentionOverlayController`,
/// and `IntentionFeedbackStore`.
/// Strictly read-only on MemoryHub; all local triage state and rules persist under `~/.freewindow/` (`0600`).
final class CycleIntentionCoordinator {
    let taskTriageStore: TaskTriageStore
    let taskRulesStore: TaskRulesStore
    private let memoryHubLoader: MemoryHubContextLoader
    private let rhythmMemoryStore: RhythmMemoryStore
    private let feedbackStore: IntentionFeedbackStore
    private let logger: EventLogger
    private let stateMachine: CycleIntentionStateMachine
    private let driftMonitor: CycleIntentionDriftMonitor
    private let overlayController: CycleIntentionOverlayController

    private struct ActiveFocusUndoSnapshot {
        let undoID: String
        let previousTaskTag: String
        let previousCanonicalTitle: String?
        let previousLocked: LockedCycleIntention?
        let previousLastLocked: LockedCycleIntention?
    }

    private var lastPresentedHighPriorityIDs: [String] = []
    private var lastPresentedWorkspaceSignal: WorkspaceRuleSignal = WorkspaceRuleSignal()
    private var activeFocusUndoSnapshot: ActiveFocusUndoSnapshot?

    var fallbackTaskTagProvider: () -> String = { "常规专注" }
    var activeWorkspaceProvider: () -> String? = { nil }
    var activeWorkspaceSignalProvider: () -> WorkspaceRuleSignal = { WorkspaceRuleSignal() }
    var recentWorkspacesProvider: () -> [String] = { [] }
    var onIntentionLocked: ((LockedCycleIntention) -> Void)?
    var onActiveFocusChanged: ((String, String?) -> Void)?
    var onDriftStateChanged: ((CycleIntentionDriftState) -> Void)?
    var onGateVisibilityChanged: (() -> Void)?
    var onToast: ((String) -> Void)?

    init(
        enabled: Bool,
        memoryHubLoader: MemoryHubContextLoader,
        rhythmMemoryStore: RhythmMemoryStore,
        logger: EventLogger,
        feedbackStore: IntentionFeedbackStore = IntentionFeedbackStore(),
        taskTriageStore: TaskTriageStore = TaskTriageStore(),
        taskRulesStore: TaskRulesStore = TaskRulesStore()
    ) {
        self.memoryHubLoader = memoryHubLoader
        self.rhythmMemoryStore = rhythmMemoryStore
        self.logger = logger
        self.feedbackStore = feedbackStore
        self.taskTriageStore = taskTriageStore
        self.taskRulesStore = taskRulesStore
        self.stateMachine = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: enabled))
        self.driftMonitor = CycleIntentionDriftMonitor()
        self.overlayController = CycleIntentionOverlayController()

        wireOverlayCallbacks()
    }

    var isEnabled: Bool { stateMachine.config.enabled }
    var isOverlayPresented: Bool { overlayController.isVisible || stateMachine.isOverlayPresented }
    var lastExternalDismissUptime: TimeInterval? { overlayController.lastExternalDismissAt }
    var isAwaitingOrStandby: Bool { stateMachine.isAwaitingOrStandby }
    var lockedIntention: LockedCycleIntention? { stateMachine.lockedIntention }
    var hasActiveUserLockedFocus: Bool { stateMachine.lockedIntention?.hasConcreteFocus ?? false }
    var currentDriftState: (isDrifting: Bool, subtitle: String?) {
        let sub = (driftMonitor.isDrifting ? lockedIntention?.lockedLabels.first.map { "略偏离 · 回「\($0)」" } ?? "略偏离本轮焦点" : nil)
        return (driftMonitor.isDrifting, sub)
    }

    /// Returns active MemoryHub + local custom tasks after local triage and 5-workday / 7-day TTL decay.
    func loadActiveTasksAfterTriageAndTTL(
        activeSignal: WorkspaceRuleSignal? = nil,
        now: Date = Date()
    ) -> [MemoryHubTaskCandidate] {
        let signal = activeSignal ?? currentWorkspaceSignal()
        let rawTasks = memoryHubLoader.loadActiveTasks(referenceDate: now)
        let rules = taskRulesStore.loadRules()
        let ruleMatch = DeterministicTaskRuleMatcher.match(rules: rules, signal: signal)
        let matchedRuleTaskIDs: Set<String> = ruleMatch?.rule.targetTaskID.map { [$0] } ?? []

        var activeWorkspaces = signal.workspaceNames
        if let ws = activeWorkspaceProvider(), !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(ws) == .orderedSame }) {
            activeWorkspaces.append(ws)
        }
        for recent in recentWorkspacesProvider() {
            if !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(recent) == .orderedSame }) {
                activeWorkspaces.append(recent)
            }
        }

        let triageState = taskTriageStore.loadState()
        let merged = TaskTriageStore.mergeActiveCandidates(
            memoryHubTasks: rawTasks,
            triageState: triageState,
            activeWorkspaceNames: activeWorkspaces,
            matchedRuleTaskIDs: matchedRuleTaskIDs,
            applyTTLDecay: true,
            referenceDate: now
        )
        if !merged.autoArchivedCandidates.isEmpty {
            taskTriageStore.persistTTLAutoArchived(merged.autoArchivedCandidates, now: now)
        }
        return merged.activeCandidates
    }

    /// Builds searchable task list for QuickSwitcher (active + snoozed + manual/TTL-archived + completed).
    func searchableTasksForQuickSwitcher(now: Date = Date()) -> [SearchableTaskItem] {
        let signal = currentWorkspaceSignal()
        let rawTasks = memoryHubLoader.loadActiveTasks(referenceDate: now)
        let rules = taskRulesStore.loadRules()
        let ruleMatch = DeterministicTaskRuleMatcher.match(rules: rules, signal: signal)
        let matchedRuleTaskIDs: Set<String> = ruleMatch?.rule.targetTaskID.map { [$0] } ?? []
        let triageState = taskTriageStore.loadState()
        return TaskTriageStore.buildSearchableTasks(
            memoryHubTasks: rawTasks,
            triageState: triageState,
            activeWorkspaceNames: signal.workspaceNames,
            matchedRuleTaskIDs: matchedRuleTaskIDs,
            referenceDate: now
        )
    }

    /// Recalls or activates a task selected from QuickSwitcher (un-archiving TTL-decayed tasks automatically),
    /// locks it as active focus, and optionally saves a deterministic workspace mapping rule.
    func activateTaskFromQuickSwitcher(
        _ item: SearchableTaskItem,
        rememberWorkspaceRule: Bool,
        now: Date = Date()
    ) {
        if item.status != .active {
            taskTriageStore.restoreTask(taskID: item.id, title: item.title, now: now)
        }
        taskTriageStore.setActiveTask(taskID: item.id, label: item.title, now: now)

        let candidate = IntentionCandidate(
            id: item.id,
            taskID: item.id,
            title: item.title,
            shortLabel: nil,
            reason: item.status == .active ? "QuickSwitcher 切换" : "QuickSwitcher 唤回",
            nextStep: item.nextStep.isEmpty ? nil : item.nextStep,
            project: item.project.isEmpty ? nil : item.project,
            priority: item.priority,
            aliases: [item.title],
            source: item.isCustom ? .custom : .memoryHub,
            score: 100.0
        )

        let actions = stateMachine.autoContinueSilently(
            candidate: candidate,
            at: now.timeIntervalSince1970,
            trigger: "quick_switcher_recall",
            fallbackTaskTag: fallbackTaskTagProvider()
        )
        apply(actions)

        if rememberWorkspaceRule {
            let signal = currentWorkspaceSignal()
            saveWorkspaceRuleIfPossible(
                signal: signal,
                targetTaskID: item.id,
                targetTaskTitle: item.title,
                targetTaskTag: candidate.shortLabel,
                targetProject: item.project,
                source: "quick_switcher",
                now: now
            )
        }

        logger.logFeature(
            .acted(
                feature: .autoTaskTagger,
                action: item.status == .archivedTTL ? "quick_switcher_ttl_recall" : "quick_switcher_task_switch",
                latencySeconds: 0
            ),
            taskTag: candidate.shortLabel,
            now: now
        )
        onToast?(item.status == .active ? "已切换焦点：\(candidate.shortLabel)" : "已唤回并设为焦点：\(candidate.shortLabel)")
        onGateVisibilityChanged?()
    }

    /// Saves a deterministic workspace mapping rule from current workspace context if a reliable signal exists.
    @discardableResult
    func saveWorkspaceRuleIfPossible(
        signal: WorkspaceRuleSignal,
        targetTaskID: String?,
        targetTaskTitle: String,
        targetTaskTag: String? = nil,
        targetProject: String? = nil,
        source: String,
        now: Date = Date()
    ) -> DeterministicTaskRule? {
        guard let suggested = DeterministicTaskRuleMatcher.suggestRule(
            from: signal,
            targetTaskID: targetTaskID,
            targetTaskTitle: targetTaskTitle,
            targetTaskTag: targetTaskTag,
            targetProject: targetProject
        ) else {
            return nil
        }
        guard let saved = taskRulesStore.upsert(suggested, now: now) else { return nil }
        logger.log(
            event: "task_rule_saved",
            taskTag: saved.targetTaskTag,
            payload: [
                "rule_id": saved.id,
                "kind": saved.kind.rawValue,
                "source": source,
                "target_task_id": saved.targetTaskID ?? "",
            ],
            now: now
        )
        logger.logFeature(
            .acted(feature: .autoTaskTagger, action: "deterministic_rule_saved:\(saved.kind.rawValue)", latencySeconds: 0),
            taskTag: saved.targetTaskTag,
            now: now
        )
        return saved
    }

    func suggestedRuleDescriptionForCurrentWorkspace() -> String? {
        let signal = currentWorkspaceSignal()
        return DeterministicTaskRuleMatcher.suggestRule(
            from: signal,
            targetTaskID: nil,
            targetTaskTitle: "当前任务"
        )?.ruleConditionDescription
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
        isBreakOverlayPresented: Bool,
        isCommsMode: Bool = false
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
            isCommsMode: isCommsMode,
            currentHour: hour
        )
        let actions = stateMachine.evaluateProactiveTick(
            signals: signals,
            fallbackTaskTag: fallbackTaskTagProvider(),
            decisionProvider: { [weak self] in
                guard let self else {
                    return .presentMorningPlanner(candidates: [], rhythmTip: nil, highPriorityIDs: [])
                }
                return self.evaluateProactiveDecision(nowDate: nowDate, manualMorningRequest: false)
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
        requestManualMorningPlanner(
            nowDate: nowDate,
            pomodoroPhase: pomodoroPhase,
            workElapsed: workElapsed,
            isMeetingActive: isMeetingActive,
            isManualDND: isManualDND,
            isScreenAsleepOrLocked: isScreenAsleepOrLocked,
            isUserPresent: isUserPresent,
            idleSeconds: idleSeconds,
            isBreakOverlayPresented: isBreakOverlayPresented
        )
    }

    /// Manually opens the Morning Priority & Order Planner anytime (PetHUD menu / MenuBar / QuickSwitcher / hotkey).
    func requestManualMorningPlanner(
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
        let decision = evaluateProactiveDecision(nowDate: nowDate, manualMorningRequest: true)
        if case let .presentMorningPlanner(candidates, rhythmTip, highPriorityIDs) = decision {
            lastPresentedHighPriorityIDs = highPriorityIDs
            let actions = stateMachine.requestMorningPlannerManually(
                signals: signals,
                candidates: candidates,
                rhythmTip: rhythmTip,
                fallbackTaskTag: fallbackTaskTagProvider()
            )
            if !actions.isEmpty {
                apply(actions)
                onGateVisibilityChanged?()
            }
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

    /// Smoothly dismisses the currently open task board overlay via toggle (e.g. PetHUD double-click),
    /// restoring any previously locked focus intact.
    func dismissOverlayByToggle(nowDate: Date = Date()) {
        if stateMachine.isOverlayPresented {
            let hour = Calendar.current.component(.hour, from: nowDate)
            let actions = stateMachine.dismissOverlayByToggle(
                at: nowDate.timeIntervalSince1970,
                hour: hour,
                fallbackTaskTag: fallbackTaskTagProvider(),
                feedbackStore: feedbackStore
            )
            if !actions.isEmpty {
                apply(actions)
                onGateVisibilityChanged?()
                return
            }
        }
        if overlayController.isVisible {
            overlayController.dismiss()
            onGateVisibilityChanged?()
        }
    }

    // MARK: - Private Decision & Candidate Pipeline

    private func currentWorkspaceSignal() -> WorkspaceRuleSignal {
        var signal = activeWorkspaceSignalProvider()
        if signal.workspaceNames.isEmpty, let ws = activeWorkspaceProvider(), !ws.isEmpty {
            signal.workspaceNames.append(ws)
        }
        return signal
    }

    private func buildEvaluationInput(
        nowDate: Date,
        manualMorningRequest: Bool
    ) -> ProactiveCycleEvaluationInput {
        let signal = currentWorkspaceSignal()
        lastPresentedWorkspaceSignal = signal

        let rawTasks = memoryHubLoader.loadActiveTasks(referenceDate: nowDate)
        let rules = taskRulesStore.loadRules()
        let triageState = taskTriageStore.loadState()
        let recent = RecentFocusLogReader.load(logsDirectory: logger.logsDirectory, referenceDate: nowDate)
        let rhythm = rhythmMemoryStore.loadMemory()
        let feedback = feedbackStore.load()

        // Persist TTL auto-archived items locally (strictly read-only on MemoryHub)
        let matchedRule = DeterministicTaskRuleMatcher.match(rules: rules, signal: signal)
        let matchedRuleIDs: Set<String> = matchedRule?.rule.targetTaskID.map { [$0] } ?? []
        let mergedForTTL = TaskTriageStore.mergeActiveCandidates(
            memoryHubTasks: rawTasks,
            triageState: triageState,
            activeWorkspaceNames: signal.workspaceNames + recent.recentWorkspaces.map(\.name),
            matchedRuleTaskIDs: matchedRuleIDs,
            recentlyAdoptedLabels: recent.confirmedFocusItems.map(\.label),
            applyTTLDecay: true,
            referenceDate: nowDate
        )
        if !mergedForTTL.autoArchivedCandidates.isEmpty {
            taskTriageStore.persistTTLAutoArchived(mergedForTTL.autoArchivedCandidates, now: nowDate)
        }

        // Integrate today's morning_rhythm_tip cleanly into Morning Planner without double-popping
        let rhythmTip: String? = {
            if let delivery = rhythmMemoryStore.morningTipForToday(date: nowDate, markShown: false), !delivery.tip.isEmpty {
                return delivery.tip
            }
            if let fallbackTip = rhythm?.morningTip.trimmingCharacters(in: .whitespacesAndNewlines), !fallbackTip.isEmpty {
                return fallbackTip
            }
            return nil
        }()

        return ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: taskTriageStore.loadState(),
            deterministicRules: rules,
            workspaceSignal: signal,
            recentFocus: recent,
            feedbackProfile: feedback,
            rhythmMemory: rhythm,
            rhythmTip: rhythmTip,
            currentCycleLockedIntention: stateMachine.lastLockedIntention ?? stateMachine.lockedIntention,
            manualMorningPlannerRequest: manualMorningRequest,
            now: nowDate,
            morningMaxCandidates: 8,
            cyclePromptMaxCandidates: 5
        )
    }

    private func evaluateProactiveDecision(
        nowDate: Date,
        manualMorningRequest: Bool
    ) -> ProactiveCycleDecision {
        let input = buildEvaluationInput(nowDate: nowDate, manualMorningRequest: manualMorningRequest)
        let decision = ProactiveCyclePlanner.evaluateCycleStart(input)
        switch decision {
        case let .presentMorningPlanner(_, _, highPriorityIDs):
            lastPresentedHighPriorityIDs = highPriorityIDs
        case let .presentCycleChangePrompt(_, _, _, highPriorityIDs):
            lastPresentedHighPriorityIDs = highPriorityIDs
        case .autoContinueSilently:
            break
        }
        return decision
    }

    private func buildDualSectionPlan(nowDate: Date = Date()) -> DualSectionPlan {
        let isMorning: Bool = {
            if case .morningPlanner = stateMachine.currentOverlayMode { return true }
            return false
        }()
        let input = buildEvaluationInput(nowDate: nowDate, manualMorningRequest: isMorning)
        let defaultVisible = isMorning ? OverlayDirectionBLayout.defaultVisibleRecommendedLimit : 4
        let plan = ProactiveCyclePlanner.buildDualSectionPlan(
            input,
            maxRecommended: 16,
            defaultVisibleRecommendedCount: defaultVisible
        )
        if !plan.highPriorityCandidateIDs.isEmpty {
            var merged = Set(lastPresentedHighPriorityIDs)
            for id in plan.highPriorityCandidateIDs { merged.insert(id) }
            lastPresentedHighPriorityIDs = Array(merged).sorted()
        }
        return plan
    }

    private func refreshVisibleOverlay(nowDate: Date = Date(), preferredFocusID: String? = nil) {
        let dualPlan = buildDualSectionPlan(nowDate: nowDate)
        let combined = dualPlan.formalTodos + dualPlan.recommendedCandidates
        stateMachine.updateActiveCandidates(combined, at: nowDate.timeIntervalSince1970)
        let state = taskTriageStore.loadState()
        let pinned = Set(state.pinnedIDs.map { TaskTriageState.normalizeKey($0) })
        let rules = taskRulesStore.loadRules()
        overlayController.updateLiveState(
            formalTodos: dualPlan.formalTodos,
            recommendedCandidates: dualPlan.recommendedCandidates,
            pinnedIDs: pinned,
            savedRules: rules,
            preferredFocusID: preferredFocusID
        )
    }

    // MARK: - Overlay Callbacks & Inline Micro-Actions

    private func wireOverlayCallbacks() {
        overlayController.onUserInteraction = { [weak self] in
            self?.stateMachine.recordUserInteraction(at: Date().timeIntervalSince1970)
        }

        overlayController.onSelectionConfirmed = { [weak self] selectedIDs, orderedTaskIDs, rememberRule in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let isMorning: Bool = {
                if case .morningPlanner = self.stateMachine.currentOverlayMode { return true }
                return false
            }()

            let activeCandidates = self.stateMachine.activeCandidates
            let primaryCand = selectedIDs.first.flatMap { id in activeCandidates.first(where: { $0.id == id }) } ?? activeCandidates.first

            if isMorning {
                self.taskTriageStore.confirmMorningPlan(
                    orderedTaskIDs: orderedTaskIDs,
                    activeTaskID: primaryCand?.taskID ?? primaryCand?.id,
                    activeTaskLabel: primaryCand?.title,
                    seenHighPriorityIDs: self.lastPresentedHighPriorityIDs,
                    now: nowDate
                )
                _ = self.rhythmMemoryStore.morningTipForToday(date: nowDate, markShown: true)
                self.logger.logFeature(
                    .acted(feature: .morningRhythmTip, action: "morning_planner_confirmed", latencySeconds: 0),
                    taskTag: primaryCand?.shortLabel ?? self.fallbackTaskTagProvider(),
                    now: nowDate
                )
                self.logger.log(
                    event: "morning_planner_confirmed",
                    taskTag: primaryCand?.shortLabel ?? self.fallbackTaskTagProvider(),
                    payload: [
                        "queue_count": "\(orderedTaskIDs.count)",
                        "active_task_id": primaryCand?.taskID ?? primaryCand?.id ?? "",
                    ],
                    now: nowDate
                )
            } else {
                self.taskTriageStore.setActiveTask(
                    taskID: primaryCand?.taskID ?? primaryCand?.id,
                    label: primaryCand?.title ?? self.fallbackTaskTagProvider(),
                    acknowledgeHighPriorityIDs: self.lastPresentedHighPriorityIDs,
                    now: nowDate
                )
            }

            if rememberRule, let picked = primaryCand {
                self.saveWorkspaceRuleIfPossible(
                    signal: self.lastPresentedWorkspaceSignal,
                    targetTaskID: picked.taskID ?? picked.id,
                    targetTaskTitle: picked.title,
                    targetTaskTag: picked.shortLabel,
                    targetProject: picked.project,
                    source: isMorning ? "morning_planner" : "cycle_change_card",
                    now: nowDate
                )
            }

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

        overlayController.onPromoteAndStart = { [weak self] candidate, rememberRule in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let isMorning: Bool = {
                if case .morningPlanner = self.stateMachine.currentOverlayMode { return true }
                return false
            }()

            _ = self.taskTriageStore.promoteCandidateToFormalTodo(
                candidate: candidate,
                insertAtTop: true,
                now: nowDate
            )
            let canonicalID = candidate.taskID ?? candidate.id
            let dualPlan = self.buildDualSectionPlan(nowDate: nowDate)
            let combined = dualPlan.formalTodos + dualPlan.recommendedCandidates
            self.stateMachine.updateActiveCandidates(combined, at: nowDate.timeIntervalSince1970)

            let orderedFormalIDs = dualPlan.formalTodos.map { $0.taskID ?? $0.id }
            if isMorning {
                self.taskTriageStore.confirmMorningPlan(
                    orderedTaskIDs: orderedFormalIDs,
                    activeTaskID: canonicalID,
                    activeTaskLabel: candidate.title,
                    seenHighPriorityIDs: self.lastPresentedHighPriorityIDs,
                    now: nowDate
                )
            } else {
                self.taskTriageStore.setActiveTask(
                    taskID: canonicalID,
                    label: candidate.title,
                    acknowledgeHighPriorityIDs: self.lastPresentedHighPriorityIDs,
                    now: nowDate
                )
            }

            if rememberRule {
                self.saveWorkspaceRuleIfPossible(
                    signal: self.lastPresentedWorkspaceSignal,
                    targetTaskID: canonicalID,
                    targetTaskTitle: candidate.title,
                    targetTaskTag: candidate.shortLabel,
                    targetProject: candidate.project,
                    source: isMorning ? "morning_promote_start" : "cycle_promote_start",
                    now: nowDate
                )
            }

            self.logger.log(
                event: "task_triage_action",
                taskTag: candidate.shortLabel,
                payload: [
                    "action": TaskTriageActionKind.promote.rawValue,
                    "task_id": canonicalID,
                    "source": candidate.source.rawValue,
                    "and_start": "true",
                ],
                now: nowDate
            )

            let promotedID = dualPlan.formalTodos.first(where: {
                TaskTriageState.normalizeKey($0.taskID ?? $0.id) == TaskTriageState.normalizeKey(canonicalID)
            })?.id ?? candidate.id

            let actions = self.stateMachine.confirmSelection(
                candidateIDs: [promotedID],
                at: nowDate.timeIntervalSince1970,
                hour: hour,
                fallbackTaskTag: self.fallbackTaskTagProvider(),
                feedbackStore: self.feedbackStore
            )
            self.apply(actions)
            self.onGateVisibilityChanged?()
        }

        overlayController.onKeepCurrentTask = { [weak self] activeTask in
            guard let self else { return }
            let nowDate = Date()
            self.taskTriageStore.setActiveTask(
                taskID: activeTask.taskID ?? activeTask.id,
                label: activeTask.title,
                acknowledgeHighPriorityIDs: self.lastPresentedHighPriorityIDs,
                now: nowDate
            )
            self.overlayController.dismiss()
            let actions = self.stateMachine.autoContinueSilently(
                candidate: activeTask,
                at: nowDate.timeIntervalSince1970,
                trigger: "user_kept_current_task",
                fallbackTaskTag: self.fallbackTaskTagProvider()
            )
            self.apply(actions)
            self.onGateVisibilityChanged?()
        }

        overlayController.onRejectionSubmitted = { [weak self] customGoal, rememberRule in
            guard let self else { return }
            let nowDate = Date()
            let hour = Calendar.current.component(.hour, from: nowDate)
            let isMorning: Bool = {
                if case .morningPlanner = self.stateMachine.currentOverlayMode { return true }
                return false
            }()
            if isMorning {
                self.taskTriageStore.markMorningPlannerShown(seenHighPriorityIDs: self.lastPresentedHighPriorityIDs, now: nowDate)
            } else {
                self.taskTriageStore.acknowledgeHighPriorityTasks(self.lastPresentedHighPriorityIDs, now: nowDate)
            }

            if let goal = customGoal, !goal.isEmpty {
                let customID = "custom:\(TaskTriageState.normalizeKey(goal))"
                self.taskTriageStore.setActiveTask(taskID: customID, label: goal, now: nowDate)
                if rememberRule {
                    self.saveWorkspaceRuleIfPossible(
                        signal: self.lastPresentedWorkspaceSignal,
                        targetTaskID: customID,
                        targetTaskTitle: goal,
                        targetTaskTag: CycleIntentionRecommender.naturalShortLabel(goal, maxLength: 12),
                        source: "custom_goal_override",
                        now: nowDate
                    )
                }
                self.logger.logFeature(
                    .overridden(feature: .autoTaskTagger, override: "cycle_card_custom_goal", withinSeconds: 0),
                    taskTag: CycleIntentionRecommender.naturalShortLabel(goal, maxLength: 12),
                    now: nowDate
                )
            }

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
            let isMorning: Bool = {
                if case .morningPlanner = self.stateMachine.currentOverlayMode { return true }
                return false
            }()
            if isMorning {
                self.taskTriageStore.markMorningPlannerShown(seenHighPriorityIDs: self.lastPresentedHighPriorityIDs, now: nowDate)
                _ = self.rhythmMemoryStore.morningTipForToday(date: nowDate, markShown: true)
                self.logger.logFeature(
                    .ignored(feature: .morningRhythmTip, reason: .dismissed),
                    taskTag: self.fallbackTaskTagProvider(),
                    now: nowDate
                )
            } else {
                self.taskTriageStore.acknowledgeHighPriorityTasks(self.lastPresentedHighPriorityIDs, now: nowDate)
            }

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

        overlayController.onTriageAction = { [weak self] candidate, actionKind in
            guard let self else { return }
            let nowDate = Date()
            let targetID = candidate.taskID ?? candidate.id

            // Capture active focus snapshot before mutating in case this triage affects the current focus
            let prevTaskTag = self.fallbackTaskTagProvider()
            let prevLocked = self.stateMachine.lockedIntention
            let prevLastLocked = self.stateMachine.lastLockedIntention
            let prevCanonical = prevLocked?.fullLockedTitles.first ?? prevLastLocked?.fullLockedTitles.first

            let undoEntry: TaskTriageUndoEntry?
            var preferredFocusIDAfterRefresh: String? = nil
            switch actionKind {
            case .promote:
                undoEntry = self.taskTriageStore.promoteCandidateToFormalTodo(
                    candidate: candidate,
                    insertAtTop: false,
                    now: nowDate
                )
                preferredFocusIDAfterRefresh = targetID
            case .complete:
                undoEntry = self.taskTriageStore.markCompleted(taskID: targetID, title: candidate.title, now: nowDate)
            case .snoozeToday:
                undoEntry = self.taskTriageStore.snoozeForToday(taskID: targetID, title: candidate.title, now: nowDate)
            case .archive:
                undoEntry = self.taskTriageStore.archiveTask(taskID: targetID, title: candidate.title, reason: "manual", now: nowDate)
            case .restore, .pin, .unpin:
                undoEntry = nil
            }

            // If user archived/completed/snoozed the active focus task, smoothly switch/clear currentTaskTag
            // so it never resurfaces from config or locked intention, while preserving 5s Undo restoration.
            let clearedLocked: Bool
            let matchedConfigTag: Bool
            if actionKind == .promote {
                clearedLocked = false
                matchedConfigTag = false
            } else {
                let normPrevTag = TaskTriageState.normalizeTitleKey(prevTaskTag)
                let normCandTitle = TaskTriageState.normalizeTitleKey(candidate.title)
                let normCandShort = TaskTriageState.normalizeTitleKey(candidate.shortLabel)
                clearedLocked = self.stateMachine.clearLockedFocusIfMatching(
                    taskID: targetID,
                    title: candidate.title,
                    shortLabel: candidate.shortLabel
                )
                matchedConfigTag = normPrevTag.count >= 2
                    && (normPrevTag == normCandTitle || normPrevTag == normCandShort)
            }

            self.logger.log(
                event: "task_triage_action",
                taskTag: candidate.shortLabel,
                payload: [
                    "action": actionKind.rawValue,
                    "task_id": targetID,
                    "source": candidate.source.rawValue,
                ],
                now: nowDate
            )
            let telemetryFeature: AIFeatureID = {
                if case .morningPlanner = self.stateMachine.currentOverlayMode { return .morningRhythmTip }
                return .autoTaskTagger
            }()
            if actionKind == .archive {
                self.logger.logFeature(
                    .overridden(feature: telemetryFeature, override: "triage_\(actionKind.rawValue)", withinSeconds: 0),
                    taskTag: candidate.shortLabel,
                    now: nowDate
                )
            } else {
                self.logger.logFeature(
                    .acted(feature: telemetryFeature, action: "triage_\(actionKind.rawValue)", latencySeconds: 0),
                    taskTag: candidate.shortLabel,
                    now: nowDate
                )
            }

            self.refreshVisibleOverlay(nowDate: nowDate, preferredFocusID: preferredFocusIDAfterRefresh)

            if clearedLocked || matchedConfigTag {
                if let undoEntry {
                    self.activeFocusUndoSnapshot = ActiveFocusUndoSnapshot(
                        undoID: undoEntry.id,
                        previousTaskTag: prevTaskTag,
                        previousCanonicalTitle: prevCanonical,
                        previousLocked: prevLocked,
                        previousLastLocked: prevLastLocked
                    )
                }
                // Only smoothly switch to the next formal Todo; never auto-promote a raw recommendation
                if let nextFormal = self.stateMachine.activeCandidates.first(where: { $0.isFormalTodo }) {
                    self.onActiveFocusChanged?(nextFormal.shortLabel, nextFormal.title)
                } else {
                    self.onActiveFocusChanged?("常规专注", nil)
                }
            } else {
                self.activeFocusUndoSnapshot = nil
            }

            if let undoEntry {
                self.overlayController.showUndoBanner(undoEntry)
            }
        }

        overlayController.onUndoRequested = { [weak self] in
            guard let self else { return }
            let nowDate = Date()
            if let reverted = self.taskTriageStore.undoLastAction(at: nowDate) {
                if let snap = self.activeFocusUndoSnapshot, snap.undoID == reverted.id {
                    self.stateMachine.restoreLockedFocus(
                        previousLocked: snap.previousLocked,
                        previousLastLocked: snap.previousLastLocked
                    )
                    self.onActiveFocusChanged?(snap.previousTaskTag, snap.previousCanonicalTitle)
                }
                self.activeFocusUndoSnapshot = nil
                self.overlayController.clearUndoBanner()
                self.refreshVisibleOverlay(nowDate: nowDate)
                self.logger.log(
                    event: "task_triage_undone",
                    taskTag: PhaseStats.sanitizeTaskTag(reverted.taskTitle),
                    payload: [
                        "reverted_action": reverted.action.rawValue,
                        "task_id": reverted.taskID,
                    ],
                    now: nowDate
                )
            } else {
                self.activeFocusUndoSnapshot = nil
                self.overlayController.clearUndoBanner()
            }
        }

        overlayController.onTogglePin = { [weak self] candidate in
            guard let self else { return }
            let nowDate = Date()
            let targetID = candidate.taskID ?? candidate.id
            let isPinned = self.taskTriageStore.togglePin(taskID: targetID, now: nowDate)
            self.logger.log(
                event: "task_triage_action",
                taskTag: candidate.shortLabel,
                payload: ["action": isPinned ? "pin" : "unpin", "task_id": targetID],
                now: nowDate
            )
            self.refreshVisibleOverlay(nowDate: nowDate)
        }

        overlayController.onReorderCandidates = { [weak self] orderedTaskIDs in
            guard let self else { return }
            self.taskTriageStore.reorderFormalTodos(orderedTaskIDs, now: Date())
            self.logger.logFeature(
                .acted(feature: .morningRhythmTip, action: "reorder_queue", latencySeconds: 0),
                taskTag: self.fallbackTaskTagProvider()
            )
        }

        overlayController.onAddCustomTask = { [weak self] title, priority in
            guard let self else { return }
            let nowDate = Date()
            if let created = self.taskTriageStore.addCustomTask(
                title: title,
                priority: priority,
                pinned: priority == "P0",
                insertAtTop: true,
                now: nowDate
            ) {
                self.logger.log(
                    event: "task_triage_action",
                    taskTag: CycleIntentionRecommender.naturalShortLabel(created.title, maxLength: 12),
                    payload: ["action": "add_custom", "task_id": created.id, "priority": created.priority],
                    now: nowDate
                )
                self.logger.logFeature(
                    .acted(feature: .morningRhythmTip, action: "add_custom_task", latencySeconds: 0),
                    taskTag: CycleIntentionRecommender.naturalShortLabel(created.title, maxLength: 12),
                    now: nowDate
                )
                self.refreshVisibleOverlay(nowDate: nowDate, preferredFocusID: created.id)
            }
        }

        overlayController.onSaveEditTask = { [weak self] candidate, newTitle, newNextStep, rememberRule in
            guard let self else { return }
            let nowDate = Date()
            let targetID = candidate.taskID ?? candidate.id
            self.taskTriageStore.editTask(
                taskID: targetID,
                newTitle: newTitle,
                newNextStep: newNextStep,
                now: nowDate
            )
            if rememberRule {
                self.saveWorkspaceRuleIfPossible(
                    signal: self.lastPresentedWorkspaceSignal,
                    targetTaskID: targetID,
                    targetTaskTitle: newTitle,
                    targetTaskTag: CycleIntentionRecommender.naturalShortLabel(newTitle, maxLength: 12),
                    targetProject: candidate.project,
                    source: "inline_edit",
                    now: nowDate
                )
            }
            self.logger.logFeature(
                .overridden(feature: .autoTaskTagger, override: "inline_edit_task", withinSeconds: 0),
                taskTag: CycleIntentionRecommender.naturalShortLabel(newTitle, maxLength: 12),
                now: nowDate
            )
            self.refreshVisibleOverlay(nowDate: nowDate)
        }

        overlayController.onDeleteRuleRequested = { [weak self] rule in
            guard let self else { return }
            let nowDate = Date()
            if self.taskRulesStore.delete(id: rule.id, now: nowDate) {
                self.logger.log(
                    event: "task_rule_deleted",
                    taskTag: rule.targetTaskTag,
                    payload: ["rule_id": rule.id, "kind": rule.kind.rawValue],
                    now: nowDate
                )
                self.refreshVisibleOverlay(nowDate: nowDate)
            }
        }
    }

    private func apply(_ actions: [CycleIntentionAction]) {
        for action in actions {
            switch action {
            case .presentOverlay:
                let nowDate = Date()
                let mode = stateMachine.currentOverlayMode ?? .morningPlanner(rhythmTip: nil)
                let dualPlan = buildDualSectionPlan(nowDate: nowDate)
                let combined = dualPlan.formalTodos + dualPlan.recommendedCandidates
                stateMachine.updateActiveCandidates(combined, at: nowDate.timeIntervalSince1970)

                let state = taskTriageStore.loadState()
                let pinned = Set(state.pinnedIDs.map { TaskTriageState.normalizeKey($0) })
                let rules = taskRulesStore.loadRules()
                let suggestedCondition = DeterministicTaskRuleMatcher.suggestRule(
                    from: lastPresentedWorkspaceSignal,
                    targetTaskID: nil,
                    targetTaskTitle: "焦点任务"
                )?.ruleConditionDescription

                if case let .morningPlanner(tip) = mode {
                    logger.logFeature(
                        .exposed(
                            feature: .morningRhythmTip,
                            trigger: "morning_priority_planner",
                            context: "formal=\(dualPlan.formalTodos.count);recommended=\(dualPlan.recommendedCandidates.count);has_tip=\(tip != nil)"
                        ),
                        taskTag: fallbackTaskTagProvider()
                    )
                }

                overlayController.show(
                    mode: mode,
                    formalTodos: dualPlan.formalTodos,
                    recommendedCandidates: dualPlan.recommendedCandidates,
                    defaultVisibleRecommendedCount: dualPlan.defaultVisibleRecommendedCount,
                    pinnedIDs: pinned,
                    suggestedRuleCondition: suggestedCondition,
                    savedRules: rules
                )

            case .dismissOverlay:
                overlayController.dismiss()

            case .startPomodoroWithIntention(let intention):
                driftMonitor.setLockedIntention(intention)
                onIntentionLocked?(intention)

            case let .logEvent(event, taskTag, payload):
                logger.log(event: event, taskTag: taskTag, payload: payload)
            }
        }
    }
}
