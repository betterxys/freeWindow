import Foundation

/// Explicit reason why a subsequent Pomodoro cycle proactively surfaces a recommendation card
/// instead of silently continuing the current active task.
public enum CycleProactiveTriggerReason: Equatable, Sendable {
    /// Foreground workspace / Git repo / deterministic rule / document switched away from current active task.
    case workspaceChanged(workspaceLabel: String, suggestedTaskTitle: String?)
    /// A new unacknowledged high-priority / urgent / blocker task appeared in MemoryHub or local queue.
    case highPriorityInserted(taskID: String, taskTitle: String)
    /// Current active task was completed, archived, snoozed, or never selected.
    case activeTaskUnavailable

    public var badgeTitle: String {
        switch self {
        case .workspaceChanged: return "工作区变化"
        case .highPriorityInserted: return "高优插入"
        case .activeTaskUnavailable: return "待选焦点"
        }
    }

    public var detailText: String {
        switch self {
        case let .workspaceChanged(workspaceLabel, suggestedTaskTitle):
            if let suggested = suggestedTaskTitle, !suggested.isEmpty {
                return "当前工作区已切至「\(workspaceLabel)」，建议切到「\(suggested)」"
            }
            return "检测到工作区已切换至「\(workspaceLabel)」"
        case let .highPriorityInserted(_, taskTitle):
            return "发现新的高优/紧急任务：「\(taskTitle)」"
        case .activeTaskUnavailable:
            return "当前焦点任务已完成或未选定，请确认本轮焦点"
        }
    }

    public var telemetryReasonKey: String {
        switch self {
        case .workspaceChanged: return "workspace_changed"
        case .highPriorityInserted: return "high_priority_inserted"
        case .activeTaskUnavailable: return "active_task_unavailable"
        }
    }
}

/// Overlay presentation mode for the unified planner & proactive recommendation card.
public enum ProactiveOverlayMode: Equatable {
    /// Daily first-cycle deep confirmation & priority/order planning (Top 5-8 candidates + morning rhythm tip).
    case morningPlanner(rhythmTip: String?)
    /// Subsequent Pomodoro start triggered by workspace change, high-priority insert, or missing active task.
    case cycleChangePrompt(reasons: [CycleProactiveTriggerReason], currentActiveTask: IntentionCandidate?)
}

/// Outcome returned by `ProactiveCyclePlanner.evaluateCycleStart(...)`.
public enum ProactiveCycleDecision: Equatable {
    /// Show the Morning Priority & Order Planner (daily first cycle or manual open).
    case presentMorningPlanner(
        candidates: [IntentionCandidate],
        rhythmTip: String?,
        highPriorityIDs: [String]
    )
    /// Show the Smart Per-Cycle Proactive Recommendation Card with explicit trigger reason badges.
    case presentCycleChangePrompt(
        reasons: [CycleProactiveTriggerReason],
        candidates: [IntentionCandidate],
        currentActiveTask: IntentionCandidate?,
        highPriorityIDs: [String]
    )
    /// No workspace change and no unacknowledged high-priority insert: silently continue current active task.
    case autoContinueSilently(activeTask: IntentionCandidate)
}

/// Input context for evaluating what should happen when a new Pomodoro cycle starts.
public struct ProactiveCycleEvaluationInput {
    public var memoryHubTasks: [MemoryHubTaskCandidate]
    public var triageState: TaskTriageState
    public var deterministicRules: [DeterministicTaskRule]
    public var workspaceSignal: WorkspaceRuleSignal
    public var recentFocus: RecentFocusHistorySnapshot
    public var feedbackProfile: IntentionFeedbackProfile
    public var rhythmMemory: RhythmMemorySnapshot?
    public var rhythmTip: String?
    public var currentCycleLockedIntention: LockedCycleIntention?
    public var manualMorningPlannerRequest: Bool
    public var now: Date
    public var timeZone: TimeZone
    public var morningMaxCandidates: Int
    public var cyclePromptMaxCandidates: Int

    public init(
        memoryHubTasks: [MemoryHubTaskCandidate],
        triageState: TaskTriageState,
        deterministicRules: [DeterministicTaskRule] = [],
        workspaceSignal: WorkspaceRuleSignal = WorkspaceRuleSignal(),
        recentFocus: RecentFocusHistorySnapshot = RecentFocusHistorySnapshot(),
        feedbackProfile: IntentionFeedbackProfile = IntentionFeedbackProfile(),
        rhythmMemory: RhythmMemorySnapshot? = nil,
        rhythmTip: String? = nil,
        currentCycleLockedIntention: LockedCycleIntention? = nil,
        manualMorningPlannerRequest: Bool = false,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        morningMaxCandidates: Int = 8,
        cyclePromptMaxCandidates: Int = 5
    ) {
        self.memoryHubTasks = memoryHubTasks
        self.triageState = triageState
        self.deterministicRules = deterministicRules
        self.workspaceSignal = workspaceSignal
        self.recentFocus = recentFocus
        self.feedbackProfile = feedbackProfile
        self.rhythmMemory = rhythmMemory
        self.rhythmTip = rhythmTip
        self.currentCycleLockedIntention = currentCycleLockedIntention
        self.manualMorningPlannerRequest = manualMorningPlannerRequest
        self.now = now
        self.timeZone = timeZone
        self.morningMaxCandidates = max(5, min(8, morningMaxCandidates))
        self.cyclePromptMaxCandidates = max(3, min(6, cyclePromptMaxCandidates))
    }
}

/// Dual-section output separating the finite, user-owned Formal Today's Checklist ("今日清单")
/// from the Importance × Urgency ranked Candidate Recommendations ("候选推荐").
public struct DualSectionPlan: Equatable {
    public let formalTodos: [IntentionCandidate]
    public let recommendedCandidates: [IntentionCandidate]
    public let defaultVisibleRecommendedCount: Int
    public let highPriorityCandidateIDs: [String]

    public init(
        formalTodos: [IntentionCandidate],
        recommendedCandidates: [IntentionCandidate],
        defaultVisibleRecommendedCount: Int = 4,
        highPriorityCandidateIDs: [String] = []
    ) {
        self.formalTodos = formalTodos
        self.recommendedCandidates = recommendedCandidates
        self.defaultVisibleRecommendedCount = max(1, defaultVisibleRecommendedCount)
        self.highPriorityCandidateIDs = highPriorityCandidateIDs
    }
}

/// Core planner uniting:
/// 1. Morning Priority & Order Planner (once on daily first cycle, or manually anytime)
/// 2. Dual-Section Separation ("今日清单" formal todos + Importance × Urgency "候选推荐")
/// 3. Smart Per-Cycle Proactive Recommendation (only on workspace change, high-priority insert, or missing active task)
/// 4. Silent auto-continuation when nothing changed (protecting deep flow)
public enum ProactiveCyclePlanner {
    /// Resolves visual display fields for a Formal Todo item while keeping the stored `rawTitle` intact.
    /// Dynamically recalculates relative dates (e.g. yesterday's `明天（12/29）` -> today's `今天（12/29）`)
    /// anchored to the item's original recording date (`anchorDate`).
    public static func resolveFormalDisplay(
        rawTitle: String,
        anchorDate: Date?,
        now: Date,
        timeZone: TimeZone = .current
    ) -> (displayTitle: String?, displaySummary: String?, shortLabel: String?) {
        let annotatedTitle: String
        if let anchor = anchorDate {
            annotatedTitle = RelativeDateAnnotator.annotate(
                rawTitle,
                anchorDate: anchor,
                now: now,
                timeZone: timeZone
            )
        } else {
            annotatedTitle = rawTitle
        }

        let separators = ["：", ": "]
        for sep in separators {
            if let range = annotatedTitle.range(of: sep) {
                let head = String(annotatedTitle[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = String(annotatedTitle[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty && CandidateSummaryEngine.displayUnits(head) <= CandidateSummaryEngine.maxTitleUnits {
                    return (head, tail.isEmpty ? nil : tail, head)
                }
            }
        }

        if annotatedTitle != rawTitle {
            return (annotatedTitle, nil, nil)
        }
        return (nil, nil, nil)
    }

    /// Pure in-memory refresh of a Formal Todo candidate when the clock crosses midnight (`00:00`),
    /// recalculating relative dates from its preserved `sourceDateISO` anchor without touching disk or mutating `title`.
    public static func refreshFormalTodoCandidateForNewDay(
        _ candidate: IntentionCandidate,
        now: Date,
        timeZone: TimeZone = .current
    ) -> IntentionCandidate {
        let anchorDate = candidate.resolvedSourceAnchorDate(timeZone: timeZone)
        let display = resolveFormalDisplay(
            rawTitle: candidate.title,
            anchorDate: anchorDate,
            now: now,
            timeZone: timeZone
        )
        return IntentionCandidate(
            id: candidate.id,
            taskID: candidate.taskID,
            title: candidate.title,
            shortLabel: display.shortLabel,
            reason: candidate.reason,
            nextStep: candidate.nextStep,
            project: candidate.project,
            priority: candidate.priority,
            aliases: candidate.aliases,
            source: candidate.source,
            score: candidate.score,
            priorityTier: candidate.priorityTier,
            urgencyScore: candidate.urgencyScore,
            importanceScore: candidate.importanceScore,
            isFormalTodo: candidate.isFormalTodo,
            displayTitle: display.displayTitle,
            displaySummary: display.displaySummary,
            originalTitle: candidate.originalTitle,
            sourceDateISO: candidate.sourceDateISO
        )
    }

    /// Builds the strictly separated Dual-Section Plan:
    /// - Top section (`formalTodos`): ONLY user-added, promoted, or confirmed formal items for today (zero silent auto-backfill).
    /// - Bottom section (`recommendedCandidates`): Importance × Urgency ranked recommendations strictly excluding
    ///   formal todos, hidden/archived/completed/snoozed items, and TTL-decayed items.
    public static func buildDualSectionPlan(
        _ input: ProactiveCycleEvaluationInput,
        maxRecommended: Int = 16,
        defaultVisibleRecommendedCount: Int = 4,
        summaryCache: CandidateSummaryCacheStore? = nil,
        allowDiskCacheRead: Bool = false
    ) -> DualSectionPlan {
        let todayKey = MemoryHubFreshness.dayKey(for: input.now, timeZone: input.timeZone)
        let ruleMatch = DeterministicTaskRuleMatcher.match(rules: input.deterministicRules, signal: input.workspaceSignal)
        let matchedRuleTaskIDs: Set<String> = {
            if let id = ruleMatch?.rule.targetTaskID, !id.isEmpty { return [id] }
            return []
        }()

        var activeWorkspaces = input.workspaceSignal.workspaceNames
        for repo in input.workspaceSignal.gitRepoRoots {
            let name = (repo as NSString).lastPathComponent
            if !name.isEmpty && !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                activeWorkspaces.append(name)
            }
        }
        for recentWs in input.recentFocus.recentWorkspaces.map(\.name) {
            if !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(recentWs) == .orderedSame }) {
                activeWorkspaces.append(recentWs)
            }
        }

        let merged = TaskTriageStore.mergeActiveCandidates(
            memoryHubTasks: input.memoryHubTasks,
            triageState: input.triageState,
            activeWorkspaceNames: activeWorkspaces,
            matchedRuleTaskIDs: matchedRuleTaskIDs,
            recentlyAdoptedLabels: input.recentFocus.confirmedFocusItems.map(\.label),
            applyTTLDecay: true,
            referenceDate: input.now,
            timeZone: input.timeZone
        )
        let activeTasks = merged.activeCandidates
        let activeTaskLookup: [String: MemoryHubTaskCandidate] = Dictionary(
            uniqueKeysWithValues: activeTasks.map { (TaskTriageState.normalizeKey($0.id), $0) }
        )

        func resolveCompactSummary(
            rawTitle: String,
            nextStep: String?,
            project: String?,
            anchorDate: Date?
        ) -> CandidateCompactSummary {
            let base: CandidateCompactSummary
            if let cache = summaryCache {
                let hash = CandidateSummaryEngine.stableHash(title: rawTitle, nextStep: nextStep)
                if let cached = allowDiskCacheRead
                    ? cache.lookup(hash: hash, now: input.now)
                    : cache.lookupInMemoryOnly(hash: hash, now: input.now) {
                    base = cached
                } else {
                    base = CandidateSummaryEngine.summarizeDeterministic(
                        rawTitle: rawTitle,
                        nextStep: nextStep,
                        project: project
                    )
                }
            } else {
                base = CandidateSummaryEngine.summarizeDeterministic(
                    rawTitle: rawTitle,
                    nextStep: nextStep,
                    project: project
                )
            }
            return CandidateSummaryEngine.annotateRelativeDates(
                in: base,
                anchorDate: anchorDate,
                now: input.now,
                timeZone: input.timeZone
            )
        }

        /// Helper moved to `ProactiveCyclePlanner.resolveFormalDisplay` so both planner and midnight in-memory refresh share identical logic.

        // 1. Top Section: Formal Today's Checklist (finite, user-owned, automatically carried over across days until completed/archived)
        let activeFormalItems = input.triageState.activeFormalTodos(onDayKey: todayKey)
        let formalTodos: [IntentionCandidate] = activeFormalItems.enumerated().map { idx, item in
            let key = TaskTriageState.normalizeKey(item.originTaskID ?? item.id)
            let matchedRaw = activeTaskLookup[key]
            let title = item.title.isEmpty ? (matchedRaw?.title ?? "今日事项") : item.title
            let project = item.project.isEmpty ? matchedRaw?.project : item.project
            let nextStep = item.nextStep.isEmpty ? matchedRaw?.nextStep : item.nextStep
            let priority = item.priority.isEmpty ? matchedRaw?.priority : item.priority
            let source: IntentionCandidateSource = item.source == "custom" ? .custom : .memoryHub
            let origTitle = item.originalTitle ?? (matchedRaw?.title != title ? matchedRaw?.title : nil)
            let anchorDate = item.resolvedAnchorDate(timeZone: input.timeZone)
                ?? matchedRaw?.resolvedAnchorDate(timeZone: input.timeZone)
            let anchorDayISO = item.resolvedAnchorDayKey(timeZone: input.timeZone)
                ?? matchedRaw?.resolvedAnchorDayKey(timeZone: input.timeZone)
                ?? (item.dayKey.isEmpty ? nil : item.dayKey)
            let display = Self.resolveFormalDisplay(
                rawTitle: title,
                anchorDate: anchorDate,
                now: input.now,
                timeZone: input.timeZone
            )
            var aliasSet = Set([title] + (matchedRaw?.aliases ?? []))
            if let origTitle, !origTitle.isEmpty { aliasSet.insert(origTitle) }
            if let dt = display.displayTitle, !dt.isEmpty { aliasSet.insert(dt) }
            return IntentionCandidate(
                id: item.id,
                taskID: item.originTaskID ?? item.id,
                title: title,
                shortLabel: display.shortLabel,
                reason: item.source == "custom" ? "自建事项" : "今日清单",
                nextStep: nextStep,
                project: project,
                priority: priority,
                aliases: Array(aliasSet),
                source: source,
                score: 200.0 - Double(idx),
                isFormalTodo: true,
                displayTitle: display.displayTitle,
                displaySummary: display.displaySummary,
                originalTitle: origTitle,
                sourceDateISO: anchorDayISO
            )
        }

        // 2. Bottom Section: Candidate Recommendations strictly excluding Formal Todos & hidden items
        let poolMax = max(maxRecommended, 12)
        let rawPool = buildCandidates(
            activeTasks: activeTasks,
            input: input,
            ruleMatch: ruleMatch,
            maxCount: poolMax + formalTodos.count,
            respectDailyOrder: false
        )

        let normActiveWS = activeWorkspaces.first.map { MemoryHubTaskMatcher.normalize($0) }
        let matchedRuleKey = ruleMatch.map { TaskTriageState.normalizeKey($0.rule.targetTaskID ?? "rule:\($0.rule.id)") }

        var recommended: [IntentionCandidate] = []
        var seenIDs: Set<String> = []
        var seenNormTitles: Set<String> = []

        for cand in rawPool {
            let key = TaskTriageState.normalizeKey(cand.taskID ?? cand.id)
            let rawTask = activeTaskLookup[key]
            let anchorDate = rawTask?.resolvedAnchorDate(timeZone: input.timeZone)
                ?? cand.resolvedSourceAnchorDate(timeZone: input.timeZone)
            let anchorDayISO = rawTask?.resolvedAnchorDayKey(timeZone: input.timeZone)
                ?? cand.sourceDateISO
            let compact = resolveCompactSummary(
                rawTitle: cand.title,
                nextStep: cand.nextStep,
                project: cand.project,
                anchorDate: anchorDate
            )
            let compactLine = compact.formattedLine

            guard !input.triageState.isCandidateHidden(
                id: cand.id,
                taskID: cand.taskID,
                title: cand.title,
                shortLabel: cand.shortLabel,
                additionalTitles: [compactLine, compact.title],
                onDayKey: todayKey
            ) else { continue }

            guard !input.triageState.isInFormalTodos(
                id: cand.id,
                taskID: cand.taskID,
                title: cand.title,
                shortLabel: cand.shortLabel,
                additionalTitles: [compactLine],
                onDayKey: todayKey
            ) else { continue }

            let normTitle = TaskTriageState.normalizeTitleKey(cand.title)
            let normCompact = TaskTriageState.normalizeTitleKey(compactLine)
            guard seenIDs.insert(key).inserted,
                  (normTitle.isEmpty || seenNormTitles.insert(normTitle).inserted) else { continue }
            if !normCompact.isEmpty {
                seenNormTitles.insert(normCompact)
            }

            let enriched: IntentionCandidate
            if cand.priorityTier != nil {
                enriched = cand.markedAsFormalTodo(false).withCompactSummary(compact, sourceDateISO: anchorDayISO)
            } else {
                let matchesWS: Bool = {
                    if cand.source == .activeWorkspace { return true }
                    guard let ws = normActiveWS, ws.count >= 3 else { return false }
                    let normProj = MemoryHubTaskMatcher.normalize(cand.project ?? "")
                    let normT = MemoryHubTaskMatcher.normalize(cand.title)
                    return (!normProj.isEmpty && (ws == normProj || ws.contains(normProj) || normProj.contains(ws)))
                        || normT.contains(ws)
                }()
                let fbDelta = input.feedbackProfile.scoreAdjustment(forKey: cand.taskID ?? cand.id, hour: Calendar.current.component(.hour, from: input.now))
                let assessment = CandidatePriorityRanker.assess(
                    CandidatePriorityInput(
                        title: cand.title,
                        nextStep: cand.nextStep ?? rawTask?.nextStep,
                        project: cand.project ?? rawTask?.project,
                        explicitPriority: rawTask?.priority ?? cand.priority,
                        personalFocus: rawTask?.personalFocus,
                        dueDate: rawTask?.dueDate,
                        derivedKind: rawTask?.derivedKind,
                        effectiveDateISO: rawTask?.effectiveDateISO ?? rawTask?.updatedAt,
                        isActiveWorkspace: matchesWS,
                        matchesDeterministicRule: matchedRuleKey != nil && key == matchedRuleKey,
                        feedbackScoreDelta: fbDelta,
                        referenceDate: input.now,
                        timeZone: input.timeZone
                    )
                )
                enriched = cand
                    .withPriorityAssessment(assessment, adjustedScore: assessment.compositeScore, isFormalTodo: false)
                    .withCompactSummary(compact, sourceDateISO: anchorDayISO)
            }
            recommended.append(enriched)
        }

        let sortedRecommended = Array(CandidatePriorityRanker.sortCandidates(recommended).prefix(maxRecommended))
        let highPriIDs = sortedRecommended
            .filter { ($0.priorityTier?.isHighPriorityForCyclePrompt ?? false) || $0.priority == "P0" }
            .map { $0.taskID ?? $0.id }

        return DualSectionPlan(
            formalTodos: formalTodos,
            recommendedCandidates: sortedRecommended,
            defaultVisibleRecommendedCount: defaultVisibleRecommendedCount,
            highPriorityCandidateIDs: highPriIDs
        )
    }

    public static func evaluateCycleStart(_ input: ProactiveCycleEvaluationInput) -> ProactiveCycleDecision {
        let todayKey = MemoryHubFreshness.dayKey(for: input.now, timeZone: input.timeZone)
        let ruleMatch = DeterministicTaskRuleMatcher.match(rules: input.deterministicRules, signal: input.workspaceSignal)
        let matchedRuleTaskIDs: Set<String> = {
            if let id = ruleMatch?.rule.targetTaskID, !id.isEmpty { return [id] }
            return []
        }()

        // 1. Merge read-only MemoryHub + local custom tasks + overrides + triage + 5-workday/7-day TTL decay.
        var activeWorkspaces = input.workspaceSignal.workspaceNames
        for repo in input.workspaceSignal.gitRepoRoots {
            let name = (repo as NSString).lastPathComponent
            if !name.isEmpty && !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                activeWorkspaces.append(name)
            }
        }
        for recentWs in input.recentFocus.recentWorkspaces.map(\.name) {
            if !activeWorkspaces.contains(where: { $0.caseInsensitiveCompare(recentWs) == .orderedSame }) {
                activeWorkspaces.append(recentWs)
            }
        }

        let merged = TaskTriageStore.mergeActiveCandidates(
            memoryHubTasks: input.memoryHubTasks,
            triageState: input.triageState,
            activeWorkspaceNames: activeWorkspaces,
            matchedRuleTaskIDs: matchedRuleTaskIDs,
            recentlyAdoptedLabels: input.recentFocus.confirmedFocusItems.map(\.label),
            applyTTLDecay: true,
            referenceDate: input.now,
            timeZone: input.timeZone
        )

        let activeTasks = merged.activeCandidates
        let highPriorityIDs = identifyHighPriorityTaskIDs(activeTasks, referenceDate: input.now, timeZone: input.timeZone)

        // 2. Check whether today's Morning Planner should run (first start of day or manual request).
        let isTodayPlanShown = input.triageState.dailyPlan?.morningPlannerShownDayKey == todayKey
            || (input.triageState.dailyPlan?.dayKey == todayKey && input.triageState.dailyPlan?.isConfirmedForDay == true)

        if input.manualMorningPlannerRequest || !isTodayPlanShown {
            let morningCandidates = buildCandidates(
                activeTasks: activeTasks,
                input: input,
                ruleMatch: ruleMatch,
                maxCount: input.morningMaxCandidates,
                respectDailyOrder: true
            )
            return .presentMorningPlanner(
                candidates: morningCandidates,
                rhythmTip: input.rhythmTip,
                highPriorityIDs: highPriorityIDs
            )
        }

        // 3. Subsequent Pomodoro cycles today: resolve current active task from dailyPlan or previous locked intention.
        let currentActiveTask = resolveCurrentActiveTask(
            activeTasks: activeTasks,
            triageState: input.triageState,
            previousLocked: input.currentCycleLockedIntention,
            todayKey: todayKey
        )

        // 4. Evaluate trigger reasons: workspace change, new high-priority insert, or missing active task.
        var reasons: [CycleProactiveTriggerReason] = []

        if currentActiveTask == nil {
            reasons.append(.activeTaskUnavailable)
        }

        // 4a. Check unacknowledged high-priority / urgent / blocker task insertions.
        let seenHighPriority = Set(
            ((input.triageState.dailyPlan?.dayKey == todayKey ? input.triageState.dailyPlan?.seenHighPriorityIDs : nil) ?? [])
                .map { TaskTriageState.normalizeKey($0) }
        )

        for task in activeTasks {
            guard isHighPriorityTask(task, referenceDate: input.now, timeZone: input.timeZone) else { continue }
            let normID = TaskTriageState.normalizeKey(task.id)
            if !seenHighPriority.contains(normID) {
                if let active = currentActiveTask,
                   TaskTriageState.normalizeKey(active.taskID ?? active.id) == normID {
                    continue
                }
                if input.triageState.isInFormalTodos(id: task.id, taskID: task.id, title: task.title, onDayKey: todayKey) {
                    continue
                }
                reasons.append(.highPriorityInserted(taskID: task.id, taskTitle: task.title))
                break
            }
        }

        // 4b. Check foreground workspace / deterministic rule change relative to current active task.
        if let active = currentActiveTask {
            if let wsChange = detectWorkspaceChange(
                activeTask: active,
                activeTasks: activeTasks,
                signal: input.workspaceSignal,
                ruleMatch: ruleMatch
            ) {
                reasons.append(wsChange)
            }
        }

        // 5. No change and no high-priority insert -> silently continue current active task!
        if reasons.isEmpty, let active = currentActiveTask {
            return .autoContinueSilently(activeTask: active)
        }

        // 6. Change or high-priority insert detected -> present Smart Per-Cycle Proactive Recommendation Card.
        let promptCandidates = buildCandidates(
            activeTasks: activeTasks,
            input: input,
            ruleMatch: ruleMatch,
            maxCount: input.cyclePromptMaxCandidates,
            respectDailyOrder: true,
            prioritizeChangeReasons: reasons,
            currentActiveTask: currentActiveTask
        )

        return .presentCycleChangePrompt(
            reasons: reasons,
            candidates: promptCandidates,
            currentActiveTask: currentActiveTask,
            highPriorityIDs: highPriorityIDs
        )
    }

    // MARK: - Helpers

    public static func isHighPriorityTask(
        _ task: MemoryHubTaskCandidate,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        let pri = (task.priority ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if pri == "p0" || pri == "urgent" || pri == "high" || pri == "critical" || pri.contains("紧急") || pri.contains("高优") {
            return true
        }
        if task.derivedKind == "blocker" {
            return true
        }
        let assessment = CandidatePriorityRanker.assess(
            CandidatePriorityInput(
                title: task.title,
                nextStep: task.nextStep,
                project: task.project,
                explicitPriority: task.priority,
                personalFocus: task.personalFocus,
                dueDate: task.dueDate,
                derivedKind: task.derivedKind,
                effectiveDateISO: task.effectiveDateISO ?? task.updatedAt,
                referenceDate: referenceDate,
                timeZone: timeZone
            )
        )
        if assessment.tier == .urgentImportant || assessment.tier == .urgent {
            return true
        }
        return false
    }

    private static func identifyHighPriorityTaskIDs(
        _ tasks: [MemoryHubTaskCandidate],
        referenceDate: Date,
        timeZone: TimeZone
    ) -> [String] {
        tasks.filter { isHighPriorityTask($0, referenceDate: referenceDate, timeZone: timeZone) }.map(\.id)
    }

    private static func resolveCurrentActiveTask(
        activeTasks: [MemoryHubTaskCandidate],
        triageState: TaskTriageState,
        previousLocked: LockedCycleIntention?,
        todayKey: String
    ) -> IntentionCandidate? {
        let activeFormal = triageState.activeFormalTodos(onDayKey: todayKey)
        let planForToday = (triageState.dailyPlan?.dayKey == todayKey) ? triageState.dailyPlan : nil

        // 1. Explicit active task set for today (if still not hidden)
        if let plan = planForToday, let activeID = plan.activeTaskID, !activeID.isEmpty {
            let normActive = TaskTriageState.normalizeKey(activeID)
            let isFormal = triageState.isInFormalTodos(id: activeID, taskID: activeID, title: plan.activeTaskLabel, onDayKey: todayKey)
            if let matched = activeTasks.first(where: { TaskTriageState.normalizeKey($0.id) == normActive }),
               !triageState.isCandidateHidden(id: matched.id, taskID: matched.id, title: matched.title, onDayKey: todayKey) {
                return makeCandidate(from: matched, score: 100.0, reason: isFormal ? "今日清单" : "当前队列焦点")
                    .markedAsFormalTodo(isFormal)
            }
            if let label = plan.activeTaskLabel, !label.isEmpty,
               !triageState.isCandidateHidden(id: activeID, taskID: activeID, title: label, onDayKey: todayKey) {
                return IntentionCandidate(
                    id: activeID,
                    taskID: activeID,
                    title: label,
                    shortLabel: nil,
                    reason: isFormal ? "今日清单" : "延续当前焦点",
                    nextStep: nil,
                    project: nil,
                    priority: nil,
                    aliases: [label],
                    source: .custom,
                    score: 95.0,
                    isFormalTodo: isFormal
                )
            }
        }

        // 2. If the previous active task was explicitly completed/archived/snoozed, prompt user to confirm next focus
        if planForToday?.activeTaskWasCleared == true {
            return nil
        }

        // 3. Default to the first uncompleted item in Today's Formal Checklist ("今日清单")
        if let firstFormal = activeFormal.first {
            let formalKey = TaskTriageState.normalizeKey(firstFormal.originTaskID ?? firstFormal.id)
            if let matched = activeTasks.first(where: { TaskTriageState.normalizeKey($0.id) == formalKey }) {
                return makeCandidate(from: matched, score: 100.0, reason: "今日清单").markedAsFormalTodo(true)
            }
            return firstFormal.toIntentionCandidate(score: 100.0)
        }

        // 4. Fallback to previous cycle locked intention when formal checklist is not yet populated
        if let locked = previousLocked {
            if let primary = locked.selectedCandidates.first {
                let candidateID = primary.taskID ?? primary.id
                if !triageState.isCandidateHidden(
                    id: primary.id,
                    taskID: primary.taskID,
                    title: primary.title,
                    shortLabel: primary.shortLabel,
                    onDayKey: todayKey
                ) {
                    if let matched = activeTasks.first(where: {
                        TaskTriageState.normalizeKey($0.id) == TaskTriageState.normalizeKey(candidateID)
                            || $0.title.caseInsensitiveCompare(primary.title) == .orderedSame
                    }) {
                        return makeCandidate(from: matched, score: 98.0, reason: "延续上一轮")
                    }
                    return primary
                }
            } else if let customGoal = locked.customGoalText, !customGoal.isEmpty {
                let customID = "custom:\(TaskTriageState.normalizeKey(customGoal))"
                if !triageState.isCandidateHidden(id: customID, taskID: nil, title: customGoal, onDayKey: todayKey) {
                    return IntentionCandidate(
                        id: customID,
                        taskID: nil,
                        title: customGoal,
                        shortLabel: nil,
                        reason: "延续上一轮",
                        nextStep: nil,
                        project: nil,
                        priority: nil,
                        aliases: [customGoal],
                        source: .custom,
                        score: 95.0
                    )
                }
            }
        }

        return nil
    }

    private static func detectWorkspaceChange(
        activeTask: IntentionCandidate,
        activeTasks: [MemoryHubTaskCandidate],
        signal: WorkspaceRuleSignal,
        ruleMatch: DeterministicTaskRuleMatch?
    ) -> CycleProactiveTriggerReason? {
        let activeIDNorm = TaskTriageState.normalizeKey(activeTask.taskID ?? activeTask.id)
        let activeTitleLower = activeTask.title.lowercased()
        let activeShortLower = activeTask.shortLabel.lowercased()

        // 1. Deterministic rule match points to a DIFFERENT task than current active task.
        if let match = ruleMatch {
            let ruleTargetIDNorm = match.rule.targetTaskID.map { TaskTriageState.normalizeKey($0) }
            let ruleTitleLower = match.rule.targetTaskTitle.lowercased()
            let ruleTagLower = match.rule.targetTaskTag.lowercased()

            let sameByID = ruleTargetIDNorm != nil && ruleTargetIDNorm == activeIDNorm
            let sameByLabel = ruleTitleLower == activeTitleLower
                || ruleTagLower == activeShortLower
                || activeTitleLower.contains(ruleTagLower)
                || ruleTitleLower.contains(activeShortLower)

            if !sameByID && !sameByLabel {
                let wsLabel = signal.primaryContextLabel ?? match.matchedSignal
                return .workspaceChanged(workspaceLabel: wsLabel, suggestedTaskTitle: match.rule.targetTaskTitle)
            }
            return nil
        }

        // 2. Foreground Git repo / workspace name differs from current active task.
        var foregroundTokens: [String] = []
        for repo in signal.gitRepoRoots {
            let name = (repo as NSString).lastPathComponent
            if name.count >= 2 { foregroundTokens.append(name) }
        }
        for ws in signal.workspaceNames where ws.count >= 2 {
            if !foregroundTokens.contains(where: { $0.caseInsensitiveCompare(ws) == .orderedSame }) {
                foregroundTokens.append(ws)
            }
        }

        guard let primaryWS = foregroundTokens.first else {
            return nil
        }

        let activeTaskRecord = activeTasks.first {
            TaskTriageState.normalizeKey($0.id) == activeIDNorm
                || $0.title.caseInsensitiveCompare(activeTask.title) == .orderedSame
        }
        var activeHaystacks = [activeTask.title, activeTask.shortLabel, activeTask.project ?? ""] + activeTask.aliases
        if let rec = activeTaskRecord {
            activeHaystacks.append(rec.project)
            activeHaystacks.append(rec.projectKey)
            activeHaystacks.append(contentsOf: rec.aliases)
        }
        let normActiveHaystacks = activeHaystacks.map { $0.lowercased() }.filter { !$0.isEmpty }
        let primaryLower = primaryWS.lowercased()
        let matchesActive = normActiveHaystacks.contains { h in
            h == primaryLower || h.contains(primaryLower) || (h.count >= 3 && primaryLower.contains(h))
        }
        if matchesActive {
            return nil
        }

        let suggestedTask = activeTasks.first { cand in
            guard TaskTriageState.normalizeKey(cand.id) != activeIDNorm else { return false }
            let fields = ([cand.title, cand.project, cand.projectKey] + cand.aliases).map { $0.lowercased() }
            return fields.contains { f in
                !f.isEmpty && (f == primaryLower || f.contains(primaryLower) || (f.count >= 3 && primaryLower.contains(f)))
            }
        }

        return .workspaceChanged(workspaceLabel: primaryWS, suggestedTaskTitle: suggestedTask?.title)
    }

    private static func buildCandidates(
        activeTasks: [MemoryHubTaskCandidate],
        input: ProactiveCycleEvaluationInput,
        ruleMatch: DeterministicTaskRuleMatch?,
        maxCount: Int,
        respectDailyOrder: Bool,
        prioritizeChangeReasons: [CycleProactiveTriggerReason] = [],
        currentActiveTask: IntentionCandidate? = nil
    ) -> [IntentionCandidate] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = input.timeZone
        let currentHour = cal.component(.hour, from: input.now)
        let todayKey = MemoryHubFreshness.dayKey(for: input.now, timeZone: input.timeZone)

        let dailyOrder: [String] = respectDailyOrder
            ? (input.triageState.dailyPlan?.dayKey == todayKey ? (input.triageState.dailyPlan?.orderedTaskIDs ?? []) : [])
            : []

        let context = CycleIntentionRecommendationContext(
            memoryHubTasks: activeTasks,
            recentHistory: input.recentFocus,
            rhythmMemory: input.rhythmMemory,
            feedbackProfile: input.feedbackProfile,
            currentHour: currentHour,
            activeWorkspaceName: input.workspaceSignal.workspaceNames.first
                ?? input.workspaceSignal.gitRepoRoots.first.map { ($0 as NSString).lastPathComponent },
            recentWorkspaceNames: input.recentFocus.recentWorkspaces.map(\.name),
            currentTaskTag: nil,
            referenceDate: input.now,
            minCandidates: 3,
            maxCandidates: maxCount,
            maxTaskAgeDays: MemoryHubFreshness.defaultMaxAgeDays,
            activeRuleSignal: input.workspaceSignal,
            deterministicRules: input.deterministicRules,
            dailyOrderedTaskIDs: dailyOrder,
            triageState: input.triageState,
            timeZone: input.timeZone
        )

        var candidates = CycleIntentionRecommender.recommend(context: context)

        // Surface any newly inserted high-priority task near the top
        for reason in prioritizeChangeReasons {
            if case let .highPriorityInserted(taskID, _) = reason {
                let normTarget = TaskTriageState.normalizeKey(taskID)
                if let existingIdx = candidates.firstIndex(where: {
                    TaskTriageState.normalizeKey($0.taskID ?? $0.id) == normTarget
                }) {
                    let item = candidates.remove(at: existingIdx)
                    candidates.insert(item, at: 0)
                } else if let task = activeTasks.first(where: { TaskTriageState.normalizeKey($0.id) == normTarget }) {
                    candidates.insert(makeCandidate(from: task, score: 118.0, reason: "新发现高优任务"), at: 0)
                }
            }
        }

        // Surface workspace-change suggested task near the top
        for reason in prioritizeChangeReasons {
            if case let .workspaceChanged(_, suggestedTitle) = reason, let suggestedTitle, !suggestedTitle.isEmpty {
                if let existingIdx = candidates.firstIndex(where: {
                    $0.title.caseInsensitiveCompare(suggestedTitle) == .orderedSame
                }) {
                    let item = candidates.remove(at: existingIdx)
                    candidates.insert(item, at: 0)
                }
            }
        }

        // Ensure deterministic rule target is near top when matched (unless hidden by triage)
        if let match = ruleMatch {
            let ruleTargetID = match.rule.targetTaskID ?? "rule:\(match.rule.id)"
            let ruleTitle = match.rule.targetTaskTitle
            if !input.triageState.isCandidateHidden(
                id: ruleTargetID,
                taskID: match.rule.targetTaskID,
                title: ruleTitle,
                shortLabel: match.rule.targetTaskTag,
                onDayKey: todayKey
            ) {
                if let existingIdx = candidates.firstIndex(where: {
                    ($0.taskID != nil && $0.taskID?.caseInsensitiveCompare(ruleTargetID) == .orderedSame)
                        || $0.title.caseInsensitiveCompare(ruleTitle) == .orderedSame
                }) {
                    let item = candidates.remove(at: existingIdx)
                    candidates.insert(item, at: 0)
                } else {
                    candidates.insert(
                        IntentionCandidate(
                            id: ruleTargetID,
                            taskID: match.rule.targetTaskID,
                            title: ruleTitle,
                            shortLabel: match.rule.targetTaskTag,
                            reason: "命中规则 · \(match.rule.kind.displayLabel)",
                            nextStep: nil,
                            project: match.rule.targetProject,
                            priority: nil,
                            aliases: [match.rule.pattern],
                            source: .activeWorkspace,
                            score: 125.0
                        ),
                        at: 0
                    )
                }
            }
        }

        // Ensure all activeTasks up to maxCount are available for morning planning (Top 5-8)
        if candidates.count < maxCount {
            var seen = Set(candidates.map { TaskTriageState.normalizeKey($0.taskID ?? $0.id) })
            var seenTitles = Set(candidates.map { $0.title.lowercased() })
            for task in activeTasks {
                guard candidates.count < maxCount else { break }
                let key = TaskTriageState.normalizeKey(task.id)
                let titleLower = task.title.lowercased()
                if !seen.contains(key) && !seenTitles.contains(titleLower) {
                    seen.insert(key)
                    seenTitles.insert(titleLower)
                    let reason = task.id.hasPrefix("local:")
                        ? "自建任务"
                        : (input.triageState.isPinned(task.id) ? "已置顶" : "候选任务")
                    candidates.append(makeCandidate(from: task, score: 35.0, reason: reason))
                }
            }
        }

        // Keep current active task visible in change-prompt mode so user can one-click keep it
        if let active = currentActiveTask,
           !input.triageState.isCandidateHidden(
               id: active.id,
               taskID: active.taskID,
               title: active.title,
               shortLabel: active.shortLabel,
               onDayKey: todayKey
           ),
           !candidates.contains(where: {
               TaskTriageState.normalizeKey($0.taskID ?? $0.id) == TaskTriageState.normalizeKey(active.taskID ?? active.id)
                   || $0.title.caseInsensitiveCompare(active.title) == .orderedSame
           }) {
            candidates.append(active)
        }

        // Final safety net: filter any triaged/hidden candidate, deduplicate & cap at maxCount
        var deduped: [IntentionCandidate] = []
        var seenIDs: Set<String> = []
        var seenNormTitles: Set<String> = []
        for c in candidates {
            guard !input.triageState.isCandidateHidden(
                id: c.id,
                taskID: c.taskID,
                title: c.title,
                shortLabel: c.shortLabel,
                onDayKey: todayKey
            ) else {
                continue
            }
            let key = TaskTriageState.normalizeKey(c.taskID ?? c.id)
            let titleNorm = TaskTriageState.normalizeTitleKey(c.title)
            if seenIDs.insert(key).inserted && (titleNorm.isEmpty || seenNormTitles.insert(titleNorm).inserted) {
                deduped.append(c)
            }
            if deduped.count >= maxCount { break }
        }
        return deduped
    }

    private static func makeCandidate(
        from task: MemoryHubTaskCandidate,
        score: Double,
        reason: String
    ) -> IntentionCandidate {
        let source: IntentionCandidateSource = {
            if task.id.hasPrefix("local:") { return .custom }
            if task.isFromDerived { return .memoryHubDerived }
            return .memoryHub
        }()
        return IntentionCandidate(
            id: task.id,
            taskID: task.id,
            title: task.title,
            shortLabel: nil,
            reason: reason,
            nextStep: task.nextStep,
            project: task.project.isEmpty ? nil : task.project,
            priority: task.priority,
            aliases: task.aliases,
            source: source,
            score: score
        )
    }
}
