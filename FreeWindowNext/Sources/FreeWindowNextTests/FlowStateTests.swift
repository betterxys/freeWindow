import Foundation
import FreeWindowNextCore

func runFlowStateTests() {
    print("--- FlowStateDetector & Natural Breakpoint Pomodoro Tests ---")

    // 1. DeepCreativeAppClassifier
    check("Flow: DeepCreativeAppClassifier recognizes IDEs, terminals, and writing/design tools",
          DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Cursor")
          && DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Xcode")
          && DeepCreativeAppClassifier.isDeepCreativeApp(appName: "iTerm2")
          && DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Obsidian")
          && DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Figma")
          && DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Unknown", bundleId: "com.microsoft.VSCode"))
    check("Flow: DeepCreativeAppClassifier excludes browsers, IM, and Finder",
          !DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Safari")
          && !DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Google Chrome")
          && !DeepCreativeAppClassifier.isDeepCreativeApp(appName: "WeChat")
          && !DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Slack")
          && !DeepCreativeAppClassifier.isDeepCreativeApp(appName: "Finder"))

    // 2. Pure scoring & state classification
    let deepSnap = FlowStateDetector.evaluateSnapshot(
        FlowSignalInput(
            frontmostAppName: "Cursor",
            appSwitchesInWindow: 0,
            crossScreenSwitchesInWindow: 0,
            idleSeconds: 1,
            primaryAppDwellSeconds: 300
        )
    )
    check("Flow: active low-switch creative app scores deepFlow (75-100)",
          deepSnap.state == .deepFlow && deepSnap.flowScore >= 75 && deepSnap.flowScore <= 100)

    let browserCalmSnap = FlowStateDetector.evaluateSnapshot(
        FlowSignalInput(
            frontmostAppName: "Safari",
            appSwitchesInWindow: 0,
            crossScreenSwitchesInWindow: 0,
            idleSeconds: 1,
            primaryAppDwellSeconds: 600
        )
    )
    check("Flow: calm non-creative app stays steady (never hijacks deepFlow grace)",
          browserCalmSnap.state == .steady && browserCalmSnap.flowScore < 75 && browserCalmSnap.flowScore > 35)

    let pausedCreativeSnap = FlowStateDetector.evaluateSnapshot(
        FlowSignalInput(
            frontmostAppName: "Xcode",
            appSwitchesInWindow: 0,
            crossScreenSwitchesInWindow: 0,
            idleSeconds: 9,
            primaryAppDwellSeconds: 300
        )
    )
    check("Flow: >=8s input pause drops creative app out of deepFlow",
          pausedCreativeSnap.state == .steady && pausedCreativeSnap.flowScore < 75)

    let driftingSnap = FlowStateDetector.evaluateSnapshot(
        FlowSignalInput(
            frontmostAppName: "Google Chrome",
            appSwitchesInWindow: 8,
            crossScreenSwitchesInWindow: 5,
            idleSeconds: 2,
            primaryAppDwellSeconds: 5
        )
    )
    check("Flow: heavy app and cross-screen switching scores drifting (0-35)",
          driftingSnap.state == .drifting && driftingSnap.flowScore >= 0 && driftingSnap.flowScore <= 35)

    // 3. Pure natural breakpoint checks
    check("Flow: natural breakpoint triggers on leftCreativeApp, switchedPrimaryApp, and >=8s inputPause",
          FlowStateDetector.detectNaturalBreakpoint(anchorApp: "Cursor", currentApp: "Safari", idleSeconds: 1, isDeepCreativeApp: false) == .leftCreativeApp
          && FlowStateDetector.detectNaturalBreakpoint(anchorApp: "Cursor", currentApp: "iTerm2", idleSeconds: 1, isDeepCreativeApp: true) == .switchedPrimaryApp
          && FlowStateDetector.detectNaturalBreakpoint(anchorApp: "Cursor", currentApp: "Cursor", idleSeconds: 7.9, isDeepCreativeApp: true) == nil
          && FlowStateDetector.detectNaturalBreakpoint(anchorApp: "Cursor", currentApp: "Cursor", idleSeconds: 8.0, isDeepCreativeApp: true) == .inputPause)

    // 4. Stateful FlowStateDetector dwell gating + grace auto-anchor across 1s boundary
    let detector = FlowStateDetector()
    var ft: TimeInterval = 10_000
    let earlyFlow = detector.observe(now: ft, frontmostAppName: "Cursor", idleSeconds: 1)
    ft += 60
    let midFlow = detector.observe(now: ft, frontmostAppName: "Cursor", idleSeconds: 1)
    ft += 60
    let settledFlow = detector.observe(now: ft, frontmostAppName: "Cursor", idleSeconds: 1)
    check("Flow: stateful detector requires >=120s dwell in creative app before entering deepFlow",
          earlyFlow.state == .steady && !earlyFlow.isDeepFlow
          && midFlow.state == .steady && !midFlow.isDeepFlow
          && settledFlow.state == .deepFlow && settledFlow.isDeepFlow && settledFlow.flowScore >= 75)

    // Enter grace on next tick while still in Cursor -> no breakpoint
    ft += 1
    let graceSteady = detector.observe(now: ft, frontmostAppName: "Cursor", idleSeconds: 2, inFlowGrace: true)
    check("Flow: during grace, continuing active coding in anchor app has no natural breakpoint",
          !graceSteady.hasNaturalBreakpoint && graceSteady.naturalBreakpointReason == nil && detector.graceAnchorApp == "Cursor")

    // Pause >= 8s -> natural breakpoint (.inputPause)
    ft += 8
    let gracePause = detector.observe(now: ft, frontmostAppName: "Cursor", idleSeconds: 8, inFlowGrace: true)
    check("Flow: during grace, >=8s input pause triggers .inputPause natural breakpoint",
          gracePause.hasNaturalBreakpoint && gracePause.naturalBreakpointReason == .inputPause)

    // Switch primary creative app (Cursor -> Xcode) -> .switchedPrimaryApp
    ft += 1
    let graceSwitch = detector.observe(now: ft, frontmostAppName: "Xcode", idleSeconds: 1, inFlowGrace: true)
    check("Flow: during grace, switching primary app triggers .switchedPrimaryApp",
          graceSwitch.hasNaturalBreakpoint && graceSwitch.naturalBreakpointReason == .switchedPrimaryApp)

    // Leave creative app (Cursor -> WeChat) -> .leftCreativeApp
    ft += 1
    let graceLeave = detector.observe(now: ft, frontmostAppName: "WeChat", idleSeconds: 1, inFlowGrace: true)
    check("Flow: during grace, leaving creative app triggers .leftCreativeApp",
          graceLeave.hasNaturalBreakpoint && graceLeave.naturalBreakpointReason == .leftCreativeApp)

    // Auto-anchor across the 1s boundary right after deepFlow (switched from Cursor to Terminal between t and t+1)
    let boundaryDet = FlowStateDetector()
    _ = boundaryDet.observe(now: 20_000, frontmostAppName: "Cursor", idleSeconds: 1)
    let atDeep = boundaryDet.observe(now: 20_120, frontmostAppName: "Cursor", idleSeconds: 1)
    let switchedImmediately = boundaryDet.observe(now: 20_121, frontmostAppName: "Terminal", idleSeconds: 1, inFlowGrace: true)
    check("Flow: entering grace remembers recent deepFlow app across 1s boundary to catch immediate switch",
          atDeep.isDeepFlow && switchedImmediately.hasNaturalBreakpoint && switchedImmediately.naturalBreakpointReason == .switchedPrimaryApp)

    // 5. Drift nudge throttling, 60s behavioral feedback & exponential backoff on consecutive ignores
    let driftDet = FlowStateDetector(
        config: FlowDetectorConfig(
            slidingWindowSeconds: 180,
            driftSustainedThresholdSeconds: 60,
            driftBaseCooldownSeconds: 300,
            driftMaxCooldownSeconds: 1200,
            driftFeedbackWindowSeconds: 60,
            driftRecoveryMinDwellSeconds: 30
        )
    )
    var dt: TimeInterval = 30_000
    let apps = ["Safari", "Slack", "WeChat", "Finder", "Chrome", "Mail"]

    func simulateDrifting(seconds: Int, startAt: inout TimeInterval) -> (nudges: [DriftNudge], feedbacks: [DriftNudgeFeedback]) {
        var nudges: [DriftNudge] = []
        var feedbacks: [DriftNudgeFeedback] = []
        for i in 1...seconds {
            startAt += 1
            let app = apps[(Int(startAt) / 5 + i) % apps.count]
            if i % 6 == 0 {
                driftDet.recordCrossScreenSwitch(at: startAt)
            }
            let res = driftDet.observe(now: startAt, frontmostAppName: app, idleSeconds: 1)
            if let n = res.driftNudge { nudges.append(n) }
            if let f = res.driftFeedback { feedbacks.append(f) }
        }
        return (nudges, feedbacks)
    }

    // First ramp up switches so state enters .drifting and stays sustained for >=60s -> emits 1st nudge
    let firstRun = simulateDrifting(seconds: 90, startAt: &dt)
    check("Flow: sustained drifting emits exactly one gentle Chinese nudge after threshold",
          firstRun.nudges.count == 1 && !firstRun.nudges[0].message.isEmpty && firstRun.nudges[0].cooldownSeconds == 300)

    // Keep switching for 60s after nudge -> 60s feedback resolves .ignored and doubles cooldown 300s -> 600s
    let ignoreRun1 = simulateDrifting(seconds: 65, startAt: &dt)
    check("Flow: failing to settle on single app within 60s marks nudge ignored and doubles cooldown (300->600)",
          ignoreRun1.nudges.isEmpty
          && ignoreRun1.feedbacks.count == 1
          && ignoreRun1.feedbacks[0].outcome == .ignored
          && ignoreRun1.feedbacks[0].consecutiveIgnores == 1
          && ignoreRun1.feedbacks[0].nextCooldownSeconds == 600
          && driftDet.consecutiveDriftIgnores == 1
          && driftDet.currentDriftCooldownSeconds == 600)

    // Wait past base cooldown (350s after nudge exposure) but still inside doubled 600s cooldown -> MUST NOT fire!
    let exposed1 = firstRun.nudges[0].exposedAt
    dt = exposed1 + 310
    let duringBackoff = simulateDrifting(seconds: 120, startAt: &dt)
    check("Flow: doubled cooldown blocks new drift nudges past base cooldown until 600s elapses",
          duringBackoff.nudges.isEmpty)

    // Advance past 600s cooldown and sustain drifting -> 2nd nudge fires
    dt = exposed1 + 610
    let secondRun = simulateDrifting(seconds: 90, startAt: &dt)
    check("Flow: 2nd drift nudge fires once doubled cooldown expires",
          secondRun.nudges.count == 1 && secondRun.nudges[0].consecutiveIgnoresBefore == 1 && secondRun.nudges[0].cooldownSeconds == 600)

    // Explicit dismissal counts as 2nd consecutive ignore -> doubles cooldown again 600 -> 1200 (max cap)
    let dismissFb = driftDet.recordDriftNudgeDismissed(at: secondRun.nudges[0].exposedAt + 5)
    check("Flow: explicit dismissal increments consecutive ignores and doubles cooldown to max cap (600->1200)",
          dismissFb != nil
          && dismissFb!.outcome == .ignored
          && dismissFb!.consecutiveIgnores == 2
          && dismissFb!.nextCooldownSeconds == 1200
          && driftDet.currentDriftCooldownSeconds == 1200)

    // Advance past 1200s cooldown -> 3rd nudge fires, then user settles on single app "Cursor" for 50s inside 60s window -> .acted & backoff resets!
    dt = secondRun.nudges[0].exposedAt + 1210
    let thirdRun = simulateDrifting(seconds: 90, startAt: &dt)
    check("Flow: 3rd drift nudge fires after 1200s capped cooldown",
          thirdRun.nudges.count == 1 && thirdRun.nudges[0].consecutiveIgnoresBefore == 2)

    var recoveryFeedbacks: [DriftNudgeFeedback] = []
    let exposed3 = thirdRun.nudges[0].exposedAt
    dt = exposed3
    for sec in 1...65 {
        dt = exposed3 + TimeInterval(sec)
        let res = driftDet.observe(now: dt, frontmostAppName: "Cursor", idleSeconds: 1)
        if let fb = res.driftFeedback { recoveryFeedbacks.append(fb) }
    }
    check("Flow: settling on single primary app within 60s marks nudge acted and resets cooldown to base (300)",
          recoveryFeedbacks.count == 1
          && recoveryFeedbacks[0].outcome == .acted
          && recoveryFeedbacks[0].consecutiveIgnores == 0
          && recoveryFeedbacks[0].nextCooldownSeconds == 300
          && driftDet.consecutiveDriftIgnores == 0
          && driftDet.currentDriftCooldownSeconds == 300)

    // Walking away (idle >= 60s) during 60s feedback window MUST NOT falsely count as acted
    let idleDriftDet = FlowStateDetector(
        config: FlowDetectorConfig(
            driftSustainedThresholdSeconds: 20,
            driftBaseCooldownSeconds: 100,
            driftFeedbackWindowSeconds: 60,
            driftRecoveryMinDwellSeconds: 30
        )
    )
    var it2: TimeInterval = 40_000
    var idleNudge: DriftNudge?
    for i in 1...40 {
        it2 += 1
        let app = apps[i % apps.count]
        idleDriftDet.recordCrossScreenSwitch(at: it2)
        if let n = idleDriftDet.observe(now: it2, frontmostAppName: app, idleSeconds: 1).driftNudge {
            idleNudge = n
            break
        }
    }
    let awayFb = idleDriftDet.observe(now: (idleNudge?.exposedAt ?? it2) + 61, frontmostAppName: "Cursor", idleSeconds: 65).driftFeedback
    check("Flow: user walking away (idle >= 60s) after drift nudge resolves ignored, not acted",
          idleNudge != nil && awayFb?.outcome == .ignored)

    // 6. AutoPomodoroSettings backward-compatible Codable decoding
    let legacyJSON = """
    {
      "workSeconds": 2700,
      "shortBreakSeconds": 300,
      "longBreakSeconds": 900,
      "cyclesBeforeLongBreak": 4,
      "preBreakWarningSeconds": 15,
      "snoozeSeconds": 900,
      "idlePauseThresholdSeconds": 60,
      "naturalBreakResetSeconds": 300
    }
    """.data(using: .utf8)!
    let decodedLegacy = try? JSONDecoder().decode(AutoPomodoroSettings.self, from: legacyJSON)
    check("Pomodoro: legacy AutoPomodoroSettings JSON decodes with default flow grace enabled (600s)",
          decodedLegacy != nil
          && decodedLegacy!.enableFlowNaturalBreak == true
          && decodedLegacy!.maxFlowGraceSeconds == 600)

    // 7. AutoPomodoroEngine 45m soft grace -> natural breakpoint break at 48m (+180s)
    let flowEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 45 * 60,
            shortBreakSeconds: 5 * 60,
            longBreakSeconds: 15 * 60,
            cyclesBeforeLongBreak: 4,
            preBreakWarningSeconds: 15,
            snoozeSeconds: 15 * 60,
            idlePauseThresholdSeconds: 60,
            naturalBreakResetSeconds: 300,
            enableFlowNaturalBreak: true,
            maxFlowGraceSeconds: 600
        )
    )
    var pt: TimeInterval = 50_000
    _ = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true, hasNaturalBreakpoint: false))

    // Advance to 44:50 (10s before 45m) while in deepFlow -> MUST suppress premature 15s warning!
    var eventsNear45: [AutoPomodoroEvent] = []
    for _ in 1...269 {
        pt += 10
        eventsNear45.append(contentsOf: flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true, hasNaturalBreakpoint: false)))
    }
    check("Pomodoro: deepFlow suppresses premature 15s warning before 45m soft grace",
          flowEng.phase == .working && !flowEng.isInFlowGrace
          && !eventsNear45.contains(where: { if case .enteredPreBreakWarning = $0 { return true }; return false }))

    // Reach 45:00 -> enters soft grace (+600s cap), does NOT start break yet
    pt += 10
    let graceEnterEvents = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true, hasNaturalBreakpoint: false))
    check("Pomodoro: reaching 45m in deepFlow enters flow grace (+600s) instead of interrupting",
          flowEng.phase == .working
          && flowEng.isInFlowGrace
          && Int(flowEng.flowGraceRemaining) == 600
          && flowEng.displayRemainingSeconds == 600
          && graceEnterEvents.contains(.enteredFlowGrace(extraCapSeconds: 600))
          && !graceEnterEvents.contains(where: { if case .startedBreak = $0 { return true }; return false }))

    // Keep coding 3 more minutes (180s) -> still in grace
    for _ in 1...18 {
        pt += 10
        let evs = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true, hasNaturalBreakpoint: false))
        if evs.contains(where: { if case .startedBreak = $0 { return true }; return false }) {
            check("Pomodoro: unexpected break during active grace", false)
        }
    }
    check("Pomodoro: grace elapsed/remaining track cleanly at 48m (+180s)",
          flowEng.isInFlowGrace && Int(flowEng.flowGraceElapsed) == 180 && Int(flowEng.flowGraceRemaining) == 420)

    // Natural breakpoint arrives at 48m -> smoothly starts break with .naturalBreakpoint reason!
    pt += 1
    let bpEvents = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 8, isDeepFlow: false, hasNaturalBreakpoint: true))
    check("Pomodoro: natural breakpoint during grace smoothly starts break with reason and graceUsedSeconds",
          flowEng.phase == .breaking
          && !flowEng.isInFlowGrace
          && flowEng.lastBreakReason == .naturalBreakpoint
          && Int(flowEng.lastFlowGraceUsedSeconds) == 181
          && bpEvents.contains(.startedBreak(isLongBreak: false, durationSeconds: 300))
          && bpEvents.contains(.startedBreakFromFlowGrace(reason: .naturalBreakpoint, graceUsedSeconds: 181))
          && DailyFocusStats.isFullFocusCycle(workElapsedSeconds: Int(flowEng.workElapsed)))

    // Finish break and verify next cycle is cleanly reset and grace re-armed (enters adaptive post-break buffer by default)
    pt += 299
    _ = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1))
    pt += 1
    let finishEvs = flowEng.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 1))
    check("Pomodoro: finishing flow-graced break resets cycle cleanly and increments completedCycles",
          flowEng.phase == .postBreakBuffer && !flowEng.isInFlowGrace && flowEng.workElapsed == 0 && flowEng.completedCycles == 1 && finishEvs.contains(.breakCompleted(completedCycles: 1)) && finishEvs.contains(.enteredPostBreakBuffer(durationSeconds: 600)))

    // 8. 55m (+10m) hard cap enforcement even if user stays in nonstop deepFlow
    let capEng = AutoPomodoroEngine()
    var ct2: TimeInterval = 60_000
    capEng.updateFlowSignals(isDeepFlow: true, hasNaturalBreakpoint: false)
    _ = capEng.tick(nowWallTime: ct2, signals: PresenceSnapshot(idleSeconds: 1))

    // Advance 45m (2700s) -> enters grace via stored updateFlowSignals
    var enteredCapGrace = false
    for _ in 1...270 {
        ct2 += 10
        let evs = capEng.tick(nowWallTime: ct2, signals: PresenceSnapshot(idleSeconds: 1))
        if evs.contains(.enteredFlowGrace(extraCapSeconds: 600)) { enteredCapGrace = true }
    }
    // Advance 9m50s (590s) -> enters 15s preBreakWarning at 54:50
    var sawHardCapWarning = false
    for _ in 1...59 {
        ct2 += 10
        let evs = capEng.tick(nowWallTime: ct2, signals: PresenceSnapshot(idleSeconds: 1))
        if evs.contains(where: { if case .enteredPreBreakWarning = $0 { return true }; return false }) {
            sawHardCapWarning = true
        }
    }
    check("Pomodoro: 55m hard cap gives 15s preBreakWarning before forced break",
          enteredCapGrace && capEng.isInFlowGrace && capEng.phase == .preBreakWarning && sawHardCapWarning)

    // Final 10s -> hits 55:00 hard cap -> forced break with .flowGraceHardCap
    ct2 += 10
    let capBreakEvs = capEng.tick(nowWallTime: ct2, signals: PresenceSnapshot(idleSeconds: 1))
    check("Pomodoro: 55m hard cap enforces break with .flowGraceHardCap (graceUsed=600s)",
          capEng.phase == .breaking
          && !capEng.isInFlowGrace
          && Int(capEng.workElapsed) == 3300
          && capEng.lastBreakReason == .flowGraceHardCap
          && capBreakEvs.contains(.startedBreak(isLongBreak: false, durationSeconds: 300))
          && capBreakEvs.contains(.startedBreakFromFlowGrace(reason: .flowGraceHardCap, graceUsedSeconds: 600)))

    // 9. Disabling enableFlowNaturalBreak falls back to strict 45m break even in deepFlow
    let strictEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 45 * 60,
            shortBreakSeconds: 5 * 60,
            enableFlowNaturalBreak: false,
            maxFlowGraceSeconds: 600
        )
    )
    var st: TimeInterval = 70_000
    _ = strictEng.tick(nowWallTime: st, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    var strictEvents: [AutoPomodoroEvent] = []
    for _ in 1...270 {
        st += 10
        strictEvents.append(contentsOf: strictEng.tick(nowWallTime: st, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true)))
    }
    check("Pomodoro: enableFlowNaturalBreak=false breaks strictly at 45m with .scheduled",
          strictEng.phase == .breaking
          && !strictEng.isInFlowGrace
          && strictEng.lastBreakReason == .scheduled
          && strictEvents.contains(where: { if case .enteredPreBreakWarning = $0 { return true }; return false })
          && !strictEvents.contains(where: { if case .enteredFlowGrace = $0 { return true }; return false })
          && strictEvents.contains(.startedBreak(isLongBreak: false, durationSeconds: 300)))

    // 10. End-to-end FlowStateDetector + AutoPomodoroEngine wiring (updateFlowSignals(from:))
    let e2eDetector = FlowStateDetector()
    let e2eEngine = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(workSeconds: 300, shortBreakSeconds: 60, preBreakWarningSeconds: 15, enableFlowNaturalBreak: true, maxFlowGraceSeconds: 120)
    )
    var et: TimeInterval = 80_000
    var sawGrace = false
    for sec in 0...360 {
        et = 80_000 + TimeInterval(sec)
        let app = (sec < 335) ? "Cursor" : "Slack"
        let assessment = e2eDetector.observe(now: et, frontmostAppName: app, idleSeconds: 1, inFlowGrace: e2eEngine.isInFlowGrace)
        e2eEngine.updateFlowSignals(from: assessment)
        let evs = e2eEngine.tick(nowWallTime: et, signals: PresenceSnapshot(idleSeconds: 1))
        if evs.contains(.enteredFlowGrace(extraCapSeconds: 120)) {
            sawGrace = true
            e2eDetector.beginGraceAnchor()
        }
        if e2eEngine.phase == .breaking {
            break
        }
    }
    check("E2E: FlowStateDetector + AutoPomodoroEngine enter grace at work target and break immediately on leaving Cursor to Slack",
          sawGrace
          && e2eEngine.phase == .breaking
          && e2eEngine.lastBreakReason == .naturalBreakpoint
          && Int(e2eEngine.lastFlowGraceUsedSeconds) == 35)

    // 11. Edge regressions: snooze during grace, live updateSettings disabling grace, escapeBreak re-arms grace, explicit recordDriftNudgeActed
    let edgeEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(workSeconds: 100, shortBreakSeconds: 30, preBreakWarningSeconds: 15, snoozeSeconds: 60, enableFlowNaturalBreak: true, maxFlowGraceSeconds: 50)
    )
    var xt: TimeInterval = 90_000
    _ = edgeEng.tick(nowWallTime: xt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    xt += 100
    let enterEdgeGrace = edgeEng.tick(nowWallTime: xt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    let snoozeInGrace = edgeEng.snooze15Minutes()
    // After snooze (+60s), reaching new target should NOT grant a second grace in the same cycle
    xt += 60
    let postSnoozeEvs = edgeEng.tick(nowWallTime: xt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    check("Pomodoro: snooze during grace exits grace and does not stack a second grace in the same cycle",
          enterEdgeGrace.contains(.enteredFlowGrace(extraCapSeconds: 50))
          && snoozeInGrace.contains(.snoozedFromWarning(addedSeconds: 60))
          && edgeEng.phase == .breaking
          && edgeEng.lastBreakReason == .scheduled
          && !postSnoozeEvs.contains(where: { if case .enteredFlowGrace = $0 { return true }; return false }))

    // Escape break re-arms flow grace for the next fresh cycle
    _ = edgeEng.escapeBreak()
    xt += 100
    let rearmedEvs = edgeEng.tick(nowWallTime: xt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    check("Pomodoro: escapeBreak resets cycle and re-arms flow grace for next cycle",
          edgeEng.isInFlowGrace && rearmedEvs.contains(.enteredFlowGrace(extraCapSeconds: 50)))

    // Live updateSettings disabling enableFlowNaturalBreak exits grace cleanly
    var disabledSettings = edgeEng.settings
    disabledSettings.enableFlowNaturalBreak = false
    edgeEng.updateSettings(disabledSettings)
    xt += 1
    let afterDisableEvs = edgeEng.tick(nowWallTime: xt, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: true))
    check("Pomodoro: disabling enableFlowNaturalBreak live exits grace and starts break cleanly",
          !edgeEng.isInFlowGrace && edgeEng.phase == .breaking && afterDisableEvs.contains(.startedBreak(isLongBreak: false, durationSeconds: 30)))

    // Explicit positive feedback API resets ignore backoff immediately
    let ctaDet = FlowStateDetector(config: FlowDetectorConfig(driftSustainedThresholdSeconds: 10, driftBaseCooldownSeconds: 100, driftMaxCooldownSeconds: 800))
    var ct3: TimeInterval = 95_000
    for i in 1...25 {
        ct3 += 1
        ctaDet.recordCrossScreenSwitch(at: ct3)
        if ctaDet.observe(now: ct3, frontmostAppName: apps[i % apps.count], idleSeconds: 1).driftNudge != nil {
            break
        }
    }
    _ = ctaDet.recordDriftNudgeDismissed(at: ct3 + 2)
    let afterDismissCooldown = ctaDet.currentDriftCooldownSeconds
    ct3 += 210
    for i in 1...25 {
        ct3 += 1
        ctaDet.recordCrossScreenSwitch(at: ct3)
        if ctaDet.observe(now: ct3, frontmostAppName: apps[i % apps.count], idleSeconds: 1).driftNudge != nil {
            break
        }
    }
    let ctaFb = ctaDet.recordDriftNudgeActed(at: ct3 + 3)
    check("Flow: explicit recordDriftNudgeActed resets consecutive ignores and cooldown to base",
          afterDismissCooldown == 200
          && ctaFb?.outcome == .acted
          && ctaFb?.consecutiveIgnores == 0
          && ctaDet.currentDriftCooldownSeconds == 100)
}
