import Foundation
import FreeWindowNextCore

func runCrossFeatureSynergyTests() {
    print("--- Cross-Feature Synergy Integration Tests ---")

    // 1. Post-break 10m comms buffer suppresses cycle-opening intention bar -> presents when buffer ends;
    //    AND away (>=30s idle / pausedAway) suspends BOTH handoff card and opening intention bar until user returns.
    do {
        let eng = AutoPomodoroEngine(
            settings: AutoPomodoroSettings(
                workSeconds: 120,
                shortBreakSeconds: 10,
                longBreakSeconds: 30,
                cyclesBeforeLongBreak: 4,
                preBreakWarningSeconds: 15,
                idlePauseThresholdSeconds: 60,
                naturalBreakResetSeconds: 300,
                enableFlowNaturalBreak: false,
                enablePostBreakBuffer: true,
                postBreakBufferSeconds: 600,
                postBreakEarlyReturnSeconds: 120
            )
        )
        let intentionSM = CycleIntentionStateMachine(config: CycleIntentionGateConfig(enabled: true))
        let candidates = [
            IntentionCandidate(id: "c1", taskID: "T-1", title: "完成 FreeWindowNext 五路集成发布", shortLabel: "五路集成发布", reason: "进行中", nextStep: "跑通全量测试并发布", project: "FreeWindow", priority: "P0", source: .memoryHub, score: 100),
            IntentionCandidate(id: "c2", taskID: "T-2", title: "整理端侧节律复盘指标", shortLabel: "节律复盘指标", reason: "高优先级", nextStep: "核验四分类账单", project: "FreeWindow", priority: "P1", source: .memoryHub, score: 85),
        ]

        var t: TimeInterval = 8_000_000
        // Start and lock cycle 1
        _ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 0))
        _ = intentionSM.evaluateTick(
            signals: CycleIntentionTickSignals(now: t, pomodoroPhase: eng.phase, workElapsed: eng.workElapsed, isUserPresent: true, idleSeconds: 0, currentHour: 10),
            candidatesProvider: { candidates }
        )
        _ = intentionSM.confirmSelection(candidateIDs: ["c1"], at: t + 1, hour: 10, feedbackStore: IntentionFeedbackStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("synergy-fb-\(UUID().uuidString).json")))

        // Complete work -> forced break -> break completes into postBreakBuffer
        t += 125
        let startBreakEvents = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
        check("Synergy-1 enters forced break at work target",
              eng.phase == .breaking && startBreakEvents.contains(where: { if case .startedBreak = $0 { return true }; return false }))

        t += 12
        let endBreakEvents = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
        check("Synergy-1 breakCompleted transitions into postBreakBuffer",
              eng.phase == .postBreakBuffer
              && endBreakEvents.contains(where: { if case .breakCompleted = $0 { return true }; return false })
              && endBreakEvents.contains(.enteredPostBreakBuffer(durationSeconds: 600)))

        // During post-break buffer (clearing WeCom for 3 minutes), opening intention bar MUST NOT present or pause timer
        var poppedDuringBuffer = false
        for _ in 0..<18 {
            t += 10
            _ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false))
            let actions = intentionSM.evaluateTick(
                signals: CycleIntentionTickSignals(now: t, pomodoroPhase: eng.phase, workElapsed: eng.workElapsed, isUserPresent: true, idleSeconds: 1, currentHour: 10),
                candidatesProvider: { candidates }
            )
            if actions.contains(where: { if case .presentOverlay = $0 { return true }; return false }) {
                poppedDuringBuffer = true
            }
        }
        check("Synergy-1 opening intention bar never interrupts during postBreakBuffer",
              eng.phase == .postBreakBuffer
              && !poppedDuringBuffer
              && !intentionSM.isOverlayPresented
              && !intentionSM.shouldPausePomodoroTick(workElapsed: eng.workElapsed, pomodoroPhase: eng.phase))

        // Return to Cursor (non-comms work app) for 2 minutes -> buffer ends early -> enters .working with workElapsed == 0
        var bufferEndedEvents: [AutoPomodoroEvent] = []
        for _ in 0..<12 {
            t += 10
            bufferEndedEvents.append(contentsOf: eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: true)))
        }
        check("Synergy-1 returning to primary work app ends postBreakBuffer cleanly into .working at workElapsed=0",
              eng.phase == .working
              && eng.workElapsed == 0
              && bufferEndedEvents.contains(where: { if case .endedPostBreakBuffer(let reason, _) = $0 { return reason == .returnedToWork }; return false }))

        // Now beginNewCycle on buffer end: if user is temporarily away (idleSeconds == 35), BOTH handoff and intention stay suspended
        intentionSM.beginNewCycle(trigger: "post_break_buffer_returned_to_work")
        let handoffSvc = BreakContextHandoffService()
        let snap = PreBreakContextSnapshot(primaryAppName: "Cursor", primaryBundleID: "com.todesktop.230313mzl4w4u92", windowTitle: "AppDelegate.swift", taskTag: "五路集成发布", capturedAt: Date(timeIntervalSince1970: t))
        handoffSvc.beginBreakSession(snapshot: snap, config: AppConfig(), apiKey: nil) { _ in }
        let awayDelivery = handoffSvc.completeBreakAndDecideDelivery(idleSeconds: 35, isAwayPhase: false, now: Date(timeIntervalSince1970: t))
        let awayIntentionActions = intentionSM.evaluateTick(
            signals: CycleIntentionTickSignals(now: t, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 35, currentHour: 10),
            candidatesProvider: { candidates }
        )
        let deferredAway: Bool = {
            if case .deferredUntilReturn = awayDelivery { return true }
            return false
        }()
        check("Synergy-1 idleSeconds>=30 suspends BOTH resume handoff card and cycle opening bar (never pops to empty chair)",
              deferredAway && awayIntentionActions.isEmpty && !intentionSM.isOverlayPresented)

        // User returns to desk (idleSeconds == 1) -> BOTH resume handoff card and opening bar deliver cleanly
        let returnDate = Date(timeIntervalSince1970: t + 20)
        let returnDelivery = handoffSvc.consumePendingHandoffOnUserReturn(now: returnDate)
        let returnIntentionActions = intentionSM.evaluateTick(
            signals: CycleIntentionTickSignals(now: t + 20, pomodoroPhase: .working, workElapsed: 0, isUserPresent: true, idleSeconds: 1, currentHour: 10),
            candidatesProvider: { candidates }
        )
        let deliveredOnReturn: Bool = {
            if case .presentNow = returnDelivery { return true }
            return false
        }()
        check("Synergy-1 returning to desk delivers deferred handoff card AND presents opening selection bar",
              deliveredOnReturn
              && returnIntentionActions.contains(where: { if case .presentOverlay = $0 { return true }; return false })
              && intentionSM.isOverlayPresented)
    }

    // 2. Opening locked focus protects PetHUD from mid-focus auto-tagging overwrite,
    //    PetHUDHover displays canonicalTaskTitle + Memory Hub metadata + dual locked focus items,
    //    and Full-day Comms Mode suppresses CycleIntentionDriftMonitor without overwriting comms styling.
    do {
        check("Synergy-2 MidFocusAutoTagScheduler never overwrites user-locked opening focus (even from default/auto tag)",
              !MidFocusAutoTagScheduler.shouldAutoAdoptTag(
                  currentTag: "常规专注",
                  lastAutoAdoptedTag: nil,
                  newTag: "自动推断标签",
                  hasLockedCycleIntention: true
              )
              && !MidFocusAutoTagScheduler.shouldAutoAdoptTag(
                  currentTag: "五路集成发布",
                  lastAutoAdoptedTag: "五路集成发布",
                  newTag: "自动推断标签",
                  hasLockedCycleIntention: true
              )
              && !MidFocusAutoTagScheduler.canRefreshAutoTag(
                  currentTag: "五路集成发布",
                  lastAutoAdoptedTag: "五路集成发布",
                  hasLockedCycleIntention: true
              )
              && MidFocusAutoTagScheduler.shouldAutoAdoptTag(
                  currentTag: "常规专注",
                  lastAutoAdoptedTag: nil,
                  newTag: "自动推断标签",
                  hasLockedCycleIntention: false
              ))

        let c1 = IntentionCandidate(id: "c1", taskID: "T-1", title: "完成 FreeWindowNext 五路并行特性集成发布", shortLabel: "五路集成发布", reason: "进行中", nextStep: "跑通单测并重签验证", project: "FreeWindow", source: .memoryHub)
        let c2 = IntentionCandidate(id: "c2", taskID: "T-2", title: "核验休后清消息缓冲与沟通态四分类账单", shortLabel: "沟通态账单", reason: "高优先级", project: "FreeWindow", source: .memoryHub)
        let locked = LockedCycleIntention(decisionKind: .selected, selectedCandidates: [c1, c2], lockedAt: 1000)

        let hoverContent = PetHUDHoverLayout.buildContent(
            from: PetHUDHoverInput(
                statusLabel: "专注中",
                countdownText: "38:20",
                isElapsedTime: false,
                taskTag: locked.primaryTaskTag ?? "常规专注",
                todayFullFocusCycles: 2,
                taskMetadata: PetHUDTaskMetadata(taskID: "T-1", taskTitle: nil, projectName: "FreeWindow", nextStep: "跑通单测并重签验证"),
                canonicalTaskTitle: c1.title,
                lockedFocusLabels: locked.fullLockedTitles
            )
        )
        check("Synergy-2 PetHUDHover displays untruncated canonicalTaskTitle, Memory Hub project/nextStep, and dual locked focus items",
              hoverContent.canonicalTitle == c1.title
              && hoverContent.projectName == "FreeWindow"
              && hoverContent.nextStep == "跑通单测并重签验证"
              && hoverContent.lockedFocusLabels == [c1.title, c2.title]
              && (hoverContent.lockedFocusLine?.contains(c2.title) == true)
              && hoverContent.plainTextSummary.contains("本轮焦点："))

        let driftMonitor = CycleIntentionDriftMonitor(config: CycleIntentionDriftConfig(driftThresholdSeconds: 60, cooldownSeconds: 300, shortSwitchGraceSeconds: 10))
        driftMonitor.setLockedIntention(locked)
        var dt: TimeInterval = 9_000_000
        // Induce drift on entertainment app first
        for _ in 0..<8 {
            _ = driftMonitor.observe(DriftObservationSample(now: dt, appName: "Bilibili", bundleID: "com.bilibili.app", isActiveWork: true, isMeetingActive: false, isCommsMode: false, idleSeconds: 0))
            dt += 10
        }
        let driftedBeforeComms = driftMonitor.isDrifting
        // Enter full-day comms mode -> must suppress drift glow and not emit drift events
        let commsState = driftMonitor.observe(
            DriftObservationSample(now: dt, appName: "企业微信", bundleID: "com.tencent.WeWorkMac", isActiveWork: true, isMeetingActive: false, isCommsMode: true, idleSeconds: 0)
        )
        check("Synergy-2 full-day comms mode immediately suppresses drift glow and emits no drift events",
              driftedBeforeComms && !commsState.isDrifting && commsState.driftSubtitle == nil && commsState.emittedEvent == nil)
    }

    // 3. Long 300s IME voice dictation triggers NEITHER paused_meeting NOR paused_away
    do {
        let classifier = BusyIntentClassifier()
        let eng = AutoPomodoroEngine(
            settings: AutoPomodoroSettings(
                workSeconds: 45 * 60,
                idlePauseThresholdSeconds: 60,
                naturalBreakResetSeconds: 300
            )
        )
        let dictationOwner = AudioProcessOwner(
            pid: 4242,
            bundleID: "com.bytedance.inputmethod.doubao",
            executableName: "DoubaoIME",
            localizedName: "豆包输入法",
            isRunningInput: true,
            isRunningOutput: false
        )
        var t: TimeInterval = 10_000_000
        var sawMeetingPause = false
        var sawAwayPause = false

        _ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 0))
        for sec in 1...300 {
            t += 1
            let decision = classifier.evaluate(
                now: t,
                rawMicActive: true,
                audioOutputActive: false,
                hasDedicatedMeetingWindow: false,
                isScreenSharing: false,
                frontAppName: "Cursor",
                frontAppBundleId: "com.todesktop.230313mzl4w4u92",
                frontWindowTitle: "AppDelegate.swift",
                isHybridIMCallWindow: false,
                audioOwnership: AudioOwnershipSnapshot(
                    inputOwners: [dictationOwner],
                    outputOwners: [],
                    isAvailable: true
                )
            )
            let evs = eng.tick(
                nowWallTime: t,
                signals: PresenceSnapshot(
                    idleSeconds: TimeInterval(sec),
                    cameraEnabled: false,
                    cameraFacePresent: false,
                    audioInputInUse: decision.shouldPausePomodoro,
                    voiceDictationActive: decision.intent == .voiceDictation
                )
            )
            if decision.shouldPausePomodoro || eng.phase == .pausedMeeting || evs.contains(.pausedForMeeting) {
                sawMeetingPause = true
            }
            if eng.phase == .pausedAway || evs.contains(.pausedAway) {
                sawAwayPause = true
            }
        }
        check("Synergy-3 300s continuous IME voice dictation triggers neither paused_meeting nor paused_away",
              !sawMeetingPause && !sawAwayPause && eng.phase == .working && Int(eng.workElapsed) == 300)
    }

    // 4. AppConfig backward compatibility with legacy 13-field next-config.json AND full round-trip of new fields
    do {
        let legacyJSON = """
        {
          "cameraPostureEnabled": true,
          "currentTaskTag": "核心研发",
          "launchAtLogin": true,
          "longBreakMinutes": 15,
          "openAIApiKey": "sk-legacy-redacted-test",
          "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1",
          "openAIModel": "hy4",
          "petOriginX": 1200,
          "petOriginY": 720,
          "shortBreakMinutes": 5,
          "thrashAlertEnabled": false,
          "workMinutes": 45,
          "postureBaseline": null
        }
        """.data(using: .utf8)!
        let decodedLegacy = try? JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        let settingsFromLegacy = decodedLegacy?.toPomodoroSettings()
        check("Synergy-4 legacy 13-field next-config.json decodes 100% backward-compatibly with safe defaults",
              decodedLegacy != nil
              && decodedLegacy?.workMinutes == 45
              && decodedLegacy?.openAIModel == "hy4"
              && decodedLegacy?.cycleIntentionEnabled == true
              && decodedLegacy?.audioDictationWhitelist == nil
              && decodedLegacy?.enablePostBreakBuffer == nil
              && decodedLegacy?.postBreakBufferMinutes == nil
              && settingsFromLegacy?.enablePostBreakBuffer == true
              && settingsFromLegacy?.postBreakBufferSeconds == 600)

        let fullCfg = AppConfig(
            openAIBaseURL: "https://tokenlink.woa.com/openapi/v1",
            openAIModel: "hy4",
            workMinutes: 45,
            cycleIntentionEnabled: false,
            audioDictationWhitelist: ["com.example.custom-ime"],
            enablePostBreakBuffer: false,
            postBreakBufferMinutes: 8
        )
        let encoded = try? JSONEncoder().encode(fullCfg)
        let roundTripped = encoded.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
        check("Synergy-4 AppConfig round-trips audioDictationWhitelist, cycleIntentionEnabled, and postBreakBuffer fields cleanly",
              roundTripped == fullCfg
              && roundTripped?.audioDictationWhitelist == ["com.example.custom-ime"]
              && roundTripped?.cycleIntentionEnabled == false
              && roundTripped?.enablePostBreakBuffer == false
              && roundTripped?.postBreakBufferMinutes == 8)
    }
}
