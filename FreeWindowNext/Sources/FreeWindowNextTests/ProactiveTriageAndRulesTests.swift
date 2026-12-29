import Foundation
import FreeWindowNextCore

func runProactiveTriageAndRulesTests() {
    print("--- Low-Friction P0 Closed Loop: Morning Planner, Smart Per-Cycle, Triage/Undo, Deterministic Rules, 5-7d TTL ---")

    let fm = FileManager.default
    let tmpRoot = fm.temporaryDirectory.appendingPathComponent("fw-p0-triage-rules-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmpRoot) }

    let tz = TimeZone(identifier: "Asia/Shanghai")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz

    func makeDate(_ y: Int, _ m: Int, _ d: Int, _ hour: Int = 10, _ min: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = cal
        comps.timeZone = tz
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = hour
        comps.minute = min
        return comps.date!
    }

    let today = makeDate(2026, 12, 28, 9, 30) // Monday 2026-12-28
    let todayKey = "2026-12-28"
    let tomorrowKey = "2026-12-29"

    func makeCandidate(
        id: String,
        title: String,
        project: String = "Alpha",
        priority: String = "P1",
        updatedAt: String = "2026-12-28T09:00:00+08:00",
        aliases: [String] = [],
        derivedKind: String? = nil
    ) -> MemoryHubTaskCandidate {
        MemoryHubTaskCandidate(
            id: id,
            title: title,
            project: project,
            projectKey: project.lowercased(),
            status: "IN_PROGRESS",
            nextStep: "推进下一步",
            aliases: aliases,
            updatedAt: updatedAt,
            personalFocus: priority == "P0" ? "priority" : "active",
            priority: priority,
            sourceDay: String(updatedAt.prefix(10)),
            dueDate: nil,
            derivedKind: derivedKind,
            derivedDay: derivedKind != nil ? String(updatedAt.prefix(10)) : nil,
            effectiveDateISO: updatedAt
        )
    }

    // =========================================================================
    // 1. Morning Priority & Order Planner: Top 5-8 candidates, reorder, add, edit, 0600 persistence
    // =========================================================================
    let triageURL = tmpRoot.appendingPathComponent("task-triage.json")
    let triageStore = TaskTriageStore(fileURL: triageURL, timeZone: tz)

    let rawTasks: [MemoryHubTaskCandidate] = [
        makeCandidate(id: "t1", title: "FreeWindowNext 架构升级", project: "freewindow-next", priority: "P0", aliases: ["freewindow-next"]),
        makeCandidate(id: "t2", title: "指标看板 SQL 排查", project: "Analytics", priority: "P1", aliases: ["analytics"]),
        makeCandidate(id: "t3", title: "双屏排布体验优化", project: "WindowMgr", priority: "P1"),
        makeCandidate(id: "t4", title: "实验复盘报告撰写", project: "ABExp", priority: "P1"),
        makeCandidate(id: "t5", title: "端侧坐姿算法微调", project: "Posture", priority: "P2"),
        makeCandidate(id: "t6", title: "依赖库安全版本升级", project: "Infra", priority: "P2"),
    ]

    let morningDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: triageStore.loadState(),
            rhythmTip: "上午 9-11 点为深度专注黄金窗，先攻 P0 任务",
            now: today,
            timeZone: tz,
            morningMaxCandidates: 8
        )
    )
    if case let .presentMorningPlanner(candidates, tip, highPriIDs) = morningDecision {
        check("P0-1 Morning Planner triggers on daily first start with Top 5-8 candidates & rhythm tip",
              candidates.count == 6
              && tip == "上午 9-11 点为深度专注黄金窗，先攻 P0 任务"
              && highPriIDs.contains("t1"))
    } else {
        check("P0-1 Morning Planner triggers on daily first start", false)
    }

    // Add custom task, locally edit a read-only MemoryHub task, reorder, and confirm morning plan
    let customTask = triageStore.addCustomTask(title: "客户紧急对齐方案", priority: "P0", pinned: true, insertAtTop: true, now: today)
    triageStore.editTask(taskID: "t2", newTitle: "核心看板 SQL 慢查询修复", newNextStep: "核对索引", now: today)
    let customID = customTask?.id ?? "local:missing"
    triageStore.confirmMorningPlan(
        orderedTaskIDs: [customID, "t2", "t1", "t3"],
        activeTaskID: customID,
        activeTaskLabel: "客户紧急对齐方案",
        seenHighPriorityIDs: [customID, "t1"],
        now: today
    )

    let triageAttrs = try? fm.attributesOfItem(atPath: triageURL.path)
    let triagePerm = (triageAttrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    check("P0-1 task-triage.json persists with strict 0600 permissions", (triagePerm & 0o777) == 0o600)

    let reloadedState = triageStore.loadState()
    let mergedAfterPlan = TaskTriageStore.mergeActiveCandidates(
        memoryHubTasks: rawTasks,
        triageState: reloadedState,
        referenceDate: today,
        timeZone: tz
    )
    check("P0-1 Morning plan preserves custom task, local override, and reordered priority queue",
          mergedAfterPlan.activeCandidates.count >= 4
          && mergedAfterPlan.activeCandidates[0].id == customID
          && mergedAfterPlan.activeCandidates[1].id == "t2"
          && mergedAfterPlan.activeCandidates[1].title == "核心看板 SQL 慢查询修复"
          && mergedAfterPlan.activeCandidates[2].id == "t1"
          && rawTasks[1].title == "指标看板 SQL 排查") // Original MemoryHub struct untouched

    // Manual morning planner reopen works anytime even after today's plan is confirmed
    let manualReopen = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: reloadedState,
            manualMorningPlannerRequest: true,
            now: today.addingTimeInterval(3600),
            timeZone: tz
        )
    )
    if case let .presentMorningPlanner(candidates, _, _) = manualReopen {
        check("P0-1 Manual Morning Planner reopen always opens with confirmed queue order",
              candidates.first?.taskID == customID)
    } else {
        check("P0-1 Manual Morning Planner reopen always opens", false)
    }

    // =========================================================================
    // 2. Smart Per-Cycle Proactive Recommendation: Silent Continuation vs Workspace Change vs High-Pri Insert + Gates
    // =========================================================================
    // Set t1 (freewindow-next) as today's active focus
    triageStore.setActiveTask(taskID: "t1", label: "FreeWindowNext 架构升级", acknowledgeHighPriorityIDs: [customID, "t1"], now: today)

    // 2a. Subsequent cycle with SAME workspace and NO new high-priority insert -> silent continuation
    let noChangeDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: triageStore.loadState(),
            workspaceSignal: WorkspaceRuleSignal(
                gitRepoRoots: ["~/src/freewindow-next"],
                workspaceNames: ["freewindow-next"],
                appName: "Cursor",
                windowTitles: ["AppDelegate.swift — freewindow-next"]
            ),
            now: today.addingTimeInterval(3000),
            timeZone: tz
        )
    )
    if case let .autoContinueSilently(activeTask) = noChangeDecision {
        check("P0-2 Subsequent cycle with no workspace change and no high-pri insert auto-continues silently",
              activeTask.taskID == "t1")
    } else {
        check("P0-2 Subsequent cycle with no change auto-continues silently", false)
    }

    // 2b. StateMachine integration: silent continuation enters .locked with zero overlay popup
    let sm = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
    sm.beginNewCycle(trigger: "break_completed")
    let normalSignals = CycleIntentionTickSignals(
        now: today.addingTimeInterval(3000).timeIntervalSince1970,
        pomodoroPhase: .working,
        workElapsed: 0,
        isMeetingActive: false,
        isManualDND: false,
        isScreenAsleepOrLocked: false,
        isUserPresent: true,
        idleSeconds: 2,
        isBreakOverlayPresented: false,
        isCommsMode: false,
        currentHour: 10
    )
    let silentActions = sm.evaluateProactiveTick(signals: normalSignals) { noChangeDecision }
    let presentedOverlayOnNoChange = silentActions.contains {
        if case .presentOverlay = $0 { return true }
        return false
    }
    check("P0-2 StateMachine locks active task silently without presenting overlay when nothing changed",
          !presentedOverlayOnNoChange && sm.lockedIntention?.selectedCandidates.first?.taskID == "t1")

    // 2c. Foreground workspace switched to another repo -> triggers .workspaceChanged proactive card
    let wsChangedDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: triageStore.loadState(),
            workspaceSignal: WorkspaceRuleSignal(
                gitRepoRoots: ["~/src/analytics"],
                workspaceNames: ["analytics"],
                appName: "Cursor",
                windowTitles: ["query.sql — analytics"]
            ),
            now: today.addingTimeInterval(6000),
            timeZone: tz
        )
    )
    if case let .presentCycleChangePrompt(reasons, candidates, activeTask, _) = wsChangedDecision {
        let hasWSReason = reasons.contains {
            if case .workspaceChanged = $0 { return true }
            return false
        }
        check("P0-2 Workspace change triggers proactive recommendation card with workspaceChanged badge & suggested task",
              hasWSReason && activeTask?.taskID == "t1" && !candidates.isEmpty)
    } else {
        check("P0-2 Workspace change triggers proactive recommendation card", false)
    }

    // 2d. New unacknowledged P0 / blocker task inserted into MemoryHub -> triggers .highPriorityInserted
    let tasksWithNewP0 = rawTasks + [
        makeCandidate(id: "t-urgent-99", title: "线上支付超时紧急止血", project: "Pay", priority: "P0", derivedKind: "blocker")
    ]
    let highPriDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: tasksWithNewP0,
            triageState: triageStore.loadState(),
            workspaceSignal: WorkspaceRuleSignal(
                gitRepoRoots: ["~/src/freewindow-next"],
                workspaceNames: ["freewindow-next"],
                appName: "Cursor"
            ),
            now: today.addingTimeInterval(9000),
            timeZone: tz
        )
    )
    if case let .presentCycleChangePrompt(reasons, candidates, _, _) = highPriDecision {
        let hasHighPri = reasons.contains {
            if case let .highPriorityInserted(taskID, _) = $0 { return taskID == "t-urgent-99" }
            return false
        }
        check("P0-2 Newly discovered unacknowledged P0 task triggers highPriorityInserted card at top",
              hasHighPri && candidates.first?.taskID == "t-urgent-99")
    } else {
        check("P0-2 Newly discovered unacknowledged P0 task triggers highPriorityInserted card", false)
    }

    // 2e. Safety gates: meeting, paused_away (idle>=30), full-day comms mode, postBreakBuffer never pop overlay
    let gatedSM = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
    gatedSM.beginNewCycle(trigger: "post_break")
    let commsSignal = CycleIntentionTickSignals(
        now: 2000, pomodoroPhase: .working, workElapsed: 0,
        isMeetingActive: false, isManualDND: false, isScreenAsleepOrLocked: false,
        isUserPresent: true, idleSeconds: 1, isBreakOverlayPresented: false, isCommsMode: true
    )
    let bufferSignal = CycleIntentionTickSignals(
        now: 2001, pomodoroPhase: .postBreakBuffer, workElapsed: 0,
        isMeetingActive: false, isManualDND: false, isScreenAsleepOrLocked: false,
        isUserPresent: true, idleSeconds: 1, isBreakOverlayPresented: false, isCommsMode: false
    )
    let awaySignal = CycleIntentionTickSignals(
        now: 2002, pomodoroPhase: .working, workElapsed: 0,
        isMeetingActive: false, isManualDND: false, isScreenAsleepOrLocked: false,
        isUserPresent: true, idleSeconds: 35, isBreakOverlayPresented: false, isCommsMode: false
    )
    let meetingSignal = CycleIntentionTickSignals(
        now: 2003, pomodoroPhase: .working, workElapsed: 0,
        isMeetingActive: true, isManualDND: false, isScreenAsleepOrLocked: false,
        isUserPresent: true, idleSeconds: 1, isBreakOverlayPresented: false, isCommsMode: false
    )
    check("P0-2 Safety gates block proactive overlay during comms mode, postBreakBuffer, away, and meeting",
          gatedSM.evaluateProactiveTick(signals: commsSignal) { wsChangedDecision }.isEmpty
          && gatedSM.evaluateProactiveTick(signals: bufferSignal) { wsChangedDecision }.isEmpty
          && gatedSM.evaluateProactiveTick(signals: awaySignal) { wsChangedDecision }.isEmpty
          && gatedSM.evaluateProactiveTick(signals: meetingSignal) { wsChangedDecision }.isEmpty)

    // 2f. Active task completed/cleared -> triggers activeTaskUnavailable on next cycle
    triageStore.markCompleted(taskID: "t1", title: "FreeWindowNext 架构升级", now: today.addingTimeInterval(9500))
    let missingActiveDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: rawTasks,
            triageState: triageStore.loadState(),
            now: today.addingTimeInterval(9600),
            timeZone: tz
        )
    )
    if case let .presentCycleChangePrompt(reasons, _, activeTask, _) = missingActiveDecision {
        check("P0-2 Completed active task triggers activeTaskUnavailable prompt on next cycle",
              reasons.contains(.activeTaskUnavailable) && activeTask == nil)
    } else {
        check("P0-2 Completed active task triggers activeTaskUnavailable prompt", false)
    }

    // =========================================================================
    // 3. Inline Micro-Actions (Complete E / Snooze H / Archive X) + 5-second Undo
    // =========================================================================
    let undoTriageURL = tmpRoot.appendingPathComponent("undo-triage.json")
    let undoStore = TaskTriageStore(fileURL: undoTriageURL, timeZone: tz)
    let t0 = today

    // 3a. Complete (E) + Undo within 5s restores immediately
    let compEntry = undoStore.markCompleted(taskID: "t3", title: "双屏排布体验优化", now: t0)
    check("P0-3 Mark completed hides task immediately and opens 5s Undo window",
          undoStore.loadState().isCompleted("t3")
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(2.5))?.id == compEntry.id)

    let undoneComp = undoStore.undoLastAction(at: t0.addingTimeInterval(3.0))
    check("P0-3 Undo within 5s cleanly reverts completion",
          undoneComp != nil && !undoStore.loadState().isCompleted("t3"))

    // 3b. Snooze Today (H): hidden today, automatically visible tomorrow
    _ = undoStore.snoozeForToday(taskID: "t4", title: "实验复盘报告撰写", now: t0)
    check("P0-3 Snooze today hides on todayKey and automatically reappears next day",
          undoStore.loadState().isSnoozed("t4", onDayKey: todayKey)
          && !undoStore.loadState().isSnoozed("t4", onDayKey: tomorrowKey))

    // 3c. Archive (X): Undo remains available past 5 seconds (unlimited multi-step Undo)
    _ = undoStore.archiveTask(taskID: "t5", title: "端侧坐姿算法微调", reason: "manual", now: t0)
    check("P0-3 Archive takes effect immediately and Undo stays valid past 5 seconds",
          undoStore.loadState().isArchived("t5")
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(4.9)) != nil
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(5.1)) != nil
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(7200)) != nil)
    _ = undoStore.undoLastAction(at: t0.addingTimeInterval(7200))
    _ = undoStore.archiveTask(taskID: "t5", title: "端侧坐姿算法微调", reason: "manual", now: t0, recordUndo: false)
    check("P0-3 Re-archived task remains archived",
          undoStore.loadState().isArchived("t5"))

    // 3d. Archiving custom task via X hides it cleanly and Undo within 5s restores it
    let tempCustom = undoStore.addCustomTask(title: "临时评审准备", priority: "P1", pinned: true, now: t0)!
    _ = undoStore.archiveTask(taskID: tempCustom.id, title: tempCustom.title, reason: "manual", now: t0.addingTimeInterval(10))
    let customSearchableWhileArchived = TaskTriageStore.buildSearchableTasks(
        memoryHubTasks: [],
        triageState: undoStore.loadState(),
        referenceDate: t0.addingTimeInterval(11),
        timeZone: tz
    )
    check("P0-3 Archive (X) on custom task hides from active pool while staying searchable",
          undoStore.loadState().isArchived(tempCustom.id)
          && undoStore.loadState().isHiddenFromActivePool(tempCustom.id, onDayKey: todayKey)
          && customSearchableWhileArchived.contains(where: { $0.id == tempCustom.id && $0.status == .archivedManual }))
    _ = undoStore.undoLastAction(at: t0.addingTimeInterval(12))
    check("P0-3 Undo within 5s restores archived custom task",
          !undoStore.loadState().isArchived(tempCustom.id)
          && undoStore.loadState().isPinned(tempCustom.id)
          && undoStore.loadState().customTasks.contains(where: { $0.id == tempCustom.id }))

    // =========================================================================
    // 4. Deterministic Local Rules (~/.freewindow/task-rules.json, 0600) & AutoTaskTagger Short-Circuit
    // =========================================================================
    let rulesURL = tmpRoot.appendingPathComponent("task-rules.json")
    let rulesStore = TaskRulesStore(fileURL: rulesURL)

    let ruleAppTitle = DeterministicTaskRule(
        kind: .appTitleKeyword,
        pattern: "PR Review",
        appName: "Google Chrome",
        targetTaskID: "t-app",
        targetTaskTag: "代码评审",
        targetTaskTitle: "代码 PR Review"
    )
    let ruleDomain = DeterministicTaskRule(
        kind: .urlDomain,
        pattern: "https://github.com/betterxys/freeWindow?token=super_secret_xyz#diff",
        targetTaskID: "t-domain",
        targetTaskTag: "仓库协作",
        targetTaskTitle: "GitHub 仓库协作"
    )
    let ruleDir = DeterministicTaskRule(
        kind: .projectDirectory,
        pattern: "/Users/tester/src/freewindow-next/Sources",
        targetTaskID: "t-dir",
        targetTaskTag: "源码开发",
        targetTaskTitle: "Sources 目录开发"
    )
    let ruleGit = DeterministicTaskRule(
        kind: .gitRepoRoot,
        pattern: "/Users/tester/src/freewindow-next",
        targetTaskID: "t-git",
        targetTaskTag: "FW迭代",
        targetTaskTitle: "FreeWindowNext 核心迭代"
    )

    rulesStore.upsert(ruleAppTitle, now: today)
    rulesStore.upsert(ruleDomain, now: today)
    rulesStore.upsert(ruleDir, now: today)
    rulesStore.upsert(ruleGit, now: today)

    let ruleAttrs = try? fm.attributesOfItem(atPath: rulesURL.path)
    let rulePerm = (ruleAttrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    let savedRules = rulesStore.loadRules()
    let rawRulesJSON = (try? String(contentsOf: rulesURL, encoding: .utf8)) ?? ""
    check("P0-4 task-rules.json enforces 0600 permissions and strips raw username & URL token",
          (rulePerm & 0o777) == 0o600
          && savedRules.count == 4
          && !rawRulesJSON.contains("/Users/danneel")
          && !rawRulesJSON.contains("super_secret_xyz")
          && savedRules.contains(where: { $0.kind == .gitRepoRoot && $0.pattern == "~/src/freewindow-next" })
          && savedRules.contains(where: { $0.kind == .urlDomain && $0.pattern == "github.com/betterxys/freewindow" }))

    // Strict tier precedence: Git repo root > project directory > URL/domain > app + title keyword
    let allSignalsPresent = WorkspaceRuleSignal(
        gitRepoRoots: ["/Users/tester/src/freewindow-next"],
        projectDirectories: ["/Users/tester/src/freewindow-next/Sources/Core"],
        urlDomains: ["https://github.com/betterxys/freeWindow/pulls"],
        appName: "Google Chrome",
        windowTitles: ["PR Review #42 - github.com"]
    )
    let m1 = DeterministicTaskRuleMatcher.match(rules: savedRules, signal: allSignalsPresent)
    check("P0-4 Priority Tier 1: gitRepoRoot beats projectDirectory, urlDomain, and app+title",
          m1?.rule.kind == .gitRepoRoot && m1?.rule.targetTaskTag == "FW迭代")

    let dirAndBelow = WorkspaceRuleSignal(
        gitRepoRoots: [],
        projectDirectories: ["~/src/freewindow-next/Sources/App"],
        urlDomains: ["github.com/betterxys/freeWindow"],
        appName: "Google Chrome",
        windowTitles: ["PR Review #42"]
    )
    let m2 = DeterministicTaskRuleMatcher.match(rules: savedRules, signal: dirAndBelow)
    check("P0-4 Priority Tier 2: projectDirectory beats urlDomain and app+title",
          m2?.rule.kind == .projectDirectory && m2?.rule.targetTaskTag == "源码开发")

    let domainAndBelow = WorkspaceRuleSignal(
        gitRepoRoots: [],
        projectDirectories: [],
        urlDomains: ["https://github.com/betterxys/freeWindow/issues/1"],
        appName: "Google Chrome",
        windowTitles: ["PR Review #42"]
    )
    let m3 = DeterministicTaskRuleMatcher.match(rules: savedRules, signal: domainAndBelow)
    check("P0-4 Priority Tier 3: urlDomain beats app+title",
          m3?.rule.kind == .urlDomain && m3?.rule.targetTaskTag == "仓库协作")

    let appTitleOnly = WorkspaceRuleSignal(
        gitRepoRoots: [],
        projectDirectories: [],
        urlDomains: [],
        appName: "Google Chrome",
        windowTitles: ["PR Review Checklist"]
    )
    let m4 = DeterministicTaskRuleMatcher.match(rules: savedRules, signal: appTitleOnly)
    check("P0-4 Priority Tier 4: app+title keyword matches accurately and generic app-only rule is rejected",
          m4?.rule.kind == .appTitleKeyword && m4?.rule.targetTaskTag == "代码评审"
          && !DeterministicTaskRule(kind: .appTitleKeyword, pattern: "", appName: "Google Chrome", targetTaskTag: "浏览").isValid)

    // AutoTaskTagger short-circuits deterministic rule BEFORE hy4 LLM inference (zero network call)
    let segWithRule = TaskSegmentSnapshot(
        appSeconds: ["Cursor": 1800],
        windowTitleKeywords: ["AppDelegate"],
        workspaceNames: ["freewindow-next"],
        memoryHubCandidates: rawTasks,
        gitRepoRoots: ["/Users/tester/src/freewindow-next"],
        deterministicRules: savedRules,
        durationSeconds: 1800
    )
    let tagSemaphore = DispatchSemaphore(value: 0)
    var ruleTagResult: AutoTaskTagResult?
    AutoTaskTagger.tagSegment(
        snapshot: segWithRule,
        baseURL: "https://unreachable.invalid/v1",
        model: "hy4",
        apiKey: "sk-dummy-must-not-be-called",
        timeoutSeconds: 2.0,
        callbackQueue: DispatchQueue.global()
    ) { res in
        ruleTagResult = res
        tagSemaphore.signal()
    }
    _ = tagSemaphore.wait(timeout: .now() + 1.0)
    check("P0-4 AutoTaskTagger deterministic rule outranks hy4 LLM and skips network call completely",
          ruleTagResult?.source == "deterministic_rule"
          && ruleTagResult?.usedAI == false
          && ruleTagResult?.tag == "FW迭代"
          && ruleTagResult?.latencyMs == 0
          && (ruleTagResult?.tagMatchSource.hasPrefix("deterministic_rule:") == true))

    // Rule hit count & deletion
    if let gitRuleID = savedRules.first(where: { $0.kind == .gitRepoRoot })?.id {
        rulesStore.recordHit(id: gitRuleID)
        let afterHit = rulesStore.loadRules().first(where: { $0.id == gitRuleID })?.hitCount ?? 0
        let deleted = rulesStore.delete(id: gitRuleID)
        check("P0-4 TaskRulesStore records hits and deletes rules cleanly",
              afterHit == 1 && deleted && rulesStore.loadRules().count == 3)
    } else {
        check("P0-4 TaskRulesStore records hits and deletes rules cleanly", false)
    }

    // =========================================================================
    // 5. 5-Workday / 7-Calendar-Day TTL Auto-Decay + Pinned/Workspace Exemption + QuickSwitcher Recall
    // =========================================================================
    let ttlURL = tmpRoot.appendingPathComponent("ttl-triage.json")
    let ttlStore = TaskTriageStore(fileURL: ttlURL, timeZone: tz)
    // Reference: Monday 2026-12-28
    // 8 calendar days / 6 workdays old -> 2026-12-20 (should auto-decay if unpinned & no active signal)
    // 3 workdays old -> 2026-12-23 (should stay active)
    let staleUnpinned = makeCandidate(id: "stale-1", title: "十天前旧调研草稿", project: "OldProj", priority: "P2", updatedAt: "2026-12-18T10:00:00+08:00")
    let stalePinned = makeCandidate(id: "stale-pinned", title: "置顶长期战略项目", project: "Strategy", priority: "P1", updatedAt: "2026-12-15T10:00:00+08:00")
    let staleActiveWS = makeCandidate(id: "stale-ws", title: "老项目但当前正在写代码", project: "legacy-repo", priority: "P2", updatedAt: "2026-12-15T10:00:00+08:00", aliases: ["legacy-repo"])
    let freshTask = makeCandidate(id: "fresh-1", title: "本周核心交付", project: "Core", priority: "P1", updatedAt: "2026-12-24T10:00:00+08:00")

    ttlStore.togglePin(taskID: "stale-pinned", now: today)

    let ttlCandidates = [staleUnpinned, stalePinned, staleActiveWS, freshTask]
    let decayEval = TaskTriageStore.mergeActiveCandidates(
        memoryHubTasks: ttlCandidates,
        triageState: ttlStore.loadState(),
        activeWorkspaceNames: ["legacy-repo"],
        applyTTLDecay: true,
        referenceDate: today,
        timeZone: tz
    )
    let activeIDs = Set(decayEval.activeCandidates.map(\.id))
    let autoArchivedIDs = Set(decayEval.autoArchivedCandidates.map(\.id))
    check("P0-5 Unpinned >=5 workdays/7d stale candidate auto-decays out of active pool while pinned, active-workspace, and fresh tasks survive",
          autoArchivedIDs.contains("stale-1")
          && !activeIDs.contains("stale-1")
          && activeIDs.contains("stale-pinned")
          && activeIDs.contains("stale-ws")
          && activeIDs.contains("fresh-1"))

    // Persist TTL auto-archive locally and verify QuickSwitcher can still search & recall it
    ttlStore.persistTTLAutoArchived(decayEval.autoArchivedCandidates, now: today)
    let searchable = TaskTriageStore.buildSearchableTasks(
        memoryHubTasks: ttlCandidates,
        triageState: ttlStore.loadState(),
        activeWorkspaceNames: ["legacy-repo"],
        referenceDate: today,
        timeZone: tz
    )
    let recalledEntry = searchable.first(where: { $0.id == "stale-1" })
    check("P0-5 TTL auto-archived task remains searchable in QuickSwitcher with archivedTTL status",
          recalledEntry != nil && recalledEntry?.status == .archivedTTL)

    // User recalls it via QuickSwitcher -> restored & adoption timestamp refreshed -> re-enters active pool
    ttlStore.restoreTask(taskID: "stale-1", now: today)
    let afterRecall = TaskTriageStore.mergeActiveCandidates(
        memoryHubTasks: ttlCandidates,
        triageState: ttlStore.loadState(),
        activeWorkspaceNames: ["legacy-repo"],
        applyTTLDecay: true,
        referenceDate: today,
        timeZone: tz
    )
    check("P0-5 Recalling TTL-archived task from QuickSwitcher restores it into active pool",
          afterRecall.activeCandidates.contains(where: { $0.id == "stale-1" }))

    // =========================================================================
    // 6. Direction B Native Warm Card Layout Tokens, Unclipped Heights & Positioning
    // =========================================================================
    check("Direction B locks spacious widths (morning 620pt, cycle prompt 560pt) and concentric radii 14pt -> 8pt",
          OverlayDirectionBLayout.panelWidth(isMorningPlanner: true) == 620
          && OverlayDirectionBLayout.panelWidth(isMorningPlanner: false) == 560
          && OverlayDirectionBLayout.outerCornerRadius == 14
          && OverlayDirectionBLayout.rowHighlightCornerRadius == 8
          && OverlayDirectionBLayout.outerCornerRadius - OverlayDirectionBLayout.rowHorizontalInset
              == OverlayDirectionBLayout.rowHighlightCornerRadius
          && OverlayDirectionBLayout.titleFontSize == 16
          && OverlayDirectionBLayout.rowFontSize >= 14.5
          && OverlayDirectionBLayout.rowHeight >= 42
          && OverlayDirectionBLayout.circleDiameter == 18
          && OverlayDirectionBLayout.panelHorizontalPadding == 20)

    // Verify 1 / 3 / 5 / 8 / 12 items in BOTH Morning Planner and Cycle Prompt modes
    let standardScreenH: CGFloat = 1040
    for isMorning in [true, false] {
        let modeName = isMorning ? "Morning" : "CyclePrompt"
        let expectedWidth: CGFloat = isMorning ? 620 : 560
        for count in [1, 3, 5, 8] {
            let m = OverlayDirectionBLayout.computeMetrics(
                isMorningPlanner: isMorning,
                itemCount: count,
                hasSubtitle: !isMorning,
                maxAvailableScreenHeight: standardScreenH
            )
            let minRequiredListH = CGFloat(count) * OverlayDirectionBLayout.rowHeight
                + CGFloat(max(0, count - 1)) * OverlayDirectionBLayout.rowSpacing
            check("Direction B \(modeName) \(count) items expands completely with zero clipping and no scrollbar",
                  m.panelWidth == expectedWidth
                  && !m.needsListScroll
                  && m.listViewportHeight >= minRequiredListH
                  && m.listViewportHeight == m.listContentHeight
                  && m.panelHeight == ceil(m.headerHeight + m.listViewportHeight + m.addSectionHeight + m.footerHeight))
        }

        // 12 items (> 8) caps list viewport at 8 rows and enables internal scrolling
        let m12 = OverlayDirectionBLayout.computeMetrics(
            isMorningPlanner: isMorning,
            itemCount: 12,
            hasSubtitle: !isMorning,
            maxAvailableScreenHeight: standardScreenH
        )
        let m8 = OverlayDirectionBLayout.computeMetrics(
            isMorningPlanner: isMorning,
            itemCount: 8,
            hasSubtitle: !isMorning,
            maxAvailableScreenHeight: standardScreenH
        )
        check("Direction B \(modeName) 12 items activates smooth internal scrolling at 8-row viewport cap",
              m12.needsListScroll
              && m12.listViewportHeight == m8.listViewportHeight
              && m12.listContentHeight > m12.listViewportHeight
              && m12.panelHeight == m8.panelHeight)
    }

    // Verify target visual proportions for 5 items (380-420pt) and 8 items (520-560pt)
    let cycle5 = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: false,
        itemCount: 5,
        hasSubtitle: true,
        maxAvailableScreenHeight: standardScreenH
    )
    let morning8 = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: true,
        itemCount: 8,
        hasSubtitle: false,
        maxAvailableScreenHeight: standardScreenH
    )
    let morning8WithTip = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: true,
        itemCount: 8,
        hasSubtitle: true,
        maxAvailableScreenHeight: standardScreenH
    )
    check("Direction B 5-item card lands comfortably in 380-420pt and 8-item card lands in 520-560pt",
          cycle5.panelHeight >= 380 && cycle5.panelHeight <= 420
          && morning8.panelHeight >= 520 && morning8.panelHeight <= 560
          && morning8WithTip.panelHeight >= 520 && morning8WithTip.panelHeight <= 560)

    // Verify expanding rules drawer increases total panel height cleanly without squashing the task list
    let collapsedDrawer = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: true,
        itemCount: 5,
        hasSubtitle: false,
        isRulesDrawerExpanded: false,
        savedRuleCount: 3,
        maxAvailableScreenHeight: standardScreenH
    )
    let expandedDrawer = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: true,
        itemCount: 5,
        hasSubtitle: false,
        isRulesDrawerExpanded: true,
        savedRuleCount: 3,
        maxAvailableScreenHeight: standardScreenH
    )
    check("Direction B expanding rules drawer increments panel height cleanly without squeezing list rows",
          expandedDrawer.rulesDrawerHeight > 0
          && expandedDrawer.panelHeight == collapsedDrawer.panelHeight + expandedDrawer.rulesDrawerHeight
          && expandedDrawer.listViewportHeight == collapsedDrawer.listViewportHeight
          && !expandedDrawer.needsListScroll)

    let screenRect = CGRect(x: 0, y: 0, width: 1728, height: 1080)
    let upperFrame = OverlayDirectionBLayout.centeredUpperFrame(
        panelWidth: OverlayDirectionBLayout.morningPanelWidth,
        panelHeight: morning8.panelHeight,
        visibleScreenFrame: screenRect
    )
    check("Direction B places overlay horizontally centered in upper-middle band within screen bounds",
          abs(upperFrame.midX - screenRect.midX) <= 1.0
          && upperFrame.width == 620
          && upperFrame.height == morning8.panelHeight
          && upperFrame.maxY < screenRect.maxY - 100
          && upperFrame.minY >= 24)

    let smallScreen = CGRect(x: -1280, y: 0, width: 500, height: 420)
    let clampedFrame = OverlayDirectionBLayout.centeredUpperFrame(
        panelWidth: OverlayDirectionBLayout.morningPanelWidth,
        panelHeight: 620,
        visibleScreenFrame: smallScreen
    )
    check("Direction B clamps gracefully on compact or negative-coord external displays",
          clampedFrame.minX >= smallScreen.minX + 24
          && clampedFrame.maxX <= smallScreen.maxX - 24
          && clampedFrame.minY >= smallScreen.minY + 24
          && clampedFrame.maxY <= smallScreen.maxY - 24)

    let calmReason = OverlayDirectionBLayout.calmTriggerReasonText(for: [
        .workspaceChanged(workspaceLabel: "freewindow-next", suggestedTaskTitle: "新任务"),
        .highPriorityInserted(taskID: "p0-1", taskTitle: "线上告警核对"),
    ])
    check("Direction B calm trigger reason formats cleanly without exclamation marks or emoji",
          calmReason == "工作区变化 · 高优插入"
          && !(calmReason?.contains("!") ?? true)
          && !(calmReason?.contains("！") ?? true))

    // =========================================================================
    // 7. Archive All Candidate Sources, Cross-Source Canonical Title Filtering,
    //    Active Focus Clearing & 5s Undo Restoration
    // =========================================================================
    let allSourcesURL = tmpRoot.appendingPathComponent("triage-all-sources.json")
    let allSourcesStore = TaskTriageStore(fileURL: allSourcesURL, timeZone: tz)
    let archiveNow = Date(timeIntervalSince1970: 1_798_424_000) // 2026-12-28T10:13:20+08:00

    let memPrimary = makeCandidate(id: "mem-alpha", title: "核心架构评审", project: "Alpha", priority: "P1")
    let memDerived = makeCandidate(id: "derived-beta", title: "性能基线补齐", project: "Beta", priority: "P2", derivedKind: "daily_todo")
    let customLocal = allSourcesStore.addCustomTask(title: "自建季度复盘清单", now: archiveNow)!

    let wsRule = DeterministicTaskRule(
        id: "rule-ws-gamma",
        kind: .projectDirectory,
        pattern: "/tmp/gamma-repo",
        targetTaskID: "rule-target-gamma",
        targetTaskTag: "网关改造",
        targetTaskTitle: "规则目标网关改造",
        targetProject: "Gamma",
        createdAtISO: "2026-12-28T08:00:00+08:00"
    )

    let confirmedFocusItem = RecentConfirmedFocusItem(
        taskID: nil,
        label: "近期锁定主线",
        count: 3,
        lastDay: "2026-12-28",
        isCustomGoal: false
    )

    let lockedFirst = LockedCycleIntention(
        decisionKind: .selected,
        selectedCandidates: [
            IntentionCandidate(
                id: "tag:近期锁定主线",
                taskID: nil,
                title: "近期锁定主线",
                shortLabel: nil,
                reason: "上次确认的专注任务",
                nextStep: nil,
                project: nil,
                priority: nil,
                aliases: ["近期锁定主线"],
                source: .userConfirmedFocus,
                score: 110.0
            )
        ],
        customGoalText: nil,
        lockedAt: archiveNow.timeIntervalSince1970 - 1800
    )

    let allSourcesHistory = RecentFocusHistorySnapshot(
        lastCycleTaskID: nil,
        lastCycleTag: "近期锁定主线",
        recentMinutesByTaskID: [:],
        recentMinutesByTag: ["高频日志任务": 40.0],
        recentTags: [RecentFocusTagStat(tag: "高频日志任务", minutes: 40.0, sessions: 3)],
        confirmedLastCycleTaskID: nil,
        confirmedLastCycleTag: "近期锁定主线",
        confirmedFocusItems: [confirmedFocusItem],
        recentWorkspaces: [RecentWorkspaceStat(name: "delta-workspace", hits: 4, lastDay: "2026-12-28")],
        hasConfirmationTracking: true
    )

    let allSourcesRhythm = RhythmMemorySnapshot(
        generatedAt: "2026-12-28T09:00:00+08:00",
        projectTimeBill: [
            RhythmProjectBillItem(tag: "节律账单条目", minutes: 35.0, sessions: 2, sharePct: 35.0)
        ]
    )

    func buildAllSourcesCandidates(
        triageState: TaskTriageState,
        previousLocked: LockedCycleIntention?
    ) -> [IntentionCandidate] {
        let input = ProactiveCycleEvaluationInput(
            memoryHubTasks: [memPrimary, memDerived],
            triageState: triageState,
            deterministicRules: [wsRule],
            workspaceSignal: WorkspaceRuleSignal(
                gitRepoRoots: ["/tmp/gamma-repo"],
                projectDirectories: ["/tmp/gamma-repo"],
                workspaceNames: ["gamma-repo"],
                appName: "Cursor",
                windowTitles: ["gamma-repo — main.swift"]
            ),
            recentFocus: allSourcesHistory,
            rhythmMemory: allSourcesRhythm,
            currentCycleLockedIntention: previousLocked,
            manualMorningPlannerRequest: true,
            now: archiveNow,
            timeZone: tz,
            morningMaxCandidates: 8
        )
        let decision = ProactiveCyclePlanner.evaluateCycleStart(input)
        switch decision {
        case .presentMorningPlanner(let candidates, _, _):
            return candidates
        case .presentCycleChangePrompt(_, let candidates, _, _):
            return candidates
        case .autoContinueSilently(let active):
            return [active]
        }
    }

    let initialAll = buildAllSourcesCandidates(
        triageState: allSourcesStore.loadState(),
        previousLocked: lockedFirst
    )
    check("All-sources initial morning list includes userConfirmedFocus, ruleMatch, memoryHub, derived, and custom",
          initialAll.contains(where: { $0.title == "近期锁定主线" })
          && initialAll.contains(where: { $0.title == "规则目标网关改造" })
          && initialAll.contains(where: { $0.title == "核心架构评审" })
          && initialAll.contains(where: { $0.title == "性能基线补齐" })
          && initialAll.contains(where: { $0.title == "自建季度复盘清单" }))

    // 7a. Archive #1 userConfirmedFocus (which is also the active locked focus) + clear locked focus
    let archiveSM = CycleIntentionStateMachine(config: CycleIntentionGateConfig())
    let topFocusCand = initialAll.first(where: { $0.title == "近期锁定主线" })!
    _ = archiveSM.autoContinueSilently(
        candidate: topFocusCand,
        at: archiveNow.timeIntervalSince1970 - 1790,
        trigger: "morning",
        fallbackTaskTag: "近期锁定主线"
    )
    let prevLockedSnap = archiveSM.lockedIntention
    let prevLastLockedSnap = archiveSM.lastLockedIntention

    let topUndo = allSourcesStore.archiveTask(
        taskID: topFocusCand.taskID ?? topFocusCand.id,
        title: topFocusCand.title,
        reason: "manual",
        now: archiveNow
    )
    let didClearLocked = archiveSM.clearLockedFocusIfMatching(
        taskID: topFocusCand.taskID ?? topFocusCand.id,
        title: topFocusCand.title,
        shortLabel: topFocusCand.shortLabel
    )
    let afterArchiveTop = buildAllSourcesCandidates(
        triageState: allSourcesStore.loadState(),
        previousLocked: archiveSM.lastLockedIntention
    )
    let afterArchiveTopEvenWithStaleLocked = buildAllSourcesCandidates(
        triageState: allSourcesStore.loadState(),
        previousLocked: lockedFirst
    )
    check("Archiving userConfirmedFocus #1 item removes it immediately, clears active locked focus, and never bounces back even if stale previousLocked still references it",
          topUndo != nil
          && didClearLocked
          && archiveSM.lockedIntention == nil
          && archiveSM.lastLockedIntention == nil
          && !afterArchiveTop.contains(where: { $0.title == "近期锁定主线" })
          && !afterArchiveTopEvenWithStaleLocked.contains(where: { $0.title == "近期锁定主线" }))

    // 7b. 5-second Undo restores BOTH the archived candidate into the list AND the locked active focus
    let undoneTop = allSourcesStore.undoLastAction(at: archiveNow.addingTimeInterval(2.5))
    archiveSM.restoreLockedFocus(previousLocked: prevLockedSnap, previousLastLocked: prevLastLockedSnap)
    let afterUndoTop = buildAllSourcesCandidates(
        triageState: allSourcesStore.loadState(),
        previousLocked: archiveSM.lastLockedIntention
    )
    check("5s Undo restores archived userConfirmedFocus candidate back to list and restores locked focus",
          undoneTop?.id == topUndo?.id
          && archiveSM.lockedIntention?.selectedCandidates.first?.title == "近期锁定主线"
          && afterUndoTop.contains(where: { $0.title == "近期锁定主线" }))

    // Re-archive userConfirmedFocus permanently, then simulate user pressing X on EVERY remaining surfaced candidate
    // across all sources (userConfirmedFocus, ruleMatch, memoryHub, derived, custom, activeWorkspace, recentFocusLog, rhythmBill)
    _ = allSourcesStore.archiveTask(taskID: topFocusCand.taskID ?? topFocusCand.id, title: topFocusCand.title, reason: "manual", now: archiveNow)
    var archivedSources = Set<IntentionCandidateSource>([topFocusCand.source])
    var archivedTitles = Set<String>([topFocusCand.title])
    var archiveSteps = 0
    while archiveSteps < 20 {
        let remaining = buildAllSourcesCandidates(
            triageState: allSourcesStore.loadState(),
            previousLocked: lockedFirst
        )
        guard let next = remaining.first else { break }
        archivedSources.insert(next.source)
        archivedTitles.insert(next.title)
        _ = allSourcesStore.archiveTask(
            taskID: next.taskID ?? next.id,
            title: next.title,
            reason: "manual",
            now: archiveNow
        )
        archiveSteps += 1
    }

    let reloadedStore = TaskTriageStore(fileURL: allSourcesURL, timeZone: tz)
    let afterArchiveAll = buildAllSourcesCandidates(
        triageState: reloadedStore.loadState(),
        previousLocked: lockedFirst
    )
    check("Archiving every source (userConfirmedFocus, ruleMatch, memoryHub, derived, custom, activeWorkspace, recentFocusLog, rhythmBill) leaves zero resurrected items across reload",
          archiveSteps < 20
          && afterArchiveAll.isEmpty
          && archivedSources.contains(.userConfirmedFocus)
          && archivedSources.contains(.memoryHub)
          && archivedSources.contains(.activeWorkspace)
          && archivedSources.contains(.recentFocusLog)
          && archivedSources.contains(.rhythmBill)
          && archivedTitles.contains("自建季度复盘清单")
          && archivedTitles.contains("核心架构评审")
          && archivedTitles.contains("性能基线补齐")
          && archivedTitles.contains("规则目标网关改造")
          && archivedTitles.contains("高频日志任务")
          && archivedTitles.contains("节律账单条目"))

    // 7c. Cross-source canonical title filtering: archiving tag:跨源测试任务 also blocks ws:/mem:/rule: with same normalized title
    let crossURL = tmpRoot.appendingPathComponent("triage-cross-source.json")
    let crossStore = TaskTriageStore(fileURL: crossURL, timeZone: tz)
    _ = crossStore.archiveTask(taskID: "tag:跨源测试任务", title: "  跨源测试任务  ", reason: "manual", now: archiveNow)
    let crossState = crossStore.loadState()
    check("Cross-source normalized title matching blocks same task resurfacing under ws:, mem:, or rule: dynamic IDs",
          crossState.isCandidateHidden(id: "ws:跨源测试任务", taskID: nil, title: "跨源测试任务", onDayKey: "2026-12-28")
          && crossState.isCandidateHidden(id: "mem-999", taskID: "mem-999", title: "跨源测试任务", onDayKey: "2026-12-28")
          && crossState.isCandidateHidden(id: "rule:r1", taskID: nil, title: "跨源测试任务", onDayKey: "2026-12-28"))

    // 7d. QuickSwitcher can still find archived MemoryHub task and restoreTask(taskID:title:) un-hides cross-source records too
    let qsSearch = TaskTriageStore.buildSearchableTasks(
        memoryHubTasks: [memPrimary, memDerived],
        triageState: reloadedStore.loadState(),
        activeWorkspaceNames: [],
        referenceDate: archiveNow,
        timeZone: tz
    )
    check("Manually archived MemoryHub task remains searchable in QuickSwitcher for on-demand recall",
          qsSearch.contains(where: { $0.id == "mem-alpha" && $0.status == .archivedManual }))

    crossStore.restoreTask(taskID: "mem-999", title: "跨源测试任务", now: archiveNow)
    let restoredCrossState = crossStore.loadState()
    check("Restoring a task by title clears cross-source archived records so it can cleanly re-enter active pool",
          !restoredCrossState.isCandidateHidden(id: "tag:跨源测试任务", taskID: nil, title: "跨源测试任务", onDayKey: "2026-12-28")
          && !restoredCrossState.isCandidateHidden(id: "mem-999", taskID: "mem-999", title: "跨源测试任务", onDayKey: "2026-12-28"))

    // =========================================================================
    // 8. Dual-Section Separation ("今日清单" vs "候选推荐"), Zero Auto-Backfill,
    //    Promote + 5s Undo, Importance × Urgency Ranker & Dual-Section Layout
    // =========================================================================

    // 8a. CandidatePriorityRanker Importance × Urgency four-quadrant & noise-sinking matrix
    let rankRef = makeDate(2026, 12, 28, 10, 0) // Monday 2026-12-28
    let aUrgentImp = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "12-28 线上故障止血并推动核心服务推全合版",
            explicitPriority: "P0",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aDueSoonImp = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "实验方案评审与验收对齐",
            explicitPriority: "P1",
            dueDate: "2026-12-30",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aCrossYearDate = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "01-07 季度核心里程碑验收汇报",
            explicitPriority: "P1",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aImportantOnly = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "核心架构重构与性能压测补齐 #1042",
            explicitPriority: "P1",
            effectiveDateISO: "2026-12-24T10:00:00+08:00",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aUrgentOnly = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "明天确认回滚脚本配置",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aNormal = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "整理本地开发脚本说明",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aVague = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "方向目前未定，以后再说先放着观望",
            effectiveDateISO: "2026-12-22T10:00:00+08:00",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aChatter1 = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "确实没问题",
            referenceDate: rankRef,
            timeZone: tz
        )
    )
    let aChatter2 = CandidatePriorityRanker.assess(
        CandidatePriorityInput(
            title: "好的收到",
            referenceDate: rankRef,
            timeZone: tz
        )
    )

    check("Ranker classifies urgent+important deliverables as .urgentImportant with calm badge",
          aUrgentImp.tier == .urgentImportant
          && aUrgentImp.tier.calmBadgeText == "重要紧急"
          && aUrgentImp.daysUntilDeadline == 0
          && aDueSoonImp.tier == .urgentImportant
          && aDueSoonImp.daysUntilDeadline == 2)

    check("Ranker parses cross-year MM-DD (01-07 relative to 2026-12-28 -> 2027-01-07, +10 days)",
          aCrossYearDate.matchedDeadlineDayKey == "2027-01-07"
          && aCrossYearDate.daysUntilDeadline == 10
          && aCrossYearDate.tier == .important)

    check("Ranker distinguishes Important-only, Urgent-only, Normal, Vague deferral, and Chatter fragments",
          aImportantOnly.tier == .important && aImportantOnly.tier.calmBadgeText == "重要"
          && aUrgentOnly.tier == .urgent && aUrgentOnly.tier.calmBadgeText == "紧急"
          && aNormal.tier == .normal && aNormal.tier.calmBadgeText == nil
          && aVague.tier == .low && aVague.tier.calmBadgeText == nil
          && aChatter1.tier == .low && aChatter1.isNoiseFragment
          && aChatter2.tier == .low && aChatter2.isNoiseFragment)

    // 8b. Dual-section isolation, zero silent auto-backfill, promote + 5s Undo, and Importance × Urgency ordering
    let dualURL = tmpRoot.appendingPathComponent("triage-dual-section.json")
    // Verify backward-compatible decoding of legacy v1 JSON without `formalTodos`
    let legacyV1JSON = """
    {"schemaVersion":1,"updatedAtISO":"2026-12-28T08:00:00+08:00","completed":{},"snoozed":{},"archived":{},"pinnedIDs":[],"customTasks":[],"overrides":{},"lastAdoptedAtByKey":{}}
    """
    try? legacyV1JSON.data(using: .utf8)?.write(to: dualURL)
    let dualStore = TaskTriageStore(fileURL: dualURL, timeZone: tz)
    check("Legacy v1 task-triage.json decodes cleanly with empty formalTodos",
          dualStore.loadState().formalTodos.isEmpty)

    let dualMemoryTasks: [MemoryHubTaskCandidate] = [
        makeCandidate(id: "d-chatter", title: "确实没问题", project: "Chat", priority: "P2", updatedAt: "2026-12-28T09:00:00+08:00"),
        makeCandidate(id: "d-vague", title: "长期方向未定先放着观望", project: "Misc", priority: "P2", updatedAt: "2026-12-23T09:00:00+08:00"),
        makeCandidate(id: "d-normal", title: "整理本地开发脚本说明", project: "Tools", priority: "P2", updatedAt: "2026-12-28T09:00:00+08:00"),
        makeCandidate(id: "d-urgent", title: "明天确认回滚脚本配置", project: "Ops", priority: "P2", updatedAt: "2026-12-28T09:00:00+08:00"),
        makeCandidate(id: "d-important", title: "核心架构重构与性能压测补齐 #1042", project: "Core", priority: "P1", updatedAt: "2026-12-26T09:00:00+08:00"),
        makeCandidate(id: "d-ui-1", title: "12-28 线上故障止血并推动推全合版", project: "Pay", priority: "P0", updatedAt: "2026-12-28T09:00:00+08:00"),
        makeCandidate(id: "d-ui-2", title: "12-30 核心实验方案评审验收", project: "Exp", priority: "P1", updatedAt: "2026-12-28T09:00:00+08:00"),
    ]

    func evalDual(state: TaskTriageState) -> DualSectionPlan {
        ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: dualMemoryTasks,
                triageState: state,
                manualMorningPlannerRequest: true,
                now: rankRef,
                timeZone: tz
            ),
            maxRecommended: 16,
            defaultVisibleRecommendedCount: 4
        )
    }

    let emptyFormalPlan = evalDual(state: dualStore.loadState())
    check("Before user adds/promotes anything, formalTodos is strictly empty (zero auto-backfill) while recommendedCandidates is ranked urgentImportant -> important -> urgent -> normal -> low",
          emptyFormalPlan.formalTodos.isEmpty
          && emptyFormalPlan.recommendedCandidates.count == 7
          && emptyFormalPlan.recommendedCandidates[0].taskID == "d-ui-1"
          && emptyFormalPlan.recommendedCandidates[0].priorityTier == .urgentImportant
          && emptyFormalPlan.recommendedCandidates[1].taskID == "d-ui-2"
          && emptyFormalPlan.recommendedCandidates[2].taskID == "d-important"
          && emptyFormalPlan.recommendedCandidates[2].priorityTier == .important
          && emptyFormalPlan.recommendedCandidates[3].taskID == "d-urgent"
          && emptyFormalPlan.recommendedCandidates[3].priorityTier == .urgent
          && Set(emptyFormalPlan.recommendedCandidates.suffix(2).compactMap(\.taskID)) == Set(["d-vague", "d-chatter"]))

    // User manually adds one formal Todo AND promotes one recommended candidate -> both enter formalTodos & vanish from recommended
    let addedFormal = dualStore.addCustomTask(title: "今日主线自建交付", priority: "P1", now: rankRef)!
    let topRec = emptyFormalPlan.recommendedCandidates[0]
    let promoteUndo = dualStore.promoteCandidateToFormalTodo(candidate: topRec, insertAtTop: false, now: rankRef)
    let afterPromotePlan = evalDual(state: dualStore.loadState())
    check("Promote moves candidate into formalTodos, removes it from recommendedCandidates, and preserves strict 0600 file perms",
          afterPromotePlan.formalTodos.count == 2
          && afterPromotePlan.formalTodos[0].taskID == addedFormal.id
          && afterPromotePlan.formalTodos[1].taskID == "d-ui-1"
          && afterPromotePlan.formalTodos.allSatisfy(\.isFormalTodo)
          && !afterPromotePlan.recommendedCandidates.contains(where: { $0.taskID == "d-ui-1" })
          && (((try? fm.attributesOfItem(atPath: dualURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777) == 0o600)

    // 5-second Undo reverts promotion cleanly back to recommendedCandidates
    let undonePromote = dualStore.undoLastAction(at: rankRef.addingTimeInterval(2.0))
    let afterUndoPromote = evalDual(state: dualStore.loadState())
    check("5s Undo cleanly reverts promoteCandidateToFormalTodo back to recommendedCandidates",
          undonePromote?.id == promoteUndo.id
          && undonePromote?.action == .promote
          && afterUndoPromote.formalTodos.count == 1
          && afterUndoPromote.recommendedCandidates.contains(where: { $0.taskID == "d-ui-1" }))

    // Re-promote, reorder formalTodos, then complete & archive ALL formalTodos -> formalTodos reaches 0 with ZERO silent backfill!
    _ = dualStore.promoteCandidateToFormalTodo(candidate: topRec, insertAtTop: false, now: rankRef)
    dualStore.reorderFormalTodos(["d-ui-1", addedFormal.id], now: rankRef)
    let afterReorderPlan = evalDual(state: dualStore.loadState())
    check("Reordering formalTodos persists exact user order without perturbing recommendedCandidates",
          afterReorderPlan.formalTodos.map(\.taskID) == ["d-ui-1", addedFormal.id])

    _ = dualStore.markCompleted(taskID: "d-ui-1", title: topRec.title, now: rankRef)
    let afterCompleteOne = evalDual(state: dualStore.loadState())
    _ = dualStore.archiveTask(taskID: addedFormal.id, title: addedFormal.title, reason: "manual", now: rankRef)
    let afterClearAllFormal = evalDual(state: dualStore.loadState())
    check("Completing/archiving formal todos strictly shrinks formalTodos to zero with ZERO silent auto-backfill from recommendations",
          afterCompleteOne.formalTodos.count == 1
          && afterCompleteOne.formalTodos[0].taskID == addedFormal.id
          && afterClearAllFormal.formalTodos.isEmpty
          && !afterClearAllFormal.recommendedCandidates.isEmpty)

    // 8c. Pomodoro cycle start: silently continues #1 formal Todo when unchanged; prompts on new urgent/important insert or cleared formal item
    let cycleDualURL = tmpRoot.appendingPathComponent("triage-cycle-dual.json")
    let cycleDualStore = TaskTriageStore(fileURL: cycleDualURL, timeZone: tz)
    let formal1 = cycleDualStore.addCustomTask(title: "正式清单主线任务", priority: "P1", now: rankRef)!
    let formal2 = cycleDualStore.addCustomTask(title: "正式清单次要任务", priority: "P2", insertAtTop: false, now: rankRef)!
    cycleDualStore.markMorningPlannerShown(seenHighPriorityIDs: [], now: rankRef)

    let calmRecTasks = [
        makeCandidate(id: "calm-1", title: "整理文档目录说明", project: "Docs", priority: "P2", updatedAt: "2026-12-28T09:00:00+08:00")
    ]
    let silentFormalDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: calmRecTasks,
            triageState: cycleDualStore.loadState(),
            now: rankRef.addingTimeInterval(3000),
            timeZone: tz
        )
    )
    if case let .autoContinueSilently(active) = silentFormalDecision {
        check("Pomodoro cycle defaults to silently continuing #1 formal Todo when unchanged",
              active.taskID == formal1.id && active.isFormalTodo)
    } else {
        check("Pomodoro cycle defaults to silently continuing #1 formal Todo when unchanged", false)
    }

    // Newly discovered urgent/important candidate triggers per-cycle change prompt
    let withNewUrgentCandidate = calmRecTasks + [
        makeCandidate(id: "new-hotfix", title: "12-28 线上告警紧急止血推全", project: "Gateway", priority: "P1", updatedAt: "2026-12-28T10:30:00+08:00")
    ]
    let urgentInsertDecision = ProactiveCyclePlanner.evaluateCycleStart(
        ProactiveCycleEvaluationInput(
            memoryHubTasks: withNewUrgentCandidate,
            triageState: cycleDualStore.loadState(),
            now: rankRef.addingTimeInterval(3600),
            timeZone: tz
        )
    )
    if case let .presentCycleChangePrompt(reasons, _, active, _) = urgentInsertDecision {
        let hitNewHotfix = reasons.contains {
            if case let .highPriorityInserted(id, _) = $0 { return id == "new-hotfix" }
            return false
        }
        check("New urgent/important candidate triggers per-cycle confirmation prompt while keeping #1 formal Todo as current active",
              hitNewHotfix && active?.taskID == formal1.id && formal2.id != formal1.id)
    } else {
        check("New urgent/important candidate triggers per-cycle confirmation prompt", false)
    }

    // 8d. Dual-section Direction B layout metrics: zero clipping for collapsed & expanded states
    let collapsedDual = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 2,
        recommendedTotalCount: 9,
        defaultVisibleRecommendedCount: 4,
        isRecommendedExpanded: false,
        hasSubtitle: false,
        maxAvailableScreenHeight: standardScreenH
    )
    let expandedDual = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 2,
        recommendedTotalCount: 9,
        defaultVisibleRecommendedCount: 4,
        isRecommendedExpanded: true,
        hasSubtitle: false,
        maxAvailableScreenHeight: standardScreenH
    )
    let emptyFormalDual = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 0,
        recommendedTotalCount: 6,
        defaultVisibleRecommendedCount: 4,
        isRecommendedExpanded: false,
        hasSubtitle: false,
        maxAvailableScreenHeight: standardScreenH
    )
    check("Dual-section layout renders collapsed Top 4 + toggle with zero clipping, expands cleanly with scroll when needed, and reserves exact empty-state row when formalTodos=0",
          !collapsedDual.needsListScroll
          && collapsedDual.listViewportHeight == collapsedDual.listContentHeight
          && expandedDual.listContentHeight > collapsedDual.listContentHeight
          && expandedDual.needsListScroll
          && !emptyFormalDual.needsListScroll
          && emptyFormalDual.listViewportHeight == emptyFormalDual.listContentHeight
          && emptyFormalDual.panelHeight == ceil(emptyFormalDual.headerHeight + emptyFormalDual.listViewportHeight + emptyFormalDual.addSectionHeight + emptyFormalDual.footerHeight))

    check("Direction B trailing text action contract uses clear minimal Chinese labels with zero duplicate promote button",
          OverlayDirectionBLayout.trailingActionTitles(isFormalSection: true) == ["改天", "归档"]
          && OverlayDirectionBLayout.trailingActionTitles(isFormalSection: false) == ["完成", "改天", "不再推"]
          && OverlayDirectionBLayout.textActionFontSize == 12
          && OverlayDirectionBLayout.textActionHorizontalPadding == 6
          && OverlayDirectionBLayout.textActionVerticalPadding == 3)

    // --- 9. Task Board Instant Open Cache, Async Refresh Policy, Drag Clamp & Close Semantics ---
    // 9a. MemoryHubContextLoader read-only mtime+size cache hit & automatic invalidation on file update
    do {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("fw-mh-cache-test-\(UUID().uuidString)", isDirectory: true)
        let stateDir = tempRoot.appendingPathComponent("state", isDirectory: true)
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let tasksURL = stateDir.appendingPathComponent("tasks.json")
        let initialJSON = """
        {
          "mh-cache-1": {
            "id": "mh-cache-1",
            "title": "缓存测试任务A",
            "status": "OPEN",
            "priority": "P1",
            "project": "demo",
            "next_step": "验证缓存",
            "updated_at": "2026-12-28T09:00:00+08:00"
          }
        }
        """
        try initialJSON.write(to: tasksURL, atomically: true, encoding: .utf8)

        let loader = MemoryHubContextLoader(tasksFileURL: tasksURL)
        check("MemoryHubContextLoader cached snapshot is nil before first load",
              loader.cachedActiveTasksSnapshot() == nil)

        let first = loader.loadActiveTasks(referenceDate: rankRef)
        let second = loader.loadActiveTasks(referenceDate: rankRef)
        let snap = loader.cachedActiveTasksSnapshot()
        check("MemoryHubContextLoader caches parsed tasks by mtime+size and serves zero-I/O snapshot",
              first.count == 1
              && second.count == 1
              && second[0].id == "mh-cache-1"
              && snap?.count == 1
              && snap?[0].title == "缓存测试任务A")

        // Mutate file content & size -> cache must auto-invalidate and return updated tasks
        let updatedJSON = """
        {
          "mh-cache-1": {
            "id": "mh-cache-1",
            "title": "缓存测试任务A",
            "status": "OPEN",
            "priority": "P1",
            "project": "demo",
            "next_step": "验证缓存",
            "updated_at": "2026-12-28T09:00:00+08:00"
          },
          "mh-cache-2": {
            "id": "mh-cache-2",
            "title": "新增缓存测试任务B",
            "status": "OPEN",
            "priority": "P0",
            "project": "demo",
            "next_step": "立即处理",
            "updated_at": "2026-12-28T10:00:00+08:00"
          }
        }
        """
        try updatedJSON.write(to: tasksURL, atomically: true, encoding: .utf8)
        let third = loader.loadActiveTasks(referenceDate: rankRef)
        check("MemoryHubContextLoader automatically invalidates cache when tasks.json changes",
              third.count == 2 && third.contains(where: { $0.id == "mh-cache-2" }))

        loader.invalidateCache()
        check("MemoryHubContextLoader.invalidateCache clears in-memory snapshot",
              loader.cachedActiveTasksSnapshot() == nil)
    } catch {
        check("MemoryHubContextLoader cache test setup succeeded", false)
    }

    // 9b. Zero-allocation fast ISO/dayKey parsing matches reference date semantics
    let parsedDateOnly = MemoryHubFreshness.parseFullDate("2026-12-28")
    let parsedISO = MemoryHubFreshness.parseFullDate("2026-12-28T19:30:45+08:00")
    let parsedISOZ = MemoryHubFreshness.parseFullDate("2026-12-28T11:30:45Z")
    let parsedInvalid = MemoryHubFreshness.parseFullDate("not-a-date")
    check("MemoryHubFreshness fast date parsing handles YYYY-MM-DD, ISO8601 offset, Z, and invalid inputs accurately",
          parsedDateOnly != nil
          && parsedISO != nil
          && parsedISOZ != nil
          && abs((parsedISO?.timeIntervalSince1970 ?? 0) - (parsedISOZ?.timeIntervalSince1970 ?? 999)) < 1.0
          && parsedInvalid == nil
          && MemoryHubFreshness.dayKey(for: parsedISO!, timeZone: tz) == "2026-12-28")

    // 9c. TaskBoardAsyncRefreshPolicy: stale generation, identical skip, edit defer, in-place apply
    let snapCandA = IntentionCandidate(
        id: "snap-a",
        taskID: "snap-a",
        title: "任务 Alpha",
        reason: "今日待办",
        nextStep: "第一步",
        priority: "P1",
        source: .memoryHub,
        score: 90,
        isFormalTodo: true
    )
    let snapCandB = IntentionCandidate(
        id: "snap-b",
        taskID: "snap-b",
        title: "任务 Beta",
        reason: "智能推荐",
        nextStep: "下一步",
        priority: "P1",
        source: .memoryHub,
        score: 70,
        isFormalTodo: false
    )
    let snapCandBUpdated = IntentionCandidate(
        id: "snap-b",
        taskID: "snap-b",
        title: "任务 Beta（更新）",
        reason: "智能推荐",
        nextStep: "新一步",
        priority: "P0",
        source: .memoryHub,
        score: 95,
        isFormalTodo: false
    )
    let baseSnap = TaskBoardCachedSnapshot(
        formalTodos: [snapCandA],
        recommendedCandidates: [snapCandB],
        defaultVisibleRecommendedCount: 4,
        pinnedIDs: ["snap-a"],
        savedRules: [],
        suggestedRuleCondition: "工作区包含 demo",
        rhythmTip: "先做最难的一件"
    )
    let identicalSnap = TaskBoardCachedSnapshot(
        formalTodos: [snapCandA],
        recommendedCandidates: [snapCandB],
        defaultVisibleRecommendedCount: 4,
        pinnedIDs: ["snap-a"],
        savedRules: [],
        suggestedRuleCondition: "工作区包含 demo",
        rhythmTip: "先做最难的一件"
    )
    let changedSnap = TaskBoardCachedSnapshot(
        formalTodos: [snapCandA],
        recommendedCandidates: [snapCandBUpdated],
        defaultVisibleRecommendedCount: 4,
        pinnedIDs: ["snap-a"],
        savedRules: [],
        suggestedRuleCondition: "工作区包含 demo",
        rhythmTip: "先做最难的一件"
    )

    check("TaskBoardAsyncRefreshPolicy skips stale generations",
          TaskBoardAsyncRefreshPolicy.decide(
              requestGeneration: 1,
              latestGeneration: 2,
              currentSnapshot: baseSnap,
              incomingSnapshot: changedSnap,
              isEditingAnyRow: false
          ) == .skipStaleGeneration)
    check("TaskBoardAsyncRefreshPolicy skips identical content for zero flicker",
          TaskBoardAsyncRefreshPolicy.decide(
              requestGeneration: 2,
              latestGeneration: 2,
              currentSnapshot: baseSnap,
              incomingSnapshot: identicalSnap,
              isEditingAnyRow: false
          ) == .skipIdentical)
    check("TaskBoardAsyncRefreshPolicy defers refresh while user is editing a row inline",
          TaskBoardAsyncRefreshPolicy.decide(
              requestGeneration: 2,
              latestGeneration: 2,
              currentSnapshot: baseSnap,
              incomingSnapshot: changedSnap,
              isEditingAnyRow: true
          ) == .deferUntilEditFinishes)
    check("TaskBoardAsyncRefreshPolicy applies changed snapshot smoothly in place",
          TaskBoardAsyncRefreshPolicy.decide(
              requestGeneration: 2,
              latestGeneration: 2,
              currentSnapshot: baseSnap,
              incomingSnapshot: changedSnap,
              isEditingAnyRow: false
          ) == .applyInPlace)

    // 9d. OverlayDirectionBLayout drag position clamp, multi-screen, unplug fallback & top-anchor resize
    let primaryScreen = CGRect(x: 0, y: 25, width: 1512, height: 957)
    let rightExternalScreen = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
    let leftNegScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)

    let validDrag = OverlayDirectionBLayout.clampedFrame(
        origin: CGPoint(x: 320, y: 260),
        panelWidth: 500,
        panelHeight: 420,
        visibleFrames: [primaryScreen, rightExternalScreen],
        primaryFrame: primaryScreen
    )
    check("Dragged overlay within primary visibleFrame preserves exact user position",
          validDrag.origin.x == 320 && validDrag.origin.y == 260)

    let offEdgeDrag = OverlayDirectionBLayout.clampedFrame(
        origin: CGPoint(x: -200, y: 920),
        panelWidth: 500,
        panelHeight: 420,
        visibleFrames: [primaryScreen],
        primaryFrame: primaryScreen
    )
    check("Dragged overlay beyond screen edge is clamped safely inside visibleFrame with edge margin",
          offEdgeDrag.minX >= primaryScreen.minX + 12
          && offEdgeDrag.maxX <= primaryScreen.maxX - 12
          && offEdgeDrag.minY >= primaryScreen.minY + 12
          && offEdgeDrag.maxY <= primaryScreen.maxY - 12)

    let onExternal = OverlayDirectionBLayout.clampedFrame(
        origin: CGPoint(x: 2100, y: 500),
        panelWidth: 500,
        panelHeight: 420,
        visibleFrames: [primaryScreen, rightExternalScreen, leftNegScreen],
        primaryFrame: primaryScreen
    )
    check("Dragged overlay on external display stays on external display",
          onExternal.origin.x == 2100 && onExternal.origin.y == 500)

    let onNegativeLeft = OverlayDirectionBLayout.clampedFrame(
        origin: CGPoint(x: -1200, y: 300),
        panelWidth: 500,
        panelHeight: 420,
        visibleFrames: [primaryScreen, leftNegScreen],
        primaryFrame: primaryScreen
    )
    check("Dragged overlay on negative-coordinate left display preserves exact position",
          onNegativeLeft.origin.x == -1200 && onNegativeLeft.origin.y == 300)

    let afterUnplug = OverlayDirectionBLayout.clampedFrame(
        origin: CGPoint(x: 2100, y: 500),
        panelWidth: 500,
        panelHeight: 420,
        visibleFrames: [primaryScreen],
        primaryFrame: primaryScreen
    )
    check("Remembered position on disconnected external display falls back safely inside primary screen",
          afterUnplug.minX >= primaryScreen.minX + 12
          && afterUnplug.maxX <= primaryScreen.maxX - 12
          && afterUnplug.minY >= primaryScreen.minY + 12
          && afterUnplug.maxY <= primaryScreen.maxY - 12)

    let resizedAnchored = OverlayDirectionBLayout.resizedFramePreservingTopAnchor(
        previousFrame: CGRect(x: 320, y: 360, width: 500, height: 400),
        newWidth: 500,
        newHeight: 520,
        visibleFrames: [primaryScreen],
        primaryFrame: primaryScreen
    )
    check("Resizing dragged panel preserves top edge anchor instead of jumping back to screen center",
          resizedAnchored.minX == 320
          && abs(resizedAnchored.maxY - 760) < 0.001
          && resizedAnchored.height == 520)

    // 9e. Close button / Esc / PetHUD double-click share hasSuspendedLockedIntention lossless restoration
    let closeSM = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
    closeSM.beginNewCycle(trigger: "close_test")
    let lockedFocus = IntentionCandidate(
        id: "focus-close-1",
        taskID: "focus-close-1",
        title: "核心架构优化",
        reason: "今日待办",
        priority: "P0",
        source: .memoryHub,
        score: 100,
        isFormalTodo: true
    )
    _ = closeSM.autoContinueSilently(
        candidate: lockedFocus,
        at: 1000,
        trigger: "test_lock",
        fallbackTaskTag: "核心架构优化"
    )
    check("Before opening mid-work overlay, hasSuspendedLockedIntention is false",
          !closeSM.hasSuspendedLockedIntention && closeSM.lockedIntention?.primaryTaskTag == "核心架构优化")

    let midWorkSignals = CycleIntentionTickSignals(
        now: 1120,
        pomodoroPhase: .working,
        workElapsed: 120,
        isMeetingActive: false,
        isManualDND: false,
        isScreenAsleepOrLocked: false,
        isUserPresent: true,
        idleSeconds: 0,
        isBreakOverlayPresented: false,
        currentHour: 14
    )
    _ = closeSM.requestMorningPlannerManually(
        signals: midWorkSignals,
        candidates: [lockedFocus],
        rhythmTip: nil,
        fallbackTaskTag: "核心架构优化"
    )
    check("Mid-work open suspends lockedIntention so close button / Esc / double-click all know to restore losslessly",
          closeSM.isOverlayPresented && closeSM.hasSuspendedLockedIntention)

    let closeActions = closeSM.dismissOverlayByToggle(
        at: 1125,
        hour: 14,
        fallbackTaskTag: "核心架构优化",
        feedbackStore: nil
    )
    let dismissedPanel = closeActions.contains {
        if case .dismissOverlay = $0 { return true }
        return false
    }
    check("Closing via × / Esc / double-click dismisses overlay and restores lockedIntention intact",
          dismissedPanel
          && !closeSM.isOverlayPresented
          && !closeSM.hasSuspendedLockedIntention
          && closeSM.lockedIntention?.primaryTaskTag == "核心架构优化"
          && closeSM.lockedIntention?.selectedCandidates.map(\.id) == ["focus-close-1"])

    // --- 10. Two-Layer Compact Candidate Summarizer, 0600 Cache, LLM Validator & Zero-Rebound Regression ---
    // 10a. Existing explicit colon split (prefix <= 5 units) + trailing punctuation stripping
    let colonCase = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "性能优化：排查列表首帧渲染慢问题并补充缓存验证。",
        nextStep: nil,
        project: nil
    )
    check("Explicit colon title <= 5 units splits cleanly without trailing period",
          colonCase.title == "性能优化"
          && CandidateSummaryEngine.displayUnits(colonCase.title) <= 5
          && !colonCase.summary.isEmpty
          && !colonCase.summary.hasSuffix("。")
          && !colonCase.summary.hasPrefix("性能优化"))

    // 10b. Long sentence with filler verbs, parenthetical names, date/priority tags -> <=5 title + concise summary
    let longSentence = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "跟进确认支付网关灰度发布方案与回滚演练（张三、李四，周三前完成）。",
        nextStep: nil,
        project: nil
    )
    check("Long sentence strips filler verbs & parenthetical names into <=5 title + clean non-redundant summary",
          CandidateSummaryEngine.isValidCompactTitle(longSentence.title)
          && CandidateSummaryEngine.displayUnits(longSentence.title) <= 5
          && !longSentence.summary.isEmpty
          && CandidateSummaryEngine.displayUnits(longSentence.summary) <= CandidateSummaryEngine.maxSummaryUnits
          && !longSentence.summary.contains("张三")
          && !longSentence.summary.contains("李四")
          && !longSentence.summary.hasPrefix(longSentence.title)
          && !longSentence.summary.hasSuffix("。"))

    // 10c. Chinese-English mixed titles preserve whole ASCII tokens and obey <= 5 visual units
    let mixedCase1 = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "[P0] 12/28 安排同步 API 鉴权接口字段变更与兼容检查（王五）",
        nextStep: nil,
        project: nil
    )
    let mixedCase2 = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "PR 评审：核对核心并发队列改动并补充边界单测。",
        nextStep: nil,
        project: nil
    )
    let mixedCase3 = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "iOS 发版回归验证与灰度监控指标确认（赵六）",
        nextStep: nil,
        project: nil
    )
    check("Mixed CJK/ASCII titles strictly respect <= 5 visual units without slicing words or leaking date tags",
          CandidateSummaryEngine.isValidCompactTitle(mixedCase1.title)
          && CandidateSummaryEngine.displayUnits(mixedCase1.title) <= 5
          && !mixedCase1.title.contains("12/28")
          && !mixedCase1.summary.contains("王五")
          && mixedCase2.title == "PR 评审"
          && CandidateSummaryEngine.displayUnits(mixedCase2.title) <= 5
          && !mixedCase2.summary.isEmpty
          && !mixedCase2.summary.hasSuffix("单元测")
          && CandidateSummaryEngine.displayUnits(mixedCase3.title) <= 5
          && !mixedCase3.summary.contains("赵六"))

    // 10d. Already ultra-short title stays concise without synthetic filler
    let ultraShort = CandidateSummaryEngine.summarizeDeterministic(rawTitle: "写周报", nextStep: nil, project: nil)
    check("Ultra-short title <= 5 chars remains intact with empty summary",
          ultraShort.title == "写周报" && ultraShort.summary.isEmpty && ultraShort.formattedLine == "写周报")

    // 10e. Layer-2 LLM JSON parsing (with markdown fence) & strict <=5 unit validation fallback
    let fencedJSON = """
    ```json
    [
      {"id": "c1", "title": "支付网关", "summary": "支付网关灰度发布方案与回滚演练（张三）。"},
      {"id": "c2", "title": "这是一个远远超过五个汉字上限的标题", "summary": "核对线上核心接口指标并记录结果。"}
    ]
    ```
    """
    let parsedLLM = CandidateSummaryEngine.parseLLMBatchJSON(fencedJSON)
    check("LLM batch JSON parser handles markdown code fences cleanly",
          parsedLLM.count == 2 && parsedLLM["c1"]?.title == "支付网关")

    let validated1 = CandidateSummaryEngine.validateLLMResult(
        rawTitle: "跟进确认支付网关灰度发布方案与回滚演练（张三）",
        nextStep: nil,
        project: nil,
        llmTitle: parsedLLM["c1"]?.title,
        llmSummary: parsedLLM["c1"]?.summary
    )
    let validated2 = CandidateSummaryEngine.validateLLMResult(
        rawTitle: "核对线上核心接口延迟指标并整理异常清单",
        nextStep: nil,
        project: nil,
        llmTitle: parsedLLM["c2"]?.title,
        llmSummary: parsedLLM["c2"]?.summary
    )
    check("LLM validator deduplicates repeated title prefix, strips brackets/periods, and falls back when LLM title > 5 units",
          validated1.title == "支付网关"
          && validated1.source == .llmCached
          && !validated1.summary.hasPrefix("支付网关")
          && !validated1.summary.contains("张三")
          && !validated1.summary.hasSuffix("。")
          && CandidateSummaryEngine.displayUnits(validated2.title) <= 5
          && validated2.title != "这是一个远远超过五个汉字上限的标题")

    // 10f. CandidateSummaryCacheStore persistence, strict 0600 permissions, LRU cap & TTL cleanup
    do {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("fw-summary-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let cacheURL = tempDir.appendingPathComponent("candidate-summaries.json")
        let cache1 = CandidateSummaryCacheStore(fileURL: cacheURL, maxEntries: 16, ttlSeconds: 3600)
        let hash1 = CandidateSummaryEngine.stableHash(title: "支付网关灰度发布方案与回滚演练", nextStep: nil)
        let hash1Repeat = CandidateSummaryEngine.stableHash(title: "  支付网关灰度发布方案与回滚演练 ", nextStep: nil)
        check("Stable summary hash is deterministic across whitespace/case", hash1 == hash1Repeat && hash1.count == 16)

        cache1.store([hash1: validated1], now: rankRef)
        let attrs = try fm.attributesOfItem(atPath: cacheURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        check("CandidateSummaryCacheStore persists file with strict 0600 permissions", perms == 0o600)

        let cache2 = CandidateSummaryCacheStore(fileURL: cacheURL, maxEntries: 16, ttlSeconds: 3600)
        let reloaded = cache2.lookup(hash: hash1, now: rankRef.addingTimeInterval(600))
        let expired = cache2.lookup(hash: hash1, now: rankRef.addingTimeInterval(7200))
        check("CandidateSummaryCacheStore reloads persisted summaries across instances and evicts expired TTL entries",
              reloaded?.title == "支付网关" && reloaded?.source == .llmCached && expired == nil)
    } catch {
        check("CandidateSummaryCacheStore persistence test setup succeeded", false)
    }

    // 10g. Promotion writes compact `短标题：短介绍`, preserves originalTitle, never duplicates across sections,
    //      and archiving/snoozing never rebounds on subsequent plan rebuilds + QuickSwitcher searches both forms.
    do {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("fw-compact-triage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let triageStore = TaskTriageStore(fileURL: tempDir.appendingPathComponent("task-triage.json"), timeZone: tz)
        let summaryCache = CandidateSummaryCacheStore(fileURL: tempDir.appendingPathComponent("candidate-summaries.json"))

        let rawLongTitle = "跟进确认支付网关灰度发布方案与回滚演练（张三、李四，周三前完成）。"
        let rawTask = MemoryHubTaskCandidate(
            id: "mh-compact-01",
            title: rawLongTitle,
            project: "payments",
            status: "OPEN",
            nextStep: "确认回滚脚本与值班名单",
            updatedAt: "2026-12-28T09:30:00+08:00",
            priority: "P1"
        )
        let otherTask = MemoryHubTaskCandidate(
            id: "mh-compact-02",
            title: "安排协调监控告警阈值治理与噪声收敛方案（陈七）。",
            project: "observability",
            status: "OPEN",
            nextStep: "梳理高频误报清单",
            updatedAt: "2026-12-28T09:20:00+08:00",
            priority: "P1"
        )

        let plan1 = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [rawTask, otherTask],
                triageState: triageStore.loadState(),
                now: rankRef,
                timeZone: tz
            ),
            summaryCache: summaryCache,
            allowDiskCacheRead: true
        )
        guard let rec1 = plan1.recommendedCandidates.first(where: { $0.taskID == "mh-compact-01" }),
              let rec2 = plan1.recommendedCandidates.first(where: { $0.taskID == "mh-compact-02" }) else {
            check("Initial dual-section plan exposes both synthetic candidates with compact summaries", false)
            return
        }
        check("Recommended candidates carry <=5 displayTitle + concise displaySummary while keeping full raw title",
              rec1.title == rawLongTitle
              && rec1.displayTitle != nil
              && CandidateSummaryEngine.displayUnits(rec1.displayTitle!) <= 5
              && !(rec1.displaySummary ?? "").isEmpty)

        // Promote rec1 into Today's Checklist -> stored as compact `短标题：短介绍` + preserves originalTitle
        _ = triageStore.promoteCandidateToFormalTodo(candidate: rec1, insertAtTop: true, now: rankRef)
        let planAfterPromote = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [rawTask, otherTask],
                triageState: triageStore.loadState(),
                now: rankRef,
                timeZone: tz
            ),
            summaryCache: summaryCache,
            allowDiskCacheRead: true
        )
        let promotedFormal = planAfterPromote.formalTodos.first(where: { $0.taskID == "mh-compact-01" })
        let stillInRecommended = planAfterPromote.recommendedCandidates.contains(where: { $0.taskID == "mh-compact-01" })
        check("Promoted candidate enters Today's Checklist as compact `短标题：短介绍`, preserves full originalTitle, and never duplicates in recommendations",
              promotedFormal != nil
              && promotedFormal!.title == rec1.formattedCompactLine
              && promotedFormal!.canonicalOriginalTitle == rawLongTitle
              && promotedFormal!.displayTitle == rec1.displayTitle
              && !stillInRecommended)

        // Archive promoted item (using canonicalOriginalTitle) & archive rec2 -> neither rebounds on refresh
        _ = triageStore.archiveTask(taskID: "mh-compact-01", title: promotedFormal!.canonicalOriginalTitle, reason: "manual", now: rankRef)
        _ = triageStore.archiveTask(taskID: "mh-compact-02", title: rec2.canonicalOriginalTitle, reason: "manual", now: rankRef)

        let planAfterArchive = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [rawTask, otherTask],
                triageState: triageStore.loadState(),
                now: rankRef,
                timeZone: tz
            ),
            summaryCache: summaryCache,
            allowDiskCacheRead: true
        )
        check("Archived compact candidates never rebound into formal todos or recommendations on subsequent refresh",
              planAfterArchive.formalTodos.isEmpty
              && !planAfterArchive.recommendedCandidates.contains(where: { $0.taskID == "mh-compact-01" || $0.taskID == "mh-compact-02" }))

        // QuickSwitcher searchable items retain both original full title and compact title/summary
        let searchable = TaskTriageStore.buildSearchableTasks(
            memoryHubTasks: [rawTask, otherTask],
            triageState: triageStore.loadState(),
            summaryCache: summaryCache,
            referenceDate: rankRef,
            timeZone: tz
        )
        let qsItem = searchable.first(where: { $0.id == "mh-compact-01" })
        check("QuickSwitcher SearchableTaskItem remains searchable by original full text, compact title, and compact summary",
              qsItem != nil
              && qsItem!.title == rawLongTitle
              && qsItem!.compactTitle == rec1.displayTitle
              && !qsItem!.compactSummary.isEmpty
              && qsItem!.status == .archivedManual)
    } catch {
        check("Compact promotion & zero-rebound test setup succeeded", false)
    }

    // 10h. Entity-preserving telegraphic style: preserves version, explicit clock time & strips pure person handles + filler
    let anchorCase = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "安排主服务 2.4 灰度方案明天 20:00 切流 (alice)",
        nextStep: nil,
        project: nil
    )
    check("Entity-preserving summarizer keeps version 2.4 and time 20:00 while stripping filler & pure handle (alice)",
          anchorCase.title == "主服务切流"
          && CandidateSummaryEngine.displayUnits(anchorCase.title) <= 5
          && anchorCase.summary.contains("2.4")
          && anchorCase.summary.contains("20:00")
          && !anchorCase.summary.contains("安排")
          && !anchorCase.summary.contains("alice")
          && !anchorCase.summary.contains("事宜"))

    // 10i. Preserves informative parenthetical experiment/entity names while stripping pure person-name parentheses
    let expCase = CandidateSummaryEngine.summarizeDeterministic(
        rawTitle: "跟进推进推荐排序（exp-rank-v3）AB 实验指标核对事宜（李四）",
        nextStep: nil,
        project: nil
    )
    let expCombined = "\(expCase.title) \(expCase.summary)"
    check("Informative parenthetical experiment name & acronym are preserved while pure person name & bureaucratic words are stripped",
          CandidateSummaryEngine.displayUnits(expCase.title) <= 5
          && expCombined.contains("exp-rank-v3")
          && expCombined.contains("AB")
          && !expCombined.contains("李四")
          && !expCombined.contains("跟进")
          && !expCombined.contains("推进")
          && !expCombined.contains("事宜"))

    // 10j. LLM validator rejects vague abstraction rewrite & dropped version/time anchors
    let vagueLLMValidated = CandidateSummaryEngine.validateLLMResult(
        rawTitle: "安排主服务 2.4 灰度方案明天 20:00 切流 (alice)",
        nextStep: nil,
        project: nil,
        llmTitle: "服务切换",
        llmSummary: "安排新版本明天切流事宜"
    )
    let vagueCombined = "\(vagueLLMValidated.title) \(vagueLLMValidated.summary)"
    check("LLM validator blocks vague abstractions ('新版本'/'事宜') and restores dropped version/time anchors",
          CandidateSummaryEngine.displayUnits(vagueLLMValidated.title) <= 5
          && vagueCombined.contains("2.4")
          && vagueCombined.contains("20:00")
          && !vagueCombined.contains("新版本")
          && !vagueCombined.contains("事宜"))

    // 10k. Legacy schemaVersion=1 / old promptVersion cache auto-invalidates on load and rewrites v2 with 0600
    do {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("fw-summary-v2-inv-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let cacheURL = tempDir.appendingPathComponent("candidate-summaries.json")
        let staleHash = CandidateSummaryEngine.stableHash(title: "安排主服务 2.4 灰度方案明天 20:00 切流 (alice)", nextStep: nil)
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "entries": {
            "\(staleHash)": {
              "title": "服务切换",
              "summary": "安排新版本明天切流事宜",
              "updatedAtISO": "2026-12-28T10:00:00+08:00"
            }
          }
        }
        """
        try legacyJSON.write(to: cacheURL, atomically: true, encoding: .utf8)

        let v2Store = CandidateSummaryCacheStore(fileURL: cacheURL)
        check("Legacy schemaVersion=1 cache is automatically invalidated on load",
              v2Store.lookup(hash: staleHash, now: rankRef) == nil && v2Store.count == 0)

        v2Store.store([staleHash: anchorCase], now: rankRef)
        let rawWritten = try String(contentsOf: cacheURL, encoding: .utf8)
        let attrs = try fm.attributesOfItem(atPath: cacheURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let reloadedStore = CandidateSummaryCacheStore(fileURL: cacheURL)
        check("Rewritten v2 cache persists schemaVersion=2, promptVersion=2, strict 0600, and reloads cleanly",
              perms == 0o600
              && rawWritten.contains("\"schemaVersion\" : 2")
              && rawWritten.contains("\"promptVersion\" : \(CandidateSummaryEngine.currentPromptVersion)")
              && reloadedStore.lookup(hash: staleHash, now: rankRef)?.title == "主服务切流")
    } catch {
        check("Legacy cache invalidation test setup succeeded", false)
    }

    // --- 11. Deterministic Display-Time Relative Date Annotation (`明天（12/29）`) ---
    let monDec28 = makeDate(2026, 12, 28, 10, 0) // Monday 2026-12-28
    let tueDec29 = makeDate(2026, 12, 29, 10, 0) // Tuesday 2026-12-29
    let wedDec30 = makeDate(2026, 12, 30, 10, 0) // Wednesday 2026-12-30
    let thuDec31 = makeDate(2026, 12, 31, 10, 0) // Thursday 2026-12-31
    let monJan04 = makeDate(2027, 1, 4, 10, 0)   // Monday 2027-01-04
    let feb28 = makeDate(2026, 2, 28, 10, 0)     // Non-leap year Feb 28

    // 11a. Standard relative day words (same-day anchor)
    check("Today / tonight / tomorrow / day-after / yesterday annotate with full-width （M/d）",
          RelativeDateAnnotator.annotate("今天完成灰度检查", anchorDate: monDec28, now: monDec28, timeZone: tz) == "今天（12/28）完成灰度检查"
          && RelativeDateAnnotator.annotate("今晚发布监控脚本", anchorDate: monDec28, now: monDec28, timeZone: tz) == "今晚（12/28）发布监控脚本"
          && RelativeDateAnnotator.annotate("2.4 灰度方案明天 20:00 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "2.4 灰度方案明天（12/29） 20:00 切流"
          && RelativeDateAnnotator.annotate("明晚 20:00 演练", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明晚（12/29） 20:00 演练"
          && RelativeDateAnnotator.annotate("后天验收接口", anchorDate: monDec28, now: monDec28, timeZone: tz) == "后天（12/30）验收接口"
          && RelativeDateAnnotator.annotate("大后天复盘", anchorDate: monDec28, now: monDec28, timeZone: tz) == "大后天（12/31）复盘"
          && RelativeDateAnnotator.annotate("昨晚告警排查", anchorDate: monDec28, now: monDec28, timeZone: tz) == "昨晚（12/27）告警排查")

    // 11b. Specific weekdays vs vague "本周 / 下周"
    check("Specific weekdays resolve precisely and vague 本周/下周 stay untouched",
          RelativeDateAnnotator.annotate("周三前交付灰度报告", anchorDate: monDec28, now: monDec28, timeZone: tz) == "周三（12/30）前交付灰度报告"
          && RelativeDateAnnotator.annotate("本周三评审", anchorDate: monDec28, now: monDec28, timeZone: tz) == "本周三（12/30）评审"
          && RelativeDateAnnotator.annotate("星期三联调", anchorDate: monDec28, now: monDec28, timeZone: tz) == "星期三（12/30）联调"
          && RelativeDateAnnotator.annotate("下周一上线", anchorDate: monDec28, now: monDec28, timeZone: tz) == "下周一（1/4）上线"
          && RelativeDateAnnotator.annotate("下周二复盘", anchorDate: monDec28, now: monDec28, timeZone: tz) == "下周二（1/5）复盘"
          && RelativeDateAnnotator.annotate("本周完成指标治理", anchorDate: monDec28, now: monDec28, timeZone: tz) == "本周完成指标治理"
          && RelativeDateAnnotator.annotate("下周启动压测", anchorDate: monDec28, now: monDec28, timeZone: tz) == "下周启动压测")

    // 11c. Cross-month and cross-year Calendar arithmetic (12/31 -> 1/1, Feb 28 -> 3/1)
    check("Cross-year and cross-month relative dates compute accurately via Calendar",
          RelativeDateAnnotator.annotate("明天发版", anchorDate: thuDec31, now: thuDec31, timeZone: tz) == "明天（1/1）发版"
          && RelativeDateAnnotator.annotate("后天回归", anchorDate: thuDec31, now: thuDec31, timeZone: tz) == "后天（1/2）回归"
          && RelativeDateAnnotator.annotate("明天切流", anchorDate: feb28, now: feb28, timeZone: tz) == "明天（3/1）切流")

    // 11d. Stale recording anchor date prevents mislabeling past "明天" as future
    check("Task written on 12/28 saying '明天' dynamically shifts to 今天(12/29) on 12/29, 昨天(12/29) on 12/30, and 12/29 on 12/31",
          RelativeDateAnnotator.annotate("明天 20:00 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明天（12/29） 20:00 切流"
          && RelativeDateAnnotator.annotate("明天 20:00 切流", anchorDate: monDec28, now: tueDec29, timeZone: tz) == "今天（12/29） 20:00 切流"
          && RelativeDateAnnotator.annotate("明天 20:00 切流", anchorDate: monDec28, now: wedDec30, timeZone: tz) == "昨天（12/29） 20:00 切流"
          && RelativeDateAnnotator.annotate("明天 20:00 切流", anchorDate: monDec28, now: thuDec31, timeZone: tz) == "12/29 20:00 切流"
          && RelativeDateAnnotator.annotate("明晚发版", anchorDate: monDec28, now: tueDec29, timeZone: tz) == "今晚（12/29）发版"
          && RelativeDateAnnotator.annotate("明晚发版", anchorDate: monDec28, now: wedDec30, timeZone: tz) == "昨晚（12/29）发版"
          && RelativeDateAnnotator.annotate("明晚发版", anchorDate: monDec28, now: thuDec31, timeZone: tz) == "12/29晚发版"
          && RelativeDateAnnotator.annotate("下周一联调", anchorDate: monDec28, now: monJan04, timeZone: tz) == "今天（1/4）联调")

    // 11e. Anti-duplication guard (never double-annotates existing dates, never confuses version 2.4 with date)
    check("Already-explicit dates are never duplicated while version decimals like 2.4 do not block annotation",
          RelativeDateAnnotator.annotate("明天（12/29）20:00 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明天（12/29）20:00 切流"
          && RelativeDateAnnotator.annotate("明天 12/29 20:00 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明天 12/29 20:00 切流"
          && RelativeDateAnnotator.annotate("明天 12-29 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明天 12-29 切流"
          && RelativeDateAnnotator.annotate("明天 12月29日 切流", anchorDate: monDec28, now: monDec28, timeZone: tz) == "明天 12月29日 切流")

    // 11f. Post-trimming annotation is never truncated even on a near-limit 21-unit summary
    let nearLimitCompact = CandidateCompactSummary(
        title: "核心服务",
        summary: "主网关接口兼容验证与灰度回归方案明天切流",
        source: .deterministic
    )
    let annotatedNearLimit = CandidateSummaryEngine.annotateRelativeDates(
        in: nearLimitCompact,
        anchorDate: monDec28,
        now: monDec28,
        timeZone: tz
    )
    check("Appended （M/d） annotation is never truncated by summary length limit",
          annotatedNearLimit.title == "核心服务"
          && annotatedNearLimit.summary.hasSuffix("明天（12/29）切流"))

    // 11g. End-to-end dual-section plan: anchor date resolution, promotion keeps date annotation, archive never rebounds
    do {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("fw-rel-date-e2e-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let triageStore = TaskTriageStore(fileURL: tempDir.appendingPathComponent("task-triage.json"), timeZone: tz)
        let summaryCache = CandidateSummaryCacheStore(fileURL: tempDir.appendingPathComponent("candidate-summaries.json"))

        let freshCutoverTask = MemoryHubTaskCandidate(
            id: "mh-reldate-fresh",
            title: "安排主服务 2.4 灰度方案明天 20:00 切流 (alice)",
            project: "core",
            status: "OPEN",
            updatedAt: "2026-12-28T09:00:00+08:00",
            priority: "P1",
            sourceDay: "2026-12-28"
        )
        let staleTwoDaysAgoTask = MemoryHubTaskCandidate(
            id: "mh-reldate-stale",
            title: "接口回归：明天完成压测指标核对（bob）",
            project: "core",
            status: "OPEN",
            updatedAt: "2026-12-26T14:00:00+08:00",
            priority: "P1",
            derivedDay: "2026-12-26"
        )

        let plan = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [freshCutoverTask, staleTwoDaysAgoTask],
                triageState: triageStore.loadState(),
                now: monDec28,
                timeZone: tz
            ),
            summaryCache: summaryCache,
            allowDiskCacheRead: true
        )
        let freshCand = plan.recommendedCandidates.first(where: { $0.taskID == "mh-reldate-fresh" })
        let staleCand = plan.recommendedCandidates.first(where: { $0.taskID == "mh-reldate-stale" })
        check("Dual-section plan anchors fresh task to 12/28 -> 明天（12/29） and 12/26 task to 昨天（12/27）",
              freshCand != nil
              && (freshCand!.displaySummary ?? "").contains("明天（12/29）")
              && staleCand != nil
              && (staleCand!.displaySummary ?? "").contains("昨天（12/27）"))

        if let freshCand {
            _ = triageStore.promoteCandidateToFormalTodo(candidate: freshCand, insertAtTop: true, now: monDec28)
            let planAfterPromote = ProactiveCyclePlanner.buildDualSectionPlan(
                ProactiveCycleEvaluationInput(
                    memoryHubTasks: [freshCutoverTask, staleTwoDaysAgoTask],
                    triageState: triageStore.loadState(),
                    now: monDec28,
                    timeZone: tz
                ),
                summaryCache: summaryCache,
                allowDiskCacheRead: true
            )
            let formal = planAfterPromote.formalTodos.first(where: { $0.taskID == "mh-reldate-fresh" })
            check("Promoted item preserves 明天（12/29） in Today's Checklist and does not duplicate in recommendations",
                  formal != nil
                  && formal!.title.contains("明天（12/29）")
                  && !planAfterPromote.recommendedCandidates.contains(where: { $0.taskID == "mh-reldate-fresh" }))

            _ = triageStore.archiveTask(taskID: "mh-reldate-fresh", title: formal!.canonicalOriginalTitle, reason: "manual", now: monDec28)
            let planAfterArchive = ProactiveCyclePlanner.buildDualSectionPlan(
                ProactiveCycleEvaluationInput(
                    memoryHubTasks: [freshCutoverTask, staleTwoDaysAgoTask],
                    triageState: triageStore.loadState(),
                    now: monDec28,
                    timeZone: tz
                ),
                summaryCache: summaryCache,
                allowDiskCacheRead: true
            )
            check("Archiving promoted date-annotated item never rebounds on refresh",
                  planAfterArchive.formalTodos.isEmpty
                  && !planAfterArchive.recommendedCandidates.contains(where: { $0.taskID == "mh-reldate-fresh" }))
        }
    } catch {
        check("Relative date E2E test setup succeeded", false)
    }

    // --- 12. Mid-Cycle Focus Switching & Dedicated Enter-for-New-Task Keyboard Policy ---
    do {
        let taskAlpha = IntentionCandidate(
            id: "formal-alpha",
            taskID: "task-alpha",
            title: "核心接口压测回归",
            reason: "今日清单",
            source: .memoryHub,
            isFormalTodo: true
        )
        let taskBeta = IntentionCandidate(
            id: "formal-beta",
            taskID: "task-beta",
            title: "发布脚本权限核验",
            reason: "今日清单",
            source: .memoryHub,
            isFormalTodo: true
        )

        let sm = CycleIntentionStateMachine()
        let t0: TimeInterval = 1_767_000_000
        _ = sm.autoContinueSilently(candidate: taskAlpha, at: t0, fallbackTaskTag: "常规专注")
        check("Initial focus is locked on taskAlpha before double-clicking PetHUD",
              sm.lockedIntention?.selectedCandidates.first?.id == "formal-alpha"
              && sm.currentActiveFocusIntention?.selectedCandidates.first?.id == "formal-alpha")

        // Double-click PetHUD mid-cycle -> opens morning planner while preserving active focus metadata
        let midSignals = CycleIntentionTickSignals(
            now: t0 + 300,
            pomodoroPhase: .working,
            workElapsed: 300,
            isUserPresent: true,
            idleSeconds: 0,
            currentHour: 11
        )
        let openActions = sm.requestMorningPlannerManually(
            signals: midSignals,
            candidates: [taskAlpha, taskBeta],
            rhythmTip: nil,
            fallbackTaskTag: "核心接口压测回归"
        )
        check("Opening board mid-cycle suspends taskAlpha and exposes it as currentActiveFocusIntention for '进行中' badge",
              openActions.contains(where: { if case .presentOverlay = $0 { return true }; return false })
              && sm.hasSuspendedLockedIntention
              && sm.currentActiveFocusIntention?.selectedCandidates.first?.id == "formal-alpha")

        // Switch focus to taskBeta directly
        let switchActions = sm.switchFocus(
            to: taskBeta,
            at: t0 + 305,
            hour: 11,
            fallbackTaskTag: "核心接口压测回归"
        )
        let emittedLocked: LockedCycleIntention? = switchActions.compactMap { action in
            if case let .startPomodoroWithIntention(locked) = action { return locked }
            return nil
        }.first

        // Even if a subsequent toggle-dismiss were called, it must be a no-op and never restore old taskAlpha
        let staleDismiss = sm.dismissOverlayByToggle(at: t0 + 306, hour: 11, fallbackTaskTag: "核心接口压测回归")
        check("Switching to taskBeta locks taskBeta, clears suspendedLockedIntention, emits startPomodoroWithIntention, and never reverts to taskAlpha",
              emittedLocked?.selectedCandidates.first?.id == "formal-beta"
              && emittedLocked?.primaryTaskTag == taskBeta.shortLabel
              && sm.lockedIntention?.selectedCandidates.first?.id == "formal-beta"
              && !sm.hasSuspendedLockedIntention
              && staleDismiss.isEmpty)

        // Verify opening again and closing without switching still restores taskBeta losslessly
        _ = sm.requestMorningPlannerManually(
            signals: midSignals,
            candidates: [taskAlpha, taskBeta],
            rhythmTip: nil,
            fallbackTaskTag: taskBeta.shortLabel
        )
        _ = sm.dismissOverlayByToggle(at: t0 + 320, hour: 11, fallbackTaskTag: taskBeta.shortLabel)
        check("Closing board without switching restores active focus taskBeta losslessly",
              sm.lockedIntention?.selectedCandidates.first?.id == "formal-beta"
              && !sm.hasSuspendedLockedIntention)
    }

    // 12b. OverlayKeyboardPolicy: Enter strictly dedicated to creating tasks (never starts/switches/promotes), IME & input protected
    check("Enter in list mode opens inline add-task even when focused on formal active task or recommended candidate",
          OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: false,
              isFocusedInRecommended: false
          )) == .openInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: false,
              isFocusedInRecommended: true
          )) == .openInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeKeypadEnter,
              isAddingTask: false,
              isFocusedInRecommended: true
          )) == .openInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              hasCommand: true,
              isAddingTask: false,
              isFocusedInRecommended: false
          )) == .passThroughToSystem)

    check("Continuous multi-task Enter while adding submits non-empty task and ignores empty Enter even if firstResponder briefly blips",
          OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: true,
              newTaskTitleTrimmedEmpty: false,
              isTextInputFirstResponder: true
          )) == .submitInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: true,
              newTaskTitleTrimmedEmpty: false,
              isTextInputFirstResponder: false
          )) == .submitInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: true,
              newTaskTitleTrimmedEmpty: true,
              isTextInputFirstResponder: false
          )) == .ignoreEmptyAddTaskEnter)

    check("IME composition (hasMarkedText) passes Return and Esc straight through without accidental submit or close",
          OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isAddingTask: true,
              newTaskTitleTrimmedEmpty: false,
              isTextInputFirstResponder: true,
              hasMarkedText: true
          )) == .passThroughToSystem
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeEscape,
              isAddingTask: true,
              isTextInputFirstResponder: true,
              hasMarkedText: true
          )) == .passThroughToSystem)

    check("Single-letter triage shortcuts (A/E/H/X/1) stay strictly silent while typing in add or edit mode",
          ["a", "e", "h", "x", "1"].allSatisfy { ch in
              OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
                  keyCode: 0,
                  charactersLowercased: ch,
                  isAddingTask: true,
                  isTextInputFirstResponder: true,
                  isFocusedInRecommended: true
              )) == .passThroughToSystem
              && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
                  keyCode: 0,
                  charactersLowercased: ch,
                  isEditingInlineRow: true,
                  isTextInputFirstResponder: true,
                  isFocusedInRecommended: false
              )) == .passThroughToSystem
          })

    check("Esc exits add-task input first without closing board; Esc in list mode closes board; inline edit Enter saves",
          OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeEscape,
              isAddingTask: true,
              isTextInputFirstResponder: true
          )) == .exitInlineAddTask
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeEscape,
              isAddingTask: false,
              isEditingInlineRow: false,
              isRulesDrawerExpanded: false
          )) == .closeOverlay
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: OverlayKeyboardPolicy.keyCodeReturn,
              isEditingInlineRow: true,
              isTextInputFirstResponder: true
          )) == .submitInlineEditRow
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: 0,
              charactersLowercased: "a",
              isAddingTask: false,
              isFocusedInRecommended: true
          )) == .promoteFocusedCandidate)

    // --- 13. Unlimited Multi-Step Undo & Cross-Restart Collapsible "已完成" Restoration ---
    do {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("fw-unlimited-undo-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let triageURL = tempDir.appendingPathComponent("task-triage.json")
        let store1 = TaskTriageStore(fileURL: triageURL, timeZone: tz)
        let baseNow = makeDate(2026, 12, 28, 10, 0)

        // 13a. Multi-step Undo stack works past 5s and across hours (3 consecutive actions undone in LIFO order)
        let stepA = store1.addCustomTask(title: "合成任务甲", priority: "P1", insertAtTop: false, now: baseNow)!
        let stepB = store1.addCustomTask(title: "合成任务乙", priority: "P1", insertAtTop: false, now: baseNow.addingTimeInterval(1))!
        let stepC = store1.addCustomTask(title: "合成任务丙", priority: "P1", insertAtTop: false, now: baseNow.addingTimeInterval(2))!

        _ = store1.markCompleted(taskID: stepA.id, title: stepA.title, originalTitle: stepA.title, now: baseNow.addingTimeInterval(10))
        _ = store1.snoozeForToday(taskID: stepB.id, title: stepB.title, now: baseNow.addingTimeInterval(20))
        _ = store1.archiveTask(taskID: stepC.id, title: stepC.title, reason: "manual", now: baseNow.addingTimeInterval(30))

        check("Multi-step Undo stack holds all 3 recent triage actions with no 5s timeout",
              store1.undoCount == 3
              && store1.activeUndoEntry(at: baseNow.addingTimeInterval(3600))?.taskID == stepC.id)

        let u1 = store1.undoLastAction(at: baseNow.addingTimeInterval(3600))
        let u2 = store1.undoLastAction(at: baseNow.addingTimeInterval(3601))
        let u3 = store1.undoLastAction(at: baseNow.addingTimeInterval(3602))
        let stateAfter3Undos = store1.loadState()
        check("Three consecutive Cmd+Z undos after 1 hour restore archive, snooze, and completion in LIFO order",
              u1?.taskID == stepC.id && !stateAfter3Undos.isArchived(stepC.id)
              && u2?.taskID == stepB.id && !stateAfter3Undos.isSnoozed(stepB.id, onDayKey: "2026-12-28")
              && u3?.taskID == stepA.id && !stateAfter3Undos.isCompleted(stepA.id)
              && store1.undoCount == 0
              && stateAfter3Undos.formalTodos.count == 3)

        // 13b. Cross-restart restoration from collapsible "已完成" preserves Formal Todo index & originalTitle AND restores Candidate Recommendations
        let promotedCand = IntentionCandidate(
            id: "mh-promo-1",
            taskID: "mh-promo-1",
            title: "安排主服务 2.4 灰度方案明天 20:00 切流",
            reason: "MemoryHub",
            source: .memoryHub,
            displayTitle: "主服务切流",
            displaySummary: "2.4 灰度方案明天（12/29） 20:00 切流",
            originalTitle: "安排主服务 2.4 灰度方案明天 20:00 切流"
        )
        _ = store1.promoteCandidateToFormalTodo(candidate: promotedCand, insertAtTop: false, now: baseNow.addingTimeInterval(60))
        // Now formalTodos order is [stepA (0), stepB (1), stepC (2), mh-promo-1 (3)]
        // Complete stepB (formal index 1) and a raw candidate recommendation "mh-rec-only"
        _ = store1.markCompleted(
            taskID: stepB.id,
            title: stepB.title,
            originalTitle: stepB.title,
            now: baseNow.addingTimeInterval(120)
        )
        _ = store1.markCompleted(
            taskID: "mh-rec-only",
            title: "推荐任务：核对接口限流阈值",
            originalTitle: "推荐任务：核对接口限流阈值",
            now: baseNow.addingTimeInterval(125)
        )

        // Simulate app restart: fresh TaskTriageStore instance (empty in-memory undo stack) reading 0600 JSON from disk
        let restartedStore = TaskTriageStore(fileURL: triageURL, timeZone: tz)
        let perms = ((try? fm.attributesOfItem(atPath: triageURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
        let completedList = restartedStore.recentCompletedTasks(now: baseNow.addingTimeInterval(7200))
        check("After restart, recentCompletedTasks lists completed items newest-first with strict 0600 file permissions",
              perms == 0o600
              && completedList.count == 2
              && completedList[0].id == "mh-rec-only" && completedList[0].wasFormalTodo == false
              && completedList[1].id == stepB.id && completedList[1].wasFormalTodo == true)

        // Restore Formal Todo (stepB) -> must return cleanly to formalTodos at index 1
        _ = restartedStore.restoreCompletedTask(taskID: stepB.id, now: baseNow.addingTimeInterval(7210))
        let stateAfterFormalRestore = restartedStore.loadState()
        let todayFormals = stateAfterFormalRestore.formalTodos.filter { $0.dayKey == "2026-12-28" }
        check("Restoring a completed Formal Todo after restart puts it back into formalTodos at its original index",
              !stateAfterFormalRestore.isCompleted(stepB.id)
              && todayFormals.count == 4
              && todayFormals[1].id == stepB.id)

        // Restore Candidate Recommendation (mh-rec-only) -> must reappear in recommendedCandidates (NOT formalTodos)
        _ = restartedStore.restoreCompletedTask(taskID: "mh-rec-only", now: baseNow.addingTimeInterval(7220))
        let recTask = MemoryHubTaskCandidate(
            id: "mh-rec-only",
            title: "推荐任务：核对接口限流阈值",
            project: "core",
            status: "OPEN",
            updatedAt: "2026-12-28T09:00:00+08:00",
            priority: "P1"
        )
        let dualAfterRecRestore = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [recTask],
                triageState: restartedStore.loadState(),
                now: baseNow.addingTimeInterval(7225),
                timeZone: tz
            )
        )
        check("Restoring a completed Candidate Recommendation returns it to recommendedCandidates without re-hiding",
              !restartedStore.loadState().isCompleted("mh-rec-only")
              && dualAfterRecRestore.recommendedCandidates.contains(where: { $0.taskID == "mh-rec-only" })
              && !dualAfterRecRestore.formalTodos.contains(where: { $0.taskID == "mh-rec-only" }))

        // 13c. Backward compatibility with legacy task-triage.json (completed record without new metadata fields)
        let legacyURL = tempDir.appendingPathComponent("legacy-triage.json")
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "updatedAtISO": "2026-12-28T10:00:00Z",
          "completed": {
            "local:legacy01": {
              "taskID": "local:legacy01",
              "title": "旧版自建任务",
              "reason": "manual",
              "updatedAtISO": "2026-12-28T09:50:00Z"
            },
            "mh-legacy-rec": {
              "taskID": "mh-legacy-rec",
              "title": "旧版推荐任务",
              "reason": "manual",
              "updatedAtISO": "2026-12-28T09:40:00Z"
            }
          },
          "snoozed": {},
          "archived": {},
          "pinnedIDs": [],
          "customTasks": [
            {
              "id": "local:legacy01",
              "title": "旧版自建任务",
              "project": "",
              "priority": "P1",
              "nextStep": "",
              "pinned": false,
              "createdAtISO": "2026-12-28T09:00:00Z",
              "updatedAtISO": "2026-12-28T09:00:00Z"
            }
          ],
          "overrides": {},
          "lastAdoptedAtByKey": {},
          "formalTodos": []
        }
        """
        try legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)
        let legacyStore = TaskTriageStore(fileURL: legacyURL, timeZone: tz)
        let legacyCompleted = legacyStore.recentCompletedTasks(now: baseNow)
        _ = legacyStore.restoreCompletedTask(taskID: "local:legacy01", now: baseNow)
        _ = legacyStore.restoreCompletedTask(taskID: "mh-legacy-rec", now: baseNow)
        let legacyStateAfter = legacyStore.loadState()
        check("Legacy task-triage.json decodes cleanly and restores legacy custom task to formalTodos & recommendation to pool",
              legacyCompleted.count == 2
              && legacyCompleted[0].wasFormalTodo == true
              && legacyCompleted[1].wasFormalTodo == false
              && legacyStateAfter.formalTodos.contains(where: { $0.id == "local:legacy01" })
              && !legacyStateAfter.isCompleted("local:legacy01")
              && !legacyStateAfter.isCompleted("mh-legacy-rec"))
    } catch {
        check("Unlimited Undo & completed restoration test setup succeeded", false)
    }

    // 13d. Cmd+Z never hijacks text Undo in add/edit mode, and works anytime outside text mode
    check("Cmd+Z passes through to TextField while adding/editing and triggers task Undo in list mode",
          OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: 6,
              charactersLowercased: "z",
              hasCommand: true,
              isAddingTask: true,
              isTextInputFirstResponder: true,
              hasUndoBanner: true
          )) == .passThroughToSystem
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: 6,
              charactersLowercased: "z",
              hasCommand: true,
              isEditingInlineRow: true,
              isTextInputFirstResponder: true,
              hasUndoBanner: true
          )) == .passThroughToSystem
          && OverlayKeyboardPolicy.decide(OverlayKeyboardContext(
              keyCode: 6,
              charactersLowercased: "z",
              hasCommand: true,
              isAddingTask: false,
              isEditingInlineRow: false,
              isTextInputFirstResponder: false,
              hasUndoBanner: true
          )) == .undo)

    // 13e. Layout metrics smoothly account for collapsed & expanded "已完成 N" section
    let metricsNoComp = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 2,
        recommendedTotalCount: 2,
        hasSubtitle: false,
        completedCount: 0,
        isCompletedExpanded: false
    )
    let metricsCompCollapsed = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 2,
        recommendedTotalCount: 2,
        hasSubtitle: false,
        completedCount: 3,
        isCompletedExpanded: false
    )
    let metricsCompExpanded = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 2,
        recommendedTotalCount: 2,
        hasSubtitle: false,
        completedCount: 3,
        isCompletedExpanded: true
    )
    check("Dual-section layout height expands smoothly when toggling collapsible '已完成' section without clipping",
          metricsCompCollapsed.panelHeight > metricsNoComp.panelHeight
          && metricsCompExpanded.panelHeight > metricsCompCollapsed.panelHeight
          && metricsCompExpanded.listContentHeight > metricsCompCollapsed.listContentHeight)

    // -------------------------------------------------------------------------
    // 14. Cross-Day Carry-Over of Unfinished Formal Todos & Midnight Anchor Recalculation
    // -------------------------------------------------------------------------
    do {
        let carryDir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-crossday-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carryDir) }

        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let dayDec20 = ISO8601DateFormatter().date(from: "2026-12-20T09:30:00+08:00")!
        let dayDec28 = ISO8601DateFormatter().date(from: "2026-12-28T10:00:00+08:00")!
        let dayDec29 = ISO8601DateFormatter().date(from: "2026-12-29T09:15:00+08:00")!
        let dayDec30 = ISO8601DateFormatter().date(from: "2026-12-30T09:15:00+08:00")!

        let carryStore = TaskTriageStore(fileURL: carryDir.appendingPathComponent("task-triage.json"), timeZone: tz)

        // 14a. Add a 9-day-old custom task (Dec 20, beyond 5-workday / 7-calendar-day TTL),
        //      a yesterday custom task with relative date (Dec 28),
        //      and promote a yesterday MemoryHub candidate containing a relative date (Dec 28).
        let oldCustom = carryStore.addCustomTask(title: "整理季度容量评估文档", insertAtTop: false, now: dayDec20)!
        let yestCustom = carryStore.addCustomTask(title: "明天 20:00 执行灰测切流", insertAtTop: false, now: dayDec28)!

        let mhPromo = MemoryHubTaskCandidate(
            id: "mh-carry-promo",
            title: "2.4 灰度方案明天 20:00 切流",
            project: "Release",
            status: "IN_PROGRESS",
            nextStep: "确认灰度名单",
            updatedAt: "2026-12-28T09:40:00+08:00",
            personalFocus: "priority",
            priority: "P0",
            sourceDay: "2026-12-28"
        )
        let mhOther = MemoryHubTaskCandidate(
            id: "mh-carry-rec",
            title: "常规监控脚本巡检",
            project: "Ops",
            status: "OPEN",
            updatedAt: "2026-12-29T08:30:00+08:00",
            priority: "P1",
            sourceDay: "2026-12-29"
        )

        let planDec28 = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [mhPromo, mhOther],
                triageState: carryStore.loadState(),
                manualMorningPlannerRequest: true,
                now: dayDec28,
                timeZone: tz
            )
        )
        let recPromoDec28 = planDec28.recommendedCandidates.first(where: { $0.taskID == "mh-carry-promo" })!
        _ = carryStore.promoteCandidateToFormalTodo(candidate: recPromoDec28, insertAtTop: false, now: dayDec28)

        // Simulate TTL decay sweep on Dec 29: unfinished formalTodos MUST NEVER be auto-archived by TTL
        let mergedDec29 = TaskTriageStore.mergeActiveCandidates(
            memoryHubTasks: [mhPromo, mhOther],
            triageState: carryStore.loadState(),
            applyTTLDecay: true,
            referenceDate: dayDec29,
            timeZone: tz
        )
        carryStore.persistTTLAutoArchived(mergedDec29.autoArchivedCandidates, now: dayDec29)

        // Build DualSectionPlan on Dec 29 (today): all 3 unfinished formalTodos must carry over intact & deduped from recommendations
        let planDec29 = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [mhPromo, mhOther],
                triageState: carryStore.loadState(),
                manualMorningPlannerRequest: true,
                now: dayDec29,
                timeZone: tz
            )
        )
        let formalIDsDec29 = planDec29.formalTodos.map { $0.taskID ?? $0.id }
        let recIDsDec29 = planDec29.recommendedCandidates.map { $0.taskID ?? $0.id }
        let yestCustomDec29 = planDec29.formalTodos.first(where: { $0.id == yestCustom.id })
        let promoDec29 = planDec29.formalTodos.first(where: { $0.taskID == "mh-carry-promo" })
        check("Unfinished custom (9d & 1d old) and promoted formalTodos automatically carry over to today, exempt from TTL decay, and stay deduped from recommendations",
              formalIDsDec29 == [oldCustom.id, yestCustom.id, "mh-carry-promo"]
              && !recIDsDec29.contains("mh-carry-promo")
              && !recIDsDec29.contains(oldCustom.id)
              && !recIDsDec29.contains(yestCustom.id)
              && recIDsDec29.contains("mh-carry-rec")
              && !carryStore.loadState().isArchived(oldCustom.id))

        // 14b. Verify original anchor dates are preserved (never mutated) and relative dates dynamically recalculate across days
        let persistedFormals = carryStore.loadState().formalTodos
        let persistedYest = persistedFormals.first(where: { $0.id == yestCustom.id })
        let persistedPromo = persistedFormals.first(where: { $0.id == "mh-carry-promo" })
        let refreshedAtDec30 = ProactiveCyclePlanner.refreshFormalTodoCandidateForNewDay(yestCustomDec29!, now: dayDec30, timeZone: tz)
        let refreshedPromoAtDec30 = ProactiveCyclePlanner.refreshFormalTodoCandidateForNewDay(promoDec29!, now: dayDec30, timeZone: tz)
        check("Cross-day carried-over formalTodos preserve original anchor dates and recalculate relative dates across midnight (Dec 28 '明天' -> Dec 29 '今天（12/29）' -> Dec 30 '昨天（12/29）')",
              persistedYest?.dayKey == "2026-12-28"
              && persistedPromo?.dayKey == "2026-12-28"
              && yestCustomDec29?.sourceDateISO == "2026-12-28"
              && (yestCustomDec29?.displayTitle?.contains("今天（12/29）") == true)
              && yestCustomDec29?.title == "明天 20:00 执行灰测切流"
              && (promoDec29?.formattedCompactLine.contains("今天（12/29）") == true)
              && (refreshedAtDec30.displayTitle?.contains("昨天（12/29）") == true)
              && (refreshedPromoAtDec30.formattedCompactLine.contains("昨天（12/29）") == true))

        // 14c. Cross-day reorder works seamlessly across carried-over items and newly added today items
        let todayCustom = carryStore.addCustomTask(title: "今日新增回归检查", insertAtTop: false, now: dayDec29)!
        carryStore.reorderFormalTodos([todayCustom.id, "mh-carry-promo", oldCustom.id, yestCustom.id], now: dayDec29)
        let reorderedIDs = carryStore.loadState().activeFormalTodos(onDayKey: "2026-12-29").map(\.id)
        check("Reordering formalTodos works seamlessly across carried-over yesterday items and today's new items",
              reorderedIDs == [todayCustom.id, "mh-carry-promo", oldCustom.id, yestCustom.id])

        // 14d. Completing or archiving a carried-over formalTodo hides it persistently (no rebound on reload),
        //      and Cmd+Z Undo or restoring from '已完成' puts it back into today's visible formalTodos with original anchor intact
        _ = carryStore.markCompleted(taskID: yestCustom.id, title: yestCustom.title, now: dayDec29)
        _ = carryStore.archiveTask(taskID: oldCustom.id, title: oldCustom.title, now: dayDec29)
        let reloadedCarryStore = TaskTriageStore(fileURL: carryDir.appendingPathComponent("task-triage.json"), timeZone: tz)
        let planAfterHide = ProactiveCyclePlanner.buildDualSectionPlan(
            ProactiveCycleEvaluationInput(
                memoryHubTasks: [mhPromo, mhOther],
                triageState: reloadedCarryStore.loadState(),
                manualMorningPlannerRequest: true,
                now: dayDec29,
                timeZone: tz
            )
        )
        let hiddenIDs = Set(planAfterHide.formalTodos.map { $0.taskID ?? $0.id })
        check("Explicitly completing or archiving carried-over formalTodos hides them persistently across reloads with zero rebound",
              !hiddenIDs.contains(yestCustom.id)
              && !hiddenIDs.contains(oldCustom.id)
              && hiddenIDs.contains("mh-carry-promo")
              && hiddenIDs.contains(todayCustom.id))

        // Undo archive (in-memory LIFO) restores oldCustom into visible list
        _ = carryStore.undoLastAction(at: dayDec29.addingTimeInterval(120))
        check("Cmd+Z Undo restores archived carried-over formalTodo back into today's visible formalTodos",
              carryStore.loadState().activeFormalTodos(onDayKey: "2026-12-29").contains(where: { $0.id == oldCustom.id }))

        // Cross-restart restore of yesterday/today completed formalTodo from '已完成' puts it back with original 2026-12-28 anchor
        let restoredStore = TaskTriageStore(fileURL: carryDir.appendingPathComponent("task-triage.json"), timeZone: tz)
        _ = restoredStore.restoreCompletedTask(taskID: yestCustom.id, now: dayDec29.addingTimeInterval(3600))
        let restoredItem = restoredStore.loadState().activeFormalTodos(onDayKey: "2026-12-29").first(where: { $0.id == yestCustom.id })
        check("Restoring a completed carried-over formalTodo from '已完成' returns it to today's visible list with original anchor dayKey preserved",
              restoredItem != nil && restoredItem?.dayKey == "2026-12-28")

        // 14e. Legacy task-triage.json (without sourceDateISO / previousFormalSourceDateISO) carries over & restores cleanly
        let legacyCrossURL = carryDir.appendingPathComponent("legacy-crossday.json")
        let legacyCrossJSON = """
        {
          "schemaVersion": 2,
          "updatedAtISO": "2026-12-28T20:00:00+08:00",
          "completed": {
            "local:yestdone": {
              "taskID": "local:yestdone",
              "title": "昨天误点完成的任务",
              "reason": "manual",
              "updatedAtISO": "2026-12-28T19:30:00+08:00",
              "wasFormalTodo": true,
              "previousFormalIndex": 0,
              "previousFormalDayKey": "2026-12-28"
            }
          },
          "snoozed": {},
          "archived": {},
          "pinnedIDs": [],
          "customTasks": [
            {
              "id": "local:yestopen",
              "title": "昨天未完成的旧格式事项",
              "project": "",
              "priority": "P1",
              "nextStep": "",
              "pinned": false,
              "createdAtISO": "2026-12-28T11:00:00+08:00",
              "updatedAtISO": "2026-12-28T11:00:00+08:00"
            }
          ],
          "overrides": {},
          "lastAdoptedAtByKey": {},
          "formalTodos": [
            {
              "id": "local:yestopen",
              "title": "昨天未完成的旧格式事项",
              "project": "",
              "priority": "P1",
              "nextStep": "",
              "source": "custom",
              "originTaskID": "local:yestopen",
              "dayKey": "2026-12-28",
              "addedAtISO": "2026-12-28T11:00:00+08:00",
              "updatedAtISO": "2026-12-28T11:00:00+08:00"
            }
          ]
        }
        """
        try legacyCrossJSON.data(using: .utf8)!.write(to: legacyCrossURL)
        let legacyCrossStore = TaskTriageStore(fileURL: legacyCrossURL, timeZone: tz)
        let carriedLegacy = legacyCrossStore.loadState().activeFormalTodos(onDayKey: "2026-12-29")
        let yestCompletedItems = legacyCrossStore.recentCompletedTasks(now: dayDec29)
        _ = legacyCrossStore.restoreCompletedTask(taskID: "local:yestdone", now: dayDec29)
        let afterLegacyRestore = legacyCrossStore.loadState().activeFormalTodos(onDayKey: "2026-12-29")
        check("Legacy task-triage.json carries over yesterday's unfinished formalTodos to today and restores yesterday's completed item cleanly",
              carriedLegacy.map(\.id) == ["local:yestopen"]
              && yestCompletedItems.map(\.id) == ["local:yestdone"]
              && afterLegacyRestore.map(\.id) == ["local:yestdone", "local:yestopen"]
              && afterLegacyRestore.first?.dayKey == "2026-12-28")
    } catch {
        check("Cross-day carry-over test setup succeeded", false)
    }
}
