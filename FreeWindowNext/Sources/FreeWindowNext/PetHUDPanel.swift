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
    @Published var lockedIntentionLabel: String? = nil
    @Published var isAwaitingIntention: Bool = false
    @Published var isIntentionDrifting: Bool = false
    @Published var intentionDriftHint: String? = nil
    @Published var bubbleText: String? = nil
    @Published var showWarningSnooze: Bool = false
    @Published var resumeHandoffCard: ResumeHandoffCard? = nil
    @Published var sceneNudge: WorkspaceSceneNudge? = nil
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
    let onResumeHandoffTapped: (ResumeHandoffCard) -> Void
    let onResumeHandoffDismissed: (ResumeHandoffCard) -> Void
    let onSceneNudgeAccepted: (WorkspaceSceneNudge) -> Void
    let onSceneNudgeDismissed: (WorkspaceSceneNudge) -> Void
    @State private var driftPulse: Bool = false

    private var isSubtleDriftActive: Bool {
        model.mood == .focused && model.isIntentionDrifting && !model.isAwaitingIntention
    }

    private var petColor: Color {
        if isSubtleDriftActive {
            return Color(red: 0.96, green: 0.72, blue: 0.28)
        }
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
        if isSubtleDriftActive {
            return Color(red: 0.82, green: 0.52, blue: 0.16)
        }
        switch model.mood {
        case .focused: return Color(red: 0.09, green: 0.62, blue: 0.48)
        case .warning15s: return Color(red: 0.88, green: 0.26, blue: 0.18)
        case .breaking: return Color(red: 0.18, green: 0.46, blue: 0.88)
        case .meetingPaused: return Color(red: 0.48, green: 0.36, blue: 0.82)
        case .awayPaused: return Color(red: 0.38, green: 0.46, blue: 0.58)
        case .postureAlert: return Color(red: 0.80, green: 0.22, blue: 0.28)
        }
    }

    private var capsuleSubtitleText: String {
        if model.isAwaitingIntention {
            return "待选焦点 · 点击开始"
        }
        if isSubtleDriftActive, let hint = model.intentionDriftHint, !hint.isEmpty {
            return hint
        }
        let focusText = model.lockedIntentionLabel ?? model.taskTag
        return "\(model.statusLabel) · \(focusText)"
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
            } else if let card = model.resumeHandoffCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.forward.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(red: 0.30, green: 0.88, blue: 0.70))
                        Text("回来接着做")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.76, green: 0.94, blue: 0.88))
                        Spacer(minLength: 4)
                        Button(action: { onResumeHandoffDismissed(card) }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.55))
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("关闭接续提示")
                    }

                    Button(action: { onResumeHandoffTapped(card) }) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(card.headline)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.95))
                                .lineLimit(3)
                                .lineSpacing(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.forward.app.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(card.targetAppName.isEmpty ? "回到原窗口" : "回到 \(card.targetAppName)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.24, green: 0.86, blue: 0.65))
                            .foregroundColor(Color(red: 0.05, green: 0.14, blue: 0.12))
                            .cornerRadius(7)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .frame(maxWidth: panelWidth - 16, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.12, blue: 0.19).opacity(0.96),
                            Color(red: 0.11, green: 0.17, blue: 0.25).opacity(0.96)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .cornerRadius(13)
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(Color(red: 0.24, green: 0.86, blue: 0.65).opacity(0.55), lineWidth: 1.0)
                )
                .shadow(color: Color.black.opacity(0.32), radius: 7, y: 3)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let nudge = model.sceneNudge {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.split.2x1.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.42, green: 0.76, blue: 1.0))
                        Text("双屏归位建议")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.78, green: 0.89, blue: 1.0))
                        Spacer(minLength: 4)
                        Button(action: { onSceneNudgeDismissed(nudge) }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.55))
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("暂不归位")
                    }

                    Text(nudge.message)
                        .font(.system(size: 11.2, weight: .medium))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: { onSceneNudgeAccepted(nudge) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                            Text("一键归位「\(nudge.preset.name)」")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.36, green: 0.72, blue: 1.0))
                        .foregroundColor(Color(red: 0.04, green: 0.11, blue: 0.18))
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: panelWidth - 16, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.11, blue: 0.18).opacity(0.96),
                            Color(red: 0.10, green: 0.15, blue: 0.24).opacity(0.96)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .cornerRadius(13)
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.50), lineWidth: 1.0)
                )
                .shadow(color: Color.black.opacity(0.30), radius: 6, y: 2)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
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
                            .opacity(isSubtleDriftActive ? (driftPulse ? 1.0 : 0.45) : 1.0)
                        Text(capsuleSubtitleText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(
                                isSubtleDriftActive
                                    ? Color(red: 0.99, green: 0.87, blue: 0.62)
                                    : Color(red: 0.80, green: 0.85, blue: 0.92)
                            )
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
                            colors: [
                                petColor.opacity(isSubtleDriftActive ? (driftPulse ? 0.95 : 0.42) : 0.75),
                                Color.white.opacity(0.20)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: isSubtleDriftActive ? 1.8 : 1.4
                    )
            )
            .shadow(
                color: isSubtleDriftActive
                    ? petColor.opacity(driftPulse ? 0.35 : 0.12)
                    : Color.black.opacity(0.32),
                radius: 7,
                y: 3
            )
            .onChange(of: isSubtleDriftActive) { active in
                if active {
                    withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                        driftPulse = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.25)) {
                        driftPulse = false
                    }
                }
            }
            .onAppear {
                if isSubtleDriftActive {
                    withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                        driftPulse = true
                    }
                }
            }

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
    var onCapsuleTapped: (() -> Void)?
    var buildContextMenu: (() -> NSMenu)?

    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if shouldPassClickToSwiftUI?(pt) == true {
            super.mouseDown(with: event)
            return
        }
        let startOrigin = window?.frame.origin ?? .zero
        window?.performDrag(with: event)
        let endOrigin = window?.frame.origin ?? .zero
        if hypot(endOrigin.x - startOrigin.x, endOrigin.y - startOrigin.y) < 2.0 {
            onCapsuleTapped?()
        }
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
    private var handoffTimer: Timer?
    private var sceneNudgeTimer: Timer?
    private var moveObserver: NSObjectProtocol?
    private var moveSaveWorkItem: DispatchWorkItem?
    private var isHiddenState: Bool = false
    private var lastPanelSize: CGSize = .zero

    private var compactSize: CGSize {
        let m = WindowGeometry.petHUDLayout(expanded: false)
        return CGSize(width: m.width, height: m.height)
    }

    private var expandedSize: CGSize {
        let m = WindowGeometry.petHUDLayout(expanded: true)
        return CGSize(width: m.width, height: m.height)
    }

    private var currentPanelSize: CGSize {
        let hasBubble = (model.bubbleText != nil)
        let hasSnooze = model.showWarningSnooze
        let hasHandoff = (model.resumeHandoffCard != nil && !hasSnooze)
        let hasSceneNudge = (model.sceneNudge != nil && !hasSnooze && !hasHandoff)

        if hasHandoff {
            let width = max(expandedSize.width, 268)
            let height = max(expandedSize.height, hasBubble ? 264 : 216)
            return CGSize(width: width, height: height)
        }
        if hasSceneNudge {
            let width = max(expandedSize.width, 264)
            let height = max(expandedSize.height, hasBubble ? 248 : 202)
            return CGSize(width: width, height: height)
        }
        if hasBubble || hasSnooze {
            return expandedSize
        }
        return compactSize
    }

    var onSnooze15m: (() -> Void)?
    var onResumeHandoffTapped: ((ResumeHandoffCard) -> Void)?
    var onResumeHandoffDismissed: ((ResumeHandoffCard, String) -> Void)?
    var onSceneNudgeAccepted: ((WorkspaceSceneNudge) -> Void)?
    var onSceneNudgeDismissed: ((WorkspaceSceneNudge, String) -> Void)?
    var onToggleDND: (() -> Void)?
    var onOpenTagEditor: (() -> Void)?
    var onOpenCycleIntention: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onPositionChanged: ((CGPoint) -> Void)?

    func show(savedOrigin: CGPoint?) {
        if let panel {
            if !panel.isVisible && !isHiddenState {
                panel.orderFrontRegardless()
            }
            return
        }
        let size = currentPanelSize
        lastPanelSize = size
        let view = makeView(size: size)
        let hosting = DraggablePetHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.shouldPassClickToSwiftUI = { [weak self] localPoint in
            guard let self else { return false }
            // Bottom 96pt is the clock capsule + cycle badge (always draggable);
            // upper area contains interactive Snooze, Resume Handoff, or Scene Nudge card actions.
            let hasInteractiveUpperCard = self.model.showWarningSnooze
                || self.model.resumeHandoffCard != nil
                || self.model.sceneNudge != nil
            return hasInteractiveUpperCard && localPoint.y > 96
        }
        hosting.onCapsuleTapped = { [weak self] in
            guard let self, self.model.isAwaitingIntention else { return }
            self.onOpenCycleIntention?()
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

    /// Keep panel tight around the clock capsule when idle, and expand upward seamlessly when showing bubble/snooze/handoff.
    func syncPanelLayoutIfNeeded() {
        guard let panel, let hostingView else { return }
        let newSize = currentPanelSize
        guard abs(newSize.width - lastPanelSize.width) > 0.5 || abs(newSize.height - lastPanelSize.height) > 0.5 else {
            return
        }
        lastPanelSize = newSize
        let oldFrame = panel.frame
        // Anchor bottom-right corner so the clock capsule never jumps when cards appear/disappear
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
            onSnooze15m: { [weak self] in self?.onSnooze15m?() },
            onResumeHandoffTapped: { [weak self] card in
                self?.handleResumeHandoffTapped(card)
            },
            onResumeHandoffDismissed: { [weak self] card in
                self?.dismissResumeHandoff(reason: "dismissed", notify: true, expectedCard: card)
            },
            onSceneNudgeAccepted: { [weak self] nudge in
                self?.handleSceneNudgeAccepted(nudge)
            },
            onSceneNudgeDismissed: { [weak self] nudge in
                self?.dismissSceneNudge(reason: "dismissed", notify: true, expectedNudge: nudge)
            }
        )
    }

    private func handleSceneNudgeAccepted(_ nudge: WorkspaceSceneNudge) {
        sceneNudgeTimer?.invalidate()
        sceneNudgeTimer = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            model.sceneNudge = nil
        }
        syncPanelLayoutIfNeeded()
        onSceneNudgeAccepted?(nudge)
    }

    private func handleResumeHandoffTapped(_ card: ResumeHandoffCard) {
        handoffTimer?.invalidate()
        handoffTimer = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            model.resumeHandoffCard = nil
        }
        syncPanelLayoutIfNeeded()
        onResumeHandoffTapped?(card)
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let intentionItem = NSMenuItem(title: "选择本轮焦点任务…", action: #selector(handleOpenCycleIntention), keyEquivalent: "")
        intentionItem.target = self
        menu.addItem(intentionItem)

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

    @objc private func handleOpenCycleIntention() { onOpenCycleIntention?() }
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

    func showResumeHandoff(
        _ card: ResumeHandoffCard,
        duration: TimeInterval = BreakContextHandoffService.defaultAutoFadeSeconds
    ) {
        handoffTimer?.invalidate()
        handoffTimer = nil
        withAnimation(.easeInOut(duration: 0.22)) {
            model.resumeHandoffCard = card
        }
        syncPanelLayoutIfNeeded()

        let fadeDuration = max(1.0, duration)
        let timer = Timer(timeInterval: fadeDuration, repeats: false) { [weak self] _ in
            self?.dismissResumeHandoff(reason: "auto_faded", notify: true, expectedCard: card)
        }
        RunLoop.main.add(timer, forMode: .common)
        handoffTimer = timer
    }

    func dismissResumeHandoff(
        reason: String = "dismissed",
        notify: Bool = true,
        expectedCard: ResumeHandoffCard? = nil
    ) {
        handoffTimer?.invalidate()
        handoffTimer = nil
        guard let active = model.resumeHandoffCard else { return }
        if let expectedCard, active != expectedCard {
            return
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            model.resumeHandoffCard = nil
        }
        syncPanelLayoutIfNeeded()
        if notify {
            onResumeHandoffDismissed?(active, reason)
        }
    }

    func showSceneNudge(_ nudge: WorkspaceSceneNudge, duration: TimeInterval = 16.0) {
        sceneNudgeTimer?.invalidate()
        sceneNudgeTimer = nil
        withAnimation(.easeInOut(duration: 0.22)) {
            model.sceneNudge = nudge
        }
        syncPanelLayoutIfNeeded()

        let fadeDuration = max(2.0, duration)
        let timer = Timer(timeInterval: fadeDuration, repeats: false) { [weak self] _ in
            self?.dismissSceneNudge(reason: "timeout", notify: true, expectedNudge: nudge)
        }
        RunLoop.main.add(timer, forMode: .common)
        sceneNudgeTimer = timer
    }

    func dismissSceneNudge(
        reason: String = "dismissed",
        notify: Bool = true,
        expectedNudge: WorkspaceSceneNudge? = nil
    ) {
        sceneNudgeTimer?.invalidate()
        sceneNudgeTimer = nil
        guard let active = model.sceneNudge else { return }
        if let expectedNudge, active != expectedNudge {
            return
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            model.sceneNudge = nil
        }
        syncPanelLayoutIfNeeded()
        if notify {
            onSceneNudgeDismissed?(active, reason)
        }
    }
}
