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

    // 3c. Archive (X) + Undo expires strictly after 5.0 seconds
    _ = undoStore.archiveTask(taskID: "t5", title: "端侧坐姿算法微调", reason: "manual", now: t0)
    check("P0-3 Archive takes effect immediately and Undo expires after 5 seconds",
          undoStore.loadState().isArchived("t5")
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(4.9)) != nil
          && undoStore.activeUndoEntry(at: t0.addingTimeInterval(5.1)) == nil
          && undoStore.undoLastAction(at: t0.addingTimeInterval(5.2)) == nil
          && undoStore.loadState().isArchived("t5"))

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
}
