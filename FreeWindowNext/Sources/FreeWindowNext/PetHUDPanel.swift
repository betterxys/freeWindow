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

    var coreKind: SnoopyPetMoodKind {
        switch self {
        case .focused: return .focused
        case .warning15s: return .warning15s
        case .breaking: return .breaking
        case .postBreakBuffer: return .postBreakBuffer
        case .commsMode: return .commsMode
        case .meetingPaused: return .meetingPaused
        case .awayPaused: return .awayPaused
        case .postureAlert: return .postureAlert
        }
    }
}

final class PetHUDModel: ObservableObject {
    @Published var mood: PetMood = .focused
    @Published var isInFlowGrace: Bool = false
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

    // Dynamic Snoopy sprite playback & interactive FX states (never trigger NSWindow resize)
    @Published var spriteState: SnoopySpriteState = .focused
    @Published var spriteFrameIndex: Int = 0
    @Published var fxTick: Int = 0
    @Published var isDraggingVisual: Bool = false
    @Published var isPettingActive: Bool = false
    @Published var isRestoredCelebrating: Bool = false
    @Published var isSceneNudgeAnimating: Bool = false
    @Published var restoredMiniWindowsConverged: Bool = false
    @Published var presentationDecision: SnoopyPetPresentationDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot())

    var dialPalette: SnoopyWatchDialPalette {
        SnoopyWatchDialTheme.resolve(
            mood: mood.coreKind,
            isInFlowGrace: isInFlowGrace,
            spriteState: spriteState,
            isSubtleDriftHint: presentationDecision.isSubtleDriftHint
        )
    }

    var accentColor: Color {
        dialPalette.badgeStrokeColor.swiftUIColor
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

    func currentPanelSize() -> CGSize {
        let sz = SnoopyPetPanelLayout.panelSize(
            hasBubble: bubbleText != nil,
            hasSnooze: showWarningSnooze,
            hasHandoff: resumeHandoffCard != nil,
            hasSceneNudge: sceneNudge != nil
        )
        return CGSize(width: sz.width, height: sz.height)
    }

    var hasInteractiveUpperOverlay: Bool {
        showWarningSnooze || resumeHandoffCard != nil || sceneNudge != nil
    }

    var hasAnyUpperOverlay: Bool {
        bubbleText != nil || hasInteractiveUpperOverlay
    }
}

/// Tiny decorative macOS window tile orbiting Snoopy when windows are scattered,
/// then converging into a tidy 2x2 grid during the 2.5s restored tap-dance celebration.
private struct MiniFloatingWindowTile: View {
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Circle().fill(Color(red: 1.0, green: 0.38, blue: 0.35)).frame(width: 2.6, height: 2.6)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.25)).frame(width: 2.6, height: 2.6)
                Circle().fill(Color(red: 0.24, green: 0.80, blue: 0.40)).frame(width: 2.6, height: 2.6)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 3)
            .frame(height: 5.5)
            .background(Color(red: 0.16, green: 0.20, blue: 0.28).opacity(0.95))

            VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(accent.opacity(0.75))
                    .frame(width: 11, height: 2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 14, height: 1.8)
            }
            .padding(.horizontal, 3)
            .padding(.top, 2.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.11, green: 0.15, blue: 0.22).opacity(0.92))
        }
        .frame(width: 22, height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .stroke(Color.white.opacity(0.55), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.32), radius: 2.5, y: 1)
    }
}

private extension SnoopyWatchDialRGB {
    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue)
    }
}

/// Classic remaining-time pie sector starting from 12 o'clock (-90 deg) and sweeping clockwise.
private struct WatchDialPieSectorShape: Shape {
    var fraction: Double

    func path(in rect: CGRect) -> Path {
        let clamped = SnoopyWatchDialGeometry.clampedFraction(fraction)
        var path = Path()
        guard SnoopyWatchDialGeometry.hasVisibleSector(remainingFraction: clamped) else {
            return path
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2.0
        if SnoopyWatchDialGeometry.isFullCircle(remainingFraction: clamped) {
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            return path
        }
        let startDeg = SnoopyWatchDialGeometry.startAngleDegrees
        let endDeg = SnoopyWatchDialGeometry.sectorEndAngleDegrees(remainingFraction: clamped)
        path.move(to: center)
        // In SwiftUI screen coordinates (y downward), clockwise: false sweeps visually clockwise (12 -> 3 -> 6 -> 9).
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(startDeg),
            endAngle: .degrees(endDeg),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Scheme A ("史努比漫画表盘"): cream comic watch dial + 12 crisp hour ticks + classic remaining pie sector
/// + Retina Snoopy seated in the lower-middle dial with subtle depth breakout + 6-o'clock embedded countdown badge.
private struct SnoopyPetStageView: View {
    @ObservedObject var model: PetHUDModel
    let spriteCache: SnoopySpriteCache

    private static let hourTicks: [SnoopyWatchDialTickMark] = SnoopyWatchDialGeometry.twelveHourTicks(
        centerX: Double(SnoopyPetPanelLayout.watchDialDiameter / 2.0),
        centerY: Double(SnoopyPetPanelLayout.watchDialDiameter / 2.0),
        ringRadius: Double(SnoopyPetPanelLayout.watchTickRingRadius)
    )

    private var currentFrameImage: NSImage? {
        let decision = model.presentationDecision
        let frameIndex = decision.shouldAnimate ? model.spriteFrameIndex : decision.staticFrameIndex
        return spriteCache.frame(for: model.spriteState, index: frameIndex)
    }

    private var timerDisplayText: String {
        if model.isAwaitingIntention {
            return "选焦点"
        }
        return model.countdownText
    }

    private var progressFraction: Double {
        SnoopyWatchDialGeometry.clampedFraction(model.remainingFraction)
    }

    private var phaseAngle: Double {
        Double(model.fxTick % 8) * (.pi / 4.0)
    }

    var body: some View {
        let decision = model.presentationDecision
        let palette = model.dialPalette
        let sectorColor = palette.sectorColor.swiftUIColor
        let badgeStroke = palette.badgeStrokeColor.swiftUIColor
        let dialCenter = CGPoint(x: SnoopyPetPanelLayout.watchDialCenterX, y: SnoopyPetPanelLayout.watchDialCenterY)
        let spriteY = SnoopyPetPanelLayout.spriteCenterY(for: model.spriteState) + (model.isDraggingVisual ? -5 : 0)

        ZStack {
            // 1. Cream comic watch dial + classic pie countdown + 12 crisp hour dots
            watchDialFaceView(sectorColor: sectorColor)
                .position(dialCenter)

            // 2. High-DPI Retina Snoopy sprite seated inside lower-middle dial with subtle ear breakout depth
            if let img = currentFrameImage {
                Image(nsImage: img)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: SnoopyPetPanelLayout.spriteRenderSize,
                        height: SnoopyPetPanelLayout.spriteRenderSize
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 1.6, x: 0, y: 1.0)
                    .position(x: dialCenter.x, y: spriteY)
            } else {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 36))
                    .foregroundColor(sectorColor)
                    .position(x: dialCenter.x, y: spriteY)
            }

            // 3. Scattered orbiting mini-windows OR tidy 2x2 converged grid on restore celebration
            if decision.showScatteredMiniWindows || decision.showConvergedMiniWindows {
                miniWindowsOverlay(
                    converged: decision.showConvergedMiniWindows && model.restoredMiniWindowsConverged,
                    accent: badgeStroke
                )
                .position(dialCenter)
            }

            // 4. Tap-dance musical notes (♪ ♫) during 2.5s restored celebration
            if decision.showRestoredNotes {
                restoredMusicNotesOverlay(accent: badgeStroke)
                    .position(dialCenter)
            }

            // 5. Gentle drifting Zzz during active breaks
            if decision.showSleepZzz {
                sleepZzzOverlay()
                    .position(dialCenter)
            }

            // 6. Rising heart FX when user pets Snoopy
            if decision.showPetHeart {
                petHeartOverlay()
                    .position(dialCenter)
            }

            // 7. Compact high-contrast 6-o'clock embedded countdown badge
            countdownBadgeView(strokeColor: badgeStroke, decision: decision)
                .position(x: dialCenter.x, y: SnoopyPetPanelLayout.timerBadgeCenterY)
        }
        .frame(width: SnoopyPetPanelLayout.stageWidth, height: SnoopyPetPanelLayout.stageHeight)
        .help(model.canonicalTaskTitle ?? model.taskTag)
    }

    @ViewBuilder
    private func watchDialFaceView(sectorColor: Color) -> some View {
        let dialSize = SnoopyPetPanelLayout.watchDialDiameter
        let pieSize = SnoopyPetPanelLayout.watchPieDiameter
        let faceColor = SnoopyWatchDialTheme.dialCreamFace.swiftUIColor
        let trackColor = SnoopyWatchDialTheme.dialPieTrack.swiftUIColor
        let inkColor = SnoopyWatchDialTheme.dialInkBlack.swiftUIColor

        ZStack {
            // Outer cream comic bezel with subtle bright halo (crisp on dark wallpapers) + soft drop shadow (crisp on light wallpapers)
            Circle()
                .fill(faceColor)
                .frame(width: dialSize, height: dialSize)
                .shadow(color: Color.white.opacity(0.28), radius: 2.2, x: 0, y: 0)
                .shadow(color: Color.black.opacity(model.isDraggingVisual ? 0.34 : 0.24), radius: model.isDraggingVisual ? 7.0 : 4.8, x: 0, y: model.isDraggingVisual ? 4.5 : 2.2)

            // Inner classic pie track + clockwise remaining sector from 12 o'clock
            Circle()
                .fill(trackColor)
                .frame(width: pieSize, height: pieSize)

            WatchDialPieSectorShape(fraction: progressFraction)
                .fill(sectorColor)
                .frame(width: pieSize, height: pieSize)

            // Inner pie ink outline
            Circle()
                .stroke(inkColor, lineWidth: SnoopyPetPanelLayout.watchInnerStrokeWidth)
                .frame(width: pieSize, height: pieSize)

            // 12 crisp comic hour tick dots (12 / 3 / 6 / 9 emphasized)
            ForEach(Self.hourTicks, id: \.index) { tick in
                Circle()
                    .fill(inkColor)
                    .frame(width: CGFloat(tick.radius * 2.0), height: CGFloat(tick.radius * 2.0))
                    .position(x: CGFloat(tick.x), y: CGFloat(tick.y))
            }

            // Bold outer comic ink outline
            Circle()
                .stroke(inkColor, lineWidth: SnoopyPetPanelLayout.watchOuterStrokeWidth)
                .frame(width: dialSize, height: dialSize)
        }
        .frame(width: dialSize, height: dialSize)
    }

    @ViewBuilder
    private func miniWindowsOverlay(converged: Bool, accent: Color) -> some View {
        let wobble = sin(phaseAngle)
        let wobbleCos = cos(phaseAngle)

        // 4 scattered coordinates orbiting outside the watch bezel -> neatly snapped 2x2 grid on restore
        let scatteredOffsets: [(CGFloat, CGFloat, Double)] = [
            (-64 + CGFloat(wobble * 2.5), -32 + CGFloat(wobbleCos * 2.2), -11 + wobble * 4),
            (64 + CGFloat(wobbleCos * 2.5), -34 - CGFloat(wobble * 2.2), 10 - wobble * 4),
            (-65 - CGFloat(wobbleCos * 2.2), 20 + CGFloat(wobble * 2.2), 8 + wobbleCos * 4),
            (65 + CGFloat(wobble * 2.2), 22 - CGFloat(wobbleCos * 2.2), -9 - wobbleCos * 4)
        ]
        let convergedOffsets: [(CGFloat, CGFloat, Double)] = [
            (36, -48, 0),
            (60, -48, 0),
            (36, -30, 0),
            (60, -30, 0)
        ]

        ZStack {
            ForEach(0..<4, id: \.self) { idx in
                let target = converged ? convergedOffsets[idx] : scatteredOffsets[idx]
                MiniFloatingWindowTile(accent: accent)
                    .rotationEffect(.degrees(target.2))
                    .scaleEffect(converged ? 0.84 : 0.96)
                    .offset(x: target.0, y: target.1)
                    .opacity(converged ? 0.94 : 0.98)
                    .animation(.spring(response: 0.42, dampingFraction: 0.78), value: converged)
            }
        }
    }

    @ViewBuilder
    private func restoredMusicNotesOverlay(accent: Color) -> some View {
        let step = model.fxTick % 4
        let liftA = CGFloat(step) * 2.6
        let liftB = CGFloat((step + 2) % 4) * 2.6
        ZStack {
            Text("♪")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(accent)
                .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                .offset(x: -54 + CGFloat(step % 2 == 0 ? -2 : 2), y: -40 - liftA)
                .opacity(step == 3 ? 0.55 : 0.96)

            Text("♫")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(Color(red: 1.0, green: 0.82, blue: 0.30))
                .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                .offset(x: 52 + CGFloat(step % 2 == 0 ? 2 : -2), y: -36 - liftB)
                .opacity((step + 2) % 4 == 3 ? 0.55 : 0.96)
        }
    }

    @ViewBuilder
    private func sleepZzzOverlay() -> some View {
        let step = model.fxTick % 4
        let drift = CGFloat(step) * 2.4
        ZStack {
            Text("z")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundColor(Color(red: 0.78, green: 0.88, blue: 1.0))
                .shadow(color: Color.black.opacity(0.55), radius: 2, y: 1)
                .offset(x: 34 + drift * 0.4, y: -40 - drift * 0.6)
                .opacity(0.78)

            Text("Z")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundColor(Color.white.opacity(0.95))
                .shadow(color: Color.black.opacity(0.55), radius: 2, y: 1)
                .offset(x: 44 + drift * 0.6, y: -50 - drift * 0.8)
                .opacity(step == 3 ? 0.45 : 0.92)
        }
    }

    @ViewBuilder
    private func petHeartOverlay() -> some View {
        let step = model.fxTick % 4
        let lift = CGFloat(step) * 3.2
        ZStack {
            if let heart = spriteCache.heartImage {
                Image(nsImage: heart)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                    .offset(x: 38, y: -42 - lift)
                    .scaleEffect(1.0 + CGFloat(step % 2) * 0.08)

                Image(nsImage: heart)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 15, height: 15)
                    .opacity(0.88)
                    .offset(x: -38, y: -36 - lift * 0.75)
            } else {
                Image(systemName: "heart.fill")
                    .font(.system(size: 14))
                    .foregroundColor(Color(red: 0.98, green: 0.36, blue: 0.48))
                    .offset(x: 36, y: -42 - lift)
            }
        }
    }

    @ViewBuilder
    private func countdownBadgeView(strokeColor: Color, decision: SnoopyPetPresentationDecision) -> some View {
        let badgeWidth = model.isAwaitingIntention
            ? SnoopyPetPanelLayout.timerBadgeAwaitingWidth
            : SnoopyPetPanelLayout.timerBadgeWidth
        let fontSize: CGFloat = model.isAwaitingIntention ? 14.5 : 17.5

        Text(timerDisplayText)
            .font(.system(size: fontSize, weight: .heavy, design: .monospaced))
            .monospacedDigit()
            .foregroundColor(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .frame(width: badgeWidth, height: SnoopyPetPanelLayout.timerBadgeHeight, alignment: .center)
            .background(SnoopyWatchDialTheme.badgeBackground.swiftUIColor.opacity(0.96))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(
                        strokeColor.opacity(0.98),
                        lineWidth: SnoopyPetPanelLayout.timerBadgeStrokeWidth
                    )
            )
            .shadow(color: Color.black.opacity(0.32), radius: 4, x: 0, y: 2)
    }
}

private struct PetHUDView: View {
    @ObservedObject var model: PetHUDModel
    let spriteCache: SnoopySpriteCache
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    let onSnooze15m: () -> Void
    let onBreakNow: () -> Void
    let onResumeHandoffTapped: (ResumeHandoffCard) -> Void
    let onResumeHandoffDismissed: (ResumeHandoffCard) -> Void
    let onSceneNudgeAccepted: (WorkspaceSceneNudge) -> Void
    let onSceneNudgeDismissed: (WorkspaceSceneNudge) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Spacer(minLength: 0)

            if let bubble = model.bubbleText {
                Text(bubble)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.92))
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.26), radius: 4, y: 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: panelWidth - 16, alignment: .trailing)
            }

            if model.showWarningSnooze {
                VStack(spacing: 6) {
                    Text("即将休息（\(model.countdownText)）")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                    HStack(spacing: 6) {
                        Button(action: onSnooze15m) {
                            Text("推迟 15 分")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white)
                                .foregroundColor(Color(red: 0.86, green: 0.40, blue: 0.08))
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)

                        Button(action: onBreakNow) {
                            Text("立即休息")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.20))
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(red: 0.90, green: 0.46, blue: 0.12).opacity(0.95))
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text(card.headline)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.95))
                                .lineLimit(2)
                                .lineSpacing(1.8)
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
                            Color(red: 0.08, green: 0.12, blue: 0.19).opacity(0.95),
                            Color(red: 0.11, green: 0.17, blue: 0.25).opacity(0.95)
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
            } else if let nudge = model.sceneNudge {
                // Lightweight scattered-window nudge pill with direct "归位 / 忽略" actions
                VStack(alignment: .leading, spacing: 6) {
                    Text(nudge.message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Button(action: { onSceneNudgeAccepted(nudge) }) {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("归位")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.36, green: 0.72, blue: 1.0))
                            .foregroundColor(Color(red: 0.04, green: 0.11, blue: 0.18))
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)

                        Button(action: { onSceneNudgeDismissed(nudge) }) {
                            Text("忽略")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.12))
                                .foregroundColor(.white.opacity(0.80))
                                .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: panelWidth - 16, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.11, blue: 0.18).opacity(0.94),
                            Color(red: 0.10, green: 0.15, blue: 0.24).opacity(0.94)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.50), lineWidth: 1.0)
                )
                .shadow(color: Color.black.opacity(0.28), radius: 6, y: 2)
            }

            // Frameless transparent Snoopy character stage + lightweight timer pill
            SnoopyPetStageView(model: model, spriteCache: spriteCache)
        }
        .padding(.horizontal, SnoopyPetPanelLayout.horizontalInset)
        .padding(.vertical, SnoopyPetPanelLayout.verticalInset)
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

/// Custom NSHostingView supporting transparent hit-testing, effortless dragging with lift-up animation,
/// zero-delay double-click to toggle task board, single-tap petting, right-click context menu, and hover tracking.
private final class DraggablePetHostingView: NSHostingView<PetHUDView> {
    var shouldPassClickToSwiftUI: ((NSPoint) -> Bool)?
    var hasActiveUpperOverlay: (() -> Bool)?
    var onCapsuleTapped: (() -> Void)?
    var onCapsuleDoubleClicked: (() -> Void)?
    var buildContextMenu: (() -> NSMenu)?
    var onMainCardHoverChanged: ((Bool) -> Void)?
    var onInteractionStarted: (() -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?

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
        SnoopyPetPanelLayout.petStageLocalRect(panelWidth: bounds.width, panelHeight: bounds.height)
    }

    /// Pass clicks through transparent empty margins when an expanded upper overlay is shown.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPt = superview != nil ? convert(point, from: superview) : point
        if mainCardLocalRect().contains(localPt) {
            return super.hitTest(point) ?? self
        }
        if hasActiveUpperOverlay?() == true && localPt.y >= SnoopyPetPanelLayout.upperCardMinY - 4 {
            return super.hitTest(point)
        }
        return nil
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
    let spriteCache = SnoopySpriteCache.shared

    private var panel: NonActivatingPetPanel?
    private var hostingView: DraggablePetHostingView?
    private var hoverPanel: NonActivatingHoverPanel?
    private var hoverHostingView: NSHostingView<PetHUDHoverDetailView>?
    private var hoverModel: PetHUDHoverModel?
    private var hoverShowWorkItem: DispatchWorkItem?
    private var hoverAnimationToken: UInt64 = 0
    private var isHoverPopoverVisible: Bool = false
    private var isDraggingPanel: Bool = false
    private var dragStartOrigin: CGPoint?
    private var isProgrammaticFrameUpdate: Bool = false
    private var isScreenLockedOrAsleep: Bool = false

    private var bubbleTimer: Timer?
    private var handoffTimer: Timer?
    private var sceneNudgeTimer: Timer?
    private var sceneNudgeAnimationTimer: Timer?
    private var petFeedbackTimer: Timer?
    private var restoredCelebrationTimer: Timer?
    private var spriteTimer: Timer?
    private var activeSpriteTimerInterval: TimeInterval = 0

    private var moveObserver: NSObjectProtocol?
    private var moveSaveWorkItem: DispatchWorkItem?
    private var isHiddenState: Bool = false
    private var lastPanelSize: CGSize = .zero

    var spriteTelemetrySummary: String {
        spriteCache.telemetrySummary
    }

    private var currentPanelSize: CGSize {
        model.currentPanelSize()
    }

    var onSnooze15m: (() -> Void)?
    var onBreakNow: (() -> Void)?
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
        sceneNudgeAnimationTimer?.invalidate()
        petFeedbackTimer?.invalidate()
        restoredCelebrationTimer?.invalidate()
        stopSpriteTimer()
        hoverShowWorkItem?.cancel()
        moveSaveWorkItem?.cancel()
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
        hoverPanel?.orderOut(nil)
    }

    // MARK: - Sprite State & Low-CPU Animation Timer

    private func buildSignalSnapshot() -> SnoopyPetSignalSnapshot {
        let panelVisible = (panel?.isVisible ?? false) && !isHiddenState
        return SnoopyPetSignalSnapshot(
            mood: model.mood.coreKind,
            isInFlowGrace: model.isInFlowGrace,
            hasSceneNudge: model.sceneNudge != nil,
            isSceneNudgeAnimating: model.isSceneNudgeAnimating,
            isAwaitingIntention: model.isAwaitingIntention,
            isIntentionDrifting: model.isIntentionDrifting,
            hasResumeHandoff: model.resumeHandoffCard != nil,
            isDragging: model.isDraggingVisual,
            isPettingActive: model.isPettingActive,
            isRestoredCelebrating: model.isRestoredCelebrating,
            isHiddenOrMeeting: !panelVisible,
            isScreenLockedOrAsleep: isScreenLockedOrAsleep
        )
    }

    private func syncSpriteAnimationState() {
        let decision = SnoopyPetStateResolver.resolve(buildSignalSnapshot())
        let stateChanged = (model.spriteState != decision.spriteState)
        if model.presentationDecision != decision {
            model.presentationDecision = decision
        }
        if stateChanged {
            model.spriteState = decision.spriteState
        }
        // Always lock onto static frame_0 when entering a calm non-animated state or switching states.
        if stateChanged || !decision.shouldAnimate {
            if model.spriteFrameIndex != decision.staticFrameIndex {
                model.spriteFrameIndex = decision.staticFrameIndex
            }
            if model.fxTick != 0 {
                model.fxTick = 0
            }
        }

        guard decision.shouldRunAnimationTimer, let targetInterval = decision.animationInterval else {
            stopSpriteTimer()
            return
        }

        if spriteTimer == nil || abs(activeSpriteTimerInterval - targetInterval) > 0.002 {
            stopSpriteTimer()
            activeSpriteTimerInterval = targetInterval
            let timer = Timer(timeInterval: targetInterval, repeats: true) { [weak self] _ in
                guard let self else { return }
                let count = max(1, self.model.spriteState.expectedFrameCount)
                self.model.spriteFrameIndex = (self.model.spriteFrameIndex + 1) % count
                self.model.fxTick &+= 1
            }
            RunLoop.main.add(timer, forMode: .common)
            spriteTimer = timer
        }
    }

    private func stopSpriteTimer() {
        spriteTimer?.invalidate()
        spriteTimer = nil
        activeSpriteTimerInterval = 0
    }

    func setScreenLockedOrAsleep(_ lockedOrAsleep: Bool) {
        guard isScreenLockedOrAsleep != lockedOrAsleep else { return }
        isScreenLockedOrAsleep = lockedOrAsleep
        syncSpriteAnimationState()
    }

    /// Triggers short happy pet feedback (`pet` 2-frame animation + rising heart FX) without delaying double-click.
    private func triggerPetInteraction() {
        petFeedbackTimer?.invalidate()
        petFeedbackTimer = nil
        model.isPettingActive = true
        syncSpriteAnimationState()

        let timer = Timer(timeInterval: SnoopyPetStateResolver.petFeedbackDurationSeconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.petFeedbackTimer = nil
            self.model.isPettingActive = false
            self.syncSpriteAnimationState()
        }
        RunLoop.main.add(timer, forMode: .common)
        petFeedbackTimer = timer
    }

    /// Plays the 2.5s happy tap-dance (`restored` 4-frame loop + ♪♫ notes + converging mini-window grid)
    /// right after the user clicks "归位" to restore scattered dual-screen windows.
    func triggerRestoredCelebration(duration: TimeInterval = SnoopyPetStateResolver.restoredCelebrationDurationSeconds) {
        restoredCelebrationTimer?.invalidate()
        restoredCelebrationTimer = nil
        model.restoredMiniWindowsConverged = false
        model.isRestoredCelebrating = true
        syncSpriteAnimationState()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, self.model.isRestoredCelebrating else { return }
            self.model.restoredMiniWindowsConverged = true
        }

        let timer = Timer(timeInterval: max(0.5, duration), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.restoredCelebrationTimer = nil
            self.model.isRestoredCelebrating = false
            self.model.restoredMiniWindowsConverged = false
            self.syncSpriteAnimationState()
        }
        RunLoop.main.add(timer, forMode: .common)
        restoredCelebrationTimer = timer
    }

    // MARK: - Metadata & State Synchronization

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

    /// Synchronizes cycle-opening intention & subtle drift state while keeping hover fresh.
    func updateCycleIntentionState(
        lockedLabel: String?,
        fullLabels: [String],
        isAwaiting: Bool
    ) {
        var needsHoverRefresh = false
        var needsSpriteSync = false
        if model.lockedIntentionLabel != lockedLabel {
            model.lockedIntentionLabel = lockedLabel
            needsHoverRefresh = true
        }
        if model.lockedIntentionFullLabels != fullLabels {
            model.lockedIntentionFullLabels = fullLabels
            needsHoverRefresh = true
        }
        if model.isAwaitingIntention != isAwaiting {
            model.isAwaitingIntention = isAwaiting
            needsHoverRefresh = true
            needsSpriteSync = true
        }
        if needsSpriteSync {
            syncSpriteAnimationState()
        }
        if needsHoverRefresh {
            refreshHoverPopoverIfVisible()
        }
    }

    func updateCycleIntentionDrift(isDrifting: Bool, hint: String?) {
        var needsSpriteSync = false
        if model.isIntentionDrifting != isDrifting {
            model.isIntentionDrifting = isDrifting
            needsSpriteSync = true
        }
        if model.intentionDriftHint != hint {
            model.intentionDriftHint = hint
        }
        if needsSpriteSync {
            syncSpriteAnimationState()
        }
    }

    /// Backward-compatible unified state updater; all parameters are optional with defaults.
    func update(
        mood: PetMood? = nil,
        isInFlowGrace: Bool? = nil,
        countdownText: String? = nil,
        remainingFraction: Double? = nil,
        statusLabel: String? = nil,
        taskTag: String? = nil,
        todayFullFocusCycles: Int? = nil,
        manualDND: Bool? = nil,
        showWarningSnooze: Bool? = nil,
        isElapsedTime: Bool? = nil,
        taskMetadata: PetHUDTaskMetadata? = nil,
        updateTaskMetadata: Bool = false,
        isScreenLockedOrAsleep: Bool? = nil
    ) {
        var needsLayoutSync = false
        var needsHoverRefresh = false
        var needsSpriteSync = false

        if let mood, model.mood != mood {
            model.mood = mood
            needsHoverRefresh = true
            needsSpriteSync = true
        }
        if let isInFlowGrace, model.isInFlowGrace != isInFlowGrace {
            model.isInFlowGrace = isInFlowGrace
            needsSpriteSync = true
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
            needsHoverRefresh = true
        }
        if let taskTag, model.taskTag != taskTag {
            model.taskTag = taskTag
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
        if let locked = isScreenLockedOrAsleep, self.isScreenLockedOrAsleep != locked {
            self.isScreenLockedOrAsleep = locked
            needsSpriteSync = true
        }
        if updateTaskMetadata {
            let normalized = (taskMetadata?.isEmpty == true) ? nil : taskMetadata
            if model.taskMetadata != normalized {
                model.taskMetadata = normalized
                needsHoverRefresh = true
            }
        }

        if needsSpriteSync {
            syncSpriteAnimationState()
        }
        if needsLayoutSync {
            syncPanelLayoutIfNeeded()
        }
        if needsHoverRefresh {
            refreshHoverPopoverIfVisible()
        }
    }

    // MARK: - Panel Lifecycle & Fixed Geometry

    func show(savedOrigin: CGPoint?) {
        if let panel {
            if !panel.isVisible && !isHiddenState {
                panel.orderFrontRegardless()
            }
            syncSpriteAnimationState()
            return
        }
        let size = currentPanelSize
        lastPanelSize = size
        let view = makeView(size: size)
        let hosting = DraggablePetHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.hasActiveUpperOverlay = { [weak self] in
            self?.model.hasAnyUpperOverlay ?? false
        }
        hosting.shouldPassClickToSwiftUI = { [weak self] localPoint in
            guard let self else { return false }
            return self.model.hasInteractiveUpperOverlay && localPoint.y >= SnoopyPetPanelLayout.upperCardMinY - 4
        }
        hosting.onCapsuleTapped = { [weak self] in
            guard let self else { return }
            if self.model.isAwaitingIntention {
                if self.isCycleIntentionOverlayVisible?() == true {
                    return
                }
                self.hideHoverPopover(animated: false)
                self.lastOpenedOverlayBySingleTapAt = ProcessInfo.processInfo.systemUptime
                self.onOpenCycleIntention?()
            } else {
                // Happy single-tap petting without ever blocking or delaying double-click task board toggle
                self.triggerPetInteraction()
            }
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
            guard let self else { return }
            self.isDraggingPanel = active
            if active {
                self.dragStartOrigin = self.panel?.frame.origin
                self.hideHoverPopover(animated: false)
            } else {
                self.dragStartOrigin = nil
                if self.model.isDraggingVisual {
                    self.model.isDraggingVisual = false
                    self.syncSpriteAnimationState()
                }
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
            // Only enter lift-up `drag` sprite once actual movement >= 2pt occurs (never flickers on clicks)
            if self.isDraggingPanel, !self.model.isDraggingVisual {
                let start = self.dragStartOrigin ?? origin
                if hypot(origin.x - start.x, origin.y - start.y) >= CGFloat(PetHUDClickGestureClassifier.dragDistanceThreshold) {
                    self.model.isDraggingVisual = true
                    self.syncSpriteAnimationState()
                }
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
        syncSpriteAnimationState()
    }

    /// Strict fixed-size layout update ONLY when upper transient cards/bubbles appear or disappear.
    /// Sprite frame playback NEVER invokes this method or mutates `NSWindow.frame`.
    func syncPanelLayoutIfNeeded() {
        guard let panel, let hostingView else { return }
        let newSize = currentPanelSize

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
            spriteCache: spriteCache,
            panelWidth: size.width,
            panelHeight: size.height,
            onSnooze15m: { [weak self] in
                self?.hideHoverPopover(animated: false)
                self?.onSnooze15m?()
            },
            onBreakNow: { [weak self] in
                self?.hideHoverPopover(animated: false)
                self?.onBreakNow?()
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
        sceneNudgeAnimationTimer?.invalidate()
        sceneNudgeAnimationTimer = nil
        model.isSceneNudgeAnimating = false
        model.sceneNudge = nil
        syncPanelLayoutIfNeeded()
        // Trigger real dual-screen restore + 2.5s happy tap-dance celebration
        triggerRestoredCelebration()
        onSceneNudgeAccepted?(nudge)
    }

    private func handleResumeHandoffTapped(_ card: ResumeHandoffCard) {
        handoffTimer?.invalidate()
        handoffTimer = nil
        model.resumeHandoffCard = nil
        syncPanelLayoutIfNeeded()
        syncSpriteAnimationState()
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
        // Cancel transient pet heart feedback immediately so double-click feels snappy
        petFeedbackTimer?.invalidate()
        petFeedbackTimer = nil
        if model.isPettingActive {
            model.isPettingActive = false
            syncSpriteAnimationState()
        }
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

    /// Avoids calling orderFrontRegardless() every second when visibility has not changed,
    /// and stops the sprite animation timer immediately whenever hidden (e.g. during meetings).
    func setHidden(_ hidden: Bool) {
        guard let panel else { return }
        if hidden {
            isHiddenState = true
            hideHoverPopover(animated: false)
            hostingView?.resetHoverState()
            if panel.isVisible {
                panel.orderOut(nil)
            }
            syncSpriteAnimationState()
        } else {
            isHiddenState = false
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            syncSpriteAnimationState()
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
        model.resumeHandoffCard = card
        syncPanelLayoutIfNeeded()
        syncSpriteAnimationState()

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
        model.resumeHandoffCard = nil
        syncPanelLayoutIfNeeded()
        syncSpriteAnimationState()
        if notify {
            onResumeHandoffDismissed?(active, reason)
        }
    }

    func showSceneNudge(_ nudge: WorkspaceSceneNudge, duration: TimeInterval = 16.0) {
        sceneNudgeTimer?.invalidate()
        sceneNudgeTimer = nil
        sceneNudgeAnimationTimer?.invalidate()
        sceneNudgeAnimationTimer = nil
        hideHoverPopover(animated: false)
        model.sceneNudge = nudge
        model.isSceneNudgeAnimating = true
        syncPanelLayoutIfNeeded()
        syncSpriteAnimationState()

        // Bounded attention burst (~4s) so scattered windows never animate indefinitely while the card remains visible.
        let burstDuration = min(max(1.0, duration), SnoopyPetStateResolver.sceneNudgeAttentionDurationSeconds)
        let burstTimer = Timer(timeInterval: burstDuration, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.sceneNudgeAnimationTimer = nil
            if self.model.isSceneNudgeAnimating {
                self.model.isSceneNudgeAnimating = false
                self.syncSpriteAnimationState()
            }
        }
        RunLoop.main.add(burstTimer, forMode: .common)
        sceneNudgeAnimationTimer = burstTimer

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
        sceneNudgeAnimationTimer?.invalidate()
        sceneNudgeAnimationTimer = nil
        model.isSceneNudgeAnimating = false
        guard let active = model.sceneNudge else { return }
        if let expectedNudge, active != expectedNudge {
            return
        }
        model.sceneNudge = nil
        syncPanelLayoutIfNeeded()
        syncSpriteAnimationState()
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

        if model.hasAnyUpperOverlay {
            // Avoid overlapping visible upper bubble/handoff/snooze/nudge cards.
            return WMRect(
                x: Int(round(panel.frame.origin.x + 8)),
                y: Int(round(panel.frame.origin.y + mainRect.origin.y)),
                w: max(120, Int(round(panel.frame.size.width - 16))),
                h: max(120, Int(round(panel.frame.size.height - 10)))
            )
        }
        return WMRect(
            x: Int(round(panel.frame.origin.x + mainRect.origin.x)),
            y: Int(round(panel.frame.origin.y + mainRect.origin.y)),
            w: max(120, Int(round(mainRect.size.width))),
            h: max(120, Int(round(mainRect.size.height)))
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
                    gap: max(4, PetHUDHoverLayout.defaultGap - Int(inset))
                )
            } else {
                placement = PetHUDHoverPlacement(
                    frame: WMRect(
                        x: anchorRect.centerX - totalWidth / 2,
                        y: anchorRect.maxY + 4,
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
