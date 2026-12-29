import Foundation
import FreeWindowNextCore

func runCycleIntentionTests() {
    print("--- Cycle Intention Recommender, Gate State Machine, Feedback Store & Drift Monitor Tests ---")

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("fw-cycle-intention-test-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    // 1. Legacy AppConfig JSON compatibility (missing cycleIntentionEnabled defaults to true)
    let legacyJSON = """
    {
      "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1",
      "openAIModel": "hy4",
      "workMinutes": 50,
      "shortBreakMinutes": 6,
      "longBreakMinutes": 15,
      "cameraPostureEnabled": true,
      "thrashAlertEnabled": false,
      "launchAtLogin": true,
      "currentTaskTag": "重构任务"
    }
    """
    let legacyCfgURL = tmpDir.appendingPathComponent("legacy-config.json")
    try! Data(legacyJSON.utf8).write(to: legacyCfgURL)
    let decodedLegacy = AppConfigStore.load(from: legacyCfgURL)
    check("CycleIntention legacy AppConfig JSON defaults cycleIntentionEnabled=true without losing existing fields",
          decodedLegacy.cycleIntentionEnabled == true
          && decodedLegacy.workMinutes == 50
          && decodedLegacy.openAIModel == "hy4"
          && decodedLegacy.currentTaskTag == "重构任务"
          && decodedLegacy.cameraPostureEnabled == true)

    var editedCfg = decodedLegacy
    editedCfg.cycleIntentionEnabled = false
    let savedDisabled = try! AppConfigStore.savePreferences(from: editedCfg, trimmedAPIKey: "", at: legacyCfgURL)
    let reloadedDisabled = AppConfigStore.load(from: legacyCfgURL)
    check("CycleIntention savePreferences persists cycleIntentionEnabled=false",
          savedDisabled.cycleIntentionEnabled == false && reloadedDisabled.cycleIntentionEnabled == false)

    // 2. Natural short label (no awkward hard truncation) & Memory Hub priority parsing
    check("CycleIntention naturalShortLabel extracts clean clause before separator and avoids dangling particle",
          CycleIntentionRecommender.naturalShortLabel("重构番茄钟：开局焦点任务推荐闭环", maxLength: 10) == "重构番茄钟"
          && CycleIntentionRecommender.naturalShortLabel("FreeWindowNext Core Architecture Refactor", maxLength: 14) == "FreeWindowNext"
          && CycleIntentionRecommender.naturalShortLabel("推进数据与指标口径的对齐工作", maxLength: 5) == "推进数据")

    let tasksURL = tmpDir.appendingPathComponent("tasks.json")
    let sampleTasksJSON: [String: Any] = [
        "t-p0": [
            "id": "t-p0",
            "title": "评测体系：补齐负样本基线",
            "project": "eval-pipeline",
            "project_label": "评测体系",
            "priority": "P0",
            "status": "OPEN",
            "next_step": "跑通 30 条评测回归用例",
            "aliases": ["eval-pipeline"],
            "updated_at": "2026-12-28T09:00:00+08:00"
        ],
        "t-p1": [
            "id": "t-p1",
            "title": "FreeWindowNext 开局推荐",
            "project": "freewindow-next",
            "project_label": "FreeWindowNext",
            "priority": "P1",
            "status": "OPEN",
            "next_step": "完成状态机与单测",
            "aliases": ["freewindow-next"],
            "updated_at": "2026-12-28T10:00:00+08:00"
        ],
        "t-p2": [
            "id": "t-p2",
            "title": "整理周报模板与归档",
            "project": "ops-docs",
            "priority": "P2",
            "status": "OPEN",
            "updated_at": "2026-12-26T10:00:00+08:00"
        ]
    ]
    try! JSONSerialization.data(withJSONObject: sampleTasksJSON).write(to: tasksURL)
    let loadedTasks = MemoryHubContextLoader(tasksFileURL: tasksURL).loadActiveTasks()
    check("CycleIntention MemoryHubContextLoader preserves priority field (P0/P1/P2)",
          loadedTasks.first(where: { $0.id == "t-p0" })?.priority == "P0"
          && loadedTasks.first(where: { $0.id == "t-p1" })?.priority == "P1"
          && loadedTasks.first(where: { $0.id == "t-p2" })?.priority == "P2")

    // 3. Recommender ranking: continuity, priority debt, rhythm golden hour, negative feedback demotion, <3 fallback
    let refDate = ISO8601DateFormatter().date(from: "2026-12-28T10:30:00+08:00")!
    let taskA = MemoryHubTaskCandidate(
        id: "task-a",
        title: "重构番茄钟推荐器",
        project: "FreeWindowNext",
        projectKey: "freewindow-next",
        status: "OPEN",
        nextStep: "完成核心排序算法",
        aliases: ["freewindow-next"],
        updatedAt: "2026-12-28T09:00:00+08:00",
        priority: "P1"
    )
    let taskB = MemoryHubTaskCandidate(
        id: "task-b",
        title: "P0 线上延迟排查",
        project: "backend-core",
        projectKey: "backend-core",
        status: "OPEN",
        nextStep: "定位慢查询火焰图",
        aliases: ["backend-core"],
        updatedAt: "2026-12-28T08:00:00+08:00",
        priority: "P0"
    )
    let taskC = MemoryHubTaskCandidate(
        id: "task-c",
        title: "团队文档归档整理",
        project: "docs",
        projectKey: "docs",
        status: "OPEN",
        updatedAt: "2026-12-20T08:00:00+08:00",
        priority: "P2"
    )
    let taskD = MemoryHubTaskCandidate(
        id: "task-d",
        title: "季度复盘材料润色",
        project: "review",
        projectKey: "review",
        status: "OPEN",
        updatedAt: "2026-12-25T08:00:00+08:00",
        priority: "P2"
    )

    let rhythm = RhythmMemorySnapshot(
        targetHighInterruptHours: [14, 15],
        bestFocusHours: [9, 10],
        projectTimeBill: [
            RhythmProjectBillItem(tag: "模型效果评测", minutes: 120, sessions: 3, sharePct: 50),
            RhythmProjectBillItem(tag: "接口压测优化", minutes: 60, sessions: 2, sharePct: 25),
        ]
    )

    // 3a. Priority debt: P0 taskB with 0 recent focus minutes beats P1 taskA that already got 90m (no continuity)
    let debtCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskA, taskB, taskC, taskD],
        recentHistory: RecentFocusHistorySnapshot(
            lastCycleTaskID: nil,
            recentMinutesByTaskID: ["task-a": 90.0, "task-b": 0.0]
        ),
        rhythmMemory: rhythm,
        currentHour: 10,
        referenceDate: refDate
    )
    let debtRecs = CycleIntentionRecommender.recommend(context: debtCtx)
    check("CycleIntentionRecommender ranks P0 task with priority debt #1 during golden hour",
          debtRecs.count == 4
          && debtRecs[0].id == "task-b"
          && debtRecs[0].reason == "高优欠账")

    // 3b. Continuity bonus: continuing taskA from last cycle lifts taskA above P0 or to top with "延续上轮"
    let continuityCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskA, taskB, taskC, taskD],
        recentHistory: RecentFocusHistorySnapshot(
            lastCycleTaskID: "task-a",
            lastCycleTag: "重构番茄钟推荐器",
            recentMinutesByTaskID: ["task-a": 45.0, "task-b": 45.0]
        ),
        rhythmMemory: rhythm,
        currentHour: 10,
        activeWorkspaceName: "freewindow-next",
        referenceDate: refDate
    )
    let continuityRecs = CycleIntentionRecommender.recommend(context: continuityCtx)
    check("CycleIntentionRecommender boosts previous cycle task with 延续上轮 reason",
          continuityRecs.first?.id == "task-a" && continuityRecs.first?.reason == "延续上轮")

    // 3c. Rhythm hour sensitivity: golden hour boosts deep P0 more than low-energy/high-interrupt hour
    let goldenCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskB, taskC],
        rhythmMemory: rhythm,
        currentHour: 10,
        referenceDate: refDate
    )
    let interruptCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskB, taskC],
        rhythmMemory: rhythm,
        currentHour: 14,
        referenceDate: refDate
    )
    let goldenB = CycleIntentionRecommender.recommend(context: goldenCtx).first(where: { $0.id == "task-b" })!.score
    let interruptB = CycleIntentionRecommender.recommend(context: interruptCtx).first(where: { $0.id == "task-b" })!.score
    let goldenC = CycleIntentionRecommender.recommend(context: goldenCtx).first(where: { $0.id == "task-c" })!.score
    let interruptC = CycleIntentionRecommender.recommend(context: interruptCtx).first(where: { $0.id == "task-c" })!.score
    check("CycleIntentionRecommender applies rhythm curve (golden hour boosts P0; interrupt hour favors lighter P2)",
          goldenB > interruptB && interruptC > goldenC)

    // 3d. Negative feedback demotion & adoption boost
    let feedbackProfile = IntentionFeedbackProfile(
        items: [
            "task-b": IntentionFeedbackItem(
                id: "task-b",
                label: "线上延迟排查",
                shownCount: 6,
                selectedCount: 0,
                rejectedCount: 5,
                hourlyRejected: ["10": 4]
            ),
            "task-a": IntentionFeedbackItem(
                id: "task-a",
                label: "重构番茄钟推荐器",
                shownCount: 5,
                selectedCount: 4,
                rejectedCount: 0,
                hourlySelected: ["10": 3]
            ),
        ]
    )
    let fbCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskA, taskB, taskC, taskD],
        rhythmMemory: rhythm,
        feedbackProfile: feedbackProfile,
        currentHour: 10,
        referenceDate: refDate
    )
    let fbRecs = CycleIntentionRecommender.recommend(context: fbCtx)
    let idxA = fbRecs.firstIndex(where: { $0.id == "task-a" }) ?? 99
    let idxB = fbRecs.firstIndex(where: { $0.id == "task-b" }) ?? 99
    check("CycleIntentionRecommender demotes heavily rejected task and promotes frequently adopted task",
          idxA == 0 && idxB > idxA)

    // 3e. Fewer than 3 Memory Hub tasks -> supplements with recent real focus tags & rhythm bill (excluding 常规专注)
    let sparseCtx = CycleIntentionRecommendationContext(
        memoryHubTasks: [taskA],
        recentHistory: RecentFocusHistorySnapshot(
            recentTags: [
                RecentFocusTagStat(tag: "常规专注", minutes: 300, sessions: 5),
                RecentFocusTagStat(tag: "坐姿功耗调优", minutes: 90, sessions: 2),
                RecentFocusTagStat(tag: "重构番茄钟推荐器", minutes: 45, sessions: 1), // dup with taskA
            ]
        ),
        rhythmMemory: rhythm,
        currentHour: 10,
        referenceDate: refDate
    )
    let sparseRecs = CycleIntentionRecommender.recommend(context: sparseCtx)
    check("CycleIntentionRecommender supplements <3 Memory Hub tasks to 3-4 unique real focus candidates",
          sparseRecs.count >= 3 && sparseRecs.count <= 4
          && !sparseRecs.contains(where: { $0.shortLabel == "常规专注" })
          && sparseRecs.contains(where: { $0.source == .memoryHub && $0.id == "task-a" })
          && sparseRecs.contains(where: { $0.source == .recentFocusLog && $0.title == "坐姿功耗调优" })
          && sparseRecs.contains(where: { $0.source == .rhythmBill }))

    // 3f. RecentFocusLogReader reads local JSONL logs without writing
    let logTestDir = tmpDir.appendingPathComponent("reader-logs", isDirectory: true)
    let logTestLogger = EventLogger(logsDirectory: logTestDir)
    logTestLogger.log(
        event: "auto_task_tagged",
        taskTag: "坐姿功耗调优",
        payload: ["tag": "坐姿功耗调优", "duration_s": "2700", "canonical_task_id": "task-a"],
        now: refDate
    )
    let readHistory = RecentFocusLogReader.load(logsDirectory: logTestDir, referenceDate: refDate, lookbackDays: 3)
    check("RecentFocusLogReader extracts lastCycleTaskID, lastCycleTag, and recent minutes from JSONL",
          readHistory.lastCycleTaskID == "task-a"
          && readHistory.lastCycleTag == "坐姿功耗调优"
          && (readHistory.recentMinutesByTaskID["task-a"] ?? 0) >= 44.9
          && readHistory.recentTags.first?.tag == "坐姿功耗调优")

    // 4. IntentionFeedbackStore persistence (0600), secret redaction, and closed-loop weight demotion
    let fbURL = tmpDir.appendingPathComponent("intention-feedback.json")
    let fbStore = IntentionFeedbackStore(fileURL: fbURL)
    let initialRecs = CycleIntentionRecommender.recommend(context: debtCtx)
    fbStore.recordShown(candidates: initialRecs, now: refDate)
    for _ in 0..<3 {
        fbStore.recordRejection(
            shown: initialRecs,
            customGoal: "排查 sk-secret1234567890abcd test@corp.com 慢接口",
            hour: 10,
            now: refDate
        )
    }
    let fbMode = (try? FileManager.default.attributesOfItem(atPath: fbURL.path)[.posixPermissions] as? Int) ?? 0
    let fbRawText = (try? String(contentsOf: fbURL, encoding: .utf8)) ?? ""
    let loadedFB = fbStore.load()
    check("IntentionFeedbackStore persists 0600 JSON, redacts secrets, and increments rejection counts",
          (fbMode & 0o777) == 0o600
          && !fbRawText.contains("sk-secret1234567890abcd")
          && !fbRawText.contains("test@corp.com")
          && loadedFB.totalRejected == 3
          && (loadedFB.items["task-b"]?.rejectedCount ?? 0) == 3
          && loadedFB.scoreAdjustment(forKey: "task-b", hour: 10) < -10.0)

    // 5. CycleIntentionStateMachine: opening gate, max 2 selection, meeting/away exemption, 90s timeout & non-deadlock resume
    let sm = CycleIntentionStateMachine(
        config: CycleIntentionGateConfig(
            enabled: true,
            maxSelections: 2,
            inactivityTimeoutSeconds: 90,
            resumeIdleThresholdSeconds: 5
        )
    )
    let pomodoro = AutoPomodoroEngine(settings: AutoPomodoroSettings(workSeconds: 2700))
    var t: TimeInterval = 1_700_000_000

    // 5a. Meeting or away state MUST NOT pop overlay
    let meetingSignals = CycleIntentionTickSignals(
        now: t,
        pomodoroPhase: .pausedMeeting,
        workElapsed: 0,
        isMeetingActive: true,
        isUserPresent: true
    )
    let awaySignals = CycleIntentionTickSignals(
        now: t + 1,
        pomodoroPhase: .pausedAway,
        workElapsed: 0,
        isUserPresent: false,
        idleSeconds: 120
    )
    let sleepSignals = CycleIntentionTickSignals(
        now: t + 2,
        pomodoroPhase: .working,
        workElapsed: 0,
        isScreenAsleepOrLocked: true,
        isUserPresent: true
    )
    check("CycleIntentionStateMachine never presents during meeting, away, or screen sleep",
          sm.evaluateTick(signals: meetingSignals, candidatesProvider: { initialRecs }).isEmpty
          && sm.evaluateTick(signals: awaySignals, candidatesProvider: { initialRecs }).isEmpty
          && sm.evaluateTick(signals: sleepSignals, candidatesProvider: { initialRecs }).isEmpty
          && !sm.isOverlayPresented)

    // 5b. User returns to seat (working, workElapsed == 0) -> presents overlay & pauses pomodoro timer
    t += 10
    let readySignals = CycleIntentionTickSignals(
        now: t,
        pomodoroPhase: .working,
        workElapsed: pomodoro.workElapsed,
        isUserPresent: true,
        idleSeconds: 0,
        currentHour: 10
    )
    let presentActions = sm.evaluateTick(signals: readySignals, candidatesProvider: { initialRecs })
    let pausedBeforeSelect = sm.shouldPausePomodoroTick(workElapsed: pomodoro.workElapsed, pomodoroPhase: pomodoro.phase)
    // Simulate 15s passing while user reads overlay: wall clock held, workElapsed stays 0
    pomodoro.holdWallClockAtCycleStart(nowWallTime: t)
    t += 15
    pomodoro.holdWallClockAtCycleStart(nowWallTime: t)
    check("CycleIntentionStateMachine presents on fresh cycle and pauses Pomodoro timer until selection",
          presentActions.contains(where: { if case .presentOverlay = $0 { return true }; return false })
          && presentActions.contains(where: { if case .logEvent(let ev, _, _) = $0 { return ev == "cycle_intention_shown" }; return false })
          && sm.isOverlayPresented
          && pausedBeforeSelect
          && pomodoro.workElapsed == 0)

    // 5c. Enforce max 2 selections constraint
    let t1 = sm.toggleSelection(candidateID: initialRecs[0].id, currentSelectedIDs: [])
    let t2 = sm.toggleSelection(candidateID: initialRecs[1].id, currentSelectedIDs: t1.selectedIDs)
    let t3 = sm.toggleSelection(candidateID: initialRecs[2].id, currentSelectedIDs: t2.selectedIDs)
    let tUn = sm.toggleSelection(candidateID: initialRecs[0].id, currentSelectedIDs: t3.selectedIDs)
    check("CycleIntentionStateMachine enforces max 2 focus selections and supports deselect",
          t1.selectedIDs.count == 1 && !t1.rejectedBecauseFull
          && t2.selectedIDs.count == 2 && !t2.rejectedBecauseFull
          && t3.selectedIDs.count == 2 && t3.rejectedBecauseFull
          && tUn.selectedIDs.count == 1 && !tUn.rejectedBecauseFull)

    // 5d. 90s inactivity auto-dismiss into non-deadlocking standby + resume when user moves mouse again
    sm.recordUserInteraction(at: t)
    let at89 = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 89, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 89),
        candidatesProvider: { initialRecs }
    )
    let at90 = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 90, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 90),
        candidatesProvider: { initialRecs }
    )
    check("CycleIntentionStateMachine auto-dismisses after 90s inactivity without deadlocking",
          at89.isEmpty
          && at90 == [CycleIntentionAction.dismissOverlay(reason: StandbyDismissReason.inactivityTimeout.rawValue)]
          && !sm.isOverlayPresented
          && sm.isAwaitingOrStandby)

    // User returns and moves mouse (idle drops from 90 -> 0) -> reopens cleanly!
    let reopenedOnActivity = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 110, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 0, currentHour: 10),
        candidatesProvider: { initialRecs }
    )
    check("CycleIntentionStateMachine reopens cleanly from timeout standby when user resumes mouse activity",
          reopenedOnActivity.contains(where: { if case .presentOverlay = $0 { return true }; return false })
          && sm.isOverlayPresented)

    // 5e. Confirming 2 candidates unlocks timer and sets PetHUD display label "任务A +1"
    let confirmStore = IntentionFeedbackStore(fileURL: tmpDir.appendingPathComponent("confirm-fb.json"))
    let confirmActions = sm.confirmSelection(
        candidateIDs: [initialRecs[0].id, initialRecs[1].id, initialRecs[2].id], // 3rd must be capped to 2
        at: t + 115,
        hour: 10,
        feedbackStore: confirmStore
    )
    let lockedTwo = sm.lockedIntention
    let pausedAfterSelect = sm.shouldPausePomodoroTick(workElapsed: 0, pomodoroPhase: .working)
    // Now tick pomodoro 10s -> workElapsed advances from 0 to 10 (NOT including the 115s overlay wait!)
    pomodoro.holdWallClockAtCycleStart(nowWallTime: t + 115)
    _ = pomodoro.tick(nowWallTime: t + 125, signals: PresenceSnapshot(idleSeconds: 0))
    check("CycleIntentionStateMachine caps selection at 2, formats PetHUD 'A +1', unlocks timer cleanly",
          lockedTwo?.selectedCandidates.count == 2
          && lockedTwo?.petDisplayLabel == "\(initialRecs[0].shortLabel) +1"
          && !pausedAfterSelect
          && Int(pomodoro.workElapsed) == 10
          && confirmActions.contains(where: { if case .logEvent(let ev, _, _) = $0 { return ev == "cycle_intention_selected" }; return false })
          && confirmStore.load().totalSelected == 1)

    // 5f. Cycle outcome alignment + beginNewCycle + reject with empty & custom goal + skip + disable
    let alignedOutcome = sm.completeCycle(
        actualElapsedSeconds: 2700,
        actualTag: initialRecs[0].shortLabel,
        actualCanonicalTaskID: initialRecs[0].taskID,
        driftCount: 0,
        driftSeconds: 0
    )
    check("CycleIntentionStateMachine computes aligned outcome at cycle end",
          alignedOutcome?.alignment == .aligned && alignedOutcome?.decisionKind == .selected)

    sm.beginNewCycle(trigger: "break_completed")
    _ = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 200, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 0),
        candidatesProvider: { initialRecs }
    )
    let rejectActions = sm.submitRejection(customGoal: nil, at: t + 205, hour: 10, feedbackStore: confirmStore)
    check("CycleIntentionStateMachine supports empty '都不准' rejection and unlocks timer",
          sm.lockedIntention?.decisionKind == .rejected
          && sm.lockedIntention?.customGoalText == nil
          && !sm.shouldPausePomodoroTick(workElapsed: 0, pomodoroPhase: .working)
          && rejectActions.contains(where: { if case .logEvent(let ev, _, let p) = $0 { return ev == "cycle_intention_rejected" && p["has_custom_goal"] == "false" }; return false }))

    sm.beginNewCycle(trigger: "break_completed")
    _ = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 300, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 0),
        candidatesProvider: { initialRecs }
    )
    let skipActions = sm.skipSelection(reason: "user_skip", at: t + 303, hour: 10, feedbackStore: confirmStore)
    check("CycleIntentionStateMachine supports Esc skip and unlocks timer",
          sm.lockedIntention?.decisionKind == .skipped
          && skipActions.contains(where: { if case .logEvent(let ev, _, _) = $0 { return ev == "cycle_intention_skipped" }; return false }))

    sm.beginNewCycle(trigger: "break_completed")
    _ = sm.evaluateTick(
        signals: CycleIntentionTickSignals(now: t + 400, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 0),
        candidatesProvider: { initialRecs }
    )
    let disableActions = sm.setEnabled(false)
    check("CycleIntentionStateMachine setEnabled(false) dismisses active overlay and disables gate",
          disableActions == [.dismissOverlay(reason: "disabled_by_user")]
          && !sm.shouldPausePomodoroTick(workElapsed: 0, pomodoroPhase: .working))

    // 6. CycleIntentionDriftMonitor: >=180s trigger, helper exclusion, instant reset on return, cooldown anti-spam
    let driftMonitor = CycleIntentionDriftMonitor(
        config: CycleIntentionDriftConfig(
            driftThresholdSeconds: 180,
            cooldownSeconds: 600,
            shortSwitchGraceSeconds: 25
        )
    )
    let codingIntention = LockedCycleIntention(
        decisionKind: .selected,
        selectedCandidates: [
            IntentionCandidate(
                id: "task-a",
                taskID: "task-a",
                title: "FreeWindowNext 开局推荐开发",
                shortLabel: "开局推荐开发",
                reason: "延续上轮",
                project: "freewindow-next",
                aliases: ["freewindow-next"]
            )
        ],
        lockedAt: 10_000
    )
    driftMonitor.setLockedIntention(codingIntention)

    var dt: TimeInterval = 10_000
    // 6a. Working in Cursor on freewindow-next + helper tools (Finder, Terminal, Chrome GitHub docs) -> NO drift
    _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Cursor", sanitizedWindowTitle: "CycleIntentionRecommender.swift — freewindow-next", workspaceName: "freewindow-next"))
    dt += 10
    let helperFinder = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Finder"))
    dt += 10
    let helperChrome = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Google Chrome", sanitizedWindowTitle: "Apple Developer Documentation — Swift"))
    check("CycleIntentionDriftMonitor excludes system helpers and technical reference browsing from drift",
          !helperFinder.isDrifting && !helperChrome.isDrifting && driftMonitor.continuousDriftSeconds == 0)

    // 6b. Short switch (20s) to WeChat then back to Cursor -> tolerated without drift
    for _ in 0..<2 {
        dt += 10
        _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "WeChat", sanitizedWindowTitle: "微信"))
    }
    dt += 5
    let afterShortReturn = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Cursor", workspaceName: "freewindow-next"))
    check("CycleIntentionDriftMonitor tolerates short switches (<25s) and resets immediately on return",
          !afterShortReturn.isDrifting && driftMonitor.continuousDriftSeconds == 0)

    // 6c. Sustained 180s on Bilibili/entertainment -> triggers subtle drift hint + sanitized event
    var emittedDriftEvents: [CycleIntentionDriftEvent] = []
    var stateBefore180: CycleIntentionDriftState?
    var stateAt180: CycleIntentionDriftState?
    for sec in 1...18 {
        dt += 10
        let st = driftMonitor.observe(DriftObservationSample(
            now: dt,
            appName: "Google Chrome",
            sanitizedWindowTitle: "哔哩哔哩 - 热门视频推荐 https://bilibili.com/video/123"
        ))
        if sec == 17 { stateBefore180 = st }
        if sec == 18 { stateAt180 = st }
        if let ev = st.emittedEvent { emittedDriftEvents.append(ev) }
    }
    check("CycleIntentionDriftMonitor triggers at >=180s continuous drift with sanitized event payload",
          stateBefore180?.isDrifting == false
          && stateAt180?.isDrifting == true
          && (stateAt180?.driftSubtitle?.contains("开局推荐开发") ?? false)
          && emittedDriftEvents.count == 1
          && emittedDriftEvents[0].driftSeconds >= 180
          && !(emittedDriftEvents[0].logPayload().values.joined(separator: " ").contains("bilibili.com")))

    // 6d. Cooldown (600s) prevents event spam while still drifting
    for _ in 0..<10 {
        dt += 10
        let st = driftMonitor.observe(DriftObservationSample(
            now: dt,
            appName: "Google Chrome",
            sanitizedWindowTitle: "哔哩哔哩 - 热门视频推荐"
        ))
        if let ev = st.emittedEvent { emittedDriftEvents.append(ev) }
    }
    check("CycleIntentionDriftMonitor suppresses duplicate drift events during 600s cooldown",
          driftMonitor.isDrifting && emittedDriftEvents.count == 1)

    // 6e. Returning to locked focus immediately restores calm state
    dt += 5
    let recovered = driftMonitor.observe(DriftObservationSample(
        now: dt,
        appName: "Cursor",
        sanitizedWindowTitle: "CycleIntentionStateMachine.swift — freewindow-next",
        workspaceName: "freewindow-next"
    ))
    check("CycleIntentionDriftMonitor immediately resets calm state upon returning to locked focus",
          !recovered.isDrifting
          && recovered.driftSubtitle == nil
          && driftMonitor.continuousDriftSeconds == 0)

    // 6f. Switching to an unrelated repository for >=180s after cooldown triggers unrelated_workspace drift
    dt += 700
    _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Cursor", workspaceName: "freewindow-next"))
    var unrelatedEvent: CycleIntentionDriftEvent?
    for _ in 1...19 {
        dt += 10
        let st = driftMonitor.observe(DriftObservationSample(
            now: dt,
            appName: "Cursor",
            sanitizedWindowTitle: "README.md — unrelated-side-repo",
            workspaceName: "unrelated-side-repo"
        ))
        if let ev = st.emittedEvent { unrelatedEvent = ev }
    }
    check("CycleIntentionDriftMonitor detects sustained drift onto unrelated workspace after cooldown",
          driftMonitor.isDrifting && unrelatedEvent?.reason == "unrelated_workspace")

    // 6g. Skipped intention keeps drift monitor silent
    driftMonitor.setLockedIntention(LockedCycleIntention(decisionKind: .skipped, lockedAt: dt))
    for _ in 1...20 {
        dt += 10
        _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Google Chrome", sanitizedWindowTitle: "YouTube"))
    }
    check("CycleIntentionDriftMonitor stays silent when user skipped opening intention",
          !driftMonitor.isDrifting && driftMonitor.totalDriftEventsInCycle == 0)

    // 6h. Regression (2026-12-29 15:57 incident): AI coding/work tools (Grok Build, ChatGPT) are recognized as work apps,
    // and returning from off-focus IM to auxiliary/browser tools for >= 30s clears stale drift instead of sticking for 26 minutes.
    driftMonitor.setLockedIntention(codingIntention)
    let grokCat = CycleIntentionDriftMonitor.classifyApp(appName: "Grok Build")
    let chatgptCat = CycleIntentionDriftMonitor.classifyApp(appName: "ChatGPT")
    for _ in 1...19 {
        dt += 10
        _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "企业微信", sanitizedWindowTitle: "企业微信"))
    }
    let driftedAfterIM = driftMonitor.isDrifting
    // Returning to Google Chrome (auxiliary browser) for 30s clears stale IM drift
    var clearedOnBrowser = false
    for _ in 1...3 {
        dt += 10
        let st = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Google Chrome", sanitizedWindowTitle: "Dashboard"))
        clearedOnBrowser = !st.isDrifting
    }
    // Re-trigger IM drift, then return to Grok Build -> clears immediately as IDE aligned work
    for _ in 1...19 {
        dt += 10
        _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "企业微信", sanitizedWindowTitle: "企业微信"))
    }
    let driftedAgain = driftMonitor.isDrifting
    dt += 5
    let backToGrok = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Grok Build", sanitizedWindowTitle: "freewindow-next"))
    check("AI work apps (Grok Build/ChatGPT) classify cleanly and returning to work/browser tools clears stale IM drift without sticking",
          grokCat == .ide
          && chatgptCat == .docs
          && driftedAfterIM
          && clearedOnBrowser
          && driftedAgain
          && !backToGrok.isDrifting
          && driftMonitor.continuousDriftSeconds == 0)

    // 7. Regression: Launch while locked/away (12:27 -> 14:10 incident) MUST present opening bar and hold workElapsed=0 on return
    do {
        let awayEng = AutoPomodoroEngine(settings: AutoPomodoroSettings(workSeconds: 2700, idlePauseThresholdSeconds: 60, naturalBreakResetSeconds: 300))
        let awaySM = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
        awaySM.beginNewCycle(trigger: "app_launch")
        let awayFB = IntentionFeedbackStore(fileURL: tmpDir.appendingPathComponent("away-return-fb.json"))

        var presentCount = 0
        func simulateTick(
            now: TimeInterval,
            idleSeconds: TimeInterval,
            screenLocked: Bool = false,
            manualDND: Bool = false,
            meetingActive: Bool = false
        ) -> [CycleIntentionAction] {
            let snap = PresenceSnapshot(
                idleSeconds: idleSeconds,
                audioInputInUse: meetingActive,
                manualDND: manualDND
            )
            let userPresent = snap.isUserPresent(idlePauseThreshold: awayEng.settings.idlePauseThresholdSeconds)
            var actions = awaySM.evaluateTick(
                signals: CycleIntentionTickSignals(
                    now: now,
                    pomodoroPhase: awayEng.phase,
                    workElapsed: awayEng.workElapsed,
                    isMeetingActive: meetingActive,
                    isManualDND: manualDND,
                    isScreenAsleepOrLocked: screenLocked,
                    isUserPresent: userPresent,
                    idleSeconds: idleSeconds,
                    currentHour: 14
                ),
                candidatesProvider: { initialRecs }
            )
            let gated = awaySM.shouldPausePomodoroTick(workElapsed: awayEng.workElapsed, pomodoroPhase: awayEng.phase)
            let holdFresh = awaySM.shouldHoldWorkClockAtCycleStart(workElapsed: awayEng.workElapsed, pomodoroPhase: awayEng.phase)
            if gated && !manualDND && !meetingActive && userPresent && !screenLocked {
                awayEng.holdWallClockAtCycleStart(nowWallTime: now)
            } else {
                let events = awayEng.tick(nowWallTime: now, signals: snap, holdFreshCycleStart: holdFresh)
                if !events.isEmpty {
                    let postActions = awaySM.evaluateTick(
                        signals: CycleIntentionTickSignals(
                            now: now,
                            pomodoroPhase: awayEng.phase,
                            workElapsed: awayEng.workElapsed,
                            isMeetingActive: meetingActive,
                            isManualDND: manualDND,
                            isScreenAsleepOrLocked: screenLocked,
                            isUserPresent: userPresent,
                            idleSeconds: idleSeconds,
                            currentHour: 14
                        ),
                        candidatesProvider: { initialRecs }
                    )
                    actions.append(contentsOf: postActions)
                }
            }
            for act in actions {
                if case .presentOverlay = act { presentCount += 1 }
            }
            return actions
        }

        // 12:27 launch while locked/away (workElapsed = 0, idleSeconds = 1369)
        var wall: TimeInterval = 1_766_900_000
        let firstTickActions = simulateTick(now: wall, idleSeconds: 1369, screenLocked: true)
        check("Away-launch regression enters paused_away at workElapsed=0 without popping overlay",
              awayEng.phase == .pausedAway
              && awayEng.workElapsed == 0
              && firstTickActions.isEmpty
              && !awaySM.isOverlayPresented)

        // Stay away & locked for 1.5 hours (5400s of 1s ticks, matching awake-locked daemon cadence)
        for sec in 1...5400 {
            wall += 1
            _ = simulateTick(now: wall, idleSeconds: 1369 + TimeInterval(sec), screenLocked: true)
        }
        check("Away-launch regression remains paused_away with workElapsed=0 after 1.5h away",
              awayEng.phase == .pausedAway
              && awayEng.workElapsed == 0
              && presentCount == 0)

        // User wakes lock screen & types unlock password for 2s (idleSeconds drops to 0 while screenLocked is still true)
        for _ in 1...2 {
            wall += 1
            _ = simulateTick(now: wall, idleSeconds: 0, screenLocked: true)
        }
        check("Away-launch regression holds workElapsed=0 and suppresses overlay while lock screen is still up",
              awayEng.workElapsed == 0
              && !awaySM.isOverlayPresented
              && presentCount == 0)

        // 14:10 user finishes unlock and returns to desk (idleSeconds = 0, screenLocked = false)
        wall += 1
        let returnActions = simulateTick(now: wall, idleSeconds: 0, screenLocked: false)
        check("Away-launch regression (12:27 -> 14:10) presents opening bar immediately on return with workElapsed=0",
              awayEng.phase == .working
              && awayEng.workElapsed == 0
              && awaySM.isOverlayPresented
              && presentCount == 1
              && returnActions.contains(where: { if case .presentOverlay = $0 { return true }; return false }))

        // Waiting 15s on overlay keeps workElapsed frozen at 0 without duplicate popups
        for _ in 1...15 {
            wall += 1
            _ = simulateTick(now: wall, idleSeconds: 1, screenLocked: false)
        }
        check("Away-launch regression holds timer at 0 without duplicate popup while awaiting selection",
              awayEng.phase == .working
              && awayEng.workElapsed == 0
              && awaySM.isOverlayPresented
              && presentCount == 1)

        // User selects a focus item -> unlocks timer cleanly and starts counting from 0
        _ = awaySM.confirmSelection(candidateIDs: [initialRecs[0].id], at: wall, hour: 14, feedbackStore: awayFB)
        awayEng.holdWallClockAtCycleStart(nowWallTime: wall)
        for _ in 1...10 {
            wall += 1
            _ = simulateTick(now: wall, idleSeconds: 0, screenLocked: false)
        }
        check("Away-launch regression resumes Pomodoro counting from 0 cleanly after user selection",
              awayEng.phase == .working
              && Int(awayEng.workElapsed) == 10
              && !awaySM.isOverlayPresented
              && presentCount == 1)

        // Direct paused_away -> working return on a single 1s tick (without intermediate screenLocked typing ticks)
        // followed by Esc skip also pops cleanly and unlocks timer
        let directEng = AutoPomodoroEngine(settings: AutoPomodoroSettings(workSeconds: 2700, idlePauseThresholdSeconds: 60, naturalBreakResetSeconds: 300))
        let directSM = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
        directSM.beginNewCycle(trigger: "app_launch")
        var dw: TimeInterval = 1_766_950_000
        _ = directEng.tick(nowWallTime: dw, signals: PresenceSnapshot(idleSeconds: 1369), holdFreshCycleStart: true)
        dw += 1
        _ = directEng.tick(nowWallTime: dw, signals: PresenceSnapshot(idleSeconds: 1370), holdFreshCycleStart: true)
        let wasAway = (directEng.phase == .pausedAway && directEng.workElapsed == 0)

        dw += 1
        let holdOnResume = directSM.shouldHoldWorkClockAtCycleStart(workElapsed: directEng.workElapsed, pomodoroPhase: directEng.phase)
        let resumeEvents = directEng.tick(nowWallTime: dw, signals: PresenceSnapshot(idleSeconds: 0), holdFreshCycleStart: holdOnResume)
        let resumeActions = directSM.evaluateTick(
            signals: CycleIntentionTickSignals(now: dw, pomodoroPhase: directEng.phase, workElapsed: directEng.workElapsed, isUserPresent: true, idleSeconds: 0, currentHour: 14),
            candidatesProvider: { initialRecs }
        )
        let heldWhileWaiting = directSM.shouldPausePomodoroTick(workElapsed: directEng.workElapsed, pomodoroPhase: directEng.phase)
        _ = directSM.skipSelection(reason: "user_skip", at: dw + 5, hour: 14, feedbackStore: awayFB)
        directEng.holdWallClockAtCycleStart(nowWallTime: dw + 5)
        let afterSkipHold = directSM.shouldHoldWorkClockAtCycleStart(workElapsed: directEng.workElapsed, pomodoroPhase: directEng.phase)
        _ = directEng.tick(nowWallTime: dw + 10, signals: PresenceSnapshot(idleSeconds: 0), holdFreshCycleStart: afterSkipHold)
        check("Direct single-tick paused_away -> working return pops opening bar at workElapsed=0 and unlocks on skip",
              wasAway
              && holdOnResume
              && resumeEvents.contains(.resumedWorking)
              && resumeActions.contains(where: { if case .presentOverlay = $0 { return true }; return false })
              && heldWhileWaiting
              && !afterSkipHold
              && Int(directEng.workElapsed) == 5)
    }

    // 8. Freshness Defense (14-day hard TTL, MM-DD/"未定"/"12:18" parsing, state/derived/, anti-self-amplification, 0-candidate degradation)
    do {
        let freshRef = ISO8601DateFormatter().date(from: "2026-12-28T14:47:12+08:00")!

        // 8a. Date parsing rejects "未定" / pure "12:18" and resolves "11-30" with source_day / referenceDate
        let parsedUndefined = MemoryHubFreshness.parseMonthDay("未定", anchorDate: nil, referenceDate: freshRef)
        let parsedPureTime = MemoryHubFreshness.parseMonthDay("12:18", anchorDate: nil, referenceDate: freshRef)
        let parsedMonthDay = MemoryHubFreshness.parseMonthDay("11-30", anchorDate: nil, referenceDate: freshRef)
        let parsedMonthDayTime = MemoryHubFreshness.parseMonthDay("12-25 17:17", anchorDate: nil, referenceDate: freshRef)
        let effFromFallback = MemoryHubFreshness.resolveEffectiveDate(
            updatedAt: "未定",
            sourceDay: "2026-11-24",
            firstSeen: "2026-11-24",
            referenceDate: freshRef
        )
        let effFromTimeOnly = MemoryHubFreshness.resolveEffectiveDate(
            updatedAt: "12:18",
            sourceDay: "2026-11-27",
            firstSeen: "2026-11-24",
            referenceDate: freshRef
        )
        check("MemoryHubFreshness rejects '未定' and pure '12:18' while parsing MM-DD and falling back to source_day",
              parsedUndefined == nil
              && parsedPureTime == nil
              && parsedMonthDay != nil && MemoryHubFreshness.dayKey(for: parsedMonthDay!) == "2026-11-30"
              && parsedMonthDayTime != nil && MemoryHubFreshness.dayKey(for: parsedMonthDayTime!) == "2026-12-25"
              && effFromFallback != nil && MemoryHubFreshness.dayKey(for: effFromFallback!) == "2026-11-24"
              && effFromTimeOnly != nil && MemoryHubFreshness.dayKey(for: effFromTimeOnly!) == "2026-11-27")

        // 8b. 14-day hard TTL & overdue due_date gate in MemoryHubContextLoader (protects both Recommender & AutoTaskTagger)
        let ttlHubRoot = tmpDir.appendingPathComponent("ttl-hub", isDirectory: true)
        let ttlStateDir = ttlHubRoot.appendingPathComponent("state", isDirectory: true)
        let ttlDerivedDir = ttlStateDir.appendingPathComponent("derived", isDirectory: true)
        try! FileManager.default.createDirectory(at: ttlDerivedDir, withIntermediateDirectories: true)
        let ttlTasksURL = ttlStateDir.appendingPathComponent("tasks.json")
        let ttlTasksJSON: [String: Any] = [
            "ZOMBIE-UNDEF": [
                "id": "ZOMBIE-UNDEF",
                "title": "旧僵尸任务（未定日期）",
                "project": "legacy",
                "status": "OPEN",
                "updated_at": "未定",
                "source_day": "2026-11-24",
                "first_seen": "2026-11-24",
                "due": "11-30"
            ],
            "ZOMBIE-TIME": [
                "id": "ZOMBIE-TIME",
                "title": "旧僵尸任务（12:18 时间戳）",
                "project": "legacy",
                "status": "OPEN",
                "updated_at": "12:18",
                "source_day": "2026-11-27",
                "first_seen": "2026-11-24",
                "due": "11-27"
            ],
            "ZOMBIE-NOV30": [
                "id": "ZOMBIE-NOV30",
                "title": "合版班车 1202 分工与执行流程，14:00 会议对齐",
                "project": "bus",
                "status": "OPEN",
                "updated_at": "11-30",
                "source_day": "2026-11-30",
                "first_seen": "2026-11-30",
                "due": "12-02"
            ],
            "OVERDUE-STALE": [
                "id": "OVERDUE-STALE",
                "title": "已过期超7天且无新进展任务",
                "project": "ops",
                "status": "OPEN",
                "updated_at": "2026-12-16",
                "source_day": "2026-12-16",
                "due": "2026-12-17"
            ],
            "FRESH-DEC27": [
                "id": "FRESH-DEC27",
                "title": "本周实时推进任务",
                "project": "active-proj",
                "status": "OPEN",
                "updated_at": "12-27",
                "source_day": "2026-12-27",
                "due": "12-30"
            ]
        ]
        try! JSONSerialization.data(withJSONObject: ttlTasksJSON).write(to: ttlTasksURL)

        let ttlLoader = MemoryHubContextLoader(tasksFileURL: ttlTasksURL)
        let loadedFreshOnly = ttlLoader.loadActiveTasks(limit: 30, referenceDate: freshRef, includeDerived: false)
        check("MemoryHubContextLoader hard 14-day TTL & >7d overdue gate eliminates November zombies and keeps fresh tasks",
              loadedFreshOnly.map(\.id) == ["FRESH-DEC27"])

        // 8c. state/derived/YYYY-MM-DD.json skips weekend empty shells and extracts priorities/candidates/blockers/observations
        let weekendShell: [String: Any] = [
            "reasoning_effort": "insufficient_evidence",
            "result": ["priorities": [], "candidates": [], "blockers": [], "task_observations": []]
        ]
        try! JSONSerialization.data(withJSONObject: weekendShell)
            .write(to: ttlDerivedDir.appendingPathComponent("2026-12-27.json"))
        try! JSONSerialization.data(withJSONObject: weekendShell)
            .write(to: ttlDerivedDir.appendingPathComponent("2026-12-26.json"))

        let fridayDerived: [String: Any] = [
            "reasoning_effort": "high",
            "result": [
                "priorities": [
                    [
                        "task_id": "ZOMBIE-NOV30",
                        "next_step": "核实 12-30 与 01-07 两批班车排期",
                        "why": "节奏顺延需要核对"
                    ]
                ],
                "candidates": [
                    ["title": "RSI 坑位核实", "next_step": "确认先看合版还是搜索坑位"]
                ],
                "blockers": [
                    ["text": "分组资料库搜索已发预发；需回归确认。"]
                ],
                "task_observations": [
                    ["task_id": "ZOMBIE-NOV30", "text": "群公告已补 12-30 与 01-07 日期"]
                ]
            ]
        ]
        try! JSONSerialization.data(withJSONObject: fridayDerived)
            .write(to: ttlDerivedDir.appendingPathComponent("2026-12-25.json"))

        let loadedWithDerived = ttlLoader.loadActiveTasks(limit: 30, referenceDate: freshRef, includeDerived: true)
        let derivedPriority = loadedWithDerived.first(where: { $0.id == "ZOMBIE-NOV30" })
        check("MemoryHubDerivedLoader skips weekend shells, extracts priorities/candidates/blockers, and refreshes stale task titles",
              loadedWithDerived.contains(where: { $0.derivedKind == "priority" && $0.derivedDay == "2026-12-25" })
              && loadedWithDerived.contains(where: { $0.derivedKind == "candidate" && $0.title == "RSI 坑位核实" })
              && loadedWithDerived.contains(where: { $0.derivedKind == "blocker" && $0.title == "分组资料库搜索已发预发" })
              && loadedWithDerived.contains(where: { $0.id == "FRESH-DEC27" })
              && !(loadedWithDerived.contains(where: { $0.id == "ZOMBIE-UNDEF" || $0.id == "ZOMBIE-TIME" }))
              && (derivedPriority?.title.contains("12-30") == true)
              && !(derivedPriority?.title.contains("1202") ?? true))

        // 8d. Anti-self-amplification: unconfirmed auto_task_tagged MUST NOT trigger +22 "延续上轮"
        let antiAmpLogsDir = tmpDir.appendingPathComponent("anti-amp-logs", isDirectory: true)
        let antiAmpLogger = EventLogger(logsDirectory: antiAmpLogsDir)
        antiAmpLogger.log(
            event: "auto_task_tagged",
            taskTag: "旧自动标签",
            payload: [
                "tag": "旧自动标签",
                "duration_s": "2700",
                "canonical_task_id": "fresh-auto-only",
                "workspaces": "freewindow-next"
            ],
            now: freshRef.addingTimeInterval(-600)
        )
        let antiAmpHistory = RecentFocusLogReader.load(logsDirectory: antiAmpLogsDir, referenceDate: freshRef, lookbackDays: 3)
        let freshAutoTask = MemoryHubTaskCandidate(
            id: "fresh-auto-only",
            title: "被自动误标的普通任务",
            project: "misc",
            status: "OPEN",
            updatedAt: "2026-12-27",
            priority: "P2"
        )
        let freshHigherTask = MemoryHubTaskCandidate(
            id: "fresh-p0",
            title: "真正高优的近期任务",
            project: "core",
            status: "OPEN",
            nextStep: "推进核心交付",
            updatedAt: "2026-12-28",
            priority: "P0"
        )
        let antiAmpRecs = CycleIntentionRecommender.recommend(
            context: CycleIntentionRecommendationContext(
                memoryHubTasks: [freshAutoTask, freshHigherTask],
                recentHistory: antiAmpHistory,
                currentHour: 14,
                activeWorkspaceName: nil,
                referenceDate: freshRef
            )
        )
        let autoCand = antiAmpRecs.first(where: { $0.id == "fresh-auto-only" })
        check("Unconfirmed auto_task_tagged never triggers +22 延续上轮 and recent logged workspace enters fresh pool",
              antiAmpHistory.hasConfirmationTracking
              && antiAmpHistory.confirmedLastCycleTaskID == nil
              && antiAmpRecs.first?.id == "fresh-p0"
              && autoCand?.reason != "延续上轮"
              && antiAmpRecs.contains(where: { $0.source == .activeWorkspace && $0.project == "freewindow-next" }))

        // User-confirmed custom goal & selection DO trigger strong continuity and enter fresh pool
        antiAmpLogger.log(
            event: "cycle_intention_rejected",
            taskTag: "接口性能优化",
            payload: ["has_custom_goal": "true", "custom_label": "接口性能优化"],
            now: freshRef.addingTimeInterval(-120)
        )
        let confirmedHistory = RecentFocusLogReader.load(logsDirectory: antiAmpLogsDir, referenceDate: freshRef, lookbackDays: 3)
        let confirmedRecs = CycleIntentionRecommender.recommend(
            context: CycleIntentionRecommendationContext(
                memoryHubTasks: [freshHigherTask],
                recentHistory: confirmedHistory,
                currentHour: 14,
                referenceDate: freshRef
            )
        )
        check("User-confirmed custom goal enters fresh candidate pool with 延续上轮 continuity",
              confirmedHistory.confirmedLastCycleTag == "接口性能优化"
              && confirmedRecs.contains(where: { $0.source == .userConfirmedFocus && $0.title == "接口性能优化" && $0.reason == "延续上轮" }))

        // 8e. Quality over quantity: 0 fresh candidates -> [] (never pad with >14d zombies or stale currentTaskTag); 1 fresh -> 1
        let zombieDirect = MemoryHubTaskCandidate(
            id: "ZOMBIE-OLD",
            title: "11月僵尸任务",
            project: "legacy",
            status: "OPEN",
            updatedAt: "11-30",
            priority: "P0",
            sourceDay: "2026-11-30",
            dueDate: "12-02"
        )
        let zeroRecs = CycleIntentionRecommender.recommend(
            context: CycleIntentionRecommendationContext(
                memoryHubTasks: [zombieDirect],
                recentHistory: RecentFocusHistorySnapshot(hasConfirmationTracking: true),
                rhythmMemory: RhythmMemorySnapshot(generatedAt: "2026-12-01T10:00:00+08:00", projectTimeBill: [
                    RhythmProjectBillItem(tag: "旧节律项目", minutes: 120, sessions: 3, sharePct: 100)
                ]),
                currentHour: 14,
                activeWorkspaceName: nil,
                currentTaskTag: "班车分工对齐",
                referenceDate: freshRef
            )
        )
        let singleRecs = CycleIntentionRecommender.recommend(
            context: CycleIntentionRecommendationContext(
                memoryHubTasks: [zombieDirect, freshHigherTask],
                recentHistory: RecentFocusHistorySnapshot(hasConfirmationTracking: true),
                currentHour: 14,
                activeWorkspaceName: nil,
                currentTaskTag: "班车分工对齐",
                referenceDate: freshRef
            )
        )
        check("Quality over quantity: 0 fresh candidates returns [] and 1 fresh candidate returns exactly 1 without zombie padding",
              zeroRecs.isEmpty
              && singleRecs.count == 1
              && singleRecs[0].id == "fresh-p0")
    }
}
