import Foundation

/// Optional Memory Hub task metadata attached to PetHUD for rich hover detail display.
public struct PetHUDTaskMetadata: Equatable {
    public let taskID: String?
    public let taskTitle: String?
    public let projectName: String?
    public let nextStep: String?

    public init(
        taskID: String? = nil,
        taskTitle: String? = nil,
        projectName: String? = nil,
        nextStep: String? = nil
    ) {
        self.taskID = Self.clean(taskID)
        self.taskTitle = Self.clean(taskTitle)
        self.projectName = Self.clean(projectName)
        self.nextStep = Self.clean(nextStep)
    }

    public init(from candidate: MemoryHubTaskCandidate) {
        self.init(
            taskID: candidate.id,
            taskTitle: candidate.title,
            projectName: candidate.project.isEmpty ? candidate.projectKey : candidate.project,
            nextStep: candidate.nextStep
        )
    }

    public var isEmpty: Bool {
        taskID == nil && taskTitle == nil && projectName == nil && nextStep == nil
    }

    private static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Pure resolver matching the current PetHUD taskTag against active Memory Hub task candidates
/// without ever showing stale metadata for an unrelated tag.
public enum PetHUDTaskMetadataResolver {
    public static func resolve(
        taskTag: String,
        candidates: [MemoryHubTaskCandidate],
        preferredCandidate: MemoryHubTaskCandidate? = nil
    ) -> PetHUDTaskMetadata? {
        let cleanedTag = taskTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTag.isEmpty else { return nil }

        if let preferred = preferredCandidate, matches(tag: cleanedTag, candidate: preferred) {
            let meta = PetHUDTaskMetadata(from: preferred)
            return meta.isEmpty ? nil : meta
        }

        guard !candidates.isEmpty else { return nil }

        if let direct = candidates.first(where: { matches(tag: cleanedTag, candidate: $0) }) {
            let meta = PetHUDTaskMetadata(from: direct)
            return meta.isEmpty ? nil : meta
        }

        if let fuzzy = MemoryHubTaskMatcher.match(
            candidates: candidates,
            workspaceNames: [],
            weightedKeywords: [cleanedTag: 15],
            fallbackKeywords: [cleanedTag],
            minimumScore: 5.0
        ) {
            let meta = PetHUDTaskMetadata(from: fuzzy.candidate)
            return meta.isEmpty ? nil : meta
        }

        return nil
    }

    public static func matches(tag: String, candidate: MemoryHubTaskCandidate) -> Bool {
        let normTag = MemoryHubTaskMatcher.normalize(tag)
        guard normTag.count >= 2 else { return false }

        let normCompact = MemoryHubTaskMatcher.normalize(candidate.compactDisplayTag())
        let normTitle = MemoryHubTaskMatcher.normalize(candidate.title)
        let normID = MemoryHubTaskMatcher.normalize(candidate.id)
        if normTag == normCompact || normTag == normTitle || normTag == normID {
            return true
        }
        if candidate.aliases.contains(where: { MemoryHubTaskMatcher.normalize($0) == normTag }) {
            return true
        }
        if normTag.count >= 4 && !normTitle.isEmpty && (normTitle.contains(normTag) || normTag.contains(normTitle)) {
            return true
        }
        return false
    }
}

/// Pure metrics for the adaptive PetHUD clock capsule and enclosing panel.
public struct PetHUDCapsuleMetrics: Equatable {
    public let capsuleWidth: Int
    public let textColumnWidth: Int
    public let panelWidth: Int
    public let panelHeight: Int
    public let isLikelyTruncated: Bool

    public init(
        capsuleWidth: Int,
        textColumnWidth: Int,
        panelWidth: Int,
        panelHeight: Int,
        isLikelyTruncated: Bool
    ) {
        self.capsuleWidth = capsuleWidth
        self.textColumnWidth = textColumnWidth
        self.panelWidth = panelWidth
        self.panelHeight = panelHeight
        self.isLikelyTruncated = isLikelyTruncated
    }
}

/// Deterministic width estimation and panel sizing logic for PetHUDPanel.
/// Keeps short tags compact (212pt) while expanding smoothly up to 296pt (panel 312pt)
/// so typical 8-12 character Chinese task tags display cleanly without truncation.
public enum PetHUDAdaptiveLayout {
    public static let minCapsuleWidth: Int = 212
    public static let maxCapsuleWidth: Int = 296
    public static let capsuleHeight: Int = 64
    public static let horizontalPanelPadding: Int = 16
    /// Non-text horizontal budget inside the capsule:
    /// 24pt horizontal padding + 48pt clock dial + 11pt HStack spacing = 83pt.
    public static let capsuleLeadingChromeWidth: Int = 83
    /// Status dot (6pt) + HStack spacing (5pt) + rendering safety cushion (8pt).
    public static let statusRowOverheadWidth: Double = 19.0

    /// Deterministic width estimation for 11pt medium system/CJK font without requiring AppKit font loading.
    public static func estimatedSubtitleWidth(_ text: String) -> Double {
        var width: Double = 0.0
        for ch in text {
            width += estimatedCharacterWidth(ch)
        }
        return width
    }

    /// Computes ideal capsule width clamped to `[minCapsuleWidth, maxCapsuleWidth]`.
    public static func capsuleWidth(statusLabel: String, taskTag: String) -> Int {
        let raw = rawDesiredCapsuleWidth(statusLabel: statusLabel, taskTag: taskTag)
        return max(minCapsuleWidth, min(maxCapsuleWidth, Int(ceil(raw))))
    }

    /// Computes full adaptive layout metrics for PetHUDPanel across compact and expanded card states.
    public static func panelMetrics(
        statusLabel: String,
        taskTag: String,
        hasBubble: Bool = false,
        hasSnooze: Bool = false,
        hasHandoff: Bool = false,
        hasSceneNudge: Bool = false
    ) -> PetHUDCapsuleMetrics {
        let rawWidth = rawDesiredCapsuleWidth(statusLabel: statusLabel, taskTag: taskTag)
        let clampedCapsuleWidth = max(minCapsuleWidth, min(maxCapsuleWidth, Int(ceil(rawWidth))))
        let isLikelyTruncated = rawWidth > Double(maxCapsuleWidth)
        let textColumnWidth = max(118, clampedCapsuleWidth - capsuleLeadingChromeWidth)

        let compactBase = WindowGeometry.petHUDLayout(expanded: false)
        let expandedBase = WindowGeometry.petHUDLayout(expanded: true)

        let activeHandoff = hasHandoff && !hasSnooze
        let activeSceneNudge = hasSceneNudge && !hasSnooze && !activeHandoff

        let baseWidth: Int
        let baseHeight: Int
        if activeHandoff {
            baseWidth = max(expandedBase.width, 268)
            baseHeight = max(expandedBase.height, hasBubble ? 264 : 216)
        } else if activeSceneNudge {
            baseWidth = max(expandedBase.width, 264)
            baseHeight = max(expandedBase.height, hasBubble ? 248 : 202)
        } else if hasBubble || hasSnooze {
            baseWidth = expandedBase.width
            baseHeight = expandedBase.height
        } else {
            baseWidth = compactBase.width
            baseHeight = compactBase.height
        }

        let panelWidth = max(baseWidth, clampedCapsuleWidth + horizontalPanelPadding)
        return PetHUDCapsuleMetrics(
            capsuleWidth: clampedCapsuleWidth,
            textColumnWidth: textColumnWidth,
            panelWidth: panelWidth,
            panelHeight: baseHeight,
            isLikelyTruncated: isLikelyTruncated
        )
    }

    /// Keeps bottom-right anchor stable when PetHUD resizes (width growth/shrink or upper card toggle),
    /// clamping safely inside the current visible display bounds.
    public static func resizedPanelOrigin(
        oldFrame: WMRect,
        newSize: (w: Int, h: Int),
        visibleFrames: [WMRect],
        primaryFrame: WMRect
    ) -> (x: Int, y: Int) {
        let anchoredOrigin = (
            x: oldFrame.maxX - newSize.w,
            y: oldFrame.y
        )
        return WindowGeometry.safePanelOrigin(
            origin: anchoredOrigin,
            panelSize: newSize,
            visibleFrames: visibleFrames,
            primaryFrame: primaryFrame
        )
    }

    private static func rawDesiredCapsuleWidth(statusLabel: String, taskTag: String) -> Double {
        let subtitle = subtitleText(statusLabel: statusLabel, taskTag: taskTag)
        let textWidth = estimatedSubtitleWidth(subtitle)
        return Double(capsuleLeadingChromeWidth) + statusRowOverheadWidth + textWidth
    }

    public static func subtitleText(statusLabel: String, taskTag: String) -> String {
        let s = statusLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = taskTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeStatus = s.isEmpty ? "专注中" : s
        let safeTag = t.isEmpty ? "常规专注" : t
        return "\(safeStatus) · \(safeTag)"
    }

    private static func estimatedCharacterWidth(_ ch: Character) -> Double {
        if ch == " " || ch == "\t" {
            return 3.4
        }
        guard let scalar = ch.unicodeScalars.first else {
            return 6.4
        }
        if isEmojiScalar(scalar) || ch.unicodeScalars.count > 1 {
            return 13.0
        }
        if isWideCJKOrFullWidth(scalar) {
            return 11.4
        }
        switch ch {
        case "·", ".", ",", ":", ";", "!", "'", "|", "i", "l", "I", "1", "-", "/", "(", ")":
            return 4.2
        case "M", "W", "@", "%":
            return 8.8
        case "A"..."Z":
            return 7.4
        default:
            return 6.4
        }
    }

    private static func isWideCJKOrFullWidth(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x2E80...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x20000...0x2FA1F).contains(v)
    }

    private static func isEmojiScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x1F300...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v)
    }
}

/// Input snapshot used to build the PetHUD hover detail popover content.
public struct PetHUDHoverInput: Equatable {
    public let statusLabel: String
    public let countdownText: String
    public let isElapsedTime: Bool
    public let taskTag: String
    public let todayFullFocusCycles: Int
    public let taskMetadata: PetHUDTaskMetadata?
    public let canonicalTaskTitle: String?
    public let lockedFocusLabels: [String]

    public init(
        statusLabel: String,
        countdownText: String,
        isElapsedTime: Bool = false,
        taskTag: String,
        todayFullFocusCycles: Int,
        taskMetadata: PetHUDTaskMetadata? = nil,
        canonicalTaskTitle: String? = nil,
        lockedFocusLabels: [String] = []
    ) {
        self.statusLabel = statusLabel
        self.countdownText = countdownText
        self.isElapsedTime = isElapsedTime
        self.taskTag = taskTag
        self.todayFullFocusCycles = todayFullFocusCycles
        self.taskMetadata = taskMetadata
        let trimmedCanonical = canonicalTaskTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.canonicalTaskTitle = (trimmedCanonical?.isEmpty == false) ? trimmedCanonical : nil
        self.lockedFocusLabels = lockedFocusLabels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Structured, untruncated text blocks displayed inside the PetHUD hover detail popover.
public struct PetHUDHoverContent: Equatable {
    public let statusTimeLine: String
    public let fullTaskTag: String
    public let canonicalTitle: String?
    public let lockedFocusLabels: [String]
    public let projectName: String?
    public let nextStep: String?
    public let cyclesLine: String

    public init(
        statusTimeLine: String,
        fullTaskTag: String,
        canonicalTitle: String?,
        lockedFocusLabels: [String] = [],
        projectName: String?,
        nextStep: String?,
        cyclesLine: String
    ) {
        self.statusTimeLine = statusTimeLine
        self.fullTaskTag = fullTaskTag
        self.canonicalTitle = canonicalTitle
        self.lockedFocusLabels = lockedFocusLabels
        self.projectName = projectName
        self.nextStep = nextStep
        self.cyclesLine = cyclesLine
    }

    public var lockedFocusLine: String? {
        guard !lockedFocusLabels.isEmpty else { return nil }
        return "本轮焦点：\(lockedFocusLabels.joined(separator: " · "))"
    }

    public var projectLine: String? {
        projectName.map { "项目：\($0)" }
    }

    public var nextStepLine: String? {
        nextStep.map { "下一步：\($0)" }
    }

    public var hasMetadata: Bool {
        projectName != nil || nextStep != nil || canonicalTitle != nil || !lockedFocusLabels.isEmpty
    }

    public var plainTextSummary: String {
        var lines: [String] = [statusTimeLine, fullTaskTag]
        if let canonicalTitle {
            lines.append("关联任务：\(canonicalTitle)")
        }
        if let lockedFocusLine {
            lines.append(lockedFocusLine)
        }
        if let projectLine {
            lines.append(projectLine)
        }
        if let nextStepLine {
            lines.append(nextStepLine)
        }
        lines.append(cyclesLine)
        return lines.joined(separator: "\n")
    }
}

public enum PetHUDHoverEdge: String, Equatable {
    case above
    case below
}

public struct PetHUDHoverPlacement: Equatable {
    public let frame: WMRect
    public let edge: PetHUDHoverEdge

    public init(frame: WMRect, edge: PetHUDHoverEdge) {
        self.frame = frame
        self.edge = edge
    }
}

/// Pure formatting, size estimation, and screen-clamped placement logic for the PetHUD hover detail popover.
public enum PetHUDHoverLayout {
    public static let minPopoverWidth: Int = 224
    public static let maxPopoverWidth: Int = 308
    public static let defaultGap: Int = 8
    public static let defaultScreenMargin: Int = 8
    public static let hoverShowDelaySeconds: TimeInterval = 0.18

    public static func buildContent(from input: PetHUDHoverInput) -> PetHUDHoverContent {
        let status = input.statusLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeStatus = status.isEmpty ? "专注中" : status
        let clock = input.countdownText.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeClock = clock.isEmpty ? "00:00" : clock
        let timeQualifier = input.isElapsedTime ? "累计" : "剩余"
        let statusTimeLine = "\(safeStatus) · \(timeQualifier) \(safeClock)"

        let cleanedTag = input.taskTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullTaskTag = cleanedTag.isEmpty ? "常规专注" : cleanedTag

        let projectName = input.taskMetadata?.projectName
        let nextStep = input.taskMetadata?.nextStep

        let canonicalTitle: String? = {
            guard let rawTitle = input.taskMetadata?.taskTitle ?? input.canonicalTaskTitle else { return nil }
            let normTitle = MemoryHubTaskMatcher.normalize(rawTitle)
            let normTag = MemoryHubTaskMatcher.normalize(fullTaskTag)
            if !normTitle.isEmpty && normTitle != normTag {
                return rawTitle
            }
            return nil
        }()

        var seenLocked: Set<String> = []
        let dedupedLockedFocus = input.lockedFocusLabels.filter { label in
            let norm = MemoryHubTaskMatcher.normalize(label)
            guard !norm.isEmpty else { return false }
            return seenLocked.insert(norm).inserted
        }

        let safeCycles = max(0, input.todayFullFocusCycles)
        let cyclesLine = "今日已完成 \(safeCycles) 轮"

        return PetHUDHoverContent(
            statusTimeLine: statusTimeLine,
            fullTaskTag: fullTaskTag,
            canonicalTitle: canonicalTitle,
            lockedFocusLabels: dedupedLockedFocus,
            projectName: projectName,
            nextStep: nextStep,
            cyclesLine: cyclesLine
        )
    }

    /// Deterministic size estimate for wrapped hover content, used both in unit tests and as a minimum floor for AppKit layout.
    public static func estimatedPopoverSize(for content: PetHUDHoverContent) -> (w: Int, h: Int) {
        let horizontalPadding = 28.0 // 14pt left + 14pt right
        let statusW = PetHUDAdaptiveLayout.estimatedSubtitleWidth(content.statusTimeLine) + 18.0
        let tagW = PetHUDAdaptiveLayout.estimatedSubtitleWidth(content.fullTaskTag) * 1.18
        let titleW = content.canonicalTitle.map { PetHUDAdaptiveLayout.estimatedSubtitleWidth($0) + 16.0 } ?? 0
        let lockedW = content.lockedFocusLine.map { PetHUDAdaptiveLayout.estimatedSubtitleWidth($0) + 20.0 } ?? 0
        let projectW = content.projectLine.map { PetHUDAdaptiveLayout.estimatedSubtitleWidth($0) + 20.0 } ?? 0
        let nextStepW = content.nextStepLine.map { PetHUDAdaptiveLayout.estimatedSubtitleWidth($0) + 20.0 } ?? 0
        let cyclesW = PetHUDAdaptiveLayout.estimatedSubtitleWidth(content.cyclesLine) + 20.0

        let desiredInnerW = max(statusW, tagW, titleW, lockedW, projectW, nextStepW, cyclesW)
        let width = max(minPopoverWidth, min(maxPopoverWidth, Int(ceil(desiredInnerW + horizontalPadding))))
        let contentInnerWidth = Double(width) - horizontalPadding

        func wrappedLineCount(_ text: String, scale: Double = 1.0, leadingIconWidth: Double = 0.0) -> Int {
            let lineBudget = max(80.0, contentInnerWidth - leadingIconWidth)
            let explicitLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            var total = 0
            for sub in explicitLines {
                let w = PetHUDAdaptiveLayout.estimatedSubtitleWidth(String(sub)) * scale
                total += max(1, Int(ceil(w / lineBudget)))
            }
            return max(1, total)
        }

        // Top & bottom padding (24) + status header (18) + spacing (6) + full tag lines (19 each) + footer spacing & line (26)
        var height = 24 + 18 + 6
        height += wrappedLineCount(content.fullTaskTag, scale: 1.18) * 19

        if let canonicalTitle = content.canonicalTitle {
            height += 4 + wrappedLineCount(canonicalTitle, scale: 1.0, leadingIconWidth: 16.0) * 16
        }

        if let lockedFocusLine = content.lockedFocusLine {
            height += 4 + wrappedLineCount(lockedFocusLine, scale: 1.0, leadingIconWidth: 18.0) * 16
        }

        if content.projectName != nil || content.nextStep != nil {
            height += 12 // divider + spacing
            if let projectLine = content.projectLine {
                height += wrappedLineCount(projectLine, scale: 1.0, leadingIconWidth: 18.0) * 16 + 4
            }
            if let nextStepLine = content.nextStepLine {
                height += wrappedLineCount(nextStepLine, scale: 1.0, leadingIconWidth: 18.0) * 16 + 4
            }
        }

        height += 10 + 16 // footer spacing + cycles row
        return (w: width, h: max(92, height))
    }

    /// Computes smart above/below popover frame strictly clamped inside the screen's visible frame (AppKit bottom-left coordinates).
    public static func computePlacement(
        anchorRect: WMRect,
        popoverSize: (w: Int, h: Int),
        visibleFrames: [WMRect],
        primaryFrame: WMRect,
        gap: Int = defaultGap,
        screenMargin: Int = defaultScreenMargin
    ) -> PetHUDHoverPlacement {
        let screen = targetVisibleFrame(
            for: anchorRect,
            visibleFrames: visibleFrames,
            primaryFrame: primaryFrame
        )
        let popW = max(120, min(popoverSize.w, max(120, screen.w)))
        let popH = max(60, min(popoverSize.h, max(60, screen.h)))

        let minX = screen.x + screenMargin
        let maxX = screen.maxX - screenMargin - popW
        let idealX = anchorRect.centerX - popW / 2
        let clampedX: Int
        if minX <= maxX {
            clampedX = max(minX, min(idealX, maxX))
        } else {
            clampedX = max(screen.x, min(idealX, screen.maxX - popW))
        }

        let minY = screen.y + screenMargin
        let maxY = screen.maxY - screenMargin - popH

        let aboveY = anchorRect.maxY + gap
        let belowY = anchorRect.y - gap - popH
        let fitsAbove = (aboveY + popH) <= (screen.maxY - screenMargin) && aboveY >= screen.y
        let fitsBelow = belowY >= (screen.y + screenMargin) && (belowY + popH) <= screen.maxY

        let chosenEdge: PetHUDHoverEdge
        let rawY: Int
        if fitsAbove {
            chosenEdge = .above
            rawY = aboveY
        } else if fitsBelow {
            chosenEdge = .below
            rawY = belowY
        } else {
            let spaceAbove = screen.maxY - anchorRect.maxY
            let spaceBelow = anchorRect.y - screen.y
            if spaceAbove >= spaceBelow {
                chosenEdge = .above
                rawY = aboveY
            } else {
                chosenEdge = .below
                rawY = belowY
            }
        }

        let clampedY: Int
        if minY <= maxY {
            clampedY = max(minY, min(rawY, maxY))
        } else {
            clampedY = max(screen.y, min(rawY, screen.maxY - popH))
        }

        return PetHUDHoverPlacement(
            frame: WMRect(x: clampedX, y: clampedY, w: popW, h: popH),
            edge: chosenEdge
        )
    }

    private static func targetVisibleFrame(
        for anchorRect: WMRect,
        visibleFrames: [WMRect],
        primaryFrame: WMRect
    ) -> WMRect {
        guard !visibleFrames.isEmpty else { return primaryFrame }

        let cx = anchorRect.centerX
        let cy = anchorRect.centerY
        if let containing = visibleFrames.first(where: { vf in
            cx >= vf.x && cx <= vf.maxX && cy >= vf.y && cy <= vf.maxY
        }) {
            return containing
        }

        var best = primaryFrame
        var bestArea = -1
        for vf in visibleFrames {
            let interX = max(0, min(anchorRect.maxX, vf.maxX) - max(anchorRect.x, vf.x))
            let interY = max(0, min(anchorRect.maxY, vf.maxY) - max(anchorRect.y, vf.y))
            let area = interX * interY
            if area > bestArea {
                bestArea = area
                best = vf
            }
        }
        return bestArea > 0 ? best : primaryFrame
    }
}

/// Primary mouse-down routing decision for `DraggablePetHostingView`.
public enum PetHUDPrimaryClickAction: Equatable {
    case passToUpperCard
    case startDrag
    case doubleClickToggleTaskBoard
    case ignore
}

/// Pure, testable classifier separating primary-button double-click from single-tap and drag
/// so repositioning PetHUD never misfires the task board toggle.
public final class PetHUDClickGestureClassifier {
    public static let dragDistanceThreshold: Double = 2.0
    public static let doubleClickMaxDrift: Double = 8.0

    private var lastPrimaryInteractionWasDrag: Bool = false
    private var pendingTapScreenPoint: (x: Double, y: Double)?
    private var lastTapScreenPoint: (x: Double, y: Double)?

    public init() {}

    public func reset() {
        lastPrimaryInteractionWasDrag = false
        pendingTapScreenPoint = nil
        lastTapScreenPoint = nil
    }

    public func classifyMouseDown(
        isPrimaryLeftButton: Bool,
        isControlModified: Bool,
        clickCount: Int,
        isUpperInteractiveCardHit: Bool,
        screenX: Double,
        screenY: Double
    ) -> PetHUDPrimaryClickAction {
        guard isPrimaryLeftButton, !isControlModified else {
            return .ignore
        }
        if isUpperInteractiveCardHit {
            reset()
            return .passToUpperCard
        }
        if clickCount == 2 {
            guard !lastPrimaryInteractionWasDrag else {
                lastPrimaryInteractionWasDrag = false
                pendingTapScreenPoint = (screenX, screenY)
                return .startDrag
            }
            if let prev = lastTapScreenPoint {
                let drift = hypot(screenX - prev.x, screenY - prev.y)
                if drift > Self.doubleClickMaxDrift {
                    lastTapScreenPoint = nil
                    pendingTapScreenPoint = (screenX, screenY)
                    return .startDrag
                }
            }
            lastTapScreenPoint = nil
            pendingTapScreenPoint = nil
            return .doubleClickToggleTaskBoard
        }
        if clickCount == 1 {
            lastPrimaryInteractionWasDrag = false
            pendingTapScreenPoint = (screenX, screenY)
            return .startDrag
        }
        return .ignore
    }

    /// Finalizes a primary mouse drag/click sequence and returns `true` only when movement stayed
    /// strictly below `dragDistanceThreshold` (a genuine single tap, not a drag).
    @discardableResult
    public func completeDrag(deltaX: Double, deltaY: Double) -> Bool {
        let moved = hypot(deltaX, deltaY) >= Self.dragDistanceThreshold
        lastPrimaryInteractionWasDrag = moved
        if moved {
            lastTapScreenPoint = nil
            pendingTapScreenPoint = nil
            return false
        }
        lastTapScreenPoint = pendingTapScreenPoint
        pendingTapScreenPoint = nil
        return true
    }
}

public enum PetHUDTaskBoardToggleDecision: Equatable {
    case open
    case dismiss
    case keepOpenFromRecentSingleTap
    case ignoreRecentDismissFlicker
}

/// Pure anti-flicker toggle policy for double-clicking PetHUD to open/dismiss the task board overlay.
public enum PetHUDTaskBoardTogglePolicy {
    public static let defaultSingleTapOpenGuardSeconds: TimeInterval = 0.45
    public static let defaultExternalDismissGuardSeconds: TimeInterval = 0.30

    public static func decideDoubleClickToggle(
        isOverlayCurrentlyPresented: Bool,
        now: TimeInterval,
        lastOpenedByPetSingleTapAt: TimeInterval?,
        lastDismissedExternallyAt: TimeInterval?,
        singleTapGuardSeconds: TimeInterval = defaultSingleTapOpenGuardSeconds,
        externalDismissGuardSeconds: TimeInterval = defaultExternalDismissGuardSeconds
    ) -> PetHUDTaskBoardToggleDecision {
        if isOverlayCurrentlyPresented {
            if let openedAt = lastOpenedByPetSingleTapAt,
               now >= openedAt,
               (now - openedAt) <= singleTapGuardSeconds {
                return .keepOpenFromRecentSingleTap
            }
            return .dismiss
        }
        if let dismissedAt = lastDismissedExternallyAt,
           now >= dismissedAt,
           (now - dismissedAt) <= externalDismissGuardSeconds {
            return .ignoreRecentDismissFlicker
        }
        return .open
    }
}

