import AppKit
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
}

private struct BreakOverlayView: View {
    @ObservedObject var model: BreakOverlayModel
    let isPrimaryScreen: Bool
    let onHoldButtonStart: () -> Void
    let onHoldButtonEnd: () -> Void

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
                            Text("本轮专注复盘（任务：\(PhaseStats.sanitizeTaskTag(model.stats.taskTag))）")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                            Spacer()
                            Text(model.usedAI ? "AI 建议" : "本地统计汇总")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.14))
                                .foregroundColor(.white.opacity(0.85))
                                .cornerRadius(6)
                        }

                        HStack(spacing: 18) {
                            statPill("专注时长", "\(model.stats.focusMinutes)m")
                            statPill("跨屏切窗", "\(model.stats.crossScreenSwitches) 次")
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

                    VStack(spacing: 10) {
                        // Zero-deadlock emergency escape: hold button 2s OR hold Esc 3s (B3)
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.white.opacity(0.12))
                                .frame(width: 240, height: 38)
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.red.opacity(0.75))
                                .frame(width: max(0, 240 * model.btnHoldProgress), height: 38)
                            Text("长按 2 秒紧急退出（记入日志）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 240, height: 38)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in onHoldButtonStart() }
                                .onEnded { _ in onHoldButtonEnd() }
                        )

                        if model.escHoldProgress > 0 {
                            ProgressView(value: model.escHoldProgress)
                                .frame(width: 240)
                                .tint(.red)
                        }
                        Text("或按住键盘 Esc 键 3 秒立即解锁退出")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .padding(.top, 6)
                } else {
                    Text("请在主屏查看本轮汇总或按住 Esc 3 秒紧急退出")
                        .font(.system(size: 15))
                        .foregroundColor(.white.opacity(0.65))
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
}

final class BreakOverlayManager {
    let model = BreakOverlayModel()
    private var windows: [NSWindow] = []
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?
    private var escStartTime: TimeInterval?
    private var btnStartTime: TimeInterval?
    private var holdTickTimer: Timer?

    var onEscapeTriggered: (() -> Void)?
    var isPresented: Bool { !windows.isEmpty }

    func present(stats: PhaseStats, isLongBreak: Bool, remainingText: String, config: AppConfig) {
        // Never stack multiple overlays (B2)
        dismiss()

        model.stats = stats
        model.isLongBreak = isLongBreak
        model.remainingText = remainingText
        model.adviceText = stats.localFallbackAdvice()
        model.usedAI = false
        model.escHoldProgress = 0
        model.btnHoldProgress = 0

        let screens = NSScreen.screens
        let primaryScreen = NSScreen.main ?? screens.first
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

        installEscapeMonitors()

        // Async OpenAI advice (<= 8s timeout, local fallback already displayed so break is NEVER blocked!)
        OpenAIAdvisorClient.fetchAdvice(stats: stats, config: config, timeoutSeconds: 8.0) { [weak self] advice, usedAI in
            guard let self, self.isPresented else { return }
            self.model.adviceText = advice
            self.model.usedAI = usedAI
        }
    }

    func updateRemaining(_ text: String) {
        model.remainingText = text
    }

    func dismiss() {
        holdTickTimer?.invalidate()
        holdTickTimer = nil
        if let m = keyDownMonitor { NSEvent.removeMonitor(m); keyDownMonitor = nil }
        if let m = keyUpMonitor { NSEvent.removeMonitor(m); keyUpMonitor = nil }
        escStartTime = nil
        btnStartTime = nil
        model.escHoldProgress = 0
        model.btnHoldProgress = 0
        for w in windows {
            w.orderOut(nil)
        }
        windows.removeAll()
    }

    private func installEscapeMonitors() {
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                if self?.escStartTime == nil {
                    self?.escStartTime = Date().timeIntervalSince1970
                }
                return nil
            }
            return event
        }
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            if event.keyCode == 53 {
                self?.escStartTime = nil
                self?.model.escHoldProgress = 0
                return nil
            }
            return event
        }
        holdTickTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, self.isPresented else { return }
            let now = Date().timeIntervalSince1970
            if let s = self.escStartTime {
                let prog = min(1.0, (now - s) / 3.0)
                self.model.escHoldProgress = prog
                if prog >= 1.0 {
                    self.dismiss()
                    self.onEscapeTriggered?()
                    return
                }
            }
            if let b = self.btnStartTime {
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
}
