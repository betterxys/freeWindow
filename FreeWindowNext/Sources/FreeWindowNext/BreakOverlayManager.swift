import AppKit
import CoreGraphics
import SwiftUI
import FreeWindowNextCore

final class BreakOverlayModel: ObservableObject {
    @Published var remainingText: String = "05:00"
    @Published var isLongBreak: Bool = false
    @Published var stats: PhaseStats = PhaseStats()
    @Published var adviceText: String = "正在生成本轮复盘建议…"
    @Published var usedAI: Bool = false
    @Published var escHoldProgress: Double = 0.0   // 0..1 over 3.0s
    @Published var btnHoldProgress: Double = 0.0   // 0..1 over 2.0s
    @Published var optionalNote: String = ""
}

private struct BreakOverlayView: View {
    @ObservedObject var model: BreakOverlayModel
    let isPrimaryScreen: Bool
    let onHoldButtonStart: () -> Void
    let onHoldButtonEnd: () -> Void
    let onOptionalNoteChanged: (String?) -> Void
    @FocusState private var isNoteFieldFocused: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.10, blue: 0.16), Color(red: 0.11, green: 0.16, blue: 0.24)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                Text(model.isLongBreak ? "🛋 长休息时间 · 彻底离开屏幕放松" : "☕ 强制休息 · 让眼睛和肩颈喘口气")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.white)

                Text(model.remainingText)
                    .font(.system(size: 68, weight: .heavy, design: .monospaced))
                    .foregroundColor(Color(red: 0.40, green: 0.88, blue: 0.72))

                if isPrimaryScreen {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            let displayTag = PhaseStats.sanitizeTaskTag(model.stats.taskTag)
                            let fullTitle = model.stats.canonicalTaskTitle.map { PhaseStats.sanitizeTaskTag($0) }
                            Text("本轮专注复盘（任务：\(displayTag)）")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .help(fullTitle ?? displayTag)
                            Spacer()
                            Text(model.usedAI ? "AI 建议" : "本地统计汇总")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.14))
                                .foregroundColor(.white.opacity(0.85))
                                .cornerRadius(6)
                        }

                        HStack(spacing: 14) {
                            statPill("专注时长", "\(model.stats.focusMinutes)m")
                            statPill("单屏切换", "\(model.stats.appSwitches) 次")
                            statPill("跨屏热键", "\(model.stats.crossScreenSwitches) 次")
                            statPill("窗口排布", "\(model.stats.windowActions) 次")
                            statPill("坐姿提醒", "\(model.stats.postureAlerts) 次")
                        }

                        let top = model.stats.topApps(limit: 4)
                        if !top.isEmpty {
                            Text("主要应用：" + top.map { "\($0.name) (\($0.minutes)m)" }.joined(separator: "  ·  "))
                                .font(.system(size: 13))
                                .foregroundColor(.white.opacity(0.8))
                        }

                        Divider().background(Color.white.opacity(0.2))

                        Text(model.adviceText)
                            .font(.system(size: 15))
                            .foregroundColor(.white.opacity(0.95))
                            .lineSpacing(4)
                    }
                    .padding(20)
                    .frame(maxWidth: 640)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.14), lineWidth: 1))
                } else {
                    Text("正在多屏同步休息（主屏可查看完整本轮复盘）")
                        .font(.system(size: 15))
                        .foregroundColor(.white.opacity(0.72))
                }

                // Zero-deadlock emergency escape rendered on EVERY screen (primary + secondary)
                VStack(spacing: 10) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 250, height: 40)
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.red.opacity(0.78))
                            .frame(width: max(0, 250 * model.btnHoldProgress), height: 40)
                        Text("长按 2 秒紧急退出（记入日志）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 250, height: 40)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in onHoldButtonStart() }
                            .onEnded { _ in onHoldButtonEnd() }
                    )

                    if model.escHoldProgress > 0 {
                        ProgressView(value: model.escHoldProgress)
                            .frame(width: 250)
                            .tint(.red)
                    }
                    Text("或按住键盘 Esc 键 3 秒立即解锁退出（失焦同样有效）")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.top, 6)

                if isPrimaryScreen {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil.line")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.45))

                        TextField(
                            "",
                            text: $model.optionalNote,
                            prompt: Text("顺手记一句回来要接的事，可不填")
                                .foregroundColor(.white.opacity(0.42))
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.92))
                        .focused($isNoteFieldFocused)
                        .onSubmit {
                            isNoteFieldFocused = false
                        }
                        .onChange(of: model.optionalNote) { newValue in
                            let limited = newValue.count > 60 ? String(newValue.prefix(60)) : newValue
                            if limited != newValue {
                                model.optionalNote = limited
                            }
                            onOptionalNoteChanged(BreakContextSanitizer.sanitizeOptionalNote(limited))
                        }

                        if !model.optionalNote.isEmpty {
                            Button {
                                model.optionalNote = ""
                                onOptionalNoteChanged(nil)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.48))
                            }
                            .buttonStyle(.plain)
                            .help("清空备忘")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: 520)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                isNoteFieldFocused ? Color(red: 0.40, green: 0.88, blue: 0.72).opacity(0.55) : Color.white.opacity(0.14),
                                lineWidth: 1
                            )
                    )
                    .padding(.top, 8)
                }
            }
            .padding(32)
        }
    }

    private func statPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundColor(.white.opacity(0.6))
            Text(value).font(.system(size: 15, weight: .bold)).foregroundColor(.white)
        }
    }
}

/// Multi-display synchronized fullscreen cover windows with hold-Esc 3s & hold-button 2s zero-deadlock escape (B3).
final class KeyableOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        // Support standard text editing shortcuts inside the optional note field without allowing ⌘W to bypass break.
        if flags == [.command] {
            switch key {
            case "v":
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
            case "x":
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
            case "a":
                if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
            case "z":
                if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
            default:
                break
            }
        } else if flags == [.command, .shift], key == "z" {
            if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class BreakOverlayManager {
    let model = BreakOverlayModel()
    private var windows: [NSWindow] = []
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var globalKeyUpMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var screenRebuildWorkItem: DispatchWorkItem?

    private var localEscDown: Bool = false
    private var escStartTime: TimeInterval?
    private var btnStartTime: TimeInterval?
    private var holdTickTimer: Timer?

    var onEscapeTriggered: (() -> Void)?
    var onAdviceResult: ((OpenAIAdviceResult) -> Void)?
    var onOptionalNoteChanged: ((String?) -> Void)?
    var currentOptionalNote: String? {
        BreakContextSanitizer.sanitizeOptionalNote(model.optionalNote)
    }
    var isPresented: Bool { !windows.isEmpty }

    func present(stats: PhaseStats, isLongBreak: Bool, remainingText: String, config: AppConfig) {
        dismiss()

        model.stats = stats
        model.isLongBreak = isLongBreak
        model.remainingText = remainingText
        model.adviceText = stats.localFallbackAdvice()
        model.usedAI = false
        model.escHoldProgress = 0
        model.btnHoldProgress = 0
        model.optionalNote = ""

        buildOverlayWindows()
        installEscapeMonitors()
        installScreenChangeObserver()

        // Async OpenAI advice (<= 8s timeout, local fallback already displayed so break is NEVER blocked!)
        OpenAIAdvisorClient.fetchAdvice(stats: stats, config: config, timeoutSeconds: 8.0) { [weak self] result in
            guard let self else { return }
            self.onAdviceResult?(result)
            guard self.isPresented else { return }
            self.model.adviceText = result.advice
            self.model.usedAI = result.usedAI
        }
    }

    func updateRemaining(_ text: String) {
        if model.remainingText != text {
            model.remainingText = text
        }
    }

    func dismiss() {
        screenRebuildWorkItem?.cancel()
        screenRebuildWorkItem = nil
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            screenChangeObserver = nil
        }
        if let obs = resignActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            resignActiveObserver = nil
        }
        holdTickTimer?.invalidate()
        holdTickTimer = nil
        if let m = keyDownMonitor { NSEvent.removeMonitor(m); keyDownMonitor = nil }
        if let m = keyUpMonitor { NSEvent.removeMonitor(m); keyUpMonitor = nil }
        if let m = globalKeyDownMonitor { NSEvent.removeMonitor(m); globalKeyDownMonitor = nil }
        if let m = globalKeyUpMonitor { NSEvent.removeMonitor(m); globalKeyUpMonitor = nil }
        localEscDown = false
        escStartTime = nil
        btnStartTime = nil
        model.escHoldProgress = 0
        model.btnHoldProgress = 0
        for w in windows {
            w.orderOut(nil)
        }
        windows.removeAll()
    }

    private func buildOverlayWindows() {
        for w in windows {
            w.orderOut(nil)
        }
        windows.removeAll()

        let screens = NSScreen.screens
        // Always designate menu-bar primary display (screens.first), NOT NSScreen.main (focused window screen)
        let primaryScreen = screens.first
        for screen in screens {
            let isPrimary = (screen == primaryScreen)
            let w = KeyableOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            w.level = .screenSaver
            w.isOpaque = true
            w.backgroundColor = .black
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = BreakOverlayView(
                model: model,
                isPrimaryScreen: isPrimary,
                onHoldButtonStart: { [weak self] in
                    if self?.btnStartTime == nil {
                        self?.btnStartTime = Date().timeIntervalSince1970
                    }
                },
                onHoldButtonEnd: { [weak self] in
                    self?.btnStartTime = nil
                    self?.model.btnHoldProgress = 0
                },
                onOptionalNoteChanged: { [weak self] note in
                    self?.onOptionalNoteChanged?(note)
                }
            )
            w.contentViewController = NSHostingController(rootView: view)
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            if isPrimary {
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil)
            }
            windows.append(w)
        }
    }

    private func installScreenChangeObserver() {
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isPresented else { return }
            self.screenRebuildWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isPresented else { return }
                self.buildOverlayWindows()
            }
            self.screenRebuildWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    private func isPhysicalEscPressed() -> Bool {
        CGEventSource.keyState(.hidSystemState, key: 53)
            || CGEventSource.keyState(.combinedSessionState, key: 53)
    }

    private func installEscapeMonitors() {
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.localEscDown = true
                if self?.escStartTime == nil {
                    self?.escStartTime = Date().timeIntervalSince1970
                }
                return nil
            }
            return event
        }
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            if event.keyCode == 53 {
                self?.localEscDown = false
                self?.escStartTime = nil
                self?.model.escHoldProgress = 0
                return nil
            }
            return event
        }
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                DispatchQueue.main.async {
                    if self?.escStartTime == nil {
                        self?.escStartTime = Date().timeIntervalSince1970
                    }
                }
            }
        }
        globalKeyUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyUp) { [weak self] event in
            if event.keyCode == 53 {
                DispatchQueue.main.async {
                    self?.localEscDown = false
                    self?.escStartTime = nil
                    self?.model.escHoldProgress = 0
                }
            }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Clear local key flag on focus loss so missed keyUp cannot trigger false escape; physical keyState takes over
            self?.localEscDown = false
        }

        holdTickTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, self.isPresented else { return }
            let now = Date().timeIntervalSince1970

            // Combine physical HID key state + local monitor so Esc works even when unfocused and resets cleanly on release
            let physEsc = self.isPhysicalEscPressed()
            let escHeld = physEsc || (NSApp.isActive && self.localEscDown)
            if escHeld {
                if self.escStartTime == nil {
                    self.escStartTime = now
                }
                if let s = self.escStartTime {
                    let prog = min(1.0, (now - s) / 3.0)
                    self.model.escHoldProgress = prog
                    if prog >= 1.0 {
                        self.dismiss()
                        self.onEscapeTriggered?()
                        return
                    }
                }
            } else if self.escStartTime != nil || self.model.escHoldProgress > 0 {
                self.localEscDown = false
                self.escStartTime = nil
                self.model.escHoldProgress = 0
            }

            // Verify primary mouse button is still physically depressed to prevent sticky DragGesture false escape
            if let b = self.btnStartTime {
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.btnStartTime = nil
                    self.model.btnHoldProgress = 0
                } else {
                    let prog = min(1.0, (now - b) / 2.0)
                    self.model.btnHoldProgress = prog
                    if prog >= 1.0 {
                        self.dismiss()
                        self.onEscapeTriggered?()
                        return
                    }
                }
            }
        }
        RunLoop.main.add(holdTickTimer!, forMode: .common)
    }
}
