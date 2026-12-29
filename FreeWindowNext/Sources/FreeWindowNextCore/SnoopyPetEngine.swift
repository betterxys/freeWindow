import AppKit
import Foundation

/// All animation states backed by 256x256 Retina transparent PNG sprites.
public enum SnoopySpriteState: String, CaseIterable, Equatable, Hashable, Sendable {
    case focused
    case flow
    case scattered
    case restored
    case posture
    case warning
    case breaking
    case drag
    case pet

    public var folderName: String { rawValue }

    public var expectedFrameCount: Int {
        switch self {
        case .pet:
            return 2
        case .focused, .flow, .scattered, .restored, .posture, .warning, .breaking, .drag:
            return 4
        }
    }

    /// Target frame playback cadence when the state actively animates.
    /// Deep-work steady states (`focused`, `flow`, `commsMode`, `postBreakBuffer`) remain still on `frame_0` with the timer stopped.
    public var framesPerSecond: Double {
        switch self {
        case .focused:
            // Gentle cadence used only when an attention cue (awaiting intention / drift / handoff) is active.
            return 3.5
        case .flow:
            return 3.5
        case .scattered:
            return 8.0
        case .restored:
            return 9.0
        case .posture:
            // Slow cadence so frames 0-1 (slouched) -> frames 2-3 (upright stretch) read unmistakably over ~6s.
            return 2.5
        case .warning:
            return 6.0
        case .breaking:
            // Ultra-slow doghouse-roof breathing loop during active breaks (2-3 fps); away/hidden/locked stay stopped.
            return 2.5
        case .drag:
            return 8.0
        case .pet:
            return 6.0
        }
    }

    public var frameInterval: TimeInterval {
        1.0 / max(1.0, framesPerSecond)
    }

    public var relativeAssetPaths: [String] {
        (0..<expectedFrameCount).map { "\(folderName)/frame_\($0).png" }
    }
}

/// Core-level mirror of PetHUD mood so state mapping is 100% unit-testable inside `FreeWindowNextCore`.
public enum SnoopyPetMoodKind: String, CaseIterable, Equatable, Sendable {
    case focused
    case warning15s
    case breaking
    case postBreakBuffer
    case commsMode
    case meetingPaused
    case awayPaused
    case postureAlert
}

/// Unified real-time signals driving the Snoopy desktop pet's animation state, FX, and power-saving timer gate.
public struct SnoopyPetSignalSnapshot: Equatable, Sendable {
    public var mood: SnoopyPetMoodKind
    public var isInFlowGrace: Bool
    public var hasSceneNudge: Bool
    public var isSceneNudgeAnimating: Bool
    public var isAwaitingIntention: Bool
    public var isIntentionDrifting: Bool
    public var hasResumeHandoff: Bool
    public var isDragging: Bool
    public var isPettingActive: Bool
    public var isRestoredCelebrating: Bool
    public var isHiddenOrMeeting: Bool
    public var isScreenLockedOrAsleep: Bool

    public init(
        mood: SnoopyPetMoodKind = .focused,
        isInFlowGrace: Bool = false,
        hasSceneNudge: Bool = false,
        isSceneNudgeAnimating: Bool = true,
        isAwaitingIntention: Bool = false,
        isIntentionDrifting: Bool = false,
        hasResumeHandoff: Bool = false,
        isDragging: Bool = false,
        isPettingActive: Bool = false,
        isRestoredCelebrating: Bool = false,
        isHiddenOrMeeting: Bool = false,
        isScreenLockedOrAsleep: Bool = false
    ) {
        self.mood = mood
        self.isInFlowGrace = isInFlowGrace
        self.hasSceneNudge = hasSceneNudge
        self.isSceneNudgeAnimating = isSceneNudgeAnimating
        self.isAwaitingIntention = isAwaitingIntention
        self.isIntentionDrifting = isIntentionDrifting
        self.hasResumeHandoff = hasResumeHandoff
        self.isDragging = isDragging
        self.isPettingActive = isPettingActive
        self.isRestoredCelebrating = isRestoredCelebrating
        self.isHiddenOrMeeting = isHiddenOrMeeting
        self.isScreenLockedOrAsleep = isScreenLockedOrAsleep
    }
}

/// Resolved presentation decision for a single frame tick.
public struct SnoopyPetPresentationDecision: Equatable, Sendable {
    public let spriteState: SnoopySpriteState
    public let staticFrameIndex: Int
    public let shouldAnimate: Bool
    public let framesPerSecond: Double
    public let shouldRunAnimationTimer: Bool
    public let showScatteredMiniWindows: Bool
    public let showConvergedMiniWindows: Bool
    public let showRestoredNotes: Bool
    public let showSleepZzz: Bool
    public let showPetHeart: Bool
    public let isSubtleDriftHint: Bool

    public var animationInterval: TimeInterval? {
        guard shouldRunAnimationTimer, framesPerSecond > 0 else { return nil }
        return 1.0 / framesPerSecond
    }

    public init(
        spriteState: SnoopySpriteState,
        staticFrameIndex: Int = 0,
        shouldAnimate: Bool,
        framesPerSecond: Double,
        shouldRunAnimationTimer: Bool,
        showScatteredMiniWindows: Bool = false,
        showConvergedMiniWindows: Bool = false,
        showRestoredNotes: Bool = false,
        showSleepZzz: Bool = false,
        showPetHeart: Bool = false,
        isSubtleDriftHint: Bool = false
    ) {
        self.spriteState = spriteState
        self.staticFrameIndex = staticFrameIndex
        self.shouldAnimate = shouldAnimate
        self.framesPerSecond = framesPerSecond
        self.shouldRunAnimationTimer = shouldRunAnimationTimer
        self.showScatteredMiniWindows = showScatteredMiniWindows
        self.showConvergedMiniWindows = showConvergedMiniWindows
        self.showRestoredNotes = showRestoredNotes
        self.showSleepZzz = showSleepZzz
        self.showPetHeart = showPetHeart
        self.isSubtleDriftHint = isSubtleDriftHint
    }
}

/// Pure deterministic resolver mapping real FreeWindowNext runtime signals 1:1 to Snoopy animations & FX.
/// Deep-work steady states (including subtle drift/awaiting/handoff hints) stay completely still on `frame_0`
/// with the frame timer stopped; animation runs ONLY for explicit bounded action reminders (`scattered` 4s burst,
/// `restored` 2.5s dance, `posture` 6s stretch, `warning` 15s tea), active breaks, or direct user interaction (`drag`/`pet`).
public enum SnoopyPetStateResolver {
    public static let restoredCelebrationDurationSeconds: TimeInterval = 2.5
    public static let petFeedbackDurationSeconds: TimeInterval = 0.95
    public static let postureDemoDurationSeconds: TimeInterval = 6.0
    public static let sceneNudgeAttentionDurationSeconds: TimeInterval = 4.0

    public static func resolve(_ signals: SnoopyPetSignalSnapshot) -> SnoopyPetPresentationDecision {
        let canRunTimer = !signals.isHiddenOrMeeting && !signals.isScreenLockedOrAsleep
        let subtleDrift = (signals.mood == .focused
                           && signals.isIntentionDrifting
                           && !signals.isAwaitingIntention
                           && !signals.hasSceneNudge
                           && !signals.isRestoredCelebrating)

        if signals.isDragging {
            return SnoopyPetPresentationDecision(
                spriteState: .drag,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.drag.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer
            )
        }

        if signals.isPettingActive {
            return SnoopyPetPresentationDecision(
                spriteState: .pet,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.pet.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer,
                showPetHeart: true
            )
        }

        if signals.isRestoredCelebrating {
            return SnoopyPetPresentationDecision(
                spriteState: .restored,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.restored.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer,
                showConvergedMiniWindows: true,
                showRestoredNotes: true
            )
        }

        if signals.mood == .warning15s {
            return SnoopyPetPresentationDecision(
                spriteState: .warning,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.warning.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer
            )
        }

        if signals.mood == .postureAlert {
            return SnoopyPetPresentationDecision(
                spriteState: .posture,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.posture.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer
            )
        }

        if signals.hasSceneNudge {
            // Play a bounded attention burst (~4s) when windows first scatter, then settle calmly onto static frame_0
            // while keeping the static mini-windows & "归位 / 忽略" nudge buttons visible.
            let animateScattered = signals.isSceneNudgeAnimating
            return SnoopyPetPresentationDecision(
                spriteState: .scattered,
                shouldAnimate: animateScattered,
                framesPerSecond: animateScattered ? SnoopySpriteState.scattered.framesPerSecond : 0.0,
                shouldRunAnimationTimer: animateScattered && canRunTimer,
                showScatteredMiniWindows: true
            )
        }

        switch signals.mood {
        case .breaking:
            return SnoopyPetPresentationDecision(
                spriteState: .breaking,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.breaking.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer,
                showSleepZzz: true
            )
        case .awayPaused, .meetingPaused:
            return SnoopyPetPresentationDecision(
                spriteState: .breaking,
                shouldAnimate: false,
                framesPerSecond: 0.0,
                shouldRunAnimationTimer: false,
                showSleepZzz: false
            )
        case .commsMode, .postBreakBuffer:
            return SnoopyPetPresentationDecision(
                spriteState: .flow,
                shouldAnimate: false,
                framesPerSecond: 0.0,
                shouldRunAnimationTimer: false
            )
        case .focused:
            if signals.isInFlowGrace && !signals.isAwaitingIntention {
                return SnoopyPetPresentationDecision(
                    spriteState: .flow,
                    shouldAnimate: false,
                    framesPerSecond: 0.0,
                    shouldRunAnimationTimer: false
                )
            }
            // All deep-work focus states (including subtle drift/awaiting/handoff hints) keep Snoopy completely still
            // on frame_0 with the frame timer stopped—drift is signaled via a steady gold badge border, never motion.
            return SnoopyPetPresentationDecision(
                spriteState: .focused,
                shouldAnimate: false,
                framesPerSecond: 0.0,
                shouldRunAnimationTimer: false,
                isSubtleDriftHint: subtleDrift
            )
        case .warning15s, .postureAlert:
            return SnoopyPetPresentationDecision(
                spriteState: .focused,
                shouldAnimate: false,
                framesPerSecond: 0.0,
                shouldRunAnimationTimer: false
            )
        }
    }
}

/// Pure RGB color token for Core-layer theme testing without pulling SwiftUI into `FreeWindowNextCore`.
public struct SnoopyWatchDialRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Semantic visual tone for the Snoopy comic watch dial sector & 6-o'clock countdown badge border.
public enum SnoopyWatchDialTone: String, CaseIterable, Equatable, Sendable {
    case focusEmerald
    case warningAmber
    case flowSkyBlue
    case postureCoral
    case neutralBuffer
    case pausedSlate
    case driftGold
    case petRose
    case dragGold
}

/// Resolved color scheme for the Scheme-A comic watch dial (cream dial face + ink strokes + pie sector + 6-o'clock badge border).
public struct SnoopyWatchDialPalette: Equatable, Sendable {
    public let tone: SnoopyWatchDialTone
    public let sectorColor: SnoopyWatchDialRGB
    public let badgeStrokeColor: SnoopyWatchDialRGB

    public init(
        tone: SnoopyWatchDialTone,
        sectorColor: SnoopyWatchDialRGB,
        badgeStrokeColor: SnoopyWatchDialRGB
    ) {
        self.tone = tone
        self.sectorColor = sectorColor
        self.badgeStrokeColor = badgeStrokeColor
    }
}

/// Deterministic palette resolver matching Scheme A ("史努比漫画表盘") status color semantics.
public enum SnoopyWatchDialTheme {
    // Classic Peanuts comic watch dial base colors
    public static let dialCreamFace = SnoopyWatchDialRGB(red: 0.988, green: 0.976, blue: 0.945)
    public static let dialPieTrack = SnoopyWatchDialRGB(red: 0.910, green: 0.898, blue: 0.863)
    public static let dialInkBlack = SnoopyWatchDialRGB(red: 0.102, green: 0.110, blue: 0.133)
    public static let badgeBackground = SnoopyWatchDialRGB(red: 0.082, green: 0.094, blue: 0.125)

    // Status accent colors
    public static let emerald = SnoopyWatchDialRGB(red: 0.180, green: 0.804, blue: 0.525)
    public static let amber = SnoopyWatchDialRGB(red: 0.961, green: 0.537, blue: 0.157)
    public static let skyBlue = SnoopyWatchDialRGB(red: 0.275, green: 0.651, blue: 0.933)
    public static let coral = SnoopyWatchDialRGB(red: 0.949, green: 0.361, blue: 0.373)
    public static let neutralBufferBlue = SnoopyWatchDialRGB(red: 0.435, green: 0.714, blue: 0.839)
    public static let pausedSlateBlue = SnoopyWatchDialRGB(red: 0.549, green: 0.624, blue: 0.725)
    public static let driftGold = SnoopyWatchDialRGB(red: 0.953, green: 0.714, blue: 0.251)
    public static let petRose = SnoopyWatchDialRGB(red: 0.965, green: 0.435, blue: 0.557)
    public static let dragGold = SnoopyWatchDialRGB(red: 0.957, green: 0.729, blue: 0.298)

    public static func resolve(
        mood: SnoopyPetMoodKind,
        isInFlowGrace: Bool,
        spriteState: SnoopySpriteState,
        isSubtleDriftHint: Bool
    ) -> SnoopyWatchDialPalette {
        // Compute underlying work-state pie sector color first so transient interactions (pet / drag)
        // never cause jarring sector color flashes while still highlighting the 6-o'clock badge border.
        let basePalette: SnoopyWatchDialPalette
        switch mood {
        case .warning15s:
            basePalette = SnoopyWatchDialPalette(tone: .warningAmber, sectorColor: amber, badgeStrokeColor: amber)
        case .postureAlert:
            basePalette = SnoopyWatchDialPalette(tone: .postureCoral, sectorColor: coral, badgeStrokeColor: coral)
        case .breaking:
            basePalette = SnoopyWatchDialPalette(tone: .flowSkyBlue, sectorColor: skyBlue, badgeStrokeColor: skyBlue)
        case .awayPaused, .meetingPaused:
            basePalette = SnoopyWatchDialPalette(tone: .pausedSlate, sectorColor: pausedSlateBlue, badgeStrokeColor: pausedSlateBlue)
        case .commsMode, .postBreakBuffer:
            basePalette = SnoopyWatchDialPalette(tone: .neutralBuffer, sectorColor: neutralBufferBlue, badgeStrokeColor: neutralBufferBlue)
        case .focused:
            if isInFlowGrace && spriteState == .flow {
                basePalette = SnoopyWatchDialPalette(tone: .flowSkyBlue, sectorColor: skyBlue, badgeStrokeColor: skyBlue)
            } else if isSubtleDriftHint {
                basePalette = SnoopyWatchDialPalette(tone: .driftGold, sectorColor: emerald, badgeStrokeColor: driftGold)
            } else {
                basePalette = SnoopyWatchDialPalette(tone: .focusEmerald, sectorColor: emerald, badgeStrokeColor: emerald)
            }
        }

        switch spriteState {
        case .warning:
            return SnoopyWatchDialPalette(tone: .warningAmber, sectorColor: amber, badgeStrokeColor: amber)
        case .posture:
            return SnoopyWatchDialPalette(tone: .postureCoral, sectorColor: coral, badgeStrokeColor: coral)
        case .pet:
            return SnoopyWatchDialPalette(tone: .petRose, sectorColor: basePalette.sectorColor, badgeStrokeColor: petRose)
        case .drag:
            return SnoopyWatchDialPalette(tone: .dragGold, sectorColor: basePalette.sectorColor, badgeStrokeColor: dragGold)
        case .focused, .flow, .scattered, .restored, .breaking:
            return basePalette
        }
    }
}

/// Pure deterministic pie-sector and 12-hour tick geometry for the Scheme-A comic watch dial.
public struct SnoopyWatchDialTickMark: Equatable, Sendable {
    public let index: Int
    public let x: Double
    public let y: Double
    public let isMajor: Bool
    public let radius: Double

    public init(index: Int, x: Double, y: Double, isMajor: Bool, radius: Double) {
        self.index = index
        self.x = x
        self.y = y
        self.isMajor = isMajor
        self.radius = radius
    }
}

public enum SnoopyWatchDialGeometry {
    public static let startAngleDegrees: Double = -90.0 // 12 o'clock
    public static let fullCircleThreshold: Double = 0.999
    public static let visibleSectorThreshold: Double = 0.002

    /// Clamps raw remaining fraction safely to `[0.0, 1.0]` (guarding NaN / Inf / out-of-range inputs).
    public static func clampedFraction(_ raw: Double) -> Double {
        guard raw.isFinite else { return 0.0 }
        return max(0.0, min(1.0, raw))
    }

    /// Clockwise sweep angle in degrees starting from 12 o'clock (`0° ... 360°`).
    public static func sectorSweepDegrees(remainingFraction: Double) -> Double {
        clampedFraction(remainingFraction) * 360.0
    }

    /// End angle in degrees (`-90° ... +270°`) for clockwise pie rendering from 12 o'clock.
    public static func sectorEndAngleDegrees(remainingFraction: Double) -> Double {
        startAngleDegrees + sectorSweepDegrees(remainingFraction: remainingFraction)
    }

    public static func isFullCircle(remainingFraction: Double) -> Bool {
        clampedFraction(remainingFraction) >= fullCircleThreshold
    }

    public static func hasVisibleSector(remainingFraction: Double) -> Bool {
        clampedFraction(remainingFraction) > visibleSectorThreshold
    }

    /// Generates all 12 crisp hour tick dots around `(centerX, centerY)` starting at 12 o'clock clockwise.
    public static func twelveHourTicks(
        centerX: Double,
        centerY: Double,
        ringRadius: Double,
        majorDotRadius: Double = 2.5,
        minorDotRadius: Double = 1.65
    ) -> [SnoopyWatchDialTickMark] {
        (0..<12).map { idx in
            let angle = -Double.pi / 2.0 + Double(idx) * (Double.pi / 6.0)
            let isMajor = (idx % 3 == 0)
            return SnoopyWatchDialTickMark(
                index: idx,
                x: centerX + ringRadius * cos(angle),
                y: centerY + ringRadius * sin(angle),
                isMajor: isMajor,
                radius: isMajor ? majorDotRadius : minorDotRadius
            )
        }
    }
}

/// Fixed-dimension geometry constants for the Scheme-A ("史努比漫画表盘") transparent frameless PetHUD panel.
/// Animation frame playback NEVER resizes `NSWindow`.
public enum SnoopyPetPanelLayout {
    /// Outer comic watch dial diameter (cream bezel + bold ink outline).
    public static let watchDialDiameter: CGFloat = 116
    /// Inner classic remaining-time pie chart diameter.
    public static let watchPieDiameter: CGFloat = 90
    /// 12-hour dot ring radius centered cleanly in the cream bezel between inner pie (45pt) and outer rim (58pt).
    public static let watchTickRingRadius: CGFloat = 51.5
    /// Outer & inner comic ink outline widths.
    public static let watchOuterStrokeWidth: CGFloat = 2.6
    public static let watchInnerStrokeWidth: CGFloat = 1.8

    /// Core Retina Snoopy character render size seated naturally inside the lower-middle watch dial
    /// with slight top-ear breakout depth while keeping the 12-o'clock pie arc clearly readable.
    public static let spriteRenderSize: CGFloat = 86

    /// Compact high-contrast 6-o'clock embedded countdown badge.
    public static let timerBadgeWidth: CGFloat = 98
    public static let timerBadgeAwaitingWidth: CGFloat = 104
    public static let timerBadgeHeight: CGFloat = 28
    public static let timerBadgeStrokeWidth: CGFloat = 2.0

    /// Stage container around the watch dial + 6-o'clock badge with generous transparent margins so shadows,
    /// floating scattered mini-windows, pet hearts, ♪♫ notes, and Zzz NEVER clip against `NSPanel` edges.
    public static let stageWidth: CGFloat = 160
    public static let stageHeight: CGFloat = 148
    /// Dial center inside the stage (top margin 12pt, dial spans y: 12...128).
    public static let watchDialCenterX: CGFloat = 80
    public static let watchDialCenterY: CGFloat = 70
    /// 6-o'clock badge center embedded cleanly into the bottom rim of the dial (spans y: 118...146).
    public static let timerBadgeCenterY: CGFloat = 132

    public static let horizontalInset: CGFloat = 8
    public static let verticalInset: CGFloat = 8

    /// Strict fixed compact panel size when idle (no upper bubble/warning/handoff/nudge overlay).
    public static let compactPanelWidth: Int = 176
    public static let compactPanelHeight: Int = 164

    /// Fixed expanded panel widths/heights only when transient interactive overlays or bubbles are active.
    public static let expandedPanelWidth: Int = 280
    public static let expandedStandardHeight: Int = 268
    public static let expandedTallHeight: Int = 300

    /// Per-state vertical center Y for Snoopy inside the stage so each sprite pose sits naturally
    /// in the lower-middle dial without colliding with the 6-o'clock countdown badge.
    public static func spriteCenterY(for state: SnoopySpriteState) -> CGFloat {
        switch state {
        case .focused:
            // Slight top-ear breakout above the inner pie rim (y=25), typewriter + Woodstock seated cleanly inside.
            return 61
        case .scattered, .restored:
            return 72
        case .flow, .warning, .posture, .breaking, .pet, .drag:
            return 70
        }
    }

    /// Computes fixed panel size for the current overlay presence (independent of sprite animation frame or task text length).
    public static func panelSize(
        hasBubble: Bool,
        hasSnooze: Bool,
        hasHandoff: Bool,
        hasSceneNudge: Bool
    ) -> (width: Int, height: Int) {
        let activeHandoff = hasHandoff && !hasSnooze
        let activeSceneNudge = hasSceneNudge && !hasSnooze && !activeHandoff

        if activeHandoff {
            return (expandedPanelWidth, hasBubble ? expandedTallHeight : expandedStandardHeight)
        }
        if activeSceneNudge {
            return (expandedPanelWidth, hasBubble ? expandedTallHeight : expandedStandardHeight)
        }
        if hasSnooze {
            return (expandedPanelWidth, hasBubble ? expandedTallHeight : expandedStandardHeight)
        }
        if hasBubble {
            return (expandedPanelWidth, expandedStandardHeight)
        }
        return (compactPanelWidth, compactPanelHeight)
    }

    /// Local AppKit (bottom-left origin) hit-test & hover anchor rect covering the watch dial + 6-o'clock badge.
    public static func petStageLocalRect(panelWidth: CGFloat, panelHeight: CGFloat) -> CGRect {
        let w = min(stageWidth, max(0, panelWidth - horizontalInset * 2))
        let h = min(stageHeight, max(0, panelHeight - verticalInset * 2))
        let x = max(horizontalInset, panelWidth - horizontalInset - w)
        return CGRect(x: x, y: verticalInset, width: w, height: h)
    }

    /// Threshold local Y (AppKit bottom-left origin) above which transient interactive cards reside.
    public static var upperCardMinY: CGFloat {
        verticalInset + stageHeight + 2
    }
}

/// One-shot in-memory cache of all 35 Snoopy Retina PNG assets (zero runtime disk I/O).
public final class SnoopySpriteCache {
    public static let shared = SnoopySpriteCache()
    public static let heartRelativePath = "fx/heart.png"

    public static var expectedSpriteFrameCount: Int {
        SnoopySpriteState.allCases.reduce(0) { $0 + $1.expectedFrameCount }
    }

    public static var expectedTotalAssetCount: Int {
        expectedSpriteFrameCount + 1 // + fx/heart.png
    }

    public let rootURL: URL?
    public let framesByState: [SnoopySpriteState: [NSImage]]
    public let heartImage: NSImage?
    public let missingRelativePaths: [String]

    public var loadedSpriteFrameCount: Int {
        framesByState.values.reduce(0) { $0 + $1.count }
    }

    public var loadedTotalAssetCount: Int {
        loadedSpriteFrameCount + (heartImage != nil ? 1 : 0)
    }

    public var isComplete: Bool {
        missingRelativePaths.isEmpty && loadedTotalAssetCount == Self.expectedTotalAssetCount
    }

    public var telemetrySummary: String {
        "\(loadedTotalAssetCount)/\(Self.expectedTotalAssetCount)"
    }

    public init(rootURL: URL? = nil) {
        let resolvedRoot = rootURL ?? Self.resolveSpritesRootURL()
        self.rootURL = resolvedRoot

        var loadedFrames: [SnoopySpriteState: [NSImage]] = [:]
        var missing: [String] = []

        for state in SnoopySpriteState.allCases {
            var stateImages: [NSImage] = []
            for relPath in state.relativeAssetPaths {
                if let root = resolvedRoot,
                   let img = Self.loadRetinaImage(at: root.appendingPathComponent(relPath), logicalPointSize: NSSize(width: 128, height: 128)) {
                    stateImages.append(img)
                } else {
                    missing.append(relPath)
                }
            }
            loadedFrames[state] = stateImages
        }

        let loadedHeart: NSImage?
        if let root = resolvedRoot,
           let heart = Self.loadRetinaImage(at: root.appendingPathComponent(Self.heartRelativePath), logicalPointSize: NSSize(width: 64, height: 64)) {
            loadedHeart = heart
        } else {
            loadedHeart = nil
            missing.append(Self.heartRelativePath)
        }

        self.framesByState = loadedFrames
        self.heartImage = loadedHeart
        self.missingRelativePaths = missing
    }

    /// Returns the cached NSImage frame for `state` and `frameIndex` (wrapping safely, zero disk I/O).
    public func frame(for state: SnoopySpriteState, index: Int) -> NSImage? {
        if let frames = framesByState[state], !frames.isEmpty {
            let safeIdx = ((index % frames.count) + frames.count) % frames.count
            return frames[safeIdx]
        }
        if let fallback = framesByState[.focused], !fallback.isEmpty {
            return fallback[0]
        }
        return nil
    }

    /// Resolves `SnoopySprites` across signed `.app` bundle, SwiftPM `.bundle`, `swift run`, and `swift test` without hardcoded paths.
    /// Checks `Bundle.main` first before lazily touching `Bundle.module` so standalone `.app` bundles never trip SwiftPM's build-path lookup.
    public static func resolveSpritesRootURL(
        mainBundle: Bundle = .main,
        moduleBundle: Bundle? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        func isValidRoot(_ url: URL) -> Bool {
            fileManager.fileExists(atPath: url.appendingPathComponent("focused/frame_0.png").path)
        }

        // 1. Standalone signed `.app` bundle (`Contents/Resources/SnoopySprites` or embedded `.bundle`)
        if let mainRes = mainBundle.resourceURL {
            let mainCandidates = [
                mainRes.appendingPathComponent("SnoopySprites", isDirectory: true),
                mainRes
                    .appendingPathComponent("FreeWindowNext_FreeWindowNextCore.bundle", isDirectory: true)
                    .appendingPathComponent("SnoopySprites", isDirectory: true),
                mainRes
                    .appendingPathComponent("FreeWindowNext_FreeWindowNextCore.bundle", isDirectory: true)
                    .appendingPathComponent("Contents/Resources/SnoopySprites", isDirectory: true),
            ]
            for url in mainCandidates where isValidRoot(url) {
                return url
            }
        }

        // 2. Adjacent SwiftPM resource bundle next to executable (`swift run` / `swift test`)
        if let execDir = mainBundle.executableURL?.deletingLastPathComponent() {
            let execCandidates = [
                execDir
                    .appendingPathComponent("FreeWindowNext_FreeWindowNextCore.bundle", isDirectory: true)
                    .appendingPathComponent("SnoopySprites", isDirectory: true),
                execDir
                    .appendingPathComponent("FreeWindowNext_FreeWindowNextCore.bundle", isDirectory: true)
                    .appendingPathComponent("Contents/Resources/SnoopySprites", isDirectory: true),
            ]
            for url in execCandidates where isValidRoot(url) {
                return url
            }
        }

        // 3. Explicit or SwiftPM module bundle fallback
        let resolvedModule = moduleBundle ?? Bundle.module
        if let modRes = resolvedModule.resourceURL {
            let url = modRes.appendingPathComponent("SnoopySprites", isDirectory: true)
            if isValidRoot(url) {
                return url
            }
        }
        if let directMod = resolvedModule.url(forResource: "SnoopySprites", withExtension: nil),
           isValidRoot(directMod) {
            return directMod
        }
        return nil
    }

    private static func loadRetinaImage(at url: URL, logicalPointSize: NSSize) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              rep.pixelsWide > 0,
              rep.pixelsHigh > 0 else {
            return nil
        }
        let img = NSImage(size: logicalPointSize)
        img.addRepresentation(rep)
        return img
    }
}
