import Foundation
import CoreGraphics

/// Pure geometric tokens and positioning math for the Direction B
/// ("Things 3 + Spotlight" warm native card) overlay in both modes:
/// - Morning Priority & Order Planner ("今日顺序", 560pt wide)
/// - Per-Cycle Proactive Recommendation ("开局确认", 480pt wide)
public enum OverlayDirectionBLayout {
    // MARK: - Panel Widths
    public static let morningPanelWidth: CGFloat = 560
    public static let cyclePromptPanelWidth: CGFloat = 480

    // MARK: - Concentric Corner Radii (outer - horizontalInset == rowHighlight)
    public static let outerCornerRadius: CGFloat = 14
    public static let rowHorizontalInset: CGFloat = 6
    public static let rowHighlightCornerRadius: CGFloat = outerCornerRadius - rowHorizontalInset // 8pt
    public static let kbdCornerRadius: CGFloat = 4
    public static let iconButtonCornerRadius: CGFloat = 6

    // MARK: - Row & Chrome Heights
    public static let rowHeight: CGFloat = 39
    public static let rowSpacing: CGFloat = 2
    public static let addRowHeight: CGFloat = 38
    public static let footerHeight: CGFloat = 34
    public static let morningMaxVisibleRows: Int = 8
    public static let cyclePromptMaxVisibleRows: Int = 4
    public static let minPanelHeight: CGFloat = 196
    public static let maxPanelHeight: CGFloat = 540

    // MARK: - Typography & Control Sizes
    public static let titleFontSize: CGFloat = 13.5
    public static let rowFontSize: CGFloat = 14
    public static let metaFontSize: CGFloat = 11
    public static let kbdFontSize: CGFloat = 11
    public static let circleDiameter: CGFloat = 16
    public static let hoverButtonSize: CGFloat = 22
    public static let symbolSize: CGFloat = 13

    public static func panelWidth(isMorningPlanner: Bool) -> CGFloat {
        isMorningPlanner ? morningPanelWidth : cyclePromptPanelWidth
    }

    /// Maximum scrollable list area height before internal vertical scrolling kicks in.
    public static func maxListHeight(isMorningPlanner: Bool) -> CGFloat {
        let maxRows = CGFloat(isMorningPlanner ? morningMaxVisibleRows : cyclePromptMaxVisibleRows)
        return maxRows * rowHeight + max(0, maxRows - 1) * rowSpacing
    }

    /// Computes a Spotlight-inspired upper-center frame inside `visibleScreenFrame`
    /// (~21% down from the top of the visible frame), clamped cleanly within screen bounds.
    public static func centeredUpperFrame(
        panelWidth: CGFloat,
        fittingHeight: CGFloat,
        visibleScreenFrame: CGRect,
        topOffsetRatio: CGFloat = 0.21,
        edgeMargin: CGFloat = 24
    ) -> CGRect {
        let clampedWidth = min(panelWidth, max(320, visibleScreenFrame.width - edgeMargin * 2))
        let maxAllowedHeight = min(maxPanelHeight, max(minPanelHeight, visibleScreenFrame.height - edgeMargin * 2))
        let clampedHeight = max(minPanelHeight, min(maxAllowedHeight, ceil(fittingHeight)))

        let x = round(visibleScreenFrame.midX - clampedWidth / 2.0)
        let preferredTopInset = round(visibleScreenFrame.height * topOffsetRatio)
        let rawY = visibleScreenFrame.maxY - preferredTopInset - clampedHeight
        let minY = visibleScreenFrame.minY + edgeMargin
        let maxY = visibleScreenFrame.maxY - clampedHeight - edgeMargin
        let clampedY = max(minY, min(maxY, round(rawY)))

        return CGRect(x: x, y: clampedY, width: clampedWidth, height: clampedHeight)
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
