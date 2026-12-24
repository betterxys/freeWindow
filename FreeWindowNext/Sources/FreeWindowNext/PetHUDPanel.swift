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
    @Published var statusLabel: String = "专注中"
    @Published var taskTag: String = "常规专注"
    @Published var bubbleText: String? = nil
    @Published var showWarningSnooze: Bool = false
    @Published var manualDND: Bool = false
}

private struct PetHUDView: View {
    @ObservedObject var model: PetHUDModel
    let onSnooze15m: () -> Void
    let onToggleDND: () -> Void
    let onOpenTagEditor: () -> Void
    let onOpenPreferences: () -> Void

    private var petColor: Color {
        switch model.mood {
        case .focused: return Color(red: 0.16, green: 0.68, blue: 0.52)
        case .warning15s: return Color(red: 0.95, green: 0.55, blue: 0.15)
        case .breaking: return Color(red: 0.25, green: 0.55, blue: 0.92)
        case .meetingPaused: return Color(red: 0.58, green: 0.45, blue: 0.88)
        case .awayPaused: return Color.gray
        case .postureAlert: return Color(red: 0.92, green: 0.34, blue: 0.36)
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
            if let bubble = model.bubbleText {
                Text(bubble)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.82))
                    .cornerRadius(10)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 230, alignment: .trailing)
            }

            if model.showWarningSnooze {
                VStack(spacing: 6) {
                    Text("即将进入强制休息（\(model.countdownText)）")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                    Button(action: onSnooze15m) {
                        Text("正忙/开会，推迟 15 分钟")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white)
                            .foregroundColor(.orange)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.orange.opacity(0.95))
                .cornerRadius(12)
                .shadow(radius: 6)
            }

            // Compact vector pet + countdown capsule
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(petColor.opacity(0.22))
                        .frame(width: 30, height: 30)
                    Image(systemName: petSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(petColor)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(model.countdownText)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(.primary)
                    Text("\(model.statusLabel) · \(model.taskTag)")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 115, alignment: .leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThickMaterial)
            .cornerRadius(20)
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(petColor.opacity(0.55), lineWidth: 1.5))
            .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
            .contextMenu {
                Button("切换任务标签…", action: onOpenTagEditor)
                Button(model.manualDND ? "关闭勿扰模式" : "开启勿扰模式（暂停计时）", action: onToggleDND)
                Divider()
                Button("偏好设置…", action: onOpenPreferences)
            }
        }
        .padding(4)
    }
}

/// Non-activating floating NSPanel: NEVER steals keyboard focus from any app (B3).
private final class NonActivatingPetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PetHUDController {
    let model = PetHUDModel()
    private var panel: NonActivatingPetPanel?
    private var bubbleTimer: Timer?
    private var moveObserver: NSObjectProtocol?

    var onSnooze15m: (() -> Void)?
    var onToggleDND: (() -> Void)?
    var onOpenTagEditor: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onPositionChanged: ((CGPoint) -> Void)?

    func show(savedOrigin: CGPoint?) {
        if let panel {
            panel.orderFrontRegardless()
            return
        }
        let view = PetHUDView(
            model: model,
            onSnooze15m: { [weak self] in self?.onSnooze15m?() },
            onToggleDND: { [weak self] in self?.onToggleDND?() },
            onOpenTagEditor: { [weak self] in self?.onOpenTagEditor?() },
            onOpenPreferences: { [weak self] in self?.onOpenPreferences?() }
        )
        let hosting = NSHostingController(rootView: view)
        let p = NonActivatingPetPanel(
            contentRect: NSRect(x: 0, y: 0, width: 245, height: 145),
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
        p.contentViewController = hosting

        if let origin = savedOrigin {
            p.setFrameOrigin(origin)
        } else if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            p.setFrameOrigin(CGPoint(x: vf.maxX - 260, y: vf.minY + 24))
        }

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: p,
            queue: .main
        ) { [weak self, weak p] _ in
            guard let origin = p?.frame.origin else { return }
            self?.onPositionChanged?(origin)
        }

        p.orderFrontRegardless()
        self.panel = p
    }

    func setHidden(_ hidden: Bool) {
        if hidden {
            panel?.orderOut(nil)
        } else {
            panel?.orderFrontRegardless()
        }
    }

    func showBubble(_ text: String, duration: TimeInterval = 5.0) {
        bubbleTimer?.invalidate()
        model.bubbleText = text
        bubbleTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            self?.model.bubbleText = nil
        }
    }
}
