import AppKit
import Foundation
import FreeWindowNextCore

var passed = 0
var failed = 0

func check(_ name: String, _ cond: @autoclosure () -> Bool) {
    if cond() {
        passed += 1
        print("  [PASS] \(name)")
    } else {
        failed += 1
        fputs("  [FAIL] \(name)\n", stderr)
    }
}

print("=== FreeWindowNextCore Self-Tests (B1-B6 + P0/P1 Regressions) ===")

// --- B1: Geometry, Dual-Display, Negative Coords, Single-Display Hotplug, Non-Resizable Clamp, PetHUD Safe Origin ---
let dLeft = DisplayInfo(id: "1", name: "MacBook", visibleFrame: WMRect(x: 0, y: 25, w: 1512, h: 957), isMain: true)
let dRight = DisplayInfo(id: "2", name: "External 4K", visibleFrame: WMRect(x: 1512, y: 0, w: 2560, h: 1440), isMain: false)
let dNegLeft = DisplayInfo(id: "3", name: "Left Display", visibleFrame: WMRect(x: -1920, y: -120, w: 1920, h: 1080), isMain: false)
let sorted = WindowGeometry.sortLeftToRight([dRight, dLeft, dNegLeft])
check("B1 sort displays left-to-right including negative coords", sorted.map(\.id) == ["3", "1", "2"])

let winOnLeft = WMRect(x: 100, y: 100, w: 800, h: 600)
let moved = WindowGeometry.computeTarget(action: .moveNextDisplay, windowFrame: winOnLeft, displays: [dLeft, dRight], isResizable: true)
check("B1 moveNextDisplay lands inside right display bounds", moved != nil && moved!.x >= dRight.visibleFrame.x && moved!.maxX <= dRight.visibleFrame.maxX)

let movedNeg = WindowGeometry.computeTarget(action: .movePrevDisplay, windowFrame: winOnLeft, displays: [dLeft, dNegLeft], isResizable: true)
check("B1 movePrevDisplay to negative-coord display stays clamped", movedNeg != nil && movedNeg!.x >= dNegLeft.visibleFrame.x && movedNeg!.maxX <= dNegLeft.visibleFrame.maxX)

let singleMove = WindowGeometry.computeTarget(action: .moveNextDisplay, windowFrame: winOnLeft, displays: [dLeft], isResizable: true)
check("B1 single-display moveNextDisplay is graceful nil no-op", singleMove == nil)

let nonResizableSnap = WindowGeometry.computeTarget(action: .maximize, windowFrame: WMRect(x: 100, y: 100, w: 420, h: 300), displays: [dLeft], isResizable: false)
check("B1 non-resizable maximize preserves size and clamps in screen", nonResizableSnap != nil && nonResizableSnap!.w == 420 && nonResizableSnap!.h == 300)

let flung = WindowGeometry.clamp(WMRect(x: 99999, y: -500, w: 800, h: 600), to: dLeft.visibleFrame)
check("B1 clamp prevents off-screen fling after hotplug", flung.x >= dLeft.visibleFrame.x && flung.maxX <= dLeft.visibleFrame.maxX && flung.y >= dLeft.visibleFrame.y)

let offscreenPet = WindowGeometry.safePanelOrigin(
    origin: (x: 2400, y: 200),
    panelSize: (w: 245, h: 145),
    visibleFrames: [dLeft.visibleFrame],
    primaryFrame: dLeft.visibleFrame
)
check("P1-4 safePanelOrigin falls back to primary screen when external display disconnected",
      offscreenPet.x >= dLeft.visibleFrame.x && offscreenPet.x + 245 <= dLeft.visibleFrame.maxX && offscreenPet.y >= dLeft.visibleFrame.y)

let validPet = WindowGeometry.safePanelOrigin(
    origin: (x: 200, y: 100),
    panelSize: (w: 245, h: 145),
    visibleFrames: [dLeft.visibleFrame],
    primaryFrame: dLeft.visibleFrame
)
check("P1-4 safePanelOrigin preserves valid on-screen origin", validPet.x == 200 && validPet.y == 100)

let qs0 = WindowGeometry.quickSwitcherLayout(itemCount: 0)
let qs1 = WindowGeometry.quickSwitcherLayout(itemCount: 1)
let qs6 = WindowGeometry.quickSwitcherLayout(itemCount: 6)
let qs20 = WindowGeometry.quickSwitcherLayout(itemCount: 20)
check("QuickSwitcher layout never collapses for 0/1/6/20 items",
      qs0.panelHeight >= 100
      && qs1.listHeight >= 50 && qs1.panelHeight >= 120
      && qs6.listHeight == 300 && qs6.panelHeight == 368
      && qs20.listHeight == 340 && qs20.panelHeight == 408)

let petCompact = WindowGeometry.petHUDLayout(expanded: false)
let petExpanded = WindowGeometry.petHUDLayout(expanded: true)
check("PetHUD layout preserves clock capsule width & expanded bubble room",
      petCompact.width >= 220 && petCompact.height >= 72
      && petExpanded.width >= petCompact.width && petExpanded.height >= 150)

check("PetHUD pie sweep degrees handles 1.0/0.75/0.5/0.0 and clamps out-of-range",
      abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: 1.0) - 360.0) < 0.001
      && abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: 0.75) - 270.0) < 0.001
      && abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: 0.5) - 180.0) < 0.001
      && abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: 0.0) - 0.0) < 0.001
      && abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: -0.3) - 0.0) < 0.001
      && abs(WindowGeometry.pieCountdownSweepDegrees(remainingFraction: 1.5) - 360.0) < 0.001)

// --- B2 & B3 & P1-1: AutoPomodoroEngine Hard Thresholds, Meeting Preservation, Idle Rollback, Sleep/Wake, Midnight ---
let settings = AutoPomodoroSettings(
    workSeconds: 45 * 60,
    shortBreakSeconds: 5 * 60,
    longBreakSeconds: 15 * 60,
    cyclesBeforeLongBreak: 4,
    preBreakWarningSeconds: 15,
    snoozeSeconds: 15 * 60,
    idlePauseThresholdSeconds: 60,
    naturalBreakResetSeconds: 300
)
let eng = AutoPomodoroEngine(settings: settings)
var t: TimeInterval = 1_000_000

@discardableResult
func advance(_ seconds: Int, step: Int = 10, signals: PresenceSnapshot) -> [AutoPomodoroEvent] {
    var all: [AutoPomodoroEvent] = []
    var remaining = seconds
    while remaining > 0 {
        let chunk = min(step, remaining)
        t += TimeInterval(chunk)
        remaining -= chunk
        all.append(contentsOf: eng.tick(nowWallTime: t, signals: signals))
    }
    return all
}

// Keyboard/mouse ALWAYS primary even if camera enabled & face NOT detected
let activeSideFace = PresenceSnapshot(idleSeconds: 5, cameraEnabled: true, cameraFacePresent: false)
_ = eng.tick(nowWallTime: t, signals: activeSideFace)
_ = advance(600, signals: activeSideFace)
check("B4/B2 keyboard/mouse primary overrides missing face on external display", eng.phase == .working && Int(eng.workElapsed) == 600)

// Camera positive-only supplement when idle > 60s
let idleWithFace = PresenceSnapshot(idleSeconds: 75, cameraEnabled: true, cameraFacePresent: true)
t += 60
_ = eng.tick(nowWallTime: t, signals: idleWithFace)
check("B2 camera positively supplements presence when watching screen idle", eng.phase == .working && Int(eng.workElapsed) == 660)

// > 60s idle with no camera -> pausedAway, rolls back 60s idle tail & credits 65s toward 300s reset
let away = PresenceSnapshot(idleSeconds: 65, cameraEnabled: false, cameraFacePresent: false)
t += 1
let evAway = eng.tick(nowWallTime: t, signals: away)
check("B2/P1-1 >60s idle transitions to pausedAway and rolls back idle tail",
      eng.phase == .pausedAway && evAway.contains(.pausedAway) && Int(eng.workElapsed) == 600 && Int(eng.pausedDuration) == 65)

// 235 more seconds away (65 + 235 = 300s total continuous idle) -> auto reset (NOT 360s!)
let evReset = advance(235, step: 5, signals: away)
check("P1-1 true 300s total continuous idle resets 45m workElapsed to 0",
      eng.workElapsed == 0 && Int(eng.lastResetWorkElapsed) == 600 && evReset.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// Resume working
t += 1
let evRes = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("B2 returns to working when user active again", eng.phase == .working && evRes.contains(.resumedWorking))

// P1-1 CRITICAL: Meeting >= 5 min (e.g. 50 min meeting) MUST NOT reset workElapsed!
_ = advance(1200, signals: PresenceSnapshot(idleSeconds: 1)) // 20 min work
let elapsedBeforeMeeting = Int(eng.workElapsed)
let meetingSnap = PresenceSnapshot(idleSeconds: 1, audioInputInUse: true)
t += 1
let evMeet = eng.tick(nowWallTime: t, signals: meetingSnap)
check("B2 live mic signal pauses for meeting", eng.phase == .pausedMeeting && evMeet.contains(.pausedForMeeting))
_ = advance(3000, step: 60, signals: meetingSnap) // 50 minutes in meeting
t += 1
let evAfterMeet = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("P1-1 meeting >=5m preserves workElapsed (never treated as natural break)",
      eng.phase == .working && Int(eng.workElapsed) == elapsedBeforeMeeting + 1 && !evAfterMeet.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// P1-1 CRITICAL: Manual DND >= 5 min MUST NOT reset workElapsed!
let elapsedBeforeDND = Int(eng.workElapsed)
let dndSnap = PresenceSnapshot(idleSeconds: 1, manualDND: true)
t += 1
let evDND = eng.tick(nowWallTime: t, signals: dndSnap)
check("P1-1 manualDND enters pausedDND", eng.phase == .pausedDND && evDND.contains(.pausedDND))
_ = advance(600, step: 60, signals: dndSnap)
t += 1
let evAfterDND = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("P1-1 manualDND >=5m preserves workElapsed",
      eng.phase == .working && Int(eng.workElapsed) == elapsedBeforeDND + 1 && !evAfterDND.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// Advance from 1202s to 2690s (10s remaining -> 15s pre-break warning!)
let evWarn = advance(1488, signals: PresenceSnapshot(idleSeconds: 1))
check("B3 enters 15s preBreakWarning before 45m break", eng.phase == .preBreakWarning && evWarn.contains(where: { if case .enteredPreBreakWarning = $0 { return true }; return false }))

// 1-click snooze 15m
let evSnooze = eng.snooze15Minutes()
check("B3 snooze15Minutes extends work target by 900s", eng.phase == .working && Int(eng.workRemaining) == 900 && evSnooze.contains(.snoozedFromWarning(addedSeconds: 900)))

// Advance past snooze -> forced break
let evBreak = advance(905, signals: PresenceSnapshot(idleSeconds: 1))
check("B3 starts forced break at work target", eng.phase == .breaking && evBreak.contains(.startedBreak(isLongBreak: false, durationSeconds: 300)))

// Zero-deadlock escape
let evEsc = eng.escapeBreak()
check("B3 escapeBreak exits break cleanly and resets cycle", eng.phase == .working && eng.workElapsed == 0 && evEsc.contains(where: { if case .escapedBreak = $0 { return true }; return false }))

// Mac sleep/wake jump >= 5m with work > 0 resets cleanly
t += 100
_ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
t += 3600 // 1 hour sleep
let evWake = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("B2 sleep/wake wall-clock jump resets cleanly with non-negative remaining",
      eng.workElapsed == 0 && eng.displayRemainingSeconds == 2700 && evWake.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// P1-1: Sleep/wake jump when workElapsed == 0 does NOT emit spurious reset, and DOES emit phase transition
t += 1
_ = eng.tick(nowWallTime: t, signals: away) // enter pausedAway with workElapsed == 0
t += 3600
let evWakeZero = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("P1-1 sleep/wake with workElapsed==0 omits spurious reset and emits resumedWorking edge",
      !evWakeZero.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }) && evWakeZero.contains(.resumedWorking))

// P1-1: updateSettings syncs currentWorkTarget immediately
var customSettings = settings
customSettings.workSeconds = 25 * 60
eng.updateSettings(customSettings)
check("P1-1 updateSettings updates currentWorkTarget immediately", Int(eng.currentWorkTarget) == 1500 && eng.displayRemainingSeconds == 1500)

// P1-1: 4th cycle triggers long break & midnight resets completedCycles
let cycleEng = AutoPomodoroEngine(settings: AutoPomodoroSettings(workSeconds: 60, shortBreakSeconds: 10, longBreakSeconds: 30, cyclesBeforeLongBreak: 4, enablePostBreakBuffer: false))
var ct: TimeInterval = 2_000_000
_ = cycleEng.tick(nowWallTime: ct, signals: PresenceSnapshot(idleSeconds: 1))
_ = cycleEng.resetDailyCyclesIfNeeded(dayKey: "2026-12-25")
var sawLongBreak = false
for _ in 1...4 {
    ct += 65
    let bEv = cycleEng.tick(nowWallTime: ct, signals: PresenceSnapshot(idleSeconds: 1))
    if bEv.contains(.startedBreak(isLongBreak: true, durationSeconds: 30)) { sawLongBreak = true }
    ct += 35
    _ = cycleEng.tick(nowWallTime: ct, signals: PresenceSnapshot(idleSeconds: 1))
}
check("P1-1 4th cycle triggers long break and completes 4 cycles", sawLongBreak && cycleEng.completedCycles == 4)
let rolled = cycleEng.resetDailyCyclesIfNeeded(dayKey: "2026-12-26")
check("P1-1 midnight rollover resets completedCycles to 0", rolled && cycleEng.completedCycles == 0)

// --- CrossScreenThrashDetector ---
let thrash = CrossScreenThrashDetector(windowSeconds: 45, thresholdCount: 3, cooldownSeconds: 600)
check("Thrash detector fires on threshold and respects cooldown",
      !thrash.recordCrossScreenSwitch(at: 10)
      && !thrash.recordCrossScreenSwitch(at: 20)
      && thrash.recordCrossScreenSwitch(at: 30)
      && !thrash.recordCrossScreenSwitch(at: 40)
      && !thrash.recordCrossScreenSwitch(at: 50)
      && !thrash.recordCrossScreenSwitch(at: 60))

// --- B4: PostureEvaluator debounce (30-60s), slouching, headTilted & 10m cooldown ---
let pe = PostureEvaluator(debounceSeconds: 40, cooldownSeconds: 600)
check("B4 uncalibrated posture evaluator returns nil", pe.evaluate(sample: FaceObservationSample(widthRatio: 0.4, centerY: 0.3), at: 50) == nil)
_ = pe.calibrate(with: FaceObservationSample(widthRatio: 0.20, centerY: 0.55), nowISO: "2026-12-24T19:00:00+08:00")
let tooCloseSample = FaceObservationSample(widthRatio: 0.30, centerY: 0.55)
check("B4 posture does not fire immediately at t=0", pe.evaluate(sample: tooCloseSample, at: 100) == nil)
check("B4 posture does not fire before 40s debounce", pe.evaluate(sample: tooCloseSample, at: 130) == nil)
check("B4 posture fires after >=40s sustained violation", pe.evaluate(sample: tooCloseSample, at: 145) == .tooClose)
check("B4 posture respects 10m cooldown (no spam)", pe.evaluate(sample: tooCloseSample, at: 200) == nil && pe.evaluate(sample: tooCloseSample, at: 250) == nil)
let slouchSample = FaceObservationSample(widthRatio: 0.20, centerY: 0.35)
check("B4 posture detects slouching after cooldown", pe.evaluate(sample: slouchSample, at: 800) == nil && pe.evaluate(sample: slouchSample, at: 845) == .slouching)

// --- B5: Sanitization, OpenAI Request Builder (Hunyuan no_think) & Local Fallback ---
let stats = PhaseStats(taskTag: "调试 sk-secret1234567890abcd test@corp.com 接口", focusMinutes: 45, appSeconds: ["Xcode": 1800, "Safari": 600], crossScreenSwitches: 12)
let payload = stats.sanitizedPromptPayload()
check("B5 sanitizedPromptPayload redacts sk- tokens & emails", !payload.contains("sk-secret1234567890abcd") && !payload.contains("test@corp.com") && payload.contains("[REDACTED]") && payload.contains("[EMAIL]"))
check("B5 localFallbackAdvice returns non-empty Chinese summary", stats.localFallbackAdvice().contains("Xcode"))
check("P2-1 compactAppSecondsJSON serializes sanitized app durations", stats.compactAppSecondsJSON() == "{\"Safari\":600,\"Xcode\":1800}")

let hyFlashBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "hy4.1-flash", systemPrompt: "sys", userContent: "usr")
let hy4UpperBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "Hy4", systemPrompt: "sys", userContent: "usr")
let hyPrefixedBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "tokenhub#hy4-flash", systemPrompt: "sys", userContent: "usr")
let hy3Body = OpenAIChatRequestBuilder.buildAdvicePayload(model: "hunyuan-3", systemPrompt: "sys", userContent: "usr")
let gptBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "gpt-4o-mini", systemPrompt: "sys", userContent: "usr")
let deepseekBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "deepseek-v4-flash", systemPrompt: "sys", userContent: "usr")
let geminiHydrogenBody = OpenAIChatRequestBuilder.buildAdvicePayload(model: "tones#gemini-4-hydrogen", systemPrompt: "sys", userContent: "usr")
check("B5 OpenAIChatRequestBuilder attaches reasoning_effort=no_think for hy4/hunyuan models",
      (hyFlashBody["reasoning_effort"] as? String) == "no_think"
      && (hy4UpperBody["reasoning_effort"] as? String) == "no_think"
      && (hyPrefixedBody["reasoning_effort"] as? String) == "no_think"
      && (hy3Body["reasoning_effort"] as? String) == "no_think")
check("B5 OpenAIChatRequestBuilder omits reasoning_effort for standard non-Hunyuan models",
      gptBody["reasoning_effort"] == nil
      && deepseekBody["reasoning_effort"] == nil
      && geminiHydrogenBody["reasoning_effort"] == nil)

// --- B6 & P1-4 & P1-6: Config 0600 without mutating parent dir, EventLogger local TZ ISO & rotation ---
let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-next-test-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpDir.path)
defer { try? FileManager.default.removeItem(at: tmpDir) }

let cfgURL = tmpDir.appendingPathComponent("next-config.json")
try! AppConfigStore.save(AppConfig(openAIModel: "gpt-4o-mini", workMinutes: 45), to: cfgURL)
let cfgMode = (try? FileManager.default.attributesOfItem(atPath: cfgURL.path)[.posixPermissions] as? Int) ?? 0
let parentMode = (try? FileManager.default.attributesOfItem(atPath: tmpDir.path)[.posixPermissions] as? Int) ?? 0
check("B5/P1-4 next-config.json saved 0600 without mutating parent dir 0755", (cfgMode & 0o777) == 0o600 && (parentMode & 0o777) == 0o755)

// Regression: partial update (e.g. PetHUD drag) preserves externally updated Base URL & Model
try! AppConfigStore.save(AppConfig(openAIBaseURL: "https://tokenlink.woa.com/openapi/v1", openAIModel: "hy4.1-flash", petOriginX: 100, petOriginY: 200), to: cfgURL)
let mergedCfg = try! AppConfigStore.update(at: cfgURL) { cfg in
    cfg.petOriginX = 873
    cfg.petOriginY = 811
}
let reloadedCfg = AppConfigStore.load(from: cfgURL)
check("AppConfigStore.update preserves external openAIBaseURL & openAIModel on partial petOrigin save",
      mergedCfg.openAIBaseURL == "https://tokenlink.woa.com/openapi/v1"
      && mergedCfg.openAIModel == "hy4.1-flash"
      && reloadedCfg.openAIBaseURL == "https://tokenlink.woa.com/openapi/v1"
      && reloadedCfg.openAIModel == "hy4.1-flash"
      && reloadedCfg.petOriginX == 873
      && reloadedCfg.petOriginY == 811)

let logger = EventLogger(logsDirectory: tmpDir.appendingPathComponent("logs", isDirectory: true))
logger.log(event: "unit_test_event", taskTag: "测试标签", projectTag: "FreeWindow", payload: ["k": "v"])
let logURL = logger.logFileURL()
let logMode = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.posixPermissions] as? Int) ?? 0
let logLine = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
check("B6 JSONL created with 0600 permissions", (logMode & 0o777) == 0o600)
check("B6 JSONL includes memory_hub_ready & source fields", logLine.contains("\"memory_hub_ready\":true") && logLine.contains("\"source\":\"freewindow-next\""))
let expectedTzSign = TimeZone.current.secondsFromGMT() == 0 ? "Z" : (TimeZone.current.secondsFromGMT() > 0 ? "+" : "-")
check("P1-6 JSONL ts uses local timezone offset", logLine.contains(expectedTzSign))

// Log rotation test
let oldLog = tmpDir.appendingPathComponent("logs/2020-01-01.jsonl")
FileManager.default.createFile(atPath: oldLog.path, contents: Data("{}".utf8))
logger.rotateOldLogs()
check("B6 rotateOldLogs removes >30-day log and preserves today", !FileManager.default.fileExists(atPath: oldLog.path) && FileManager.default.fileExists(atPath: logURL.path))

check("B6 defaultConfigURL isolated to next-config.json", AppConfigStore.defaultConfigURL.lastPathComponent == "next-config.json")

// --- MeetingSignalMatcher: Dedicated meeting apps vs Hybrid IM apps ---
check("MeetingSignalMatcher dedicated TencentMeeting triggers regardless of title",
      MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tencent.meeting", appName: "腾讯会议", focusedWindowTitle: nil) == (true, "frontmost_meeting_app"))
check("MeetingSignalMatcher dedicated Zoom triggers",
      MeetingSignalMatcher.isFrontmostMeeting(bundleId: "us.zoom.xos", appName: "zoom.us", focusedWindowTitle: "").active)
check("MeetingSignalMatcher dedicated FaceTime triggers",
      MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.apple.FaceTime", appName: "FaceTime", focusedWindowTitle: nil).active)
check("MeetingSignalMatcher hybrid WeCom normal chat window does NOT trigger",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tencent.WeWorkMac", appName: "企业微信", focusedWindowTitle: "企业微信").active)
check("MeetingSignalMatcher hybrid WeCom with nil title (no AX) safely does NOT trigger",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tencent.WeWorkMac", appName: "企业微信", focusedWindowTitle: nil).active)
check("MeetingSignalMatcher hybrid WeCom voice/video call window triggers",
      MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tencent.WeWorkMac", appName: "企业微信", focusedWindowTitle: "语音通话") == (true, "frontmost_im_meeting_window")
      && MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tencent.WeWorkMac", appName: "企业微信", focusedWindowTitle: "视频会议 - 产品评审").active)
check("MeetingSignalMatcher hybrid Feishu chat vs meeting window",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.bytedance.feishu", appName: "飞书", focusedWindowTitle: "飞书 - 消息").active
      && MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.bytedance.feishu", appName: "飞书", focusedWindowTitle: "飞书视频会议").active)
check("MeetingSignalMatcher hybrid Slack chat vs Huddle window",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tinyspeck.slackmacgap", appName: "Slack", focusedWindowTitle: "#engineering - Slack").active
      && MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.tinyspeck.slackmacgap", appName: "Slack", focusedWindowTitle: "Huddle - #engineering").active)
check("MeetingSignalMatcher hybrid Teams chat vs Call/Meeting window",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.microsoft.teams2", appName: "Microsoft Teams", focusedWindowTitle: "Chat | Microsoft Teams").active
      && MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.microsoft.teams2", appName: "Microsoft Teams", focusedWindowTitle: "Weekly Standup Meeting | Microsoft Teams").active)
check("MeetingSignalMatcher hybrid DingTalk chat vs screen share window",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.alibaba.DingTalkMac", appName: "钉钉", focusedWindowTitle: "钉钉").active
      && MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.alibaba.DingTalkMac", appName: "钉钉", focusedWindowTitle: "屏幕共享").active)
check("MeetingSignalMatcher non-meeting app with 'Meeting' in title does NOT trigger",
      !MeetingSignalMatcher.isFrontmostMeeting(bundleId: "com.todesktop.230313mzl4w4u92", appName: "Cursor", focusedWindowTitle: "Meeting Notes.md").active)

// --- MeetingSignalDebouncer: 60s mic debounce vs immediate camera release & visible meeting window ---
let micDeb = MeetingSignalDebouncer()
let d0 = micDeb.evaluate(now: 1000.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
let d30 = micDeb.evaluate(now: 1030.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
let d59 = micDeb.evaluate(now: 1059.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
check("MeetingSignalDebouncer default threshold is 60s and voice dictation 0s/30s/59s does NOT pause focus or hide PetHUD",
      micDeb.micSustainedThreshold == 60.0
      && !d0.isMeetingActive && !d30.isMeetingActive && !d59.isMeetingActive && abs(d59.micSustainedSeconds - 59.0) < 0.01)
check("MeetingSignalDebouncer rawMicActive immediately triggers camera hardware release at 0s/30s/59s",
      d0.shouldReleaseCameraImmediately && d30.shouldReleaseCameraImmediately && d59.shouldReleaseCameraImmediately)

let d60 = micDeb.evaluate(now: 1060.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
check("MeetingSignalDebouncer continuous >=60s mic triggers paused_meeting with mic_sustained",
      d60.isMeetingActive && d60.effectiveMicMeeting && d60.shouldReleaseCameraImmediately && d60.reason == "mic_sustained" && abs(d60.micSustainedSeconds - 60.0) < 0.01)

// Intermittent voice typing: 40s on -> off -> 40s on must reset timer and NOT trigger meeting
let micDeb2 = MeetingSignalDebouncer()
_ = micDeb2.evaluate(now: 2000.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
let dOffBefore = micDeb2.evaluate(now: 2040.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
let dReleased = micDeb2.evaluate(now: 2041.0, rawMicActive: false, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
_ = micDeb2.evaluate(now: 2042.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
let dSecond40 = micDeb2.evaluate(now: 2082.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: false, screenShareActive: false, frontmostMeetingActive: false)
check("MeetingSignalDebouncer 40s on -> release -> 40s on resets timer and does NOT trigger",
      !dOffBefore.isMeetingActive && !dReleased.isMeetingActive && !dReleased.shouldReleaseCameraImmediately && dReleased.micSustainedSeconds == 0 && !dSecond40.isMeetingActive && abs(dSecond40.micSustainedSeconds - 40.0) < 0.01)

// Mic + visible dedicated meeting window triggers immediately at 0s (unaffected by 60s threshold)
let micDeb3 = MeetingSignalDebouncer()
let dMeetWin = micDeb3.evaluate(now: 3000.0, rawMicActive: true, hasVisibleDedicatedMeetingWindow: true, screenShareActive: false, frontmostMeetingActive: false)
check("MeetingSignalDebouncer mic + visible dedicated meeting window triggers immediately at 0s",
      dMeetWin.isMeetingActive && dMeetWin.effectiveMicMeeting && dMeetWin.shouldReleaseCameraImmediately && dMeetWin.reason == "mic_with_meeting_window")

// Screen share or frontmost meeting triggers immediately even without mic
let dShare = micDeb3.evaluate(now: 3001.0, rawMicActive: false, hasVisibleDedicatedMeetingWindow: false, screenShareActive: true, frontmostMeetingActive: false)
check("MeetingSignalDebouncer screen share triggers immediately even without mic",
      dShare.isMeetingActive && dShare.shouldReleaseCameraImmediately && dShare.reason == "screen_share")

// --- MainMenuBuilder: Standard Edit / Window / App menu for .accessory app ⌘V/⌘C/⌘X/⌘A/⌘Z ---
let stdMenu = MainMenuBuilder.buildStandardMainMenu()
let allMenuItems = stdMenu.items.compactMap(\.submenu).flatMap(\.items)
func hasMenuItem(action: Selector, key: String, modifiers: NSEvent.ModifierFlags) -> Bool {
    allMenuItems.contains {
        $0.action == action
        && $0.keyEquivalent == key
        && $0.keyEquivalentModifierMask == modifiers
    }
}
check("MainMenuBuilder includes standard Edit shortcuts (⌘Z/⇧⌘Z/⌘X/⌘C/⌘V/⌘A)",
      hasMenuItem(action: Selector(("undo:")), key: "z", modifiers: [.command])
      && hasMenuItem(action: Selector(("redo:")), key: "z", modifiers: [.command, .shift])
      && hasMenuItem(action: #selector(NSText.cut(_:)), key: "x", modifiers: [.command])
      && hasMenuItem(action: #selector(NSText.copy(_:)), key: "c", modifiers: [.command])
      && hasMenuItem(action: #selector(NSText.paste(_:)), key: "v", modifiers: [.command])
      && hasMenuItem(action: #selector(NSText.selectAll(_:)), key: "a", modifiers: [.command]))
check("MainMenuBuilder includes Window ⌘W and App ⌘Q shortcuts",
      hasMenuItem(action: #selector(NSWindow.performClose(_:)), key: "w", modifiers: [.command])
      && hasMenuItem(action: #selector(NSApplication.terminate(_:)), key: "q", modifiers: [.command]))

// Verify real AppKit performKeyEquivalent dispatch for ⌘V -> paste: and ⌘A -> selectAll:
// via NSApplication's responder chain without popping any window or touching NSPasteboard.general
final class EditActionProbeDelegate: NSObject, NSApplicationDelegate {
    var receivedPaste = false
    var receivedSelectAll = false
    @objc func paste(_ sender: Any?) { receivedPaste = true }
    @objc func selectAll(_ sender: Any?) { receivedSelectAll = true }
}
let testApp = NSApplication.shared
let probeDelegate = EditActionProbeDelegate()
testApp.delegate = probeDelegate
testApp.mainMenu = stdMenu
let cmdVEvent = NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: [.command],
    timestamp: 0,
    windowNumber: 0,
    context: nil,
    characters: "v",
    charactersIgnoringModifiers: "v",
    isARepeat: false,
    keyCode: 9
)!
let cmdAEvent = NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: [.command],
    timestamp: 0,
    windowNumber: 0,
    context: nil,
    characters: "a",
    charactersIgnoringModifiers: "a",
    isARepeat: false,
    keyCode: 0
)!
let pasteHandled = stdMenu.performKeyEquivalent(with: cmdVEvent)
let selectAllHandled = stdMenu.performKeyEquivalent(with: cmdAEvent)
check("MainMenuBuilder dispatches ⌘V and ⌘A via AppKit responder chain",
      pasteHandled && probeDelegate.receivedPaste && selectAllHandled && probeDelegate.receivedSelectAll)

// Also verify EditableKeyWindow dispatches ⌘V and ⌘A directly even if mainMenu were nil
probeDelegate.receivedPaste = false
probeDelegate.receivedSelectAll = false
testApp.mainMenu = nil
let editWin = EditableKeyWindow(
    contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
)
let winPasteHandled = editWin.performKeyEquivalent(with: cmdVEvent)
let winSelectAllHandled = editWin.performKeyEquivalent(with: cmdAEvent)
check("EditableKeyWindow dispatches ⌘V and ⌘A directly via performKeyEquivalent even without mainMenu",
      editWin.canBecomeKey && winPasteHandled && probeDelegate.receivedPaste && winSelectAllHandled && probeDelegate.receivedSelectAll)

// --- CameraGatePolicy: Full branch coverage (AC vs battery, lock, display/system sleep, away, DND, break, meeting) ---
let baseGate = CameraGateSignals(
    cameraPostureEnabled: true,
    isOnACPower: true,
    isScreenLocked: false,
    isScreenAsleep: false,
    isSystemAsleep: false,
    phase: .working,
    shouldReleaseCameraImmediately: false,
    manualDND: false
)
check("CameraGatePolicy allows sampling when enabled, on AC, unlocked, awake, working, no meeting/DND",
      CameraGatePolicy.evaluate(baseGate) == CameraGateDecision(allowed: true, reason: nil))
check("CameraGatePolicy allows sampling during preBreakWarning when on AC",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .preBreakWarning)).allowed)
check("CameraGatePolicy blocks when cameraPostureEnabled is false",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: false, isOnACPower: true)) == CameraGateDecision(allowed: false, reason: .disabled))
check("CameraGatePolicy blocks on battery power and resumes on AC",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: false)) == CameraGateDecision(allowed: false, reason: .onBattery)
      && CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true)).allowed)
check("CameraGatePolicy blocks on screen lock",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, isScreenLocked: true)) == CameraGateDecision(allowed: false, reason: .screenLocked))
check("CameraGatePolicy blocks on display sleep",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, isScreenAsleep: true)) == CameraGateDecision(allowed: false, reason: .screenAsleep))
check("CameraGatePolicy blocks on system sleep",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, isSystemAsleep: true)) == CameraGateDecision(allowed: false, reason: .systemAsleep))
check("CameraGatePolicy blocks during break",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .breaking)) == CameraGateDecision(allowed: false, reason: .breaking))
check("CameraGatePolicy blocks during pausedAway",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .pausedAway)) == CameraGateDecision(allowed: false, reason: .pausedAway))
check("CameraGatePolicy blocks during manual DND and pausedDND",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, manualDND: true)) == CameraGateDecision(allowed: false, reason: .pausedDND)
      && CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .pausedDND)) == CameraGateDecision(allowed: false, reason: .pausedDND))
check("CameraGatePolicy blocks immediately on mic/meeting/screen-share",
      CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, shouldReleaseCameraImmediately: true)) == CameraGateDecision(allowed: false, reason: .meetingOrMic)
      && CameraGatePolicy.evaluate(CameraGateSignals(cameraPostureEnabled: true, isOnACPower: true, phase: .pausedMeeting)) == CameraGateDecision(allowed: false, reason: .meetingOrMic))

// --- Intermittent 20s sampling: PostureEvaluator debounce/gap-reset + 30s presence window + local HH:mm ---
let pe20 = PostureEvaluator(debounceSeconds: 40, cooldownSeconds: 600, maxSampleGapSeconds: 90)
_ = pe20.calibrate(with: FaceObservationSample(widthRatio: 0.20, centerY: 0.50), nowISO: "2026-12-25T17:41:15+08:00")
let bad20 = FaceObservationSample(widthRatio: 0.30, centerY: 0.50)
check("Intermittent 20s PostureEvaluator triggers on 3rd consecutive bad sample (0s/20s/40s) and respects 10m cooldown",
      pe20.evaluate(sample: bad20, at: 1000) == nil
      && pe20.evaluate(sample: bad20, at: 1020) == nil
      && pe20.evaluate(sample: bad20, at: 1040) == .tooClose
      && pe20.evaluate(sample: bad20, at: 1060) == nil
      && pe20.evaluate(sample: bad20, at: 1100) == nil)
check("Intermittent 20s PostureEvaluator resets debounce after >90s sampling pause (e.g. battery/meeting gap)",
      pe20.evaluate(sample: bad20, at: 2000) == nil
      && pe20.evaluate(sample: bad20, at: 2120) == nil
      && pe20.evaluate(sample: bad20, at: 2140) == nil
      && pe20.evaluate(sample: bad20, at: 2160) == .tooClose)

check("CameraGatePolicy 30s face fresh window matches 20s intermittent sampling interval",
      CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: 1000, now: 1020)
      && CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: 1000, now: 1030)
      && !CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: 1000, now: 1031)
      && !CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: 0, now: 1000))

let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!
let utcBaseline = PostureBaseline(widthRatio: 0.20, centerY: 0.16, calibratedAtISO: "2026-12-25T09:41:15Z")
let localBaseline = PostureBaseline(widthRatio: 0.20, centerY: 0.16, calibratedAtISO: "2026-12-25T17:41:15+08:00")
check("PostureBaseline.localHHmmString converts both UTC Z and local ISO strings to local HH:mm",
      utcBaseline.localHHmmString(timeZone: shanghaiTZ) == "17:41"
      && localBaseline.localHHmmString(timeZone: shanghaiTZ) == "17:41")

// Intermittent presence supplement with AutoPomodoroEngine (20s bursts keep user present during 60s+ idle; >30s without face pauses away)
let interEng = AutoPomodoroEngine(settings: settings)
var it: TimeInterval = 5_000_000
var lastFaceAt: TimeInterval = it
_ = interEng.tick(nowWallTime: it, signals: PresenceSnapshot(idleSeconds: 0, cameraEnabled: true, cameraFacePresent: true))
// Simulate reading passively for 90s while 20s intermittent bursts refresh face at +20, +40, +60, +80
for sec in 1...90 {
    it += 1
    if sec % 20 == 0 { lastFaceAt = it }
    let faceFresh = CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: lastFaceAt, now: it)
    _ = interEng.tick(nowWallTime: it, signals: PresenceSnapshot(idleSeconds: TimeInterval(sec), cameraEnabled: true, cameraFacePresent: faceFresh))
}
check("Intermittent 20s camera bursts sustain working presence across 90s passive reading",
      interEng.phase == .working && Int(interEng.workElapsed) == 90)
// Now user leaves screen (no new face after sec=80); once >30s since lastFaceAt (at sec=111 -> +21s later), transitions to pausedAway
for sec in 91...115 {
    it += 1
    let faceFresh = CameraGatePolicy.isFaceRecentlyPresent(lastFaceSeenAt: lastFaceAt, now: it)
    _ = interEng.tick(nowWallTime: it, signals: PresenceSnapshot(idleSeconds: TimeInterval(sec), cameraEnabled: true, cameraFacePresent: faceFresh))
}
check("Intermittent 20s presence transitions to pausedAway once 30s face window expires",
      interEng.phase == .pausedAway)

// --- Regression: Saving Preferences with stale @State copy MUST NOT clobber calibrated postureBaseline or petOrigin ---
let prefURL = tmpDir.appendingPathComponent("prefs-regression.json")
let initialDisk = AppConfig(
    openAIBaseURL: "https://tokenlink.woa.com/openapi/v1",
    openAIModel: "hy4",
    openAIApiKey: "sk-initial-key",
    workMinutes: 45,
    cameraPostureEnabled: true,
    postureBaseline: nil,
    petOriginX: 100,
    petOriginY: 200
)
try! AppConfigStore.save(initialDisk, to: prefURL)
// Simulate PreferencesView holding stale @State where postureBaseline == nil and petOrigin == (100, 200)
var stalePrefsState = AppConfigStore.load(from: prefURL)
// Meanwhile user calibrates posture & drags PetHUD
let freshBaseline = PostureBaseline(widthRatio: 0.21, centerY: 0.35, calibratedAtISO: "2026-12-25T17:50:00+08:00")
_ = try! AppConfigStore.update(at: prefURL) { cfg in
    cfg.postureBaseline = freshBaseline
    cfg.petOriginX = 910
    cfg.petOriginY = 820
}
// User edits workMinutes and clicks Save with stalePrefsState (postureBaseline still nil)
stalePrefsState.workMinutes = 50
let afterPrefsSave = try! AppConfigStore.savePreferences(from: stalePrefsState, trimmedAPIKey: "sk-initial-key", at: prefURL)
let reloadedAfterPrefsSave = AppConfigStore.load(from: prefURL)
let prefMode = (try? FileManager.default.attributesOfItem(atPath: prefURL.path)[.posixPermissions] as? Int) ?? 0
check("AppConfigStore.savePreferences preserves calibrated postureBaseline & petOrigin when saving stale Preferences copy",
      afterPrefsSave.postureBaseline == freshBaseline
      && reloadedAfterPrefsSave.postureBaseline == freshBaseline
      && reloadedAfterPrefsSave.petOriginX == 910
      && reloadedAfterPrefsSave.petOriginY == 820
      && reloadedAfterPrefsSave.workMinutes == 50
      && reloadedAfterPrefsSave.openAIModel == "hy4"
      && reloadedAfterPrefsSave.openAIApiKey == "sk-initial-key"
      && (prefMode & 0o777) == 0o600)

// --- DailyFocusStats: full 45-minute focus cycles count from JSONL (excludes preview breaks, preserves snoozed & escaped cycles) ---
let focusLogger = EventLogger(logsDirectory: tmpDir.appendingPathComponent("focus-logs", isDirectory: true))
let focusDate = Date()
// 1. Manual preview break (< 2695s) -> excluded
focusLogger.log(event: "break_started", taskTag: "编码", payload: ["work_elapsed_s": "120"], now: focusDate)
// 2. Rounding edge 2695s -> included (even if user later escapes break)
focusLogger.log(event: "break_started", taskTag: "编码", payload: ["work_elapsed_s": "2695"], now: focusDate)
focusLogger.log(event: "break_escape", taskTag: "编码", payload: ["remaining_s": "200"], now: focusDate)
// 3. Snoozed +15m then completed 60m -> included
focusLogger.log(event: "pre_break_snooze", taskTag: "编码", payload: ["added_s": "900", "work_elapsed_s": "2690"], now: focusDate)
focusLogger.log(event: "break_started", taskTag: "编码", payload: ["work_elapsed_s": "3600"], now: focusDate)
focusLogger.log(event: "break_completed", taskTag: "编码", payload: ["cycles": "1"], now: focusDate)
// 4. Below threshold 2694s -> excluded
focusLogger.log(event: "break_started", taskTag: "编码", payload: ["work_elapsed_s": "2694"], now: focusDate)
check("DailyFocusStats threshold helper matches >= 2695s boundary",
      !DailyFocusStats.isFullFocusCycle(workElapsedSeconds: 2694)
      && DailyFocusStats.isFullFocusCycle(workElapsedSeconds: 2695)
      && DailyFocusStats.isFullFocusCycle(workElapsedSeconds: 2700)
      && DailyFocusStats.isFullFocusCycle(workElapsedSeconds: 3600))
check("EventLogger.countFullFocusCycles recovers exact full 45m cycles across restarts and filters manual previews",
      focusLogger.countFullFocusCycles(for: focusDate) == 2)

// --- AI-Native v2 test suites (Workstreams A-F) ---
runFeatureTelemetryTests()
runAutoTaskTaggerTests()
runFlowStateTests()
runBreakHandoffTests()
runWorkspaceOrchestratorTests()
runBusyIntentClassifierTests()
runAudioProcessInspectorTests()
runMemoryIntegrationTests()
runPetHUDHoverTests()
runProactivityFixesTests()
runCommsAndBufferTests()
runCycleIntentionTests()
runCrossFeatureSynergyTests()
runProactiveTriageAndRulesTests()
runSnoopyPetTests()

print("=== Result: \(passed) passed, \(failed) failed ===")
exit(failed == 0 ? 0 : 1)
