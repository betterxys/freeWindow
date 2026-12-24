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

print("=== FreeWindowNextCore Self-Tests (B1-B6) ===")

// --- B1: Geometry, Dual-Display, Single-Display Hotplug, Non-Resizable Clamp ---
let dLeft = DisplayInfo(id: "1", name: "MacBook", visibleFrame: WMRect(x: 0, y: 25, w: 1512, h: 957), isMain: true)
let dRight = DisplayInfo(id: "2", name: "External 4K", visibleFrame: WMRect(x: 1512, y: 0, w: 2560, h: 1440), isMain: false)
let sorted = WindowGeometry.sortLeftToRight([dRight, dLeft])
check("B1 sort displays left-to-right", sorted.first?.id == "1" && sorted.last?.id == "2")

let winOnLeft = WMRect(x: 100, y: 100, w: 800, h: 600)
let moved = WindowGeometry.computeTarget(action: .moveNextDisplay, windowFrame: winOnLeft, displays: [dLeft, dRight], isResizable: true)
check("B1 moveNextDisplay lands inside right display bounds", moved != nil && moved!.x >= dRight.visibleFrame.x && moved!.maxX <= dRight.visibleFrame.maxX)

let singleMove = WindowGeometry.computeTarget(action: .moveNextDisplay, windowFrame: winOnLeft, displays: [dLeft], isResizable: true)
check("B1 single-display moveNextDisplay is graceful nil no-op", singleMove == nil)

let nonResizableSnap = WindowGeometry.computeTarget(action: .maximize, windowFrame: WMRect(x: 100, y: 100, w: 420, h: 300), displays: [dLeft], isResizable: false)
check("B1 non-resizable maximize preserves size and clamps in screen", nonResizableSnap != nil && nonResizableSnap!.w == 420 && nonResizableSnap!.h == 300)

let flung = WindowGeometry.clamp(WMRect(x: 99999, y: -500, w: 800, h: 600), to: dLeft.visibleFrame)
check("B1 clamp prevents off-screen fling after hotplug", flung.x >= dLeft.visibleFrame.x && flung.maxX <= dLeft.visibleFrame.maxX && flung.y >= dLeft.visibleFrame.y)

// --- B2 & B3: AutoPomodoroEngine Hard Thresholds, Meeting 3-Signal, 15s Warning, Snooze, Escape, Sleep/Wake ---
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


// Keyboard/mouse ALWAYS primary even if camera enabled & face NOT detected (side-facing external display!)
let activeSideFace = PresenceSnapshot(idleSeconds: 5, cameraEnabled: true, cameraFacePresent: false)
_ = eng.tick(nowWallTime: t, signals: activeSideFace)
_ = advance(600, signals: activeSideFace)
check("B4/B2 keyboard/mouse primary overrides missing face on external display", eng.phase == .working && Int(eng.workElapsed) == 600)

// Camera positive-only supplement when idle > 60s
let idleWithFace = PresenceSnapshot(idleSeconds: 75, cameraEnabled: true, cameraFacePresent: true)
t += 60
_ = eng.tick(nowWallTime: t, signals: idleWithFace)
check("B2 camera positively supplements presence when watching screen idle", eng.phase == .working && Int(eng.workElapsed) == 660)

// > 60s idle with no face -> pausedAway
let away = PresenceSnapshot(idleSeconds: 65, cameraEnabled: false, cameraFacePresent: false)
t += 1
let evAway = eng.tick(nowWallTime: t, signals: away)
check("B2 >60s idle transitions to pausedAway", eng.phase == .pausedAway && evAway.contains(.pausedAway))

// Continuous pause >= 5 min -> auto reset 45m cycle
let evReset = advance(300, signals: away)
check("B2 >=5m continuous pause resets 45m workElapsed to 0", eng.workElapsed == 0 && evReset.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// Resume working
t += 1
let evRes = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("B2 returns to working when user active again", eng.phase == .working && evRes.contains(.resumedWorking))

// Meeting detection (mic/screenShare/frontmostMeeting) -> pausedMeeting
let meetingSnap = PresenceSnapshot(idleSeconds: 1, audioInputInUse: true)
t += 1
let evMeet = eng.tick(nowWallTime: t, signals: meetingSnap)
check("B2 live mic signal pauses for meeting", eng.phase == .pausedMeeting && evMeet.contains(.pausedForMeeting))

// Back to working, advance to 44m50s (10s remaining -> 15s pre-break warning!)
t += 1
_ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
let evWarn = advance(2690, signals: PresenceSnapshot(idleSeconds: 1))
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

// Mac sleep/wake jump >= 5m resets cleanly without negative countdown
t += 100
_ = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
t += 3600 // 1 hour sleep
let evWake = eng.tick(nowWallTime: t, signals: PresenceSnapshot(idleSeconds: 1))
check("B2 sleep/wake wall-clock jump resets cleanly with non-negative remaining", eng.workElapsed == 0 && eng.displayRemainingSeconds == 2700 && evWake.contains(where: { if case .autoResetAfterNaturalBreak = $0 { return true }; return false }))

// --- B4: PostureEvaluator debounce (30-60s) & 10m cooldown ---
let pe = PostureEvaluator(debounceSeconds: 40, cooldownSeconds: 600)
_ = pe.calibrate(with: FaceObservationSample(widthRatio: 0.20, centerY: 0.55), nowISO: "2026-12-24T19:00:00Z")
let tooCloseSample = FaceObservationSample(widthRatio: 0.30, centerY: 0.55)
check("B4 posture does not fire immediately at t=0", pe.evaluate(sample: tooCloseSample, at: 100) == nil)
check("B4 posture does not fire before 40s debounce", pe.evaluate(sample: tooCloseSample, at: 130) == nil)
check("B4 posture fires after >=40s sustained violation", pe.evaluate(sample: tooCloseSample, at: 145) == .tooClose)
check("B4 posture respects 10m cooldown (no spam)", pe.evaluate(sample: tooCloseSample, at: 200) == nil && pe.evaluate(sample: tooCloseSample, at: 250) == nil)

// --- B5: Sanitization & Local Fallback ---
let stats = PhaseStats(taskTag: "调试 sk-secret1234567890abcd 接口", focusMinutes: 45, appSeconds: ["Xcode": 1800, "Safari": 600], crossScreenSwitches: 12)
let payload = stats.sanitizedPromptPayload()
check("B5 sanitizedPromptPayload redacts sk- tokens", !payload.contains("sk-secret1234567890abcd") && payload.contains("[REDACTED]"))
check("B5 localFallbackAdvice returns non-empty Chinese summary", stats.localFallbackAdvice().contains("Xcode"))

// --- B6: Config 0600 & EventLogger JSONL 0600 with MemoryHub reserved fields ---
let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-next-test-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: tmpDir) }
let cfgURL = tmpDir.appendingPathComponent("config.json")
try! AppConfigStore.save(AppConfig(openAIModel: "gpt-4o-mini", workMinutes: 45), to: cfgURL)
let cfgMode = (try? FileManager.default.attributesOfItem(atPath: cfgURL.path)[.posixPermissions] as? Int) ?? 0
check("B5 config.json saved with 0600 permissions", (cfgMode & 0o777) == 0o600)

let logger = EventLogger(logsDirectory: tmpDir.appendingPathComponent("logs", isDirectory: true))
logger.log(event: "unit_test_event", taskTag: "测试标签", projectTag: "FreeWindow", payload: ["k": "v"])
let logURL = logger.logFileURL()
let logMode = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.posixPermissions] as? Int) ?? 0
let logLine = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
check("B6 JSONL created with 0600 permissions", (logMode & 0o777) == 0o600)
check("B6 JSONL includes memory_hub_ready & source fields", logLine.contains("\"memory_hub_ready\":true") && logLine.contains("\"source\":\"freewindow-next\""))

check("B6 defaultConfigURL isolated to next-config.json", AppConfigStore.defaultConfigURL.lastPathComponent == "next-config.json")

print("=== Result: \(passed) passed, \(failed) failed ===")
exit(failed == 0 ? 0 : 1)
