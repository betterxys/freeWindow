import AppKit
import SwiftUI
import FreeWindowNextCore

enum PetMood: Equatable {
    case focused
    case warning15s
    case breaking
    case postBreakBuffer
    case commsMode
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
    @Published var isElapsedTime: Bool = false
    @Published var taskMetadata: PetHUDTaskMetadata? = nil
    @Published var canonicalTaskTitle: String? = nil
    @Published var lockedIntentionLabel: String? = nil
    @Published var lockedIntentionFullLabels: [String] = []
    @Published var isAwaitingIntention: Bool = false
    @Published var isIntentionDrifting: Bool = false
    @Published var intentionDriftHint: String? = nil
    @Published var bubbleText: String? = nil
    @Published var showWarningSnooze: Bool = false
    @Published var resumeHandoffCard: ResumeHandoffCard? = nil
    @Published var sceneNudge: WorkspaceSceneNudge? = nil
    @Published var manualDND: Bool = false
    @Published var todayFullFocusCycles: Int = 0

    var accentColor: Color {
        switch mood {
        case .focused: return Color(red: 0.24, green: 0.86, blue: 0.65)
        case .warning15s: return Color(red: 0.99, green: 0.54, blue: 0.20)
        case .breaking: return Color(red: 0.36, green: 0.70, blue: 1.0)
        case .postBreakBuffer: return Color(red: 0.24, green: 0.80, blue: 0.92)
        case .commsMode: return Color(red: 0.96, green: 0.74, blue: 0.30)
        case .meetingPaused: return Color(red: 0.68, green: 0.56, blue: 0.98)
        case .awayPaused: return Color(red: 0.56, green: 0.64, blue: 0.75)
        case .postureAlert: return Color(red: 0.98, green: 0.40, blue: 0.42)
        }
    }

    var secondaryAccentColor: Color {
        switch mood {
        case .focused: return Color(red: 0.09, green: 0.62, blue: 0.48)
        case .warning15s: return Color(red: 0.88, green: 0.26, blue: 0.18)
        case .breaking: return Color(red: 0.18, green: 0.46, blue: 0.88)
        case .postBreakBuffer: return Color(red: 0.12, green: 0.56, blue: 0.72)
        case .commsMode: return Color(red: 0.78, green: 0.52, blue: 0.16)
        case .meetingPaused: return Color(red: 0.48, green: 0.36, blue: 0.82)
        case .awayPaused: return Color(red: 0.38, green: 0.46, blue: 0.58)
        case .postureAlert: return Color(red: 0.80, green: 0.22, blue: 0.28)
        }
    }

    func makeHoverContent() -> PetHUDHoverContent {
        PetHUDHoverLayout.buildContent(
            from: PetHUDHoverInput(
                statusLabel: statusLabel,
                countdownText: countdownText,
                isElapsedTime: isElapsedTime,
                taskTag: taskTag,
                todayFullFocusCycles: todayFullFocusCycles,
                taskMetadata: taskMetadata,
                canonicalTaskTitle: canonicalTaskTitle,
                lockedFocusLabels: lockedIntentionFullLabels
            )
        )
    }

    func currentMetrics() -> PetHUDCapsuleMetrics {
        let isSubtleDrift = (mood == .focused && isIntentionDrifting && !isAwaitingIntention)
        let effectiveStatus: String
        let effectiveTag: String
        if isAwaitingIntention {
            effectiveStatus = "待选焦点"
            effectiveTag = "点击开始"
        } else if isSubtleDrift, let hint = intentionDriftHint, !hint.isEmpty {
            effectiveStatus = ""
            effectiveTag = hint
        } else {
            effectiveStatus = statusLabel
            effectiveTag = lockedIntentionLabel ?? taskTag
        }
        return PetHUDAdaptiveLayout.panelMetrics(
            statusLabel: effectiveStatus,
            taskTag: effectiveTag,
            hasBubble: bubbleText != nil,
            hasSnooze: showWarningSnooze,
            hasHandoff: resumeHandoffCard != nil,
            hasSceneNudge: sceneNudge != nil
        )
    }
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

            Circle()
                .stroke(Color.white.opacity(0.22), lineWidth: 1.1)
                .frame(width: 45, height: 45)

            ForEach(0..<12, id: \.self) { i in
                let major = (i % 3 == 0)
                Rectangle()
                    .fill(Color.white.opacity(major ? 0.86 : 0.42))
                    .frame(width: major ? 1.5 : 1.0, height: major ? 4.5 : 2.5)
                    .offset(y: -18.5)
                    .rotationEffect(.degrees(Double(i) * 30.0))
            }

            if sweepDegrees > 0.5 && sweepDegrees < 359.5 {
                Rectangle()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: 1.0, height: 20.5)
                    .offset(y: -10.25)
            }

            if sweepDegrees > 0.5 {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white)
                    .frame(width: 1.8, height: 19.5)
                    .offset(y: -9.75)
                    .rotationEffect(.degrees(sweepDegrees))
                    .shadow(color: Color.black.opacity(0.45), radius: 1.5)
            }

            Circle()
                .fill(Color.white)
                .frame(width: 5.5, height: 5.5)
                .overlay(Circle().stroke(Color(red: 0.08, green: 0.10, blue: 0.15), lineWidth: 1.2))
                .shadow(color: Color.black.opacity(0.35), radius: 1.5)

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
        return model.accentColor
    }

    private var petSecondaryColor: Color {
        if isSubtleDriftActive {
            return Color(red: 0.82, green: 0.52, blue: 0.16)
        }
        return model.secondaryAccentColor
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
        case .postBreakBuffer: return "tray.full.fill"
        case .commsMode: return "bubble.left.and.bubble.right.fill"
        case .meetingPaused: return "mic.fill"
        case .awayPaused: return "moon.zzz.fill"
        case .postureAlert: return "figure.stand"
        }
    }

    private var capsuleMetrics: PetHUDCapsuleMetrics {
        model.currentMetrics()
    }

    var body: some View {
        let metrics = capsuleMetrics
        let capsuleWidth = CGFloat(metrics.capsuleWidth)
        let textColumnWidth = CGFloat(metrics.textColumnWidth)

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

            // High-contrast adaptive-width clock-style Pomodoro pet capsule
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
                            .help(model.canonicalTaskTitle ?? model.taskTag)
                    }
                }
                .frame(width: textColumnWidth, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(width: capsuleWidth, height: CGFloat(PetHUDAdaptiveLayout.capsuleHeight), alignment: .leading)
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

            // Compact daily full-45m focus cycles badge aligned cleanly beneath the clock dial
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
            .frame(width: capsuleWidth, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: panelWidth, height: panelHeight, alignment: .bottomTrailing)
    }
}

private final class PetHUDHoverModel: ObservableObject {
    @Published var content: PetHUDHoverContent
    @Published var accentColor: Color
    @Published var targetWidth: CGFloat

    init(content: PetHUDHoverContent, accentColor: Color, targetWidth: CGFloat) {
        self.content = content
        self.accentColor = accentColor
        self.targetWidth = targetWidth
    }
}

/// Untruncated, focus-free hover detail card displaying full task tag, timing, Memory Hub metadata, and daily cycles.
private struct PetHUDHoverDetailView: View {
    @ObservedObject var hoverModel: PetHUDHoverModel
    static let shadowInset: CGFloat = 6

    var body: some View {
        let content = hoverModel.content
        let accent = hoverModel.accentColor

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 6.5, height: 6.5)
                Text(content.statusTimeLine)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(Color(red: 0.80, green: 0.87, blue: 0.96))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(content.fullTaskTag)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if let canonicalTitle = content.canonicalTitle {
                Text(canonicalTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(red: 0.72, green: 0.80, blue: 0.91))
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let lockedFocusLine = content.lockedFocusLine {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "target")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(accent.opacity(0.95))
                        .padding(.top, 2)
                    Text(lockedFocusLine)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(red: 0.86, green: 0.92, blue: 0.99))
                        .lineSpacing(1.5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if content.projectName != nil || content.nextStep != nil {
                Rectangle()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 0.8)
                    .padding(.vertical, 1)

                VStack(alignment: .leading, spacing: 4) {
                    if let projectName = content.projectName {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(accent.opacity(0.92))
                                .padding(.top, 2)
                            Text("项目：\(projectName)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(Color(red: 0.84, green: 0.90, blue: 0.97))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let nextStep = content.nextStep {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(Color(red: 0.56, green: 0.82, blue: 1.0))
                                .padding(.top, 2)
                            Text("下一步：\(nextStep)")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(Color(red: 0.77, green: 0.84, blue: 0.93))
                                .lineSpacing(1.5)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.8)
                .padding(.top, 1)

            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accent)
                Text(content.cyclesLine)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(Color(red: 0.82, green: 0.87, blue: 0.95))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: hoverModel.targetWidth, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.11, blue: 0.17).opacity(0.96),
                    Color(red: 0.12, green: 0.16, blue: 0.24).opacity(0.96)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.55), Color.white.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .shadow(color: Color.black.opacity(0.36), radius: 7, y: 3)
        .padding(Self.shadowInset)
    }
}

/// Non-activating floating NSPanel: NEVER steals keyboard focus from any app (B3).
private final class NonActivatingPetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Click-through, non-activating hover popover panel so mouse events never flicker or steal focus.
private final class NonActivatingHoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Custom NSHostingView that allows effortless dragging from anywhere on the clock capsule
/// even inside a non-activating borderless NSPanel, plus reliable AppKit right-click menu
/// and activeAlways NSTrackingArea hover detection over the main card.
private final class DraggablePetHostingView: NSHostingView<PetHUDView> {
    var shouldPassClickToSwiftUI: ((NSPoint) -> Bool)?
    var onCapsuleTapped: (() -> Void)?
    var onCapsuleDoubleClicked: (() -> Void)?
    var buildContextMenu: (() -> NSMenu)?
    var onMainCardHoverChanged: ((Bool) -> Void)?
    var onInteractionStarted: (() -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var mainCardWidth: CGFloat = CGFloat(PetHUDAdaptiveLayout.minCapsuleWidth)

    private var hoverTrackingArea: NSTrackingArea?
    private var isHoveringMainCard: Bool = false
    private let clickClassifier = PetHUDClickGestureClassifier()

    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    func mainCardLocalRect() -> NSRect {
        let rightInset: CGFloat = 8
        let bottomInset: CGFloat = 6
        let mainCardHeight: CGFloat = 88 // 64pt clock capsule + 6pt gap + 18pt cycle badge
        let width = min(bounds.width - rightInset * 2, mainCardWidth)
        let x = max(rightInset, bounds.width - rightInset - width)
        return NSRect(x: x, y: bottomInset, width: max(0, width), height: mainCardHeight)
    }

    private func updateHoverState(for event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = mainCardLocalRect().contains(pt)
        if inside != isHoveringMainCard {
            isHoveringMainCard = inside
            onMainCardHoverChanged?(inside)
        }
    }

    func resetHoverState() {
        isHoveringMainCard = false
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateHoverState(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHoverState(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if isHoveringMainCard {
            isHoveringMainCard = false
            onMainCardHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isHoveringMainCard = false
        onInteractionStarted?()

        let pt = convert(event.locationInWindow, from: nil)
        let hitUpperCard = shouldPassClickToSwiftUI?(pt) == true
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        let action = clickClassifier.classifyMouseDown(
            isPrimaryLeftButton: event.type == .leftMouseDown && event.buttonNumber == 0,
            isControlModified: event.modifierFlags.contains(.control),
            clickCount: event.clickCount,
            isUpperInteractiveCardHit: hitUpperCard,
            screenX: Double(screenPoint.x),
            screenY: Double(screenPoint.y)
        )

        switch action {
        case .passToUpperCard:
            super.mouseDown(with: event)
            return
        case .doubleClickToggleTaskBoard:
            onCapsuleDoubleClicked?()
            return
        case .ignore:
            return
        case .startDrag:
            onDragStateChanged?(true)
            defer { onDragStateChanged?(false) }
            let startOrigin = window?.frame.origin ?? .zero
            window?.performDrag(with: event)
            let endOrigin = window?.frame.origin ?? .zero
            if clickClassifier.completeDrag(
                deltaX: Double(endOrigin.x - startOrigin.x),
                deltaY: Double(endOrigin.y - startOrigin.y)
            ) {
                onCapsuleTapped?()
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        isHoveringMainCard = false
        clickClassifier.reset()
        onInteractionStarted?()

        if let menu = buildContextMenu?() {
            onDragStateChanged?(true)
            defer { onDragStateChanged?(false) }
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
    private var hoverPanel: NonActivatingHoverPanel?
    private var hoverHostingView: NSHostingView<PetHUDHoverDetailView>?
    private var hoverModel: PetHUDHoverModel?
    private var hoverShowWorkItem: DispatchWorkItem?
    private var hoverAnimationToken: UInt64 = 0
    private var isHoverPopoverVisible: Bool = false
    private var isDraggingPanel: Bool = false
    private var isProgrammaticFrameUpdate: Bool = false
    private var bubbleTimer: Timer?
    private var handoffTimer: Timer?
    private var sceneNudgeTimer: Timer?
    private var moveObserver: NSObjectProtocol?
    private var moveSaveWorkItem: DispatchWorkItem?
    private var isHiddenState: Bool = false
    private var lastPanelSize: CGSize = .zero

    private var currentPanelMetrics: PetHUDCapsuleMetrics {
        model.currentMetrics()
    }

    private var currentPanelSize: CGSize {
        let m = currentPanelMetrics
        return CGSize(width: m.panelWidth, height: m.panelHeight)
    }

    var onSnooze15m: (() -> Void)?
    var onResumeHandoffTapped: ((ResumeHandoffCard) -> Void)?
    var onResumeHandoffDismissed: ((ResumeHandoffCard, String) -> Void)?
    var onSceneNudgeAccepted: ((WorkspaceSceneNudge) -> Void)?
    var onSceneNudgeDismissed: ((WorkspaceSceneNudge, String) -> Void)?
    var onToggleDND: (() -> Void)?
    var onOpenTagEditor: (() -> Void)?
    var onOpenCycleIntention: (() -> Void)?
    var onDismissCycleIntention: (() -> Void)?
    var isCycleIntentionOverlayVisible: (() -> Bool)?
    var lastOverlayExternalDismissAt: (() -> TimeInterval?)?
    var shouldSuppressHoverPopover: (() -> Bool)?
    var onOpenPreferences: (() -> Void)?
    var onPositionChanged: ((CGPoint) -> Void)?

    private var lastOpenedOverlayBySingleTapAt: TimeInterval?

    deinit {
        bubbleTimer?.invalidate()
        handoffTimer?.invalidate()
        sceneNudgeTimer?.invalidate()
        hoverShowWorkItem?.cancel()
        moveSaveWorkItem?.cancel()
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
        hoverPanel?.orderOut(nil)
    }

    /// Lightweight optional metadata setter for Memory Hub authoritative task context.
    func setTaskMetadata(_ metadata: PetHUDTaskMetadata?) {
        let normalized = (metadata?.isEmpty == true) ? nil : metadata
        guard model.taskMetadata != normalized else { return }
        model.taskMetadata = normalized
        refreshHoverPopoverIfVisible()
    }

    /// Convenience overload accepting a Memory Hub active task candidate directly.
    func setTaskMetadata(from candidate: MemoryHubTaskCandidate?) {
        setTaskMetadata(candidate.map { PetHUDTaskMetadata(from: $0) })
    }

    /// Synchronizes cycle-opening intention & subtle drift state while keeping adaptive capsule width and hover fresh.
    func updateCycleIntentionState(
        lockedLabel: String?,
        fullLabels: [String],
        isAwaiting: Bool
    ) {
        var needsLayoutSync = false
        var needsHoverRefresh = false
        if model.lockedIntentionLabel != lockedLabel {
            model.lockedIntentionLabel = lockedLabel
            needsLayoutSync = true
            needsHoverRefresh = true
        }
        if model.lockedIntentionFullLabels != fullLabels {
            model.lockedIntentionFullLabels = fullLabels
            needsHoverRefresh = true
        }
        if model.isAwaitingIntention != isAwaiting {
            model.isAwaitingIntention = isAwaiting
            needsLayoutSync = true
            needsHoverRefresh = true
        }
        if needsLayoutSync {
            syncPanelLayoutIfNeeded()
        }
        if needsHoverRefresh {
            refreshHoverPopoverIfVisible()
        }
    }

    func updateCycleIntentionDrift(isDrifting: Bool, hint: String?) {
        var needsLayoutSync = false
        if model.isIntentionDrifting != isDrifting {
            model.isIntentionDrifting = isDrifting
            needsLayoutSync = true
        }
        if model.intentionDriftHint != hint {
            model.intentionDriftHint = hint
            needsLayoutSync = true
        }
        if needsLayoutSync {
            syncPanelLayoutIfNeeded()
        }
    }

    /// Backward-compatible unified state updater; all parameters are optional with defaults.
    func update(
        mood: PetMood? = nil,
        countdownText: String? = nil,
        remainingFraction: Double? = nil,
        statusLabel: String? = nil,
        taskTag: String? = nil,
        todayFullFocusCycles: Int? = nil,
        manualDND: Bool? = nil,
        showWarningSnooze: Bool? = nil,
        isElapsedTime: Bool? = nil,
        taskMetadata: PetHUDTaskMetadata? = nil,
        updateTaskMetadata: Bool = false
    ) {
        var needsLayoutSync = false
        var needsHoverRefresh = false

        if let mood, model.mood != mood {
            model.mood = mood
            needsHoverRefresh = true
        }
        if let countdownText, model.countdownText != countdownText {
            model.countdownText = countdownText
            needsHoverRefresh = true
        }
        if let remainingFraction, abs(model.remainingFraction - remainingFraction) > 0.0005 {
            model.remainingFraction = remainingFraction
        }
        if let statusLabel, model.statusLabel != statusLabel {
            model.statusLabel = statusLabel
            needsLayoutSync = true
            needsHoverRefresh = true
        }
        if let taskTag, model.taskTag != taskTag {
            model.taskTag = taskTag
            needsLayoutSync = true
            needsHoverRefresh = true
        }
        if let todayFullFocusCycles, model.todayFullFocusCycles != todayFullFocusCycles {
            model.todayFullFocusCycles = todayFullFocusCycles
            needsHoverRefresh = true
        }
        if let manualDND, model.manualDND != manualDND {
            model.manualDND = manualDND
        }
        if let showWarningSnooze, model.showWarningSnooze != showWarningSnooze {
            model.showWarningSnooze = showWarningSnooze
            needsLayoutSync = true
        }
        if let isElapsedTime, model.isElapsedTime != isElapsedTime {
            model.isElapsedTime = isElapsedTime
            needsHoverRefresh = true
        }
        if updateTaskMetadata {
            let normalized = (taskMetadata?.isEmpty == true) ? nil : taskMetadata
            if model.taskMetadata != normalized {
                model.taskMetadata = normalized
                needsHoverRefresh = true
            }
        }

        if needsLayoutSync {
            syncPanelLayoutIfNeeded()
        }
        if needsHoverRefresh {
            refreshHoverPopoverIfVisible()
        }
    }

    func show(savedOrigin: CGPoint?) {
        if let panel {
            if !panel.isVisible && !isHiddenState {
                panel.orderFrontRegardless()
            }
            return
        }
        let metrics = currentPanelMetrics
        let size = CGSize(width: metrics.panelWidth, height: metrics.panelHeight)
        lastPanelSize = size
        let view = makeView(size: size)
        let hosting = DraggablePetHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.mainCardWidth = CGFloat(metrics.capsuleWidth)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.shouldPassClickToSwiftUI = { [weak self] localPoint in
            guard let self else { return false }
            let hasInteractiveUpperCard = self.model.showWarningSnooze
                || self.model.resumeHandoffCard != nil
                || self.model.sceneNudge != nil
            return hasInteractiveUpperCard && localPoint.y > 96
        }
        hosting.onCapsuleTapped = { [weak self] in
            guard let self, self.model.isAwaitingIntention else { return }
            if self.isCycleIntentionOverlayVisible?() == true {
                return
            }
            self.hideHoverPopover(animated: false)
            self.lastOpenedOverlayBySingleTapAt = ProcessInfo.processInfo.systemUptime
            self.onOpenCycleIntention?()
        }
        hosting.onCapsuleDoubleClicked = { [weak self] in
            self?.handleCapsuleDoubleClicked()
        }
        hosting.buildContextMenu = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }
        hosting.onMainCardHoverChanged = { [weak self] hovering in
            self?.handleMainCardHoverChanged(hovering)
        }
        hosting.onInteractionStarted = { [weak self] in
            self?.hideHoverPopover(animated: false)
        }
        hosting.onDragStateChanged = { [weak self] active in
            self?.isDraggingPanel = active
            if active {
                self?.hideHoverPopover(animated: false)
            }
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
        isProgrammaticFrameUpdate = true
        p.setFrame(NSRect(origin: safeOrigin, size: size), display: true)
        isProgrammaticFrameUpdate = false

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: p,
            queue: .main
        ) { [weak self, weak p] _ in
            guard let self, let origin = p?.frame.origin else { return }
            if self.isProgrammaticFrameUpdate {
                return
            }
            self.hideHoverPopover(animated: false)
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

    /// Keep panel tight around the adaptive clock capsule when idle, and expand smoothly for wider tags or upper cards.
    func syncPanelLayoutIfNeeded() {
        guard let panel, let hostingView else { return }
        let metrics = currentPanelMetrics
        let newSize = CGSize(width: metrics.panelWidth, height: metrics.panelHeight)
        hostingView.mainCardWidth = CGFloat(metrics.capsuleWidth)

        guard abs(newSize.width - lastPanelSize.width) > 0.5 || abs(newSize.height - lastPanelSize.height) > 0.5 else {
            return
        }
        lastPanelSize = newSize
        let oldFrame = panel.frame
        let oldRect = WMRect(
            x: Int(round(oldFrame.origin.x)),
            y: Int(round(oldFrame.origin.y)),
            w: Int(round(oldFrame.size.width)),
            h: Int(round(oldFrame.size.height))
        )
        let (vfs, primaryRect) = currentScreenVisibleFrames()
        let clamped: CGPoint
        if let primaryRect {
            let safe = PetHUDAdaptiveLayout.resizedPanelOrigin(
                oldFrame: oldRect,
                newSize: (w: Int(round(newSize.width)), h: Int(round(newSize.height))),
                visibleFrames: vfs,
                primaryFrame: primaryRect
            )
            clamped = CGPoint(x: safe.x, y: safe.y)
        } else {
            clamped = CGPoint(x: oldFrame.maxX - newSize.width, y: oldFrame.minY)
        }

        isProgrammaticFrameUpdate = true
        hostingView.rootView = makeView(size: newSize)
        hostingView.frame = NSRect(origin: .zero, size: newSize)
        panel.setFrame(NSRect(origin: clamped, size: newSize), display: true)
        isProgrammaticFrameUpdate = false

        if isHoverPopoverVisible {
            refreshHoverPopoverIfVisible()
        }
    }

    private func makeView(size: CGSize) -> PetHUDView {
        PetHUDView(
            model: model,
            panelWidth: size.width,
            panelHeight: size.height,
            onSnooze15m: { [weak self] in
                self?.hideHoverPopover(animated: false)
                self?.onSnooze15m?()
            },
            onResumeHandoffTapped: { [weak self] card in
                self?.hideHoverPopover(animated: false)
                self?.handleResumeHandoffTapped(card)
            },
            onResumeHandoffDismissed: { [weak self] card in
                self?.hideHoverPopover(animated: false)
                self?.dismissResumeHandoff(reason: "dismissed", notify: true, expectedCard: card)
            },
            onSceneNudgeAccepted: { [weak self] nudge in
                self?.hideHoverPopover(animated: false)
                self?.handleSceneNudgeAccepted(nudge)
            },
            onSceneNudgeDismissed: { [weak self] nudge in
                self?.hideHoverPopover(animated: false)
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
        hideHoverPopover(animated: false)
        let menu = NSMenu()
        let intentionItem = NSMenuItem(title: "今日任务排期与优先级 (⌃⌥P)…", action: #selector(handleOpenCycleIntention), keyEquivalent: "")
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

    @objc private func handleOpenCycleIntention() {
        hideHoverPopover(animated: false)
        onOpenCycleIntention?()
    }

    private func handleCapsuleDoubleClicked() {
        hideHoverPopover(animated: false)
        hostingView?.resetHoverState()
        let now = ProcessInfo.processInfo.systemUptime
        let decision = PetHUDTaskBoardTogglePolicy.decideDoubleClickToggle(
            isOverlayCurrentlyPresented: isCycleIntentionOverlayVisible?() ?? false,
            now: now,
            lastOpenedByPetSingleTapAt: lastOpenedOverlayBySingleTapAt,
            lastDismissedExternallyAt: lastOverlayExternalDismissAt?()
        )
        switch decision {
        case .open:
            lastOpenedOverlayBySingleTapAt = nil
            onOpenCycleIntention?()
        case .dismiss:
            lastOpenedOverlayBySingleTapAt = nil
            onDismissCycleIntention?()
        case .keepOpenFromRecentSingleTap, .ignoreRecentDismissFlicker:
            break
        }
    }

    @objc private func handleOpenTagEditor() {
        hideHoverPopover(animated: false)
        onOpenTagEditor?()
    }

    @objc private func handleToggleDND() {
        hideHoverPopover(animated: false)
        onToggleDND?()
    }

    @objc private func handleOpenPreferences() {
        hideHoverPopover(animated: false)
        onOpenPreferences?()
    }

    /// Re-clamp pet position onto a connected display when monitors are plugged/unplugged.
    func reconcileScreenBounds() {
        guard let panel else { return }
        hideHoverPopover(animated: false)
        let cur = panel.frame.origin
        let safe = computeSafeOrigin(cur, panelSize: currentPanelSize)
        if abs(safe.x - cur.x) > 1 || abs(safe.y - cur.y) > 1 {
            isProgrammaticFrameUpdate = true
            panel.setFrameOrigin(safe)
            isProgrammaticFrameUpdate = false
        }
    }

    private func currentScreenVisibleFrames() -> (frames: [WMRect], primary: WMRect?) {
        let screens = NSScreen.screens
        guard let primary = screens.first else {
            return ([], nil)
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
        return (vfs, primaryRect)
    }

    private func computeSafeOrigin(_ origin: CGPoint?, panelSize: CGSize) -> CGPoint {
        let (vfs, primaryRect) = currentScreenVisibleFrames()
        guard let primaryRect else {
            return origin ?? CGPoint(x: 100, y: 100)
        }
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
            hideHoverPopover(animated: false)
            hostingView?.resetHoverState()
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
        hideHoverPopover(animated: false)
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
        hideHoverPopover(animated: false)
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

    // MARK: - Focus-Free Hover Detail Popover Panel

    /// Refreshes hover popover text and position when live countdown/metadata updates during hover.
    func refreshHoverPopoverIfVisible() {
        if shouldSuppressHoverPopover?() == true {
            hideHoverPopover(animated: false)
            return
        }
        guard isHoverPopoverVisible,
              let panel,
              panel.isVisible,
              !isHiddenState,
              !isDraggingPanel else {
            return
        }
        guard isMouseCurrentlyOverMainCard() else {
            hideHoverPopover(animated: true)
            return
        }
        updateHoverPopoverContentAndFrame(reposition: true)
    }

    private func handleMainCardHoverChanged(_ hovering: Bool) {
        hoverShowWorkItem?.cancel()
        hoverShowWorkItem = nil

        guard hovering else {
            hideHoverPopover(animated: true)
            return
        }
        if shouldSuppressHoverPopover?() == true {
            hideHoverPopover(animated: false)
            return
        }
        guard !isHiddenState, !isDraggingPanel, panel?.isVisible == true else {
            return
        }
        if isHoverPopoverVisible {
            refreshHoverPopoverIfVisible()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.presentHoverPopoverIfStillHovering()
        }
        hoverShowWorkItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + PetHUDHoverLayout.hoverShowDelaySeconds,
            execute: work
        )
    }

    private func isMouseCurrentlyOverMainCard() -> Bool {
        guard let panel, let hostingView, panel.isVisible else { return false }
        let localRect = hostingView.mainCardLocalRect()
        let screenRect = NSRect(
            x: panel.frame.origin.x + localRect.origin.x,
            y: panel.frame.origin.y + localRect.origin.y,
            width: localRect.size.width,
            height: localRect.size.height
        )
        return screenRect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func ensureHoverPanel(content: PetHUDHoverContent, targetWidth: CGFloat) -> NonActivatingHoverPanel {
        if let hoverPanel, let hoverModel {
            hoverModel.content = content
            hoverModel.accentColor = model.accentColor
            hoverModel.targetWidth = targetWidth
            return hoverPanel
        }

        let hm = PetHUDHoverModel(
            content: content,
            accentColor: model.accentColor,
            targetWidth: targetWidth
        )
        let hv = NSHostingView(rootView: PetHUDHoverDetailView(hoverModel: hm))
        hv.sizingOptions = []

        let p = NonActivatingHoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: targetWidth + PetHUDHoverDetailView.shadowInset * 2, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = hv
        p.alphaValue = 0

        self.hoverModel = hm
        self.hoverHostingView = hv
        self.hoverPanel = p
        return p
    }

    private func computeHoverAnchorRect() -> WMRect? {
        guard let panel, let hostingView else { return nil }
        let mainRect = hostingView.mainCardLocalRect()
        let hasUpperOverlay = (model.bubbleText != nil)
            || model.showWarningSnooze
            || (model.resumeHandoffCard != nil)
            || (model.sceneNudge != nil)

        if hasUpperOverlay {
            // Avoid overlapping visible upper bubble/handoff/snooze/nudge cards.
            return WMRect(
                x: Int(round(panel.frame.origin.x + 8)),
                y: Int(round(panel.frame.origin.y + mainRect.origin.y)),
                w: max(120, Int(round(panel.frame.size.width - 16))),
                h: max(88, Int(round(panel.frame.size.height - 12)))
            )
        }
        return WMRect(
            x: Int(round(panel.frame.origin.x + mainRect.origin.x)),
            y: Int(round(panel.frame.origin.y + mainRect.origin.y)),
            w: max(120, Int(round(mainRect.size.width))),
            h: max(80, Int(round(mainRect.size.height)))
        )
    }

    @discardableResult
    private func updateHoverPopoverContentAndFrame(reposition: Bool) -> NonActivatingHoverPanel? {
        guard let anchorRect = computeHoverAnchorRect() else { return nil }
        let content = model.makeHoverContent()
        let estimated = PetHUDHoverLayout.estimatedPopoverSize(for: content)
        let cardWidth = CGFloat(estimated.w)
        let hp = ensureHoverPanel(content: content, targetWidth: cardWidth)

        if let hoverHostingView {
            hoverHostingView.layoutSubtreeIfNeeded()
        }
        let inset = PetHUDHoverDetailView.shadowInset
        let measuredHeight = hoverHostingView?.fittingSize.height ?? 0
        let totalWidth = Int(ceil(cardWidth + inset * 2))
        let totalHeight = max(
            estimated.h + Int(ceil(inset * 2)),
            Int(ceil(measuredHeight))
        )

        if reposition {
            let (vfs, primaryRect) = currentScreenVisibleFrames()
            let placement: PetHUDHoverPlacement
            if let primaryRect {
                placement = PetHUDHoverLayout.computePlacement(
                    anchorRect: anchorRect,
                    popoverSize: (w: totalWidth, h: totalHeight),
                    visibleFrames: vfs,
                    primaryFrame: primaryRect,
                    gap: max(2, PetHUDHoverLayout.defaultGap - Int(inset))
                )
            } else {
                placement = PetHUDHoverPlacement(
                    frame: WMRect(
                        x: anchorRect.centerX - totalWidth / 2,
                        y: anchorRect.maxY + 2,
                        w: totalWidth,
                        h: totalHeight
                    ),
                    edge: .above
                )
            }
            let targetFrame = NSRect(
                x: placement.frame.x,
                y: placement.frame.y,
                width: placement.frame.w,
                height: placement.frame.h
            )
            hoverHostingView?.frame = NSRect(origin: .zero, size: targetFrame.size)
            hp.setFrame(targetFrame, display: true)
        }
        return hp
    }

    private func presentHoverPopoverIfStillHovering() {
        guard !isHiddenState,
              !isDraggingPanel,
              shouldSuppressHoverPopover?() != true,
              panel?.isVisible == true,
              isMouseCurrentlyOverMainCard() else {
            return
        }
        guard let hp = updateHoverPopoverContentAndFrame(reposition: true) else { return }

        hoverAnimationToken &+= 1
        isHoverPopoverVisible = true
        hp.alphaValue = 0
        hp.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hp.animator().alphaValue = 1.0
        }
    }

    func hideHoverPopover(animated: Bool) {
        hoverShowWorkItem?.cancel()
        hoverShowWorkItem = nil
        hoverAnimationToken &+= 1
        let token = hoverAnimationToken
        isHoverPopoverVisible = false

        guard let hp = hoverPanel else { return }
        if !animated || !hp.isVisible {
            hp.alphaValue = 0
            hp.orderOut(nil)
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.11
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            hp.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak hp] in
            DispatchQueue.main.async {
                guard let self, let hp, self.hoverAnimationToken == token else { return }
                hp.orderOut(nil)
            }
        })
    }
}
