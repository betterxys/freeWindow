import AppKit
import SwiftUI
import FreeWindowNextCore

enum PetMood: Equatable {
    case focused
    case warning15s
    case breaking
    case meetingPaused
    case awayPaused
    case postureAlert
}

final class PetHUDModel: ObservableObject {
    @Published var mood: PetMood = .focused
    @Published var countdownText: String = "45:00"
    @Published var remainingFraction: Double = 1.0
    @Published var statusLabel: String = "专注中"
    @Published var taskTag: String = "常规专注"
    @Published var bubbleText: String? = nil
    @Published var showWarningSnooze: Bool = false
    @Published var manualDND: Bool = false
    @Published var todayFullFocusCycles: Int = 0
}

/// Time Timer style solid pie sector starting at 12 o'clock (-90°) and sweeping clockwise by `sweepDegrees`.
/// As remaining time shrinks, the trailing edge recedes counter-clockwise back toward 12 o'clock.
private struct PieSector: Shape {
    var sweepDegrees: Double

    var animatableData: Double {
        get { sweepDegrees }
        set { sweepDegrees = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let sweep = max(0.0, min(360.0, sweepDegrees))
        guard sweep > 0.05 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2.0
        if sweep >= 359.95 {
            return Path(ellipseIn: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
            ))
        }
        var p = Path()
        p.move(to: center)
        p.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(-90.0),
            endAngle: .degrees(-90.0 + sweep),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

private struct AnalogClockDialView: View {
    let remainingFraction: Double
    let accent: Color
    let accentSecondary: Color
    let badgeSymbol: String

    private var sweepDegrees: Double {
        WindowGeometry.pieCountdownSweepDegrees(remainingFraction: remainingFraction)
    }

    var body: some View {
        ZStack {
            // Recessed dark clock base (exposed gradually as time elapses)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.13, green: 0.17, blue: 0.24),
                            Color(red: 0.07, green: 0.09, blue: 0.14)
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 24
                    )
                )
                .frame(width: 46, height: 46)

            // Solid Time Timer pie sector representing remaining time
            PieSector(sweepDegrees: sweepDegrees)
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.95), accentSecondary.opacity(0.88)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 22
                    )
                )
                .frame(width: 42, height: 42)

            // Subtle inner glow rim around the dial
            Circle()
                .stroke(Color.white.opacity(0.22), lineWidth: 1.1)
                .frame(width: 45, height: 45)

            // 12 crisp clock ticks overlaid so both filled & elapsed regions read as a real clock dial
            ForEach(0..<12, id: \.self) { i in
                let major = (i % 3 == 0)
                Rectangle()
                    .fill(Color.white.opacity(major ? 0.86 : 0.42))
                    .frame(width: major ? 1.5 : 1.0, height: major ? 4.5 : 2.5)
                    .offset(y: -18.5)
                    .rotationEffect(.degrees(Double(i) * 30.0))
            }

            // Static 12 o'clock origin hairline when partially elapsed so start boundary is crisp
            if sweepDegrees > 0.5 && sweepDegrees < 359.5 {
                Rectangle()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: 1.0, height: 20.5)
                    .offset(y: -10.25)
            }

            // Crisp bright receding edge pointer at current remaining angle
            if sweepDegrees > 0.5 {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white)
                    .frame(width: 1.8, height: 19.5)
                    .offset(y: -9.75)
                    .rotationEffect(.degrees(sweepDegrees))
                    .shadow(color: Color.black.opacity(0.45), radius: 1.5)
            }

            // Center pivot pin
            Circle()
                .fill(Color.white)
                .frame(width: 5.5, height: 5.5)
                .overlay(Circle().stroke(Color(red: 0.08, green: 0.10, blue: 0.15), lineWidth: 1.2))
                .shadow(color: Color.black.opacity(0.35), radius: 1.5)

            // Compact vector pet / state badge tucked neatly at outer bottom-right
            ZStack {
                Circle()
                    .fill(Color(red: 0.09, green: 0.12, blue: 0.18))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(accent.opacity(0.90), lineWidth: 1.1))
                Image(systemName: badgeSymbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(accent)
            }
            .offset(x: 17.5, y: 17.5)
        }
        .frame(width: 48, height: 48)
    }
}

private struct PetHUDView: View {
    @ObservedObject var model: PetHUDModel
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    let onSnooze15m: () -> Void

    private var petColor: Color {
        switch model.mood {
        case .focused: return Color(red: 0.24, green: 0.86, blue: 0.65)
        case .warning15s: return Color(red: 0.99, green: 0.54, blue: 0.20)
        case .breaking: return Color(red: 0.36, green: 0.70, blue: 1.0)
        case .meetingPaused: return Color(red: 0.68, green: 0.56, blue: 0.98)
        case .awayPaused: return Color(red: 0.56, green: 0.64, blue: 0.75)
        case .postureAlert: return Color(red: 0.98, green: 0.40, blue: 0.42)
        }
    }

    private var petSecondaryColor: Color {
        switch model.mood {
        case .focused: return Color(red: 0.09, green: 0.62, blue: 0.48)
        case .warning15s: return Color(red: 0.88, green: 0.26, blue: 0.18)
        case .breaking: return Color(red: 0.18, green: 0.46, blue: 0.88)
        case .meetingPaused: return Color(red: 0.48, green: 0.36, blue: 0.82)
        case .awayPaused: return Color(red: 0.38, green: 0.46, blue: 0.58)
        case .postureAlert: return Color(red: 0.80, green: 0.22, blue: 0.28)
        }
    }

    private var petSymbol: String {
        switch model.mood {
        case .focused: return "hare.fill"
        case .warning15s: return "bell.badge.fill"
        case .breaking: return "cup.and.saucer.fill"
        case .meetingPaused: return "mic.fill"
        case .awayPaused: return "moon.zzz.fill"
        case .postureAlert: return "figure.stand"
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Spacer(minLength: 0)

            if let bubble = model.bubbleText {
                Text(bubble)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.94))
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: panelWidth - 16, alignment: .trailing)
            }

            if model.showWarningSnooze {
                VStack(spacing: 5) {
                    Text("即将进入强制休息（\(model.countdownText)）")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                    Button(action: onSnooze15m) {
                        Text("正忙/开会，推迟 15 分钟")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white)
                            .foregroundColor(Color(red: 0.88, green: 0.42, blue: 0.08))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(red: 0.92, green: 0.48, blue: 0.12).opacity(0.96))
                .cornerRadius(12)
                .shadow(color: Color.black.opacity(0.28), radius: 6, y: 2)
            }

            // High-contrast clock-style Pomodoro pet capsule (guaranteed fixed width & height)
            HStack(spacing: 11) {
                AnalogClockDialView(
                    remainingFraction: model.remainingFraction,
                    accent: petColor,
                    accentSecondary: petSecondaryColor,
                    badgeSymbol: petSymbol
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(model.countdownText)
                        .font(.system(size: 21, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(petColor)
                            .frame(width: 6, height: 6)
                        Text("\(model.statusLabel) · \(model.taskTag)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(red: 0.80, green: 0.85, blue: 0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(minWidth: 118, maxWidth: 136, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(width: 212, height: 64, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.09, green: 0.12, blue: 0.18).opacity(0.93),
                        Color(red: 0.13, green: 0.17, blue: 0.24).opacity(0.93)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [petColor.opacity(0.75), Color.white.opacity(0.20)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.4
                    )
            )
            .shadow(color: Color.black.opacity(0.32), radius: 7, y: 3)

            // Compact daily full-45m focus cycles badge tucked cleanly below the clock dial
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(petColor)
                    Text("今日 \(model.todayFullFocusCycles) 轮")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(Color(red: 0.86, green: 0.90, blue: 0.96))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 18)
                .background(Color(red: 0.09, green: 0.12, blue: 0.18).opacity(0.88))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(petColor.opacity(0.40), lineWidth: 0.9)
                )
                .shadow(color: Color.black.opacity(0.24), radius: 3, y: 1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 8)
            .frame(width: 212, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: panelWidth, height: panelHeight, alignment: .bottomTrailing)
    }
}

/// Non-activating floating NSPanel: NEVER steals keyboard focus from any app (B3).
private final class NonActivatingPetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Custom NSHostingView that allows effortless dragging from anywhere on the clock capsule
/// even inside a non-activating borderless NSPanel, plus reliable AppKit right-click menu.
private final class DraggablePetHostingView: NSHostingView<PetHUDView> {
    var shouldPassClickToSwiftUI: ((NSPoint) -> Bool)?
    var buildContextMenu: (() -> NSMenu)?

    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if shouldPassClickToSwiftUI?(pt) == true {
            super.mouseDown(with: event)
            return
        }
        window?.performDrag(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = buildContextMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

final class PetHUDController: NSObject {
    let model = PetHUDModel()
    private var panel: NonActivatingPetPanel?
    private var hostingView: DraggablePetHostingView?
    private var bubbleTimer: Timer?
    private var moveObserver: NSObjectProtocol?
    private var moveSaveWorkItem: DispatchWorkItem?
    private var isHiddenState: Bool = false
    private var isExpanded: Bool = false

    private var compactSize: CGSize {
        let m = WindowGeometry.petHUDLayout(expanded: false)
        return CGSize(width: m.width, height: m.height)
    }

    private var expandedSize: CGSize {
        let m = WindowGeometry.petHUDLayout(expanded: true)
        return CGSize(width: m.width, height: m.height)
    }

    private var currentPanelSize: CGSize {
        isExpanded ? expandedSize : compactSize
    }

    var onSnooze15m: (() -> Void)?
    var onToggleDND: (() -> Void)?
    var onOpenTagEditor: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onPositionChanged: ((CGPoint) -> Void)?

    func show(savedOrigin: CGPoint?) {
        if let panel {
            if !panel.isVisible && !isHiddenState {
                panel.orderFrontRegardless()
            }
            return
        }
        isExpanded = (model.bubbleText != nil || model.showWarningSnooze)
        let size = currentPanelSize
        let view = makeView(size: size)
        let hosting = DraggablePetHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.shouldPassClickToSwiftUI = { [weak self] localPoint in
            guard let self else { return false }
            // Bottom 96pt is the clock capsule + cycle badge (always draggable); upper area contains interactive Snooze button.
            return self.model.showWarningSnooze && localPoint.y > 96
        }
        hosting.buildContextMenu = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }

        let p = NonActivatingPetPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.hasShadow = false
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = hosting
        p.setContentSize(size)

        let safeOrigin = computeSafeOrigin(savedOrigin, panelSize: size)
        p.setFrame(NSRect(origin: safeOrigin, size: size), display: true)

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: p,
            queue: .main
        ) { [weak self, weak p] _ in
            guard let self, let origin = p?.frame.origin else { return }
            self.moveSaveWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.onPositionChanged?(origin)
            }
            self.moveSaveWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        isHiddenState = false
        p.orderFrontRegardless()
        self.hostingView = hosting
        self.panel = p
    }

    /// Keep panel tight around the clock capsule when idle, and expand upward seamlessly when showing bubble/snooze.
    func syncPanelLayoutIfNeeded() {
        guard let panel, let hostingView else { return }
        let wantExpanded = (model.bubbleText != nil || model.showWarningSnooze)
        guard wantExpanded != isExpanded else { return }
        isExpanded = wantExpanded
        let newSize = currentPanelSize
        let oldFrame = panel.frame
        // Anchor bottom-right corner so the clock capsule never jumps when bubble appears/disappears
        let newOrigin = CGPoint(
            x: oldFrame.maxX - newSize.width,
            y: oldFrame.minY
        )
        let clampedOrigin = computeSafeOrigin(newOrigin, panelSize: newSize)
        hostingView.rootView = makeView(size: newSize)
        hostingView.frame = NSRect(origin: .zero, size: newSize)
        panel.setFrame(NSRect(origin: clampedOrigin, size: newSize), display: true)
    }

    private func makeView(size: CGSize) -> PetHUDView {
        PetHUDView(
            model: model,
            panelWidth: size.width,
            panelHeight: size.height,
            onSnooze15m: { [weak self] in self?.onSnooze15m?() }
        )
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let tagItem = NSMenuItem(title: "切换任务标签…", action: #selector(handleOpenTagEditor), keyEquivalent: "")
        tagItem.target = self
        menu.addItem(tagItem)

        let dndTitle = model.manualDND ? "关闭勿扰模式" : "开启勿扰模式（暂停计时）"
        let dndItem = NSMenuItem(title: dndTitle, action: #selector(handleToggleDND), keyEquivalent: "")
        dndItem.target = self
        menu.addItem(dndItem)

        menu.addItem(.separator())

        let prefItem = NSMenuItem(title: "偏好设置…", action: #selector(handleOpenPreferences), keyEquivalent: "")
        prefItem.target = self
        menu.addItem(prefItem)
        return menu
    }

    @objc private func handleOpenTagEditor() { onOpenTagEditor?() }
    @objc private func handleToggleDND() { onToggleDND?() }
    @objc private func handleOpenPreferences() { onOpenPreferences?() }

    /// Re-clamp pet position onto a connected display when monitors are plugged/unplugged.
    func reconcileScreenBounds() {
        guard let panel else { return }
        let cur = panel.frame.origin
        let safe = computeSafeOrigin(cur, panelSize: currentPanelSize)
        if abs(safe.x - cur.x) > 1 || abs(safe.y - cur.y) > 1 {
            panel.setFrameOrigin(safe)
        }
    }

    private func computeSafeOrigin(_ origin: CGPoint?, panelSize: CGSize) -> CGPoint {
        let screens = NSScreen.screens
        guard let primary = screens.first else {
            return origin ?? CGPoint(x: 100, y: 100)
        }
        let vfs = screens.map { s -> WMRect in
            let vf = s.visibleFrame
            return WMRect(
                x: Int(round(vf.origin.x)),
                y: Int(round(vf.origin.y)),
                w: Int(round(vf.size.width)),
                h: Int(round(vf.size.height))
            )
        }
        let pvf = primary.visibleFrame
        let primaryRect = WMRect(
            x: Int(round(pvf.origin.x)),
            y: Int(round(pvf.origin.y)),
            w: Int(round(pvf.size.width)),
            h: Int(round(pvf.size.height))
        )
        let candidate = origin.map { (x: Int(round($0.x)), y: Int(round($0.y))) }
        let safe = WindowGeometry.safePanelOrigin(
            origin: candidate,
            panelSize: (w: Int(panelSize.width), h: Int(panelSize.height)),
            visibleFrames: vfs,
            primaryFrame: primaryRect
        )
        return CGPoint(x: safe.x, y: safe.y)
    }

    /// Avoids calling orderFrontRegardless() every second when visibility has not changed.
    func setHidden(_ hidden: Bool) {
        guard let panel else { return }
        if hidden {
            isHiddenState = true
            if panel.isVisible {
                panel.orderOut(nil)
            }
        } else {
            isHiddenState = false
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    func showBubble(_ text: String, duration: TimeInterval = 5.0) {
        bubbleTimer?.invalidate()
        model.bubbleText = text
        syncPanelLayoutIfNeeded()
        bubbleTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.model.bubbleText = nil
            self.syncPanelLayoutIfNeeded()
        }
    }
}
