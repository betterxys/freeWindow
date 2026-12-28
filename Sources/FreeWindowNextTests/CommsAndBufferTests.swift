import Foundation
import FreeWindowNextCore

func runCommsAndBufferTests() {
    print("--- Post-Break Adaptive Buffer & Full-Day Comms Mode Tests ---")

    // 1. CommsAppClassifier: Chinese & English names + common bundle IDs vs non-comms primary work apps
    let commsSamples: [(String, String?)] = [
        ("企业微信", "com.tencent.WeWorkMac"),
        ("WeCom", nil),
        ("微信", "com.tencent.xinWeChat"),
        ("WeChat", nil),
        ("Slack", "com.tinyspeck.slackmacgap"),
        ("Mail", "com.apple.mail"),
        ("邮件", nil),
        ("Microsoft Outlook", "com.microsoft.Outlook"),
        ("飞书", "com.bytedance.feishu"),
        ("Lark", "com.electron.lark"),
        ("钉钉", "com.alibaba.DingTalkMac"),
        ("DingTalk", nil),
        ("Calendar", "com.apple.iCal"),
        ("日历", nil),
        ("Telegram", "ru.keepcoder.telegram"),
        ("Discord", "com.hnc.discord"),
    ]
    check("CommsClassifier recognizes all standard CN/EN comms & inbox apps and bundleIDs",
          commsSamples.allSatisfy { CommsAppClassifier.isCommsApp(appName: $0.0, bundleId: $0.1) }
          && commsSamples.allSatisfy { !CommsAppClassifier.isNonCommsWorkApp(appName: $0.0, bundleId: $0.1) })

    let primaryWorkSamples: [(String, String?)] = [
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Xcode", "com.apple.dt.Xcode"),
        ("Terminal", "com.apple.Terminal"),
        ("Obsidian", "md.obsidian"),
        ("Notion", "notion.id"),
        ("Google Chrome", "com.google.Chrome"),
        ("Figma", "com.figma.Desktop"),
    ]
    check("CommsClassifier classifies IDEs/terminals/docs/browsers as non-comms primary work apps",
          primaryWorkSamples.allSatisfy { !CommsAppClassifier.isCommsApp(appName: $0.0, bundleId: $0.1) }
          && primaryWorkSamples.allSatisfy { CommsAppClassifier.isNonCommsWorkApp(appName: $0.0, bundleId: $0.1) })

    check("CommsClassifier excludes FreeWindowNext and system utilities from non-comms primary work apps",
          !CommsAppClassifier.isNonCommsWorkApp(appName: "FreeWindowNext", bundleId: "com.freewindow.next")
          && !CommsAppClassifier.isNonCommsWorkApp(appName: "Spotlight", bundleId: "com.apple.Spotlight")
          && !CommsAppClassifier.isNonCommsWorkApp(appName: "Unknown", bundleId: nil))

    // 2. Backward-compatible AutoPomodoroSettings decoding defaults to post-break buffer enabled (600s / 120s)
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
    let decoded = try? JSONDecoder().decode(AutoPomodoroSettings.self, from: legacyJSON)
    check("PostBreakBuffer: legacy AutoPomodoroSettings JSON decodes with default 600s buffer and 120s early-return enabled",
          decoded != nil
          && decoded!.enablePostBreakBuffer == true
          && decoded!.postBreakBufferSeconds == 600
          && decoded!.postBreakEarlyReturnSeconds == 120)

    // 3. Post-break 10m adaptive buffer: natural break completion enters .postBreakBuffer without deducting next 45m focus
    let bufEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 45 * 60,
            shortBreakSeconds: 5 * 60,
            enableFlowNaturalBreak: false,
            enablePostBreakBuffer: true,
            postBreakBufferSeconds: 600,
            postBreakEarlyReturnSeconds: 120
        )
    )
    var bt: TimeInterval = 100_000
    _ = bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: true))
    // Advance 45m to trigger forced break
    for _ in 1...270 {
        bt += 10
        _ = bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: true))
    }
    check("PostBreakBuffer: reaches breaking after 45m work", bufEng.phase == .breaking)

    // Complete 5m forced break naturally -> enters .postBreakBuffer (600s), workElapsed == 0
    var breakDoneEvents: [AutoPomodoroEvent] = []
    for _ in 1...30 {
        bt += 10
        breakDoneEvents.append(contentsOf: bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false)))
    }
    check("PostBreakBuffer: natural break completion enters .postBreakBuffer (600s) and does not deduct next 45m countdown",
          bufEng.phase == .postBreakBuffer
          && bufEng.completedCycles == 1
          && bufEng.workElapsed == 0
          && bufEng.displayRemainingSeconds == 600
          && breakDoneEvents.contains(.breakCompleted(completedCycles: 1))
          && breakDoneEvents.contains(.enteredPostBreakBuffer(durationSeconds: 600)))

    // CameraGatePolicy allows posture monitoring during .postBreakBuffer
    check("PostBreakBuffer: CameraGatePolicy keeps posture monitoring active during buffer on AC",
          CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .postBreakBuffer)).allowed)

    // 4. Clearing messages in WeCom for 4m -> stays in .postBreakBuffer, workElapsed still 0
    for _ in 1...24 {
        bt += 10
        _ = bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false))
    }
    check("PostBreakBuffer: 4m clearing messages stays in buffer with 360s remaining and workElapsed == 0",
          bufEng.phase == .postBreakBuffer
          && Int(bufEng.postBreakBufferElapsed) == 240
          && bufEng.displayRemainingSeconds == 360
          && bufEng.workElapsed == 0
          && bufEng.postBreakWorkDwellSeconds == 0)

    // Return to Cursor for 60s, then glance at WeCom for 10s -> resets 120s early-return counter
    for _ in 1...6 {
        bt += 10
        _ = bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: true))
    }
    let dwellAt60 = bufEng.postBreakWorkDwellSeconds
    bt += 10
    _ = bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false))
    check("PostBreakBuffer: brief comms switch resets 120s early-return dwell counter",
          Int(dwellAt60) == 60 && bufEng.postBreakWorkDwellSeconds == 0 && bufEng.phase == .postBreakBuffer)

    // Now stay continuously in non-comms primary work app (Cursor/Terminal) for 120s -> auto-ends buffer with .returnedToWork!
    var earlyEndEvents: [AutoPomodoroEvent] = []
    for _ in 1...12 {
        bt += 10
        earlyEndEvents.append(contentsOf: bufEng.tick(nowWallTime: bt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: true)))
    }
    check("PostBreakBuffer: continuous 120s in non-comms work app auto-ends buffer early (returned_to_work) into fresh .working",
          bufEng.phase == .working
          && bufEng.workElapsed == 0
          && bufEng.displayRemainingSeconds == 2700
          && bufEng.lastPostBreakBufferEndReason == .returnedToWork
          && Int(bufEng.lastPostBreakBufferDuration) == 430
          && earlyEndEvents.contains(.endedPostBreakBuffer(reason: .returnedToWork, durationSeconds: 430)))

    // 5. 10-minute timeout smoothly transitions into normal eye-care .working timer (reason = .timeout)
    let timeoutEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 600,
            shortBreakSeconds: 60,
            enableFlowNaturalBreak: false,
            enablePostBreakBuffer: true,
            postBreakBufferSeconds: 600,
            postBreakEarlyReturnSeconds: 120
        )
    )
    var tt: TimeInterval = 200_000
    _ = timeoutEng.tick(nowWallTime: tt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false))
    _ = timeoutEng.forceStartBreakNow()
    for _ in 1...6 {
        tt += 10
        _ = timeoutEng.tick(nowWallTime: tt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false))
    }
    check("PostBreakBuffer timeout test enters .postBreakBuffer after break", timeoutEng.phase == .postBreakBuffer)

    // Stay in WeCom for full 600s -> auto transitions to .working with reason = .timeout
    var timeoutEvents: [AutoPomodoroEvent] = []
    for _ in 1...60 {
        tt += 10
        timeoutEvents.append(contentsOf: timeoutEng.tick(nowWallTime: tt, signals: PresenceSnapshot(idleSeconds: 1, isNonCommsWorkApp: false)))
    }
    check("PostBreakBuffer: reaching 10m timeout smoothly transitions to .working (reason=timeout) so eye-care never lapses",
          timeoutEng.phase == .working
          && timeoutEng.workElapsed == 0
          && timeoutEng.lastPostBreakBufferEndReason == .timeout
          && Int(timeoutEng.lastPostBreakBufferDuration) == 600
          && timeoutEvents.contains(.endedPostBreakBuffer(reason: .timeout, durationSeconds: 600)))

    // Disabling enablePostBreakBuffer keeps legacy direct-to-working behavior
    let disabledBufEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 600,
            shortBreakSeconds: 60,
            enablePostBreakBuffer: false
        )
    )
    var dt2: TimeInterval = 250_000
    _ = disabledBufEng.tick(nowWallTime: dt2, signals: PresenceSnapshot(idleSeconds: 1))
    _ = disabledBufEng.forceStartBreakNow()
    dt2 += 60
    let legacyFinishEvs = disabledBufEng.tick(nowWallTime: dt2, signals: PresenceSnapshot(idleSeconds: 1))
    check("PostBreakBuffer: enablePostBreakBuffer=false preserves direct transition to .working",
          disabledBufEng.phase == .working
          && legacyFinishEvs.contains(.breakCompleted(completedCycles: 1))
          && !legacyFinishEvs.contains(where: { if case .enteredPostBreakBuffer = $0 { return true }; return false }))

    // 6. Full-day CommsModeDetector: 120s trigger, 60s exit, brief glances ignored
    let commsDet = CommsModeDetector()
    var ct: TimeInterval = 300_000

    // Brief 90s WeCom check -> must NOT enter .comms
    _ = commsDet.observe(now: ct, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
    ct += 90
    let glanceRes = commsDet.observe(now: ct, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
    ct += 10
    let backQuick = commsDet.observe(now: ct, frontmostAppName: "Cursor", frontmostBundleId: "com.todesktop.230313mzl4w4u92", idleSeconds: 1)
    check("CommsMode: <120s comms glance does not enter .comms and resets dwell on returning to Cursor",
          glanceRes.substate == .deepFocus
          && glanceRes.transition == nil
          && backQuick.substate == .deepFocus
          && commsDet.commsDwellSeconds == 0)

    // Continuous 120s across WeCom (80s) + Mail (40s) -> enters .comms!
    for _ in 1...8 {
        ct += 10
        let r = commsDet.observe(now: ct, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
        if r.substate == .comms {
            check("CommsMode: should not trigger early at <=80s", false)
        }
    }
    var enterTransition: CommsModeTransition?
    for _ in 1...4 {
        ct += 10
        let r = commsDet.observe(now: ct, frontmostAppName: "Mail", frontmostBundleId: "com.apple.mail", idleSeconds: 1)
        if let tr = r.transition { enterTransition = tr }
    }
    var enteredCommsOK = false
    if case .entered(let app, _, let dwell, let preApps) = enterTransition {
        enteredCommsOK = (app == "企业微信" && dwell == 120 && (preApps["企业微信"] ?? 0) == 80 && (preApps["Mail"] ?? 0) == 40)
    }
    check("CommsMode: continuous >=120s in comms apps enters .comms with pre-trigger app breakdown",
          commsDet.isInCommsMode && enteredCommsOK)

    // Spend 180s more in WeCom (total comms = 300s), then return to Cursor: 50s still in .comms, 60s smoothly exits!
    for _ in 1...18 {
        ct += 10
        let r = commsDet.observe(now: ct, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
        if !r.shouldExemptDriftNudge || !r.shouldExcludeFromFocusTagging {
            check("CommsMode: must exempt drift nudge and exclude focus tagging during .comms", false)
        }
    }
    for _ in 1...5 {
        ct += 10
        let r = commsDet.observe(now: ct, frontmostAppName: "Cursor", frontmostBundleId: "com.todesktop.230313mzl4w4u92", idleSeconds: 1)
        if r.substate != .comms {
            check("CommsMode: should not exit before 60s continuous work dwell", false)
        }
    }
    ct += 10
    let exitRes = commsDet.observe(now: ct, frontmostAppName: "Cursor", frontmostBundleId: "com.todesktop.230313mzl4w4u92", idleSeconds: 1)
    var exitOK = false
    if case .exited(let primaryApp, let dur, let appMap, let reason) = exitRes.transition {
        exitOK = (primaryApp == "企业微信" && dur == 300 && reason == "returned_to_work" && (appMap["企业微信"] ?? 0) == 260 && (appMap["Mail"] ?? 0) == 40)
    }
    check("CommsMode: 60s continuous non-comms work exits .comms cleanly with exact 300s comms duration (excluding 60s Cursor ramp)",
          exitRes.substate == .deepFocus
          && !commsDet.isInCommsMode
          && commsDet.totalCommsSecondsInCycle == 300
          && exitOK)

    // 7. Eye-care health clock continues ticking during .comms (45m straight in WeCom STILL triggers eye-care break!)
    let eyeEng = AutoPomodoroEngine(
        settings: AutoPomodoroSettings(
            workSeconds: 45 * 60,
            shortBreakSeconds: 5 * 60,
            enableFlowNaturalBreak: true,
            maxFlowGraceSeconds: 600
        )
    )
    let eyeComms = CommsModeDetector()
    var et: TimeInterval = 400_000
    _ = eyeComms.observe(now: et, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
    _ = eyeEng.tick(nowWallTime: et, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: false))
    var sawEyeBreak = false
    for _ in 1...270 {
        et += 10
        _ = eyeComms.observe(now: et, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
        let evs = eyeEng.tick(nowWallTime: et, signals: PresenceSnapshot(idleSeconds: 1, isDeepFlow: false))
        if evs.contains(.startedBreak(isLongBreak: false, durationSeconds: 300)) {
            sawEyeBreak = true
        }
    }
    let forcedFlush = eyeComms.forceExitIfNeeded(reason: "break_started")
    var flushedFull45m = false
    if case .exited(_, let dur, _, let reason) = forcedFlush {
        flushedFull45m = (dur == 2700 && reason == "break_started")
    }
    check("EyeCareRedline: 45m continuous WeCom in .comms mode still triggers mandatory eye-care break and accounts 2700s comms",
          sawEyeBreak && eyeEng.phase == .breaking && flushedFull45m && eyeComms.totalCommsSecondsInCycle == 2700)

    // 8. FlowStateDetector drift nudge exemption during .postBreakBuffer and .comms
    let driftExemptDet = FlowStateDetector(
        config: FlowDetectorConfig(
            slidingWindowSeconds: 180,
            driftSustainedThresholdSeconds: 30,
            driftBaseCooldownSeconds: 120
        )
    )
    let commsApps = ["企业微信", "Mail", "Slack", "Calendar", "微信"]
    var ft: TimeInterval = 500_000
    var nudgesDuringExempt = 0
    for i in 1...90 {
        ft += 1
        driftExemptDet.recordCrossScreenSwitch(at: ft)
        let res = driftExemptDet.observe(
            now: ft,
            frontmostAppName: commsApps[i % commsApps.count],
            idleSeconds: 1,
            isActiveWork: true,
            isExemptFromDriftNudge: true
        )
        if res.driftNudge != nil { nudgesDuringExempt += 1 }
    }
    check("DriftExemption: rapid comms switching emits ZERO drift nudges when exempt (buffer or .comms)",
          nudgesDuringExempt == 0)

    // Once exemption ends (normal deep focus), sustained drifting triggers normally again
    var nudgesAfterExempt = 0
    for i in 1...60 {
        ft += 1
        driftExemptDet.recordCrossScreenSwitch(at: ft)
        let res = driftExemptDet.observe(
            now: ft,
            frontmostAppName: commsApps[i % commsApps.count],
            idleSeconds: 1,
            isActiveWork: true,
            isExemptFromDriftNudge: false
        )
        if res.driftNudge != nil { nudgesAfterExempt += 1 }
    }
    check("DriftExemption: drift detection resumes cleanly once exemption is lifted",
          nudgesAfterExempt == 1)

    // 9. Unpolluted task tagging: 35m Cursor + 10m WeCom excludes WeCom from main task snapshot & AutoTaskTagger
    var mixStats = PhaseStats(taskTag: "常规专注", focusMinutes: 45)
    let mixComms = CommsModeDetector()
    var mt: TimeInterval = 600_000
    // 35m (2100s) in Cursor
    for sec in 0..<2100 {
        mt = 600_000 + TimeInterval(sec)
        let r = mixComms.observe(now: mt, frontmostAppName: "Cursor", frontmostBundleId: "com.todesktop.230313mzl4w4u92", idleSeconds: 1)
        if !r.shouldExcludeFromFocusTagging {
            mixStats.appSeconds["Cursor", default: 0] += 1
        }
    }
    // 10m (600s) in 企业微信
    for sec in 2100..<2700 {
        mt = 600_000 + TimeInterval(sec)
        let r = mixComms.observe(now: mt, frontmostAppName: "企业微信", frontmostBundleId: "com.tencent.WeWorkMac", idleSeconds: 1)
        if case .entered(_, _, _, let preApps) = r.transition {
            mixStats.excludeCommsAppSeconds(preApps)
        }
        if !r.shouldExcludeFromFocusTagging {
            mixStats.appSeconds["企业微信", default: 0] += 1
        }
    }
    if case .exited(_, let dur, _, _) = mixComms.forceExitIfNeeded(reason: "break_started") {
        mixStats.commsSeconds += dur
    }
    let deepFocusSeconds = max(0, 2700 - mixStats.commsSeconds)
    let tagSnap = TaskSegmentSnapshot(
        appSeconds: mixStats.appSeconds,
        workspaceNames: ["freewindow-next"],
        durationSeconds: deepFocusSeconds
    )
    let heuristicTag = AutoTaskTagger.heuristicTag(for: tagSnap)
    check("UnpollutedTagging: 35m Cursor + 10m WeCom isolates commsSeconds (~600s) and keeps AutoTaskTagger focused on coding",
          mixStats.commsSeconds >= 599 && mixStats.commsSeconds <= 601
          && (mixStats.appSeconds["企业微信"] ?? 0) <= 1
          && (mixStats.appSeconds["Cursor"] ?? 0) == 2100
          && deepFocusSeconds >= 2099 && deepFocusSeconds <= 2101
          && !heuristicTag.contains("沟通"))

    // 10. FeatureTelemetry round-trip for new features post_break_comms_buffer & comms_mode_classifier
    let newFeatureEvents: [FeatureTelemetryEvent] = [
        .exposed(feature: .postBreakCommsBuffer, trigger: "break_completed", context: "duration_s=600"),
        .acted(feature: .postBreakCommsBuffer, action: "returned_to_work", latencySeconds: 320),
        .exposed(feature: .commsModeClassifier, trigger: "sustained_comms_dwell", context: "app=企业微信;dwell_s=120"),
        .acted(feature: .commsModeClassifier, action: "comms_session:returned_to_work", latencySeconds: 480),
    ]
    let ts = "2026-12-28T11:30:00.000+08:00"
    let jsonl = newFeatureEvents.compactMap { FeatureTelemetry.encodeJSONLLine(event: $0, ts: ts) }.joined(separator: "\n")
    let parsedNew = FeatureTelemetry.parseEvents(inJSONLContent: jsonl)
    let summaries = FeatureTelemetry.summarizeAll(events: parsedNew)
    check("FeatureTelemetry supports post_break_comms_buffer & comms_mode_classifier end-to-end",
          parsedNew == newFeatureEvents
          && summaries[.postBreakCommsBuffer]?.exposedCount == 1
          && summaries[.postBreakCommsBuffer]?.actedCount == 1
          && summaries[.commsModeClassifier]?.exposedCount == 1
          && summaries[.commsModeClassifier]?.actedCount == 1)
}
