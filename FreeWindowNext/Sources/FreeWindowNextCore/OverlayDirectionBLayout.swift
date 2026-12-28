import Foundation
import CoreGraphics

/// Deterministic layout metrics computed for a specific overlay state so SwiftUI
/// never suffers from `NSHostingView` + `ScrollView` intrinsic-height collapse.
public struct OverlayDirectionBMetrics: Equatable, Sendable {
    public let panelWidth: CGFloat
    public let headerHeight: CGFloat
    public let listContentHeight: CGFloat
    public let listViewportHeight: CGFloat
    public let needsListScroll: Bool
    public let hintHeight: CGFloat
    public let addSectionHeight: CGFloat
    public let rulesDrawerHeight: CGFloat
    public let footerHeight: CGFloat
    public let panelHeight: CGFloat

    public init(
        panelWidth: CGFloat,
        headerHeight: CGFloat,
        listContentHeight: CGFloat,
        listViewportHeight: CGFloat,
        needsListScroll: Bool,
        hintHeight: CGFloat,
        addSectionHeight: CGFloat,
        rulesDrawerHeight: CGFloat,
        footerHeight: CGFloat,
        panelHeight: CGFloat
    ) {
        self.panelWidth = panelWidth
        self.headerHeight = headerHeight
        self.listContentHeight = listContentHeight
        self.listViewportHeight = listViewportHeight
        self.needsListScroll = needsListScroll
        self.hintHeight = hintHeight
        self.addSectionHeight = addSectionHeight
        self.rulesDrawerHeight = rulesDrawerHeight
        self.footerHeight = footerHeight
        self.panelHeight = panelHeight
    }
}

/// Pure geometric tokens and deterministic sizing math for the Direction B
/// ("Things 3 + Spotlight" warm native card) overlay in both modes:
/// - Morning Priority & Order Planner ("今日顺序", 620pt wide)
/// - Per-Cycle Proactive Recommendation ("开局确认", 560pt wide)
public enum OverlayDirectionBLayout {
    // MARK: - Panel Widths
    public static let morningPanelWidth: CGFloat = 620
    public static let cyclePromptPanelWidth: CGFloat = 560

    // MARK: - Concentric Corner Radii (outer - horizontalInset == rowHighlight)
    public static let outerCornerRadius: CGFloat = 14
    public static let rowHorizontalInset: CGFloat = 6
    public static let rowHighlightCornerRadius: CGFloat = outerCornerRadius - rowHorizontalInset // 8pt
    public static let kbdCornerRadius: CGFloat = 4
    public static let iconButtonCornerRadius: CGFloat = 6

    // MARK: - Spacious Padding, Row & Chrome Heights
    public static let panelHorizontalPadding: CGFloat = 20
    public static let rowInnerHorizontalPadding: CGFloat = panelHorizontalPadding - rowHorizontalInset // 14pt -> exact 20pt visual alignment
    public static let rowHeight: CGFloat = 44
    public static let rowSpacing: CGFloat = 3
    public static let listVerticalPadding: CGFloat = 4
    public static let inlineEditExtraHeight: CGFloat = 36

    public static let headerHeightNoSubtitle: CGFloat = 50
    public static let headerHeightWithSubtitle: CGFloat = 70
    public static let addRowHeight: CGFloat = 42
    public static let addSectionHeight: CGFloat = 52 // 42 + top 2 + bottom 8
    public static let hintRowHeight: CGFloat = 24
    public static let footerHeight: CGFloat = 42

    // Rules drawer deterministic heights
    public static let rulesDrawerBaseHeight: CGFloat = 44
    public static let rulesDrawerEmptyContentHeight: CGFloat = 26
    public static let rulesDrawerRowHeight: CGFloat = 30
    public static let rulesDrawerRowSpacing: CGFloat = 4
    public static let rulesDrawerMaxVisibleRows: Int = 4

    /// Up to 8 items always expand completely with zero clipping and zero scrollbar
    /// in BOTH Morning Planner and Cycle Prompt modes.
    public static let maxUnscrolledRows: Int = 8
    public static let minPanelHeight: CGFloat = 192
    public static let defaultScreenEdgeMargin: CGFloat = 24

    // MARK: - Typography & Control Sizes
    public static let titleFontSize: CGFloat = 16
    public static let rowFontSize: CGFloat = 14.5
    public static let metaFontSize: CGFloat = 12
    public static let kbdFontSize: CGFloat = 11
    public static let circleDiameter: CGFloat = 18
    public static let hoverButtonSize: CGFloat = 24
    public static let symbolSize: CGFloat = 13.5
    public static let textActionFontSize: CGFloat = 12
    public static let textActionHorizontalPadding: CGFloat = 6
    public static let textActionVerticalPadding: CGFloat = 3

    /// Clear, minimal Chinese trailing action titles (replacing ambiguous SF Symbols).
    public static func trailingActionTitles(isFormalSection: Bool) -> [String] {
        isFormalSection ? ["改天", "归档"] : ["完成", "改天", "不再推"]
    }

    // Dual-section deterministic chrome tokens
    public static let sectionHeaderHeight: CGFloat = 24
    public static let sectionDividerBlockHeight: CGFloat = 13 // top 6 + 1px line + bottom 6
    public static let emptyFormalRowHeight: CGFloat = 44
    public static let expandToggleRowHeight: CGFloat = 32
    public static let defaultVisibleRecommendedLimit: Int = 4
    /// Maximum unscrolled content height before smooth internal ScrollView engages (~8.5 rows + headers).
    public static let maxDualUnscrolledContentHeight: CGFloat = 460

    public static func panelWidth(isMorningPlanner: Bool) -> CGFloat {
        isMorningPlanner ? morningPanelWidth : cyclePromptPanelWidth
    }

    /// Exact natural height for the unified Dual-Section list ("今日清单" + "候选推荐" + optional expand row).
    public static func dualSectionContentHeight(
        formalCount: Int,
        recommendedTotalCount: Int,
        defaultVisibleRecommendedCount: Int = defaultVisibleRecommendedLimit,
        isRecommendedExpanded: Bool = false,
        isEditingAnyRow: Bool = false
    ) -> (
        formalSectionHeight: CGFloat,
        recommendedSectionHeight: CGFloat,
        visibleRecommendedCount: Int,
        hiddenRecommendedCount: Int,
        totalContentHeight: CGFloat
    ) {
        let formalRowsH: CGFloat
        if formalCount == 0 {
            formalRowsH = emptyFormalRowHeight
        } else {
            formalRowsH = CGFloat(formalCount) * rowHeight + CGFloat(max(0, formalCount - 1)) * rowSpacing
        }
        let formalSectionH = sectionHeaderHeight + formalRowsH

        let visibleRec = isRecommendedExpanded
            ? recommendedTotalCount
            : min(recommendedTotalCount, max(1, defaultVisibleRecommendedCount))
        let hiddenRec = max(0, recommendedTotalCount - visibleRec)

        let recommendedSectionH: CGFloat
        if recommendedTotalCount <= 0 {
            recommendedSectionH = 0
        } else {
            let recRowsH = CGFloat(visibleRec) * rowHeight + CGFloat(max(0, visibleRec - 1)) * rowSpacing
            let toggleH: CGFloat = (recommendedTotalCount > defaultVisibleRecommendedCount) ? (rowSpacing + expandToggleRowHeight) : 0
            recommendedSectionH = sectionDividerBlockHeight + sectionHeaderHeight + recRowsH + toggleH
        }

        let editExtra: CGFloat = (isEditingAnyRow && (formalCount > 0 || visibleRec > 0)) ? inlineEditExtraHeight : 0
        let total = formalSectionH + recommendedSectionH + listVerticalPadding + editExtra
        return (formalSectionH, recommendedSectionH, visibleRec, hiddenRec, total)
    }

    /// Computes complete deterministic panel & list viewport metrics for the Dual-Section layout.
    /// Zero half-row clipping when within viewport cap; smooth internal scrolling when expanded beyond cap.
    public static func computeDualSectionMetrics(
        isMorningPlanner: Bool,
        formalCount: Int,
        recommendedTotalCount: Int,
        defaultVisibleRecommendedCount: Int = defaultVisibleRecommendedLimit,
        isRecommendedExpanded: Bool = false,
        hasSubtitle: Bool,
        hasHint: Bool = false,
        isEditingAnyRow: Bool = false,
        isRulesDrawerExpanded: Bool = false,
        savedRuleCount: Int = 0,
        maxAvailableScreenHeight: CGFloat? = nil
    ) -> OverlayDirectionBMetrics {
        let width = panelWidth(isMorningPlanner: isMorningPlanner)
        let headerH = hasSubtitle ? headerHeightWithSubtitle : headerHeightNoSubtitle
        let hintH = hasHint ? hintRowHeight : 0
        let drawerH = rulesDrawerHeight(isExpanded: isRulesDrawerExpanded, savedRuleCount: savedRuleCount)
        let chromeH = headerH + hintH + addSectionHeight + drawerH + footerHeight

        let parts = dualSectionContentHeight(
            formalCount: formalCount,
            recommendedTotalCount: recommendedTotalCount,
            defaultVisibleRecommendedCount: defaultVisibleRecommendedCount,
            isRecommendedExpanded: isRecommendedExpanded,
            isEditingAnyRow: isEditingAnyRow
        )
        let fullContentH = parts.totalContentHeight
        let capByDefault = maxDualUnscrolledContentHeight + (isEditingAnyRow ? inlineEditExtraHeight : 0)
        var targetViewportH = fullContentH <= capByDefault ? fullContentH : capByDefault

        if let maxScreenH = maxAvailableScreenHeight {
            let maxPanelH = max(minPanelHeight, floor(maxScreenH - defaultScreenEdgeMargin * 2))
            let maxViewportByScreen = max(rowHeight * 2 + sectionHeaderHeight + listVerticalPadding, maxPanelH - chromeH)
            if targetViewportH > maxViewportByScreen {
                targetViewportH = maxViewportByScreen
            }
        }

        let needsScroll = fullContentH > targetViewportH + 0.5
        let totalHeight = max(minPanelHeight, ceil(chromeH + targetViewportH))

        return OverlayDirectionBMetrics(
            panelWidth: width,
            headerHeight: headerH,
            listContentHeight: fullContentH,
            listViewportHeight: ceil(targetViewportH),
            needsListScroll: needsScroll,
            hintHeight: hintH,
            addSectionHeight: addSectionHeight,
            rulesDrawerHeight: drawerH,
            footerHeight: footerHeight,
            panelHeight: totalHeight
        )
    }

    /// Exact natural height required to render `itemCount` rows without clipping.
    public static func fullListContentHeight(itemCount: Int, isEditingAnyRow: Bool = false) -> CGFloat {
        let effectiveRows = max(1, itemCount) // 0 items still shows one calm empty-state row
        let rowsHeight = CGFloat(effectiveRows) * rowHeight
            + CGFloat(max(0, effectiveRows - 1)) * rowSpacing
            + listVerticalPadding
        return rowsHeight + (isEditingAnyRow && itemCount > 0 ? inlineEditExtraHeight : 0)
    }

    /// Exact height for up to `maxUnscrolledRows` (8) rows before scrolling activates.
    public static func maxUnscrolledListHeight(isEditingAnyRow: Bool = false) -> CGFloat {
        fullListContentHeight(itemCount: maxUnscrolledRows, isEditingAnyRow: isEditingAnyRow)
    }

    /// Exact height for the collapsible rules drawer.
    public static func rulesDrawerHeight(isExpanded: Bool, savedRuleCount: Int) -> CGFloat {
        guard isExpanded else { return 0 }
        if savedRuleCount <= 0 {
            return rulesDrawerBaseHeight + rulesDrawerEmptyContentHeight
        }
        let visibleRules = min(savedRuleCount, rulesDrawerMaxVisibleRows)
        let listH = CGFloat(visibleRules) * rulesDrawerRowHeight
            + CGFloat(max(0, visibleRules - 1)) * rulesDrawerRowSpacing
        return rulesDrawerBaseHeight + listH + 8
    }

    /// Computes complete deterministic panel & list viewport metrics.
    /// Guarantees: for `itemCount <= 8` (when screen height allows),
    /// `listViewportHeight == listContentHeight` and `needsListScroll == false`.
    public static func computeMetrics(
        isMorningPlanner: Bool,
        itemCount: Int,
        hasSubtitle: Bool,
        hasHint: Bool = false,
        isEditingAnyRow: Bool = false,
        isRulesDrawerExpanded: Bool = false,
        savedRuleCount: Int = 0,
        maxAvailableScreenHeight: CGFloat? = nil
    ) -> OverlayDirectionBMetrics {
        let width = panelWidth(isMorningPlanner: isMorningPlanner)
        let headerH = hasSubtitle ? headerHeightWithSubtitle : headerHeightNoSubtitle
        let hintH = hasHint ? hintRowHeight : 0
        let drawerH = rulesDrawerHeight(isExpanded: isRulesDrawerExpanded, savedRuleCount: savedRuleCount)
        let chromeH = headerH + hintH + addSectionHeight + drawerH + footerHeight

        let fullContentH = fullListContentHeight(itemCount: itemCount, isEditingAnyRow: isEditingAnyRow)
        let capByRowLimit = maxUnscrolledListHeight(isEditingAnyRow: isEditingAnyRow)
        var targetViewportH = itemCount <= maxUnscrolledRows ? fullContentH : min(fullContentH, capByRowLimit)

        if let maxScreenH = maxAvailableScreenHeight {
            let maxPanelH = max(minPanelHeight, floor(maxScreenH - defaultScreenEdgeMargin * 2))
            let maxViewportByScreen = max(rowHeight * 2 + listVerticalPadding, maxPanelH - chromeH)
            if targetViewportH > maxViewportByScreen {
                targetViewportH = maxViewportByScreen
            }
        }

        let needsScroll = fullContentH > targetViewportH + 0.5
        let totalHeight = max(minPanelHeight, ceil(chromeH + targetViewportH))

        return OverlayDirectionBMetrics(
            panelWidth: width,
            headerHeight: headerH,
            listContentHeight: fullContentH,
            listViewportHeight: ceil(targetViewportH),
            needsListScroll: needsScroll,
            hintHeight: hintH,
            addSectionHeight: addSectionHeight,
            rulesDrawerHeight: drawerH,
            footerHeight: footerHeight,
            panelHeight: totalHeight
        )
    }

    /// Computes a Spotlight-inspired upper-center frame inside `visibleScreenFrame`
    /// (~18% down from the top of the visible frame), clamped cleanly within screen bounds.
    public static func centeredUpperFrame(
        panelWidth: CGFloat,
        panelHeight: CGFloat,
        visibleScreenFrame: CGRect,
        topOffsetRatio: CGFloat = 0.18,
        edgeMargin: CGFloat = defaultScreenEdgeMargin
    ) -> CGRect {
        let clampedWidth = min(panelWidth, max(320, visibleScreenFrame.width - edgeMargin * 2))
        let maxAllowedHeight = max(minPanelHeight, visibleScreenFrame.height - edgeMargin * 2)
        let clampedHeight = max(minPanelHeight, min(maxAllowedHeight, ceil(panelHeight)))

        let x = round(visibleScreenFrame.midX - clampedWidth / 2.0)
        let preferredTopInset = round(visibleScreenFrame.height * topOffsetRatio)
        let rawY = visibleScreenFrame.maxY - preferredTopInset - clampedHeight
        let minY = visibleScreenFrame.minY + edgeMargin
        let maxY = visibleScreenFrame.maxY - clampedHeight - edgeMargin
        let clampedY = max(minY, min(maxY, round(rawY)))

        return CGRect(x: x, y: clampedY, width: clampedWidth, height: clampedHeight)
    }

    /// Clamps a user-dragged overlay frame cleanly within a currently connected display's `visibleFrame`
    /// (falling back to `primaryFrame` if the previously used external display was disconnected).
    public static func clampedFrame(
        origin: CGPoint,
        panelWidth: CGFloat,
        panelHeight: CGFloat,
        visibleFrames: [CGRect],
        primaryFrame: CGRect,
        edgeMargin: CGFloat = 12
    ) -> CGRect {
        let candidate = CGRect(x: origin.x, y: origin.y, width: panelWidth, height: panelHeight)
        let targetScreen = resolveTargetScreen(
            for: candidate,
            visibleFrames: visibleFrames,
            primaryFrame: primaryFrame
        )
        let safeMarginX = min(edgeMargin, max(0, (targetScreen.width - panelWidth) / 2.0))
        let safeMarginY = min(edgeMargin, max(0, (targetScreen.height - panelHeight) / 2.0))
        let clampedW = min(panelWidth, max(320, targetScreen.width - safeMarginX * 2))
        let clampedH = max(minPanelHeight, min(max(minPanelHeight, targetScreen.height - safeMarginY * 2), ceil(panelHeight)))

        let minX = targetScreen.minX + safeMarginX
        let maxX = max(minX, targetScreen.maxX - clampedW - safeMarginX)
        let minY = targetScreen.minY + safeMarginY
        let maxY = max(minY, targetScreen.maxY - clampedH - safeMarginY)

        let clampedX = round(max(minX, min(maxX, origin.x)))
        let clampedY = round(max(minY, min(maxY, origin.y)))
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    /// Resizes a user-positioned overlay while anchoring its top edge (`maxY`) and horizontal center (`midX`),
    /// then clamping inside the target display's visible bounds so expanding/collapsing never jumps back to center.
    public static func resizedFramePreservingTopAnchor(
        previousFrame: CGRect,
        newWidth: CGFloat,
        newHeight: CGFloat,
        visibleFrames: [CGRect],
        primaryFrame: CGRect,
        edgeMargin: CGFloat = 12
    ) -> CGRect {
        let anchoredOrigin = CGPoint(
            x: round(previousFrame.midX - newWidth / 2.0),
            y: round(previousFrame.maxY - newHeight)
        )
        return clampedFrame(
            origin: anchoredOrigin,
            panelWidth: newWidth,
            panelHeight: newHeight,
            visibleFrames: visibleFrames,
            primaryFrame: primaryFrame,
            edgeMargin: edgeMargin
        )
    }

    private static func resolveTargetScreen(
        for rect: CGRect,
        visibleFrames: [CGRect],
        primaryFrame: CGRect
    ) -> CGRect {
        guard !visibleFrames.isEmpty else { return primaryFrame }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let containing = visibleFrames.first(where: { $0.contains(center) }) {
            return containing
        }
        var bestScreen = primaryFrame
        var bestArea: CGFloat = 0
        for vf in visibleFrames {
            let inter = rect.intersection(vf)
            if !inter.isNull {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = vf
                }
            }
        }
        return bestArea > 0 ? bestScreen : primaryFrame
    }

    /// Formats the calm, single-line secondary trigger reason shown beneath the
    /// "开局确认" title (no exclamation marks, no colored banners, no emoji).
    public static func calmTriggerReasonText(for reasons: [CycleProactiveTriggerReason]) -> String? {
        guard !reasons.isEmpty else { return nil }
        var seen: Set<String> = []
        var parts: [String] = []
        for reason in reasons {
            let label = reason.badgeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty && seen.insert(label).inserted {
                parts.append(label)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Lightweight in-memory snapshot of the Task Board dual-section content for instant (<50ms) first-frame open.
public struct TaskBoardCachedSnapshot: Equatable {
    public let formalTodos: [IntentionCandidate]
    public let recommendedCandidates: [IntentionCandidate]
    public let defaultVisibleRecommendedCount: Int
    public let pinnedIDs: Set<String>
    public let savedRules: [DeterministicTaskRule]
    public let suggestedRuleCondition: String?
    public let rhythmTip: String?
    public let highPriorityIDs: [String]

    public init(
        formalTodos: [IntentionCandidate],
        recommendedCandidates: [IntentionCandidate],
        defaultVisibleRecommendedCount: Int = OverlayDirectionBLayout.defaultVisibleRecommendedLimit,
        pinnedIDs: Set<String> = [],
        savedRules: [DeterministicTaskRule] = [],
        suggestedRuleCondition: String? = nil,
        rhythmTip: String? = nil,
        highPriorityIDs: [String] = []
    ) {
        self.formalTodos = formalTodos
        self.recommendedCandidates = recommendedCandidates
        self.defaultVisibleRecommendedCount = max(1, defaultVisibleRecommendedCount)
        self.pinnedIDs = pinnedIDs
        self.savedRules = savedRules
        self.suggestedRuleCondition = suggestedRuleCondition
        self.rhythmTip = rhythmTip
        self.highPriorityIDs = highPriorityIDs
    }

    /// True when visible content is identical so an async refresh can skip re-rendering completely (zero flicker).
    public func hasEquivalentVisibleContent(to other: TaskBoardCachedSnapshot) -> Bool {
        formalTodos == other.formalTodos
            && recommendedCandidates == other.recommendedCandidates
            && defaultVisibleRecommendedCount == other.defaultVisibleRecommendedCount
            && pinnedIDs == other.pinnedIDs
            && savedRules == other.savedRules
            && suggestedRuleCondition == other.suggestedRuleCondition
            && rhythmTip == other.rhythmTip
    }
}

public enum TaskBoardAsyncRefreshAction: Equatable {
    case skipStaleGeneration
    case skipIdentical
    case deferUntilEditFinishes
    case applyInPlace
}

/// Pure, testable coordinator policy governing background async refreshes of the open task board overlay.
public enum TaskBoardAsyncRefreshPolicy {
    public static func decide(
        requestGeneration: UInt64,
        latestGeneration: UInt64,
        currentSnapshot: TaskBoardCachedSnapshot,
        incomingSnapshot: TaskBoardCachedSnapshot,
        isEditingAnyRow: Bool
    ) -> TaskBoardAsyncRefreshAction {
        guard requestGeneration == latestGeneration else {
            return .skipStaleGeneration
        }
        if incomingSnapshot.hasEquivalentVisibleContent(to: currentSnapshot) {
            return .skipIdentical
        }
        if isEditingAnyRow {
            return .deferUntilEditFinishes
        }
        return .applyInPlace
    }
}
