import AppKit
import SwiftUI
import FreeWindowNextCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config: AppConfig = AppConfigStore.load()
    private let logger = EventLogger()
    private let windowCoord = WindowSwitchCoordinator()
    private let menuBar = MenuBarController()
    private let pet = PetHUDController()
    private let overlay = BreakOverlayManager()
    private let camera = CameraPostureService()
    private let thrashDetector = CrossScreenThrashDetector()
    private lazy var engine = AutoPomodoroEngine(settings: config.toPomodoroSettings())
    private lazy var postureEval = PostureEvaluator(baseline: config.postureBaseline)

    private var stats = PhaseStats()
    private var manualDND = false
    private var userHidPet = false
    private var tickTimer: Timer?
    private var prefsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.rotateOldLogs()
        stats.taskTag = config.currentTaskTag
        stats.focusMinutes = config.workMinutes

        setupMenuBar()
        setupPet()
        setupWindowCoordinator()
        setupBreakOverlay()
        setupCamera()
        setupWorkspaceNotifications()

        if config.cameraPostureEnabled {
            camera.startIfAuthorized()
        }

        // Start 1s wall-clock main loop
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
        RunLoop.main.add(tickTimer!, forMode: .common)

        logger.log(
            event: "app_started",
            taskTag: config.currentTaskTag,
            payload: [
                "ax_trusted": "\(AccessibilityService.shared.isTrusted)",
                "camera_enabled": "\(config.cameraPostureEnabled)",
                "work_minutes": "\(config.workMinutes)",
                "hotkey_conflicts": "\(HotkeyService.shared.conflicts.count)"
            ]
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        camera.stopImmediately()
        overlay.dismiss()
        logger.log(event: "app_terminated", taskTag: config.currentTaskTag)
    }

    private func setupMenuBar() {
        menuBar.currentTag = config.currentTaskTag
        menuBar.isAXTrusted = AccessibilityService.shared.isTrusted
        menuBar.onSwitchOtherDisplay = { [weak self] in self?.windowCoord.focusOtherDisplayWindow() }
        menuBar.onOpenQuickSwitcher = { [weak self] in self?.windowCoord.toggleQuickSwitcher() }
        menuBar.onTogglePet = { [weak self] in
            guard let self else { return }
            self.userHidPet.toggle()
            self.menuBar.isPetHidden = self.userHidPet
            self.pet.setHidden(self.userHidPet)
        }
        menuBar.onToggleDND = { [weak self] in self?.toggleDND() }
        menuBar.onSetTaskTag = { [weak self] in self?.promptTaskTag() }
        menuBar.onTriggerTestBreak = { [weak self] in
            guard let self else { return }
            let events = self.engine.forceStartBreakNow()
            self.processEngineEvents(events)
        }
        menuBar.onOpenPreferences = { [weak self] in self?.openPreferences() }
        menuBar.onOpenLogsFolder = {
            let url = AppConfigStore.defaultDirectory
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        }
        menuBar.onOpenAXSettings = { AccessibilityService.shared.openAccessibilitySettings() }
        menuBar.onQuit = { NSApp.terminate(nil) }
        menuBar.start()
    }

    private func setupPet() {
        pet.model.taskTag = config.currentTaskTag
        pet.onSnooze15m = { [weak self] in
            guard let self else { return }
            let events = self.engine.snooze15Minutes()
            self.stats.snoozeCount += 1
            self.processEngineEvents(events)
            self.pet.showBubble("已推迟 15 分钟，专心处理眼前事")
        }
        pet.onToggleDND = { [weak self] in self?.toggleDND() }
        pet.onOpenTagEditor = { [weak self] in self?.promptTaskTag() }
        pet.onOpenPreferences = { [weak self] in self?.openPreferences() }
        pet.onPositionChanged = { [weak self] pt in
            guard let self else { return }
            self.config.petOriginX = Double(pt.x)
            self.config.petOriginY = Double(pt.y)
            try? AppConfigStore.save(self.config)
        }
        let savedPt: CGPoint? = {
            if let x = config.petOriginX, let y = config.petOriginY {
                return CGPoint(x: x, y: y)
            }
            return nil
        }()
        pet.show(savedOrigin: savedPt)
    }

    private func setupWindowCoordinator() {
        windowCoord.onToast = { [weak self] msg in
            self?.pet.showBubble(msg, duration: 4.5)
        }
        windowCoord.onCrossScreenSwitch = { [weak self] in
            guard let self else { return }
            self.stats.crossScreenSwitches += 1
            if self.config.thrashAlertEnabled && self.thrashDetector.recordCrossScreenSwitch(at: Date().timeIntervalSince1970) {
                self.pet.showBubble("刚刚跨屏切得有点密，深呼吸聚焦当前任务吧")
                self.logger.log(event: "cross_screen_thrash_alert", taskTag: self.config.currentTaskTag)
            }
        }
        windowCoord.onWindowAction = { [weak self] eventName, payload in
            guard let self else { return }
            self.stats.windowActions += 1
            self.logger.log(event: eventName, taskTag: self.config.currentTaskTag, payload: payload)
        }
        windowCoord.start()
    }

    private func setupBreakOverlay() {
        overlay.onEscapeTriggered = { [weak self] in
            guard let self else { return }
            let events = self.engine.escapeBreak()
            self.processEngineEvents(events)
            self.pet.showBubble("已紧急退出休息并记入日志")
        }
    }

    private func setupCamera() {
        camera.onFaceSample = { [weak self] sample in
            guard let self, self.config.cameraPostureEnabled else { return }
            if let issue = self.postureEval.evaluate(sample: sample, at: Date().timeIntervalSince1970) {
                self.stats.postureAlerts += 1
                self.pet.model.mood = .postureAlert
                let msg: String
                switch issue {
                case .tooClose: msg = "离屏幕有点近啦，稍微往后靠一点"
                case .slouching: msg = "有点低头含胸了，抬头挺胸放松肩颈"
                case .headTilted: msg = "头歪久了颈椎累，摆正一下坐姿"
                }
                self.pet.showBubble(msg, duration: 6.0)
                self.logger.log(event: "posture_alert", taskTag: self.config.currentTaskTag, payload: ["issue": issue.rawValue])
            }
        }
    }

    private func setupWorkspaceNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleTick()
        }
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.camera.stopImmediately()
        }
    }

    private func handleTick() {
        let live = BusySignalService.shared.collect()
        let meetingActive = live.audioInputInUse || live.screenShareActive || live.frontmostMeetingApp

        // B4: Immediately stop camera hardware <= 1s whenever meeting or mic is active!
        if meetingActive {
            camera.stopImmediately()
        } else if config.cameraPostureEnabled && engine.phase != .breaking {
            camera.startIfAuthorized()
        }

        // Accumulate frontmost app duration (app name only, never window titles) during work
        if engine.phase == .working || engine.phase == .preBreakWarning {
            let safeApp = PhaseStats.sanitizeAppName(live.frontmostAppName)
            stats.appSeconds[safeApp, default: 0] += 1
        }

        let snap = PresenceSnapshot(
            idleSeconds: live.idleSeconds,
            cameraEnabled: config.cameraPostureEnabled,
            cameraFacePresent: camera.isFaceRecentlyPresent,
            audioInputInUse: live.audioInputInUse,
            screenShareActive: live.screenShareActive,
            frontmostMeetingApp: live.frontmostMeetingApp,
            manualDND: manualDND
        )

        let events = engine.tick(nowWallTime: Date().timeIntervalSince1970, signals: snap)
        processEngineEvents(events)
        refreshUI(meetingActive: meetingActive)
    }

    private func processEngineEvents(_ events: [AutoPomodoroEvent]) {
        for ev in events {
            switch ev {
            case .enteredPreBreakWarning(let rem):
                logger.log(event: "pre_break_warning", taskTag: config.currentTaskTag, payload: ["remaining_s": "\(rem)"])
            case .startedBreak(let isLong, let dur):
                stats.focusMinutes = config.workMinutes
                stats.taskTag = config.currentTaskTag
                camera.stopImmediately()
                overlay.present(stats: stats, isLongBreak: isLong, remainingText: formatClock(dur), config: config)
                logger.log(
                    event: "break_started",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "is_long": "\(isLong)",
                        "duration_s": "\(dur)",
                        "cross_screen_switches": "\(stats.crossScreenSwitches)",
                        "window_actions": "\(stats.windowActions)"
                    ]
                )
            case .breakCompleted(let cycles):
                overlay.dismiss()
                resetPhaseStats()
                logger.log(event: "break_completed", taskTag: config.currentTaskTag, payload: ["cycles": "\(cycles)"])
                pet.showBubble("休息结束！开始新一轮 \(config.workMinutes) 分钟专注")
            case .pausedForMeeting:
                stats.meetingPauses += 1
                logger.log(event: "paused_meeting", taskTag: config.currentTaskTag)
            case .pausedAway:
                stats.awayPauses += 1
                logger.log(event: "paused_away", taskTag: config.currentTaskTag)
            case .pausedDND:
                logger.log(event: "paused_dnd", taskTag: config.currentTaskTag)
            case .resumedWorking:
                logger.log(event: "resumed_working", taskTag: config.currentTaskTag)
            case .autoResetAfterNaturalBreak(let secs):
                resetPhaseStats()
                logger.log(event: "auto_reset_natural_break", taskTag: config.currentTaskTag, payload: ["paused_s": "\(secs)"])
            case .snoozedFromWarning(let added):
                logger.log(event: "pre_break_snooze", taskTag: config.currentTaskTag, payload: ["added_s": "\(added)"])
            case .escapedBreak(let rem):
                resetPhaseStats()
                logger.log(event: "break_escape", taskTag: config.currentTaskTag, payload: ["remaining_s": "\(rem)"])
            }
        }
    }

    private func resetPhaseStats() {
        stats = PhaseStats(taskTag: config.currentTaskTag, focusMinutes: config.workMinutes)
    }

    private func refreshUI(meetingActive: Bool) {
        let clock = formatClock(engine.displayRemainingSeconds)
        pet.model.countdownText = clock
        pet.model.taskTag = config.currentTaskTag
        pet.model.manualDND = manualDND
        pet.model.showWarningSnooze = (engine.phase == .preBreakWarning)

        menuBar.isAXTrusted = AccessibilityService.shared.isTrusted
        menuBar.isDND = manualDND
        menuBar.currentTag = config.currentTaskTag

        switch engine.phase {
        case .working:
            pet.model.mood = .focused
            pet.model.statusLabel = "专注中"
            menuBar.updateTitle("🍅 \(clock)")
        case .preBreakWarning:
            pet.model.mood = .warning15s
            pet.model.statusLabel = "即将休息"
            menuBar.updateTitle("⏰ \(clock)")
        case .breaking:
            pet.model.mood = .breaking
            pet.model.statusLabel = "休息中"
            menuBar.updateTitle("☕ \(clock)")
            overlay.updateRemaining(clock)
        case .pausedMeeting:
            pet.model.mood = .meetingPaused
            pet.model.statusLabel = "开会暂停"
            menuBar.updateTitle("🎙 \(clock)")
        case .pausedAway:
            pet.model.mood = .awayPaused
            pet.model.statusLabel = "离席暂停"
            menuBar.updateTitle("💤 \(clock)")
        case .pausedDND:
            pet.model.mood = .awayPaused
            pet.model.statusLabel = "勿扰暂停"
            menuBar.updateTitle("🔕 \(clock)")
        }

        // Auto-hide pet during meetings or user toggle to avoid covering shared screens
        pet.setHidden(userHidPet || meetingActive || overlay.isPresented)
    }

    private func toggleDND() {
        manualDND.toggle()
        menuBar.isDND = manualDND
        pet.showBubble(manualDND ? "已开启勿扰，暂停自动计时" : "已关闭勿扰，恢复自动专注")
    }

    private func promptTaskTag() {
        let alert = NSAlert()
        alert.messageText = "设置当前任务标签"
        alert.informativeText = "用于阶段复盘统计与后续 MemoryHub 对接（不阻塞计时）："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = config.currentTaskTag
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let newTag = PhaseStats.sanitizeTaskTag(field.stringValue)
            config.currentTaskTag = newTag
            stats.taskTag = newTag
            try? AppConfigStore.save(config)
            logger.log(event: "task_tag_changed", taskTag: newTag)
        }
    }

    private func openPreferences() {
        if let w = prefsWindow {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let view = PreferencesView(
            config: config,
            apiKeyInput: OpenAIAdvisorClient.resolveAPIKey(config: config) ?? "",
            hotkeyResults: HotkeyService.shared.results,
            isAXTrusted: AccessibilityService.shared.isTrusted,
            onSave: { [weak self] newCfg, newKey in
                guard let self else { return }
                self.config = newCfg
                self.engine.settings = newCfg.toPomodoroSettings()
                if !newKey.isEmpty {
                    KeychainSecretStore.saveAPIKey(newKey)
                }
                try? AppConfigStore.save(newCfg)
                if newCfg.cameraPostureEnabled {
                    self.camera.startIfAuthorized()
                } else {
                    self.camera.stopImmediately()
                }
                self.logger.log(event: "config_saved", taskTag: newCfg.currentTaskTag)
            },
            onCalibratePosture: { [weak self] in
                guard let self else { return "内部错误" }
                guard let sample = self.camera.latestFaceSample else {
                    return "暂未检测到人脸，请先开启摄像头开关并正视屏幕 3 秒后重试"
                }
                let base = self.postureEval.calibrate(with: sample, nowISO: ISO8601DateFormatter().string(from: Date()))
                self.config.postureBaseline = base
                try? AppConfigStore.save(self.config)
                self.logger.log(event: "posture_calibrated", taskTag: self.config.currentTaskTag)
                return "✅ 标准坐姿已校准！"
            },
            onOpenAXSettings: { AccessibilityService.shared.openAccessibilitySettings() }
        )
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "FreeWindow 偏好设置"
        w.contentViewController = NSHostingController(rootView: view)
        w.center()
        w.isReleasedWhenClosed = false
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        prefsWindow = w
    }

    private func formatClock(_ secs: Int) -> String {
        let m = max(0, secs) / 60
        let s = max(0, secs) % 60
        return String(format: "%02d:%02d", m, s)
    }
}
