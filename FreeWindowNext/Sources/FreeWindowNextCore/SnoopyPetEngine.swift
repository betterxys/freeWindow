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
/// Deep-work steady states stay completely still on `frame_0` with the frame timer stopped; animation runs
/// only for attention cues, explicit state reminders, active breaks, or direct user interaction.
public enum SnoopyPetStateResolver {
    public static let restoredCelebrationDurationSeconds: TimeInterval = 2.5
    public static let petFeedbackDurationSeconds: TimeInterval = 0.95
    public static let postureDemoDurationSeconds: TimeInterval = 6.0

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
            return SnoopyPetPresentationDecision(
                spriteState: .scattered,
                shouldAnimate: true,
                framesPerSecond: SnoopySpriteState.scattered.framesPerSecond,
                shouldRunAnimationTimer: canRunTimer,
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
            let needsGentleAttention = signals.isAwaitingIntention || signals.isIntentionDrifting || signals.hasResumeHandoff
            if needsGentleAttention {
                return SnoopyPetPresentationDecision(
                    spriteState: .focused,
                    shouldAnimate: true,
                    framesPerSecond: SnoopySpriteState.focused.framesPerSecond,
                    shouldRunAnimationTimer: canRunTimer,
                    isSubtleDriftHint: subtleDrift
                )
            }
            if signals.isInFlowGrace {
                return SnoopyPetPresentationDecision(
                    spriteState: .flow,
                    shouldAnimate: false,
                    framesPerSecond: 0.0,
                    shouldRunAnimationTimer: false
                )
            }
            return SnoopyPetPresentationDecision(
                spriteState: .focused,
                shouldAnimate: false,
                framesPerSecond: 0.0,
                shouldRunAnimationTimer: false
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

/// Fixed-dimension geometry constants for the transparent frameless Snoopy PetHUD panel.
/// Animation frame playback NEVER resizes `NSWindow`.
public enum SnoopyPetPanelLayout {
    /// Core Retina character render size (94x94pt from 256x256px PNGs).
    public static let spriteRenderSize: CGFloat = 94
    /// Stage container around the sprite (room for floating mini-windows, heart FX, ♪♫ notes, Zzz, and ground shadow).
    public static let stageWidth: CGFloat = 140
    public static let stageHeight: CGFloat = 104
    /// Ultra-light translucent timer pill tucked neatly beneath Snoopy's paws.
    public static let timerPillHeight: CGFloat = 22
    public static let stageToPillSpacing: CGFloat = 4
    public static let horizontalInset: CGFloat = 6
    public static let verticalInset: CGFloat = 6

    /// Strict fixed compact panel size when idle (no upper bubble/warning/handoff/nudge overlay).
    public static let compactPanelWidth: Int = 152
    public static let compactPanelHeight: Int = 144

    /// Fixed expanded panel widths/heights only when transient interactive overlays or bubbles are active.
    public static let expandedPanelWidth: Int = 276
    public static let expandedStandardHeight: Int = 246
    public static let expandedTallHeight: Int = 278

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

    /// Local AppKit (bottom-left origin) hit-test & hover anchor rect covering Snoopy's stage + footer timer pill.
    public static func petStageLocalRect(panelWidth: CGFloat, panelHeight: CGFloat) -> CGRect {
        let w = min(stageWidth, max(0, panelWidth - horizontalInset * 2))
        let h = min(stageHeight + stageToPillSpacing + timerPillHeight, max(0, panelHeight - verticalInset * 2))
        let x = max(horizontalInset, panelWidth - horizontalInset - w)
        return CGRect(x: x, y: verticalInset, width: w, height: h)
    }

    /// Threshold local Y (AppKit bottom-left origin) above which transient interactive cards reside.
    public static var upperCardMinY: CGFloat {
        verticalInset + timerPillHeight + stageToPillSpacing + stageHeight + 2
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
