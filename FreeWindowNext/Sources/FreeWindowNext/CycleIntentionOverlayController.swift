import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FreeWindowNextCore

struct UndoBannerState: Equatable {
    let id: String
    let message: String
    let undoCount: Int
}

final class CycleIntentionOverlayModel: ObservableObject {
    @Published var mode: ProactiveOverlayMode = .morningPlanner(rhythmTip: nil)
    /// Top section: finite, user-owned Formal Today's Checklist ("今日清单").
    @Published var formalTodos: [IntentionCandidate] = []
    /// Bottom section: Importance × Urgency ranked Candidate Recommendations ("候选推荐").
    @Published var recommendedCandidates: [IntentionCandidate] = []
    /// Collapsible bottom section: recently completed tasks restorable anytime (persists across restarts).
    @Published var completedTasks: [CompletedTaskDisplayItem] = []
    @Published var isCompletedExpanded: Bool = false
    @Published var defaultVisibleRecommendedCount: Int = OverlayDirectionBLayout.defaultVisibleRecommendedLimit
    @Published var isRecommendedExpanded: Bool = false

    @Published var pinnedIDs: Set<String> = []
    @Published var selectedIDs: [String] = []
    @Published var focusedCandidateID: String? = nil
    @Published var hoveredCandidateID: String? = nil
    @Published var hintMessage: String? = nil

    // Inline bottom light-add row state (Things 3 / Sunsama style, no modal form)
    @Published var isAddingTask: Bool = false
    @Published var newTaskTitle: String = ""
    @Published var newTaskIsP0: Bool = false
    @Published var addInputFocusRequestID: UInt64 = 0

    // Current active focus task metadata (populated for both morningPlanner & cycleChangePrompt modes)
    @Published var activeFocusTaskID: String? = nil
    @Published var activeFocusTaskTitle: String? = nil
    @Published var activeFocusCanonicalTitle: String? = nil

    // Inline row edit state (triggered via double-click or context menu)
    @Published var editingCandidateID: String? = nil
    @Published var editingTitleText: String = ""
    @Published var editingNextStepText: String = ""

    // Unlimited multi-step Undo state hosted inside the unified bottom bar (never auto-expires)
    @Published var undoBanner: UndoBannerState? = nil

    // Quiet deterministic workspace rule toggle & collapsible drawer
    @Published var suggestedRuleCondition: String? = nil
    @Published var rememberWorkspaceRule: Bool = true
    @Published var isRulesDrawerExpanded: Bool = false
    @Published var savedRules: [DeterministicTaskRule] = []

    // Deterministic viewport/panel metrics kept in sync with NSPanel frame
    @Published var layoutMetrics: OverlayDirectionBMetrics = OverlayDirectionBLayout.computeDualSectionMetrics(
        isMorningPlanner: true,
        formalCount: 0,
        recommendedTotalCount: 0,
        hasSubtitle: false
    )

    var visibleRecommendedCandidates: [IntentionCandidate] {
        if isRecommendedExpanded {
            return recommendedCandidates
        }
        return Array(recommendedCandidates.prefix(max(1, defaultVisibleRecommendedCount)))
    }

    var hiddenRecommendedCount: Int {
        max(0, recommendedCandidates.count - visibleRecommendedCandidates.count)
    }

    /// Unified keyboard-navigable order: Formal Todos followed by currently visible Candidate Recommendations.
    var navigableItems: [IntentionCandidate] {
        formalTodos + visibleRecommendedCandidates
    }

    /// Complete flat list across both sections (for lookup/confirmation).
    var allItems: [IntentionCandidate] {
        formalTodos + recommendedCandidates
    }

    var isMorningPlanner: Bool {
        if case .morningPlanner = mode { return true }
        return false
    }

    var currentActiveTaskInChangeMode: IntentionCandidate? {
        if case let .cycleChangePrompt(_, active) = mode { return active }
        return nil
    }

    var triggerReasons: [CycleProactiveTriggerReason] {
        if case let .cycleChangePrompt(reasons, _) = mode { return reasons }
        return []
    }

    var rhythmTip: String? {
        if case let .morningPlanner(tip) = mode { return tip }
        return nil
    }

    var subtitleText: String? {
        if !isMorningPlanner {
            return OverlayDirectionBLayout.calmTriggerReasonText(for: triggerReasons)
        }
        let trimmed = rhythmTip?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var panelWidth: CGFloat {
        layoutMetrics.panelWidth
    }

    func recomputeLayoutMetrics(maxAvailableScreenHeight: CGFloat? = nil) -> OverlayDirectionBMetrics {
        let metrics = OverlayDirectionBLayout.computeDualSectionMetrics(
            isMorningPlanner: isMorningPlanner,
            formalCount: formalTodos.count,
            recommendedTotalCount: recommendedCandidates.count,
            defaultVisibleRecommendedCount: defaultVisibleRecommendedCount,
            isRecommendedExpanded: isRecommendedExpanded,
            hasSubtitle: subtitleText != nil,
            hasHint: !(hintMessage?.isEmpty ?? true),
            isEditingAnyRow: editingCandidateID != nil,
            isRulesDrawerExpanded: isRulesDrawerExpanded,
            savedRuleCount: savedRules.count,
            maxAvailableScreenHeight: maxAvailableScreenHeight,
            completedCount: completedTasks.count,
            isCompletedExpanded: isCompletedExpanded
        )
        self.layoutMetrics = metrics
        return metrics
    }

    func reset(
        mode: ProactiveOverlayMode,
        formalTodos: [IntentionCandidate],
        recommendedCandidates: [IntentionCandidate],
        defaultVisibleRecommendedCount: Int = OverlayDirectionBLayout.defaultVisibleRecommendedLimit,
        pinnedIDs: Set<String>,
        suggestedRuleCondition: String?,
        savedRules: [DeterministicTaskRule],
        activeFocusTaskID: String? = nil,
        activeFocusTaskTitle: String? = nil,
        activeFocusCanonicalTitle: String? = nil,
        completedTasks: [CompletedTaskDisplayItem] = [],
        undoBanner: UndoBannerState? = nil
    ) {
        self.mode = mode
        self.formalTodos = formalTodos
        self.recommendedCandidates = recommendedCandidates
        self.completedTasks = completedTasks
        self.isCompletedExpanded = false
        self.defaultVisibleRecommendedCount = max(1, defaultVisibleRecommendedCount)
        self.isRecommendedExpanded = false
        self.pinnedIDs = pinnedIDs
        let firstNav = (formalTodos + Array(recommendedCandidates.prefix(max(1, defaultVisibleRecommendedCount)))).first
        self.selectedIDs = firstNav.map { [$0.id] } ?? []
        self.focusedCandidateID = firstNav?.id
        self.hoveredCandidateID = nil
        self.hintMessage = nil
        self.isAddingTask = formalTodos.isEmpty && recommendedCandidates.isEmpty
        self.newTaskTitle = ""
        self.newTaskIsP0 = false
        self.activeFocusTaskID = Self.nonEmptyTrimmed(activeFocusTaskID)
        self.activeFocusTaskTitle = Self.nonEmptyTrimmed(activeFocusTaskTitle)
        self.activeFocusCanonicalTitle = Self.nonEmptyTrimmed(activeFocusCanonicalTitle)
        self.editingCandidateID = nil
        self.editingTitleText = ""
        self.editingNextStepText = ""
        self.undoBanner = undoBanner
        self.suggestedRuleCondition = suggestedRuleCondition
        self.rememberWorkspaceRule = suggestedRuleCondition != nil
        self.isRulesDrawerExpanded = false
        self.savedRules = savedRules
    }

    func refreshDualSections(
        formalTodos updatedFormal: [IntentionCandidate],
        recommendedCandidates updatedRecommended: [IntentionCandidate],
        pinnedIDs: Set<String>,
        savedRules: [DeterministicTaskRule]? = nil,
        preferredFocusID: String? = nil,
        completedTasks updatedCompleted: [CompletedTaskDisplayItem]? = nil
    ) {
        let prevNav = navigableItems
        let prevFocusIndex = prevNav.firstIndex(where: { $0.id == focusedCandidateID })

        self.formalTodos = updatedFormal
        self.recommendedCandidates = updatedRecommended
        self.pinnedIDs = pinnedIDs
        if let savedRules {
            self.savedRules = savedRules
        }
        if let updatedCompleted {
            self.completedTasks = updatedCompleted
            if updatedCompleted.isEmpty {
                self.isCompletedExpanded = false
            }
        }
        if updatedRecommended.count <= defaultVisibleRecommendedCount {
            self.isRecommendedExpanded = false
        }

        let currentNav = navigableItems
        let validIDs = Set(currentNav.map(\.id))
        self.selectedIDs = self.selectedIDs.filter { validIDs.contains($0) }

        if let preferred = preferredFocusID, validIDs.contains(preferred) {
            self.focusedCandidateID = preferred
            self.selectedIDs = [preferred]
        } else if let currentFocus = focusedCandidateID, validIDs.contains(currentFocus) {
            if self.selectedIDs.isEmpty {
                self.selectedIDs = [currentFocus]
            }
        } else if let prevIdx = prevFocusIndex, !currentNav.isEmpty {
            let clamped = max(0, min(currentNav.count - 1, prevIdx))
            let nextID = currentNav[clamped].id
            self.focusedCandidateID = nextID
            if self.selectedIDs.isEmpty {
                self.selectedIDs = [nextID]
            }
        } else {
            self.focusedCandidateID = currentNav.first?.id
            if self.selectedIDs.isEmpty, let first = currentNav.first {
                self.selectedIDs = [first.id]
            }
        }
    }

    /// Keyboard actions strictly follow keyboard focus (mouse hover never steals keyboard selection).
    func keyboardFocusedCandidate() -> IntentionCandidate? {
        let nav = navigableItems
        if let focused = focusedCandidateID, let cand = nav.first(where: { $0.id == focused }) {
            return cand
        }
        if let sel = selectedIDs.first, let cand = nav.first(where: { $0.id == sel }) {
            return cand
        }
        return nav.first
    }

    func isCandidateInFormalSection(_ candidate: IntentionCandidate) -> Bool {
        formalTodos.contains(where: { $0.id == candidate.id })
    }

    func isCandidateInRecommendedSection(_ candidate: IntentionCandidate) -> Bool {
        recommendedCandidates.contains(where: { $0.id == candidate.id })
    }

    func isFocusedInRecommendedSection() -> Bool {
        guard let focused = keyboardFocusedCandidate() else { return false }
        return isCandidateInRecommendedSection(focused)
    }

    func moveFocus(delta: Int) {
        let nav = navigableItems
        guard !nav.isEmpty else { return }
        let curIdx = nav.firstIndex(where: { $0.id == focusedCandidateID }) ?? 0
        let nextIdx = max(0, min(nav.count - 1, curIdx + delta))
        let targetID = nav[nextIdx].id
        focusedCandidateID = targetID
        selectedIDs = [targetID]
    }

    static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var hasActiveFocusTask: Bool {
        if currentActiveTaskInChangeMode != nil { return true }
        if let id = activeFocusTaskID, !id.isEmpty { return true }
        if let title = activeFocusTaskTitle, !title.isEmpty, title != "常规专注" { return true }
        if let canonical = activeFocusCanonicalTitle, !canonical.isEmpty, canonical != "常规专注" { return true }
        return false
    }

    func isCurrentActiveTask(_ candidate: IntentionCandidate) -> Bool {
        let cKey = TaskTriageState.normalizeKey(candidate.taskID ?? candidate.id)
        let cRawIDKey = TaskTriageState.normalizeKey(candidate.id)
        if let active = currentActiveTaskInChangeMode {
            let aKey = TaskTriageState.normalizeKey(active.taskID ?? active.id)
            if cKey == aKey || cRawIDKey == aKey {
                return true
            }
        }
        if let activeID = activeFocusTaskID, !activeID.isEmpty {
            let normActiveID = TaskTriageState.normalizeKey(activeID)
            if !normActiveID.isEmpty && (cKey == normActiveID || cRawIDKey == normActiveID) {
                return true
            }
        }
        let candTitleKeys: Set<String> = Set([
            candidate.title,
            candidate.canonicalOriginalTitle,
            candidate.shortLabel,
            candidate.compactSummary.title,
        ].map { TaskTriageState.normalizeTitleKey($0) }.filter { $0.count >= 2 })

        for rawActiveTitle in [activeFocusCanonicalTitle, activeFocusTaskTitle].compactMap({ $0 }) {
            guard rawActiveTitle != "常规专注" else { continue }
            let norm = TaskTriageState.normalizeTitleKey(rawActiveTitle)
            if norm.count >= 2 && candTitleKeys.contains(norm) {
                return true
            }
        }
        return false
    }

    /// Quiet, monochrome trailing meta text at rest (strictly NO colored pill walls or emoji).
    func calmMetaLabel(for candidate: IntentionCandidate, isFormalSection: Bool) -> String? {
        if isFormalSection {
            // Active status is shown quietly inline beside the title so trailing space stays calm and uncluttered.
            return nil
        }
        // Recommended section: only top Importance × Urgency tiers show subtle grey text
        if let tierText = candidate.priorityTier?.calmBadgeText {
            return tierText
        }
        if !isMorningPlanner {
            if isCurrentActiveTask(candidate) { return "进行中" }
            if candidate.priority?.uppercased() == "P0" { return "重要紧急" }
        }
        return nil
    }
}

// MARK: - Direction B Semantic Palette

private struct DirectionBPalette {
    let isDark: Bool
    let highContrast: Bool
    let reduceTransparency: Bool

    var warmSurfaceTint: Color {
        if reduceTransparency { return .clear }
        return isDark
            ? Color(red: 0.188, green: 0.180, blue: 0.165).opacity(0.42)
            : Color(red: 1.0, green: 0.988, blue: 0.969).opacity(0.62)
    }

    var innerStroke: Color {
        if isDark {
            return Color.white.opacity(highContrast ? 0.24 : 0.13)
        }
        return Color.black.opacity(highContrast ? 0.22 : 0.09)
    }

    var rowFocusedFill: Color {
        if isDark {
            return Color.white.opacity(highContrast ? 0.16 : 0.11)
        }
        return Color.black.opacity(highContrast ? 0.11 : 0.068)
    }

    var rowHoverFill: Color {
        if isDark {
            return Color.white.opacity(highContrast ? 0.10 : 0.06)
        }
        return Color.black.opacity(highContrast ? 0.07 : 0.04)
    }

    var iconButtonHoverFill: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.07)
    }

    var textActionHoverFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var kbdFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    var kbdStroke: Color {
        isDark ? Color.white.opacity(highContrast ? 0.22 : 0.13) : Color.black.opacity(highContrast ? 0.20 : 0.10)
    }

    var separator: Color {
        Color(nsColor: .separatorColor).opacity(highContrast ? 0.9 : 0.65)
    }

    var primaryText: Color { Color(nsColor: .labelColor) }
    var secondaryText: Color { Color(nsColor: .secondaryLabelColor) }
    var tertiaryText: Color { Color(nsColor: .tertiaryLabelColor) }
    var accent: Color { Color(nsColor: .controlAccentColor) }
    var destructiveHover: Color { Color(nsColor: .systemRed).opacity(0.85) }
}

// MARK: - Drag Reorder Delegate

private struct CandidateDropDelegate: DropDelegate {
    let targetCandidate: IntentionCandidate
    @Binding var draggedID: String?
    let candidates: [IntentionCandidate]
    let onReorder: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedID,
              draggedID != targetCandidate.id,
              let fromIdx = candidates.firstIndex(where: { $0.id == draggedID }),
              let toIdx = candidates.firstIndex(where: { $0.id == targetCandidate.id }) else {
            return
        }
        var ids = candidates.map(\.id)
        let moved = ids.remove(at: fromIdx)
        ids.insert(moved, at: toIdx)
        onReorder(ids)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

// MARK: - Direction B Native Warm Card View

private struct CycleIntentionOverlayView: View {
    @ObservedObject var model: CycleIntentionOverlayModel
    let onSelectCandidate: (String) -> Void
    let onSwitchToCandidate: (IntentionCandidate) -> Void
    let onConfirmSelection: () -> Void
    let onKeepCurrentTask: () -> Void
    let onSkip: () -> Void
    let onClose: () -> Void
    let onTriageAction: (IntentionCandidate, TaskTriageActionKind) -> Void
    let onTogglePin: (IntentionCandidate) -> Void
    let onMoveCandidate: (IntentionCandidate, Int) -> Void
    let onReorderCandidates: ([String]) -> Void
    let onAddCustomTask: (String, String) -> Void
    let onSaveEditTask: (IntentionCandidate, String, String) -> Void
    let onUndo: () -> Void
    let onRestoreCompleted: (CompletedTaskDisplayItem) -> Void
    let onDeleteRule: (DeterministicTaskRule) -> Void
    let onUserInteraction: () -> Void
    let onWindowDragEnded: () -> Void
    let onLayoutChange: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @FocusState private var addInputFocused: Bool
    @FocusState private var editTitleFocused: Bool
    @State private var draggedCandidateID: String? = nil
    @State private var hoveredCircleID: String? = nil
    @State private var hoveredCompletedID: String? = nil
    @State private var hoveredActionKey: String? = nil
    @State private var isHoveringCloseButton: Bool = false

    private var palette: DirectionBPalette {
        DirectionBPalette(
            isDark: colorScheme == .dark,
            highContrast: colorSchemeContrast == .increased,
            reduceTransparency: reduceTransparency
        )
    }

    private var metrics: OverlayDirectionBMetrics {
        model.layoutMetrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
                .frame(height: metrics.headerHeight, alignment: .topLeading)

            listSection
                .frame(height: metrics.listViewportHeight, alignment: .top)

            if let hint = model.hintMessage, !hint.isEmpty {
                Text(hint)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
                    .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
                    .frame(height: metrics.hintHeight, alignment: .center)
            }

            lightAddRow
                .padding(.horizontal, OverlayDirectionBLayout.rowHorizontalInset)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .frame(height: metrics.addSectionHeight, alignment: .center)

            if model.isRulesDrawerExpanded {
                rulesDrawerSection
                    .frame(height: metrics.rulesDrawerHeight, alignment: .top)
            }

            footerBarSection
                .frame(height: metrics.footerHeight)
        }
        .frame(width: metrics.panelWidth, height: metrics.panelHeight, alignment: .topLeading)
        .background(
            ZStack {
                palette.warmSurfaceTint
                OverlayWindowDragHandleView(
                    tooltip: nil,
                    onDragStarted: onUserInteraction,
                    onDragEnded: onWindowDragEnded
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: OverlayDirectionBLayout.outerCornerRadius, style: .circular))
        .overlay(
            RoundedRectangle(cornerRadius: OverlayDirectionBLayout.outerCornerRadius, style: .circular)
                .strokeBorder(palette.innerStroke, lineWidth: 1)
        )
        .onChange(of: model.isAddingTask) { adding in
            if adding {
                DispatchQueue.main.async { addInputFocused = true }
            } else {
                addInputFocused = false
            }
        }
        .onChange(of: model.addInputFocusRequestID) { _ in
            if model.isAddingTask {
                DispatchQueue.main.async { addInputFocused = true }
            }
        }
        .onChange(of: model.isRulesDrawerExpanded) { _ in
            onLayoutChange()
        }
    }

    // MARK: - Spacious Minimal Header (Direction B + Native Drag Handle + Quiet Close)

    private var headerSection: some View {
        let subtitleTooltip: String? = {
            guard let subtitle = model.subtitleText else { return nil }
            return model.isMorningPlanner
                ? subtitle
                : model.triggerReasons.map(\.detailText).joined(separator: "；")
        }()

        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.isMorningPlanner ? "今日顺序" : "开局确认")
                        .font(.system(size: OverlayDirectionBLayout.titleFontSize, weight: .semibold))
                        .foregroundColor(palette.primaryText)

                    Spacer(minLength: 8)

                    Text(model.formalTodos.isEmpty ? "今日已清空" : "今日 \(model.formalTodos.count) 项")
                        .font(.system(size: OverlayDirectionBLayout.metaFontSize, weight: .regular))
                        .foregroundColor(palette.tertiaryText)
                }

                if let subtitle = model.subtitleText {
                    Text(subtitle)
                        .font(.system(size: OverlayDirectionBLayout.metaFontSize, weight: .regular))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(
                OverlayWindowDragHandleView(
                    tooltip: subtitleTooltip,
                    onDragStarted: onUserInteraction,
                    onDragEnded: onWindowDragEnded
                )
            )

            Button {
                onUserInteraction()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(isHoveringCloseButton ? palette.primaryText : palette.tertiaryText)
                    .frame(
                        width: OverlayDirectionBLayout.hoverButtonSize,
                        height: OverlayDirectionBLayout.hoverButtonSize
                    )
                    .background(
                        RoundedRectangle(
                            cornerRadius: OverlayDirectionBLayout.iconButtonCornerRadius,
                            style: .continuous
                        )
                        .fill(isHoveringCloseButton ? palette.iconButtonHoverFill : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringCloseButton = hovering
            }
            .offset(y: -2)
            .help("关闭 (Esc)")
            .accessibilityLabel("关闭任务看板")
        }
        .padding(.leading, OverlayDirectionBLayout.panelHorizontalPadding)
        .padding(.trailing, OverlayDirectionBLayout.panelHorizontalPadding - 4)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    // MARK: - Deterministic Unclipped Dual-Section List ("今日清单" + "候选推荐")

    @ViewBuilder
    private var listSection: some View {
        if metrics.needsListScroll {
            ScrollView(.vertical, showsIndicators: true) {
                dualSectionStack
            }
            .frame(height: metrics.listViewportHeight)
        } else {
            dualSectionStack
                .frame(height: metrics.listViewportHeight, alignment: .top)
        }
    }

    private var dualSectionStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Top Section: Formal Today's Checklist ("今日清单", finite & user-owned)
            sectionHeaderRow(title: "今日清单", countText: "\(model.formalTodos.count)")

            if model.formalTodos.isEmpty {
                HStack(spacing: 8) {
                    Text(
                        model.recommendedCandidates.isEmpty
                            ? "今日清单已清空，可在下方添加今日事项"
                            : "今日清单已清空，可从下方候选收入或新增"
                    )
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    Spacer()
                }
                .frame(height: OverlayDirectionBLayout.emptyFormalRowHeight)
                .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
            } else {
                VStack(spacing: OverlayDirectionBLayout.rowSpacing) {
                    ForEach(Array(model.formalTodos.enumerated()), id: \.element.id) { idx, cand in
                        taskRow(index: idx, candidate: cand, isFormalSection: true)
                            .if(model.isMorningPlanner && model.formalTodos.count > 1) { view in
                                view
                                    .onDrop(
                                        of: [UTType.text],
                                        delegate: CandidateDropDelegate(
                                            targetCandidate: cand,
                                            draggedID: $draggedCandidateID,
                                            candidates: model.formalTodos,
                                            onReorder: onReorderCandidates
                                        )
                                    )
                            }
                    }
                }
                .padding(.horizontal, OverlayDirectionBLayout.rowHorizontalInset)
            }

            // 2. Bottom Section: Candidate Recommendations ("候选推荐", ranked by Importance × Urgency)
            if !model.recommendedCandidates.isEmpty {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: 1)
                    .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
                    .padding(.vertical, 6)

                sectionHeaderRow(title: "候选推荐", countText: "\(model.recommendedCandidates.count)")

                VStack(spacing: OverlayDirectionBLayout.rowSpacing) {
                    ForEach(Array(model.visibleRecommendedCandidates.enumerated()), id: \.element.id) { idx, cand in
                        taskRow(index: idx, candidate: cand, isFormalSection: false)
                    }

                    if model.recommendedCandidates.count > model.defaultVisibleRecommendedCount {
                        recommendedExpandToggleRow
                    }
                }
                .padding(.horizontal, OverlayDirectionBLayout.rowHorizontalInset)
            }

            // 3. Collapsible Bottom Section: Recently Completed ("已完成 N", collapsed by default, restorable anytime)
            if !model.completedTasks.isEmpty {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: 1)
                    .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
                    .padding(.vertical, 6)

                VStack(spacing: OverlayDirectionBLayout.rowSpacing) {
                    completedExpandToggleRow

                    if model.isCompletedExpanded {
                        ForEach(model.completedTasks) { item in
                            completedTaskRow(item)
                        }
                    }
                }
                .padding(.horizontal, OverlayDirectionBLayout.rowHorizontalInset)
            }
        }
        .padding(.vertical, 2)
    }

    private func sectionHeaderRow(title: String, countText: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.tertiaryText)
            Text(countText)
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(palette.tertiaryText.opacity(0.8))
            Spacer()
        }
        .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
        .frame(height: OverlayDirectionBLayout.sectionHeaderHeight)
    }

    private var recommendedExpandToggleRow: some View {
        Button {
            onUserInteraction()
            model.isRecommendedExpanded.toggle()
            onLayoutChange()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.isRecommendedExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.tertiaryText)
                Text(
                    model.isRecommendedExpanded
                        ? "收起较低优先级项"
                        : "展开其余 \(model.hiddenRecommendedCount) 项"
                )
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(palette.tertiaryText)
                Spacer()
            }
            .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
            .frame(height: OverlayDirectionBLayout.expandToggleRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.isRecommendedExpanded ? "折叠低优先级候选" : "查看其余较低优先级候选")
    }

    private var completedExpandToggleRow: some View {
        Button {
            onUserInteraction()
            model.isCompletedExpanded.toggle()
            onLayoutChange()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.isCompletedExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(palette.tertiaryText)
                Text("已完成 \(model.completedTasks.count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(palette.tertiaryText)
                Spacer()
            }
            .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
            .frame(height: OverlayDirectionBLayout.expandToggleRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.isCompletedExpanded ? "收起已完成记录" : "展开已完成记录，可随时撤销还原")
    }

    private func completedTaskRow(_ item: CompletedTaskDisplayItem) -> some View {
        let isHovered = hoveredCompletedID == item.id
        let isCircleHovered = hoveredCircleID == "done-\(item.id)"
        let tooltipLines = [
            item.canonicalOriginalTitle,
            item.wasFormalTodo ? "原属：今日清单（点击撤销还原）" : "原属：候选推荐（点击撤销还原）",
        ]

        return ZStack(alignment: .leading) {
            RoundedRectangle(
                cornerRadius: OverlayDirectionBLayout.rowHighlightCornerRadius,
                style: .continuous
            )
            .fill(isHovered ? palette.rowHoverFill : Color.clear)

            HStack(alignment: .center, spacing: 11) {
                Button {
                    onUserInteraction()
                    onRestoreCompleted(item)
                } label: {
                    Image(systemName: isCircleHovered ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: OverlayDirectionBLayout.circleDiameter - 1, weight: .light))
                        .foregroundColor(isCircleHovered ? palette.accent : palette.tertiaryText.opacity(0.75))
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    let key = "done-\(item.id)"
                    hoveredCircleID = hovering ? key : (hoveredCircleID == key ? nil : hoveredCircleID)
                }
                .help("撤销完成并还原")
                .accessibilityLabel("撤销完成「\(item.title)」")

                Text(item.title)
                    .font(.system(size: OverlayDirectionBLayout.rowFontSize - 0.5, weight: .regular))
                    .foregroundColor(palette.secondaryText)
                    .strikethrough(true, color: palette.tertiaryText.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isHovered {
                    rowTextActionButton(
                        key: "restore-\(item.id)",
                        title: "撤销",
                        help: "撤销完成并还原至原位置",
                        emphasized: true
                    ) {
                        onRestoreCompleted(item)
                    }
                }
            }
            .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
            .frame(height: OverlayDirectionBLayout.rowHeight)
        }
        .contentShape(Rectangle())
        .help(tooltipLines.joined(separator: "\n"))
        .onHover { hovering in
            if hovering {
                hoveredCompletedID = item.id
            } else if hoveredCompletedID == item.id {
                hoveredCompletedID = nil
            }
        }
    }

    private func taskRow(index: Int, candidate: IntentionCandidate, isFormalSection: Bool) -> some View {
        let isFocused = model.focusedCandidateID == candidate.id
        let isHovered = model.hoveredCandidateID == candidate.id
        let showActions = isFocused || isHovered
        let isPinned = model.pinnedIDs.contains(TaskTriageState.normalizeKey(candidate.taskID ?? candidate.id))
        let isEditing = model.editingCandidateID == candidate.id
        let isCurrentActive = isFormalSection && model.isCurrentActiveTask(candidate)
        let isFirst = isFormalSection && index == 0
        let isLast = isFormalSection && index == model.formalTodos.count - 1
        let isCircleHovered = hoveredCircleID == candidate.id
        let canReorderFormal = isFormalSection && model.isMorningPlanner && model.formalTodos.count > 1

        return Group {
            if isEditing {
                inlineEditRow(candidate: candidate)
            } else {
                ZStack(alignment: .leading) {
                    RoundedRectangle(
                        cornerRadius: OverlayDirectionBLayout.rowHighlightCornerRadius,
                        style: .continuous
                    )
                    .fill(
                        isFocused
                            ? palette.rowFocusedFill
                            : (isHovered ? palette.rowHoverFill : Color.clear)
                    )

                    if isFocused {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(palette.accent)
                            .frame(width: 2)
                            .padding(.vertical, 10)
                            .padding(.leading, 2)
                    }

                    HStack(alignment: .center, spacing: 11) {
                        if isFormalSection {
                            // Formal Todo: Things 3 light circular check control (18pt; click to complete + 5s Undo)
                            Button {
                                onUserInteraction()
                                onTriageAction(candidate, .complete)
                            } label: {
                                Image(systemName: isCircleHovered ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: OverlayDirectionBLayout.circleDiameter, weight: .light))
                                    .foregroundColor(isCircleHovered ? palette.accent : palette.tertiaryText)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredCircleID = hovering ? candidate.id : (hoveredCircleID == candidate.id ? nil : hoveredCircleID)
                            }
                            .help("标为已完成 (E)")
                            .accessibilityLabel("完成「\(candidate.title)」")
                        } else {
                            // Recommended Candidate: quiet plus.circle leading action (click to promote into Today's Checklist + 5s Undo)
                            Button {
                                onUserInteraction()
                                onTriageAction(candidate, .promote)
                            } label: {
                                Image(systemName: isCircleHovered ? "plus.circle.fill" : "plus.circle")
                                    .font(.system(size: OverlayDirectionBLayout.circleDiameter - 1, weight: .light))
                                    .foregroundColor(isCircleHovered ? palette.accent : palette.tertiaryText.opacity(0.82))
                                    .frame(width: 20, height: 20)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredCircleID = hovering ? candidate.id : (hoveredCircleID == candidate.id ? nil : hoveredCircleID)
                            }
                            .help("加入今日清单 (A)")
                            .accessibilityLabel("加入今日清单「\(candidate.title)」")
                        }

                        // Single-line two-part compact typography (Direction B):
                        // - Recommendations always render as <=5-unit primary title + secondary short description.
                        // - Formal todos render the same two-part hierarchy when formatted as `短标题：短介绍`,
                        //   or single clean primary title for custom freeform entries.
                        // Selection, double-click inline edit, and formal-list drag live strictly on this
                        // content area so leading & trailing action buttons never have clicks swallowed.
                        HStack(spacing: 6) {
                            candidateTitleLabel(for: candidate, isFormalSection: isFormalSection, isFocused: isFocused)

                            if isCurrentActive {
                                Text("进行中")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(palette.accent)
                                    .fixedSize(horizontal: true, vertical: false)
                            }

                            if isPinned && isFormalSection {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10, weight: .regular))
                                    .foregroundColor(palette.tertiaryText)
                                    .help("已置顶（豁免 TTL 自动沉底）")
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            beginInlineEdit(for: candidate)
                        }
                        .onTapGesture(count: 1) {
                            onSelectCandidate(candidate.id)
                        }
                        .if(canReorderFormal) { view in
                            view.onDrag {
                                draggedCandidateID = candidate.id
                                onUserInteraction()
                                return NSItemProvider(object: candidate.id as NSString)
                            }
                        }

                        // Right trailing slot: zero visual clutter at rest; clear, quiet Chinese text actions on hover/focus
                        if showActions {
                            HStack(spacing: 2) {
                                if isFormalSection && !isCurrentActive {
                                    let switchLabel = model.hasActiveFocusTask ? "切换" : "开始"
                                    rowTextActionButton(
                                        key: "\(candidate.id)-switch",
                                        title: switchLabel,
                                        help: model.hasActiveFocusTask ? "切换当前专注为此任务" : "开始专注此任务",
                                        emphasized: true
                                    ) {
                                        onSwitchToCandidate(candidate)
                                    }
                                }

                                if !isFormalSection {
                                    rowTextActionButton(
                                        key: "\(candidate.id)-complete",
                                        title: "完成",
                                        help: "标为已完成 (E)"
                                    ) {
                                        onTriageAction(candidate, .complete)
                                    }
                                }

                                rowTextActionButton(
                                    key: "\(candidate.id)-snooze",
                                    title: "改天",
                                    help: "今日不做，明天再看 (H)"
                                ) {
                                    onTriageAction(candidate, .snoozeToday)
                                }

                                rowTextActionButton(
                                    key: "\(candidate.id)-archive",
                                    title: isFormalSection ? "归档" : "不再推",
                                    help: isFormalSection ? "归档移出清单 (X)" : "归档，不再主动推荐 (X)"
                                ) {
                                    onTriageAction(candidate, .archive)
                                }

                                if canReorderFormal {
                                    HStack(spacing: 1) {
                                        rowSymbolButton(
                                            key: "\(candidate.id)-up",
                                            systemName: "chevron.up",
                                            hoverSymbolName: nil,
                                            help: "上移优先级 (⌥↑)",
                                            isDestructive: false,
                                            disabled: isFirst,
                                            compactWidth: 18
                                        ) {
                                            onMoveCandidate(candidate, -1)
                                        }

                                        rowSymbolButton(
                                            key: "\(candidate.id)-down",
                                            systemName: "chevron.down",
                                            hoverSymbolName: nil,
                                            help: "下移优先级 (⌥↓)",
                                            isDestructive: false,
                                            disabled: isLast,
                                            compactWidth: 18
                                        ) {
                                            onMoveCandidate(candidate, 1)
                                        }
                                    }
                                    .padding(.leading, 2)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        } else if let calmMeta = model.calmMetaLabel(for: candidate, isFormalSection: isFormalSection) {
                            Text(calmMeta)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(palette.tertiaryText)
                        } else if canReorderFormal {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(palette.tertiaryText.opacity(0.72))
                                .frame(width: 20, height: 20)
                                .help("拖拽或按 ⌥↑ / ⌥↓ 调整顺序")
                        }
                    }
                    .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
                    .frame(height: OverlayDirectionBLayout.rowHeight)
                }
                .contentShape(Rectangle())
                .help(rowTooltip(for: candidate))
                .onHover { hovering in
                    if hovering {
                        model.hoveredCandidateID = candidate.id
                    } else if model.hoveredCandidateID == candidate.id {
                        model.hoveredCandidateID = nil
                    }
                }
                .contextMenu {
                    if isFormalSection && !isCurrentActive {
                        Button(model.hasActiveFocusTask ? "切换为此专注任务" : "开始专注此任务") {
                            onSwitchToCandidate(candidate)
                        }
                        Divider()
                    }
                    if !isFormalSection {
                        Button("加入今日清单 (A)") {
                            onTriageAction(candidate, .promote)
                        }
                        Divider()
                    }
                    Button("编辑标题与下一步…") {
                        beginInlineEdit(for: candidate)
                    }
                    if isFormalSection {
                        Button(isPinned ? "取消置顶" : "置顶（豁免 TTL 自动沉底）") {
                            onTogglePin(candidate)
                        }
                    }
                    if canReorderFormal {
                        Divider()
                        Button("上移优先级 (⌥↑)") {
                            onMoveCandidate(candidate, -1)
                        }
                        .disabled(isFirst)
                        Button("下移优先级 (⌥↓)") {
                            onMoveCandidate(candidate, 1)
                        }
                        .disabled(isLast)
                    }
                    Divider()
                    Button("标为已完成 (E)") {
                        onTriageAction(candidate, .complete)
                    }
                    Button("改天再看 (H)") {
                        onTriageAction(candidate, .snoozeToday)
                    }
                    Button(isFormalSection ? "归档 (X)" : "不再推荐 (X)") {
                        onTriageAction(candidate, .archive)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(candidate.title)
                .accessibilityHint(
                    isFormalSection
                        ? "E 完成，H 改天，X 归档，回车新建任务"
                        : "A 加入今日，E 完成，H 改天，X 不再推"
                )
            }
        }
    }

    private func inlineEditRow(candidate: IntentionCandidate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("任务标题", text: $model.editingTitleText)
                    .textFieldStyle(.plain)
                    .font(.system(size: OverlayDirectionBLayout.rowFontSize, weight: .medium))
                    .foregroundColor(palette.primaryText)
                    .focused($editTitleFocused)
                    .onChange(of: model.editingTitleText) { _ in onUserInteraction() }

                Button("保存") {
                    saveInlineEdit(for: candidate)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(palette.accent)

                Button("取消") {
                    model.editingCandidateID = nil
                    onLayoutChange()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(palette.secondaryText)
            }

            TextField("下一步动作（可选）", text: $model.editingNextStepText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(palette.secondaryText)
                .onChange(of: model.editingNextStepText) { _ in onUserInteraction() }
        }
        .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
        .padding(.vertical, 10)
        .frame(height: OverlayDirectionBLayout.rowHeight + OverlayDirectionBLayout.inlineEditExtraHeight)
        .background(
            RoundedRectangle(
                cornerRadius: OverlayDirectionBLayout.rowHighlightCornerRadius,
                style: .continuous
            )
            .fill(palette.rowFocusedFill)
        )
        .onAppear {
            DispatchQueue.main.async {
                editTitleFocused = true
                onLayoutChange()
            }
        }
    }

    @ViewBuilder
    private func candidateTitleLabel(
        for candidate: IntentionCandidate,
        isFormalSection: Bool,
        isFocused: Bool
    ) -> some View {
        let twoPart: (title: String, summary: String)? = {
            if !isFormalSection {
                let compact = candidate.compactSummary
                return (compact.title, compact.summary)
            }
            if let dt = candidate.displayTitle, !dt.isEmpty {
                return (dt, candidate.displaySummary ?? "")
            }
            return nil
        }()

        if let parts = twoPart {
            if parts.summary.isEmpty {
                Text(parts.title)
                    .font(.system(
                        size: OverlayDirectionBLayout.rowFontSize,
                        weight: .medium
                    ))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                HStack(spacing: 0) {
                    Text(parts.title)
                        .font(.system(
                            size: OverlayDirectionBLayout.rowFontSize,
                            weight: .medium
                        ))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text("：")
                        .font(.system(
                            size: OverlayDirectionBLayout.rowFontSize - 0.5,
                            weight: .regular
                        ))
                        .foregroundColor(palette.tertiaryText)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(parts.summary)
                        .font(.system(
                            size: OverlayDirectionBLayout.rowFontSize - 0.5,
                            weight: isFocused ? .medium : .regular
                        ))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else {
            Text(candidate.title)
                .font(.system(
                    size: OverlayDirectionBLayout.rowFontSize,
                    weight: isFocused ? .medium : .regular
                ))
                .foregroundColor(palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func beginInlineEdit(for candidate: IntentionCandidate) {
        onUserInteraction()
        model.isAddingTask = false
        model.editingCandidateID = candidate.id
        model.editingTitleText = candidate.isFormalTodo ? candidate.title : candidate.formattedCompactLine
        model.editingNextStepText = candidate.nextStep ?? ""
        DispatchQueue.main.async {
            editTitleFocused = true
            onLayoutChange()
        }
    }

    private func saveInlineEdit(for candidate: IntentionCandidate) {
        let trimmed = model.editingTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSaveEditTask(candidate, trimmed, model.editingNextStepText)
        model.editingCandidateID = nil
        onLayoutChange()
    }

    private func rowTooltip(for candidate: IntentionCandidate) -> String {
        let fullTitle = candidate.canonicalOriginalTitle
        var parts: [String] = [fullTitle]
        if let project = candidate.project, !project.isEmpty {
            parts.append("项目：\(project)")
        }
        if let nextStep = candidate.nextStep, !nextStep.isEmpty {
            parts.append("下一步：\(nextStep)")
        }
        if !candidate.reason.isEmpty {
            parts.append("来源：\(candidate.reason)")
        }
        return parts.joined(separator: "\n")
    }

    private func rowTextActionButton(
        key: String,
        title: String,
        help: String,
        emphasized: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isBtnHovered = hoveredActionKey == key
        let textColor: Color = {
            if emphasized { return palette.accent }
            return isBtnHovered ? palette.primaryText : palette.secondaryText
        }()
        return Button {
            onUserInteraction()
            action()
        } label: {
            Text(title)
                .font(.system(size: OverlayDirectionBLayout.textActionFontSize, weight: emphasized ? .medium : .regular))
                .foregroundColor(textColor)
                .padding(.horizontal, OverlayDirectionBLayout.textActionHorizontalPadding)
                .padding(.vertical, OverlayDirectionBLayout.textActionVerticalPadding)
                .background(
                    RoundedRectangle(
                        cornerRadius: OverlayDirectionBLayout.iconButtonCornerRadius,
                        style: .continuous
                    )
                    .fill(isBtnHovered ? palette.textActionHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            hoveredActionKey = hovering ? key : (hoveredActionKey == key ? nil : hoveredActionKey)
        }
        .help(help)
        .accessibilityLabel(help)
    }

    private func rowSymbolButton(
        key: String,
        systemName: String,
        hoverSymbolName: String?,
        help: String,
        isDestructive: Bool,
        disabled: Bool = false,
        compactWidth: CGFloat = OverlayDirectionBLayout.hoverButtonSize,
        action: @escaping () -> Void
    ) -> some View {
        let isBtnHovered = hoveredActionKey == key && !disabled
        let symbol = (isBtnHovered ? (hoverSymbolName ?? systemName) : systemName)
        let fgColor: Color = {
            if disabled { return palette.tertiaryText.opacity(0.45) }
            if isBtnHovered && isDestructive { return palette.destructiveHover }
            if isBtnHovered { return palette.primaryText }
            return palette.secondaryText
        }()

        return Button {
            onUserInteraction()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: OverlayDirectionBLayout.symbolSize, weight: .regular))
                .foregroundColor(fgColor)
                .frame(width: compactWidth, height: OverlayDirectionBLayout.hoverButtonSize)
                .background(
                    RoundedRectangle(
                        cornerRadius: OverlayDirectionBLayout.iconButtonCornerRadius,
                        style: .continuous
                    )
                    .fill(isBtnHovered ? palette.iconButtonHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering in
            hoveredActionKey = hovering ? key : (hoveredActionKey == key ? nil : hoveredActionKey)
        }
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - Light Inline Add Row (No Secondary Popup)

    private var lightAddRow: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: "plus")
                .font(.system(size: 13.5, weight: .regular))
                .foregroundColor(model.isAddingTask ? palette.secondaryText : palette.tertiaryText)
                .frame(width: 20, height: 20)

            if model.isAddingTask {
                TextField("添加今日事项（回车连续新建，Esc 退出）", text: $model.newTaskTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: OverlayDirectionBLayout.rowFontSize, weight: .regular))
                    .foregroundColor(palette.primaryText)
                    .focused($addInputFocused)
                    .onChange(of: model.newTaskTitle) { _ in onUserInteraction() }

                if !model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        onUserInteraction()
                        model.newTaskIsP0.toggle()
                    } label: {
                        Text("高优")
                            .font(.system(size: 11, weight: model.newTaskIsP0 ? .medium : .regular))
                            .foregroundColor(model.newTaskIsP0 ? palette.accent : palette.tertiaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(model.newTaskIsP0 ? palette.accent.opacity(0.12) : palette.kbdFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("设为高优并置顶")
                }
            } else {
                Button {
                    onUserInteraction()
                    model.editingCandidateID = nil
                    model.isAddingTask = true
                    DispatchQueue.main.async { addInputFocused = true }
                } label: {
                    Text("添加今日事项")
                        .font(.system(size: OverlayDirectionBLayout.rowFontSize, weight: .regular))
                        .foregroundColor(palette.tertiaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, OverlayDirectionBLayout.rowInnerHorizontalPadding)
        .frame(height: OverlayDirectionBLayout.addRowHeight)
        .background(
            RoundedRectangle(
                cornerRadius: OverlayDirectionBLayout.rowHighlightCornerRadius,
                style: .continuous
            )
            .fill(model.isAddingTask ? palette.rowHoverFill : Color.clear)
        )
    }

    // MARK: - Quiet Collapsible Rules Drawer

    private var rulesDrawerSection: some View {
        let visibleRules = min(model.savedRules.count, OverlayDirectionBLayout.rulesDrawerMaxVisibleRows)
        let scrollHeight = CGFloat(visibleRules) * OverlayDirectionBLayout.rulesDrawerRowHeight
            + CGFloat(max(0, visibleRules - 1)) * OverlayDirectionBLayout.rulesDrawerRowSpacing

        return VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)

            HStack {
                Text("本地工作区映射规则（优先于自动推理）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.secondaryText)
                Spacer()
                Button("收起") {
                    onUserInteraction()
                    model.isRulesDrawerExpanded = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(palette.tertiaryText)
            }

            if model.savedRules.isEmpty {
                Text("暂无已保存规则；确认焦点时保持「记住映射」开启即可自动沉淀。")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(palette.tertiaryText)
                    .frame(height: OverlayDirectionBLayout.rulesDrawerEmptyContentHeight, alignment: .leading)
            } else {
                ScrollView(.vertical, showsIndicators: model.savedRules.count > OverlayDirectionBLayout.rulesDrawerMaxVisibleRows) {
                    VStack(spacing: OverlayDirectionBLayout.rulesDrawerRowSpacing) {
                        ForEach(model.savedRules) { rule in
                            HStack(spacing: 6) {
                                Text(rule.kind.displayLabel)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(palette.secondaryText)
                                Text(rule.ruleConditionDescription)
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundColor(palette.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(palette.tertiaryText)
                                Text(rule.targetTaskTitle)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(palette.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Button {
                                    onDeleteRule(rule)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(palette.tertiaryText)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .help("删除此规则")
                                .accessibilityLabel("删除规则 \(rule.ruleConditionDescription)")
                            }
                            .padding(.horizontal, 10)
                            .frame(height: OverlayDirectionBLayout.rulesDrawerRowHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.rowHoverFill)
                            )
                        }
                    }
                }
                .frame(height: scrollHeight)
            }
        }
        .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
        .padding(.bottom, 8)
    }

    // MARK: - Unified Minimal Footer Bar (kbd Badges + 5s Undo + Quiet Controls)

    private var footerBarSection: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.separator)
                .frame(height: 1)

            HStack(alignment: .center, spacing: 10) {
                if let undo = model.undoBanner {
                    HStack(spacing: 8) {
                        Text(undo.message)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Button {
                            onUndo()
                        } label: {
                            Text(undo.undoCount > 1 ? "撤销 (\(undo.undoCount))" : "撤销")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .help("撤销最近操作（不限时，⌘Z 可连续撤回）")

                        kbdBadge("⌘Z")
                    }
                    .transition(.opacity)
                } else {
                    HStack(spacing: 8) {
                        if model.isFocusedInRecommendedSection() {
                            kbdPair("A", "加入")
                            kbdPair("E", "完成")
                            kbdPair("H", "改天")
                            kbdPair("X", "不再推")
                        } else {
                            kbdPair("↵", "新建")
                            kbdPair("E", "完成")
                            kbdPair("H", "改天")
                            kbdPair("X", "归档")
                        }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 12) {
                    if let cond = model.suggestedRuleCondition, !cond.isEmpty {
                        Button {
                            onUserInteraction()
                            model.rememberWorkspaceRule.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: model.rememberWorkspaceRule ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundColor(model.rememberWorkspaceRule ? palette.accent : palette.tertiaryText)
                                Text("记住映射")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundColor(palette.tertiaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("记住此工作区映射：\(cond)")
                    }

                    Button {
                        onUserInteraction()
                        model.isRulesDrawerExpanded.toggle()
                    } label: {
                        Text(model.savedRules.isEmpty ? "规则" : "规则 \(model.savedRules.count)")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(model.isRulesDrawerExpanded ? palette.primaryText : palette.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .help("查看或管理本地确定性规则")

                    if !model.isMorningPlanner, model.currentActiveTaskInChangeMode != nil {
                        Button("保持") {
                            onKeepCurrentTask()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(palette.secondaryText)
                    }

                    Button(primaryActionButtonTitle) {
                        onConfirmSelection()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(model.allItems.isEmpty ? palette.tertiaryText : palette.accent)
                    .disabled(model.allItems.isEmpty)
                }
            }
            .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
            .frame(height: OverlayDirectionBLayout.footerHeight - 1)
        }
    }

    private var primaryActionButtonTitle: String {
        if model.isFocusedInRecommendedSection() {
            return model.hasActiveFocusTask ? "加入并切换" : "加入并开始"
        }
        if let focused = model.keyboardFocusedCandidate(), model.isCurrentActiveTask(focused) {
            return "保持"
        }
        return model.hasActiveFocusTask ? "切换" : "开始"
    }

    private func kbdPair(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            kbdBadge(key)
            Text(label)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(palette.tertiaryText)
        }
    }

    private func kbdBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: OverlayDirectionBLayout.kbdFontSize, weight: .medium))
            .foregroundColor(palette.secondaryText)
            .padding(.horizontal, 5)
            .frame(minWidth: 19, minHeight: 19)
            .background(
                RoundedRectangle(cornerRadius: OverlayDirectionBLayout.kbdCornerRadius, style: .continuous)
                    .fill(palette.kbdFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: OverlayDirectionBLayout.kbdCornerRadius, style: .continuous)
                    .strokeBorder(palette.kbdStroke, lineWidth: 1)
            )
    }
}

private extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

// MARK: - Native AppKit Window Drag Handle (reliable inside borderless NSPanel + NSHostingView)

private final class OverlayDragHandleNSView: NSView {
    var onDragStarted: (() -> Void)?
    var onDragEnded: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown,
              event.buttonNumber == 0,
              !event.modifierFlags.contains(.control) else {
            super.mouseDown(with: event)
            return
        }
        let startOrigin = window?.frame.origin ?? .zero
        onDragStarted?()
        window?.performDrag(with: event)
        let endOrigin = window?.frame.origin ?? .zero
        if hypot(endOrigin.x - startOrigin.x, endOrigin.y - startOrigin.y) >= 1.0 {
            onDragEnded?()
        }
    }
}

private struct OverlayWindowDragHandleView: NSViewRepresentable {
    let tooltip: String?
    let onDragStarted: () -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> OverlayDragHandleNSView {
        let view = OverlayDragHandleNSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.toolTip = tooltip
        view.onDragStarted = onDragStarted
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: OverlayDragHandleNSView, context: Context) {
        if nsView.toolTip != tooltip {
            nsView.toolTip = tooltip
        }
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

// MARK: - Borderless Keyable Floating Panel

private final class KeyableIntentionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Overlay Controller (Native NSVisualEffectView .popover + 9-Slice Mask Host)

final class CycleIntentionOverlayController {
    private var panel: KeyableIntentionPanel?
    private var effectView: NSVisualEffectView?
    private var hostingView: NSHostingView<CycleIntentionOverlayView>?
    private let model = CycleIntentionOverlayModel()
    private var keyMonitor: Any?
    private var moveObserver: NSObjectProtocol?
    private var moveClampWorkItem: DispatchWorkItem?
    private weak var previouslyActiveApp: NSRunningApplication?
    private var visibilityAnimationToken: UInt64 = 0
    private var isDismissing: Bool = false
    private(set) var lastExternalDismissAt: TimeInterval?
    private var customUserOrigin: CGPoint?
    private var isProgrammaticFrameUpdate: Bool = false
    private var deferredAsyncSnapshot: TaskBoardCachedSnapshot?

    var onSelectionConfirmed: (([String], [String], Bool) -> Void)?
    var onSwitchToCandidate: ((IntentionCandidate, [String], Bool) -> Void)?
    var onPromoteAndStart: ((IntentionCandidate, Bool) -> Void)?
    var onKeepCurrentTask: ((IntentionCandidate) -> Void)?
    var onRejectionSubmitted: ((String?, Bool) -> Void)?
    var onSkipped: (() -> Void)?
    var onCloseRequested: (() -> Void)?
    var onUserInteraction: (() -> Void)?
    var onTriageAction: ((IntentionCandidate, TaskTriageActionKind) -> Void)?
    var onTogglePin: ((IntentionCandidate) -> Void)?
    var onReorderCandidates: (([String]) -> Void)?
    var onAddCustomTask: ((String, String) -> Void)?
    var onSaveEditTask: ((IntentionCandidate, String, String, Bool) -> Void)?
    var onUndoRequested: (() -> Void)?
    var onRestoreCompleted: ((CompletedTaskDisplayItem) -> Void)?
    var onDeleteRuleRequested: ((DeterministicTaskRule) -> Void)?

    deinit {
        removeKeyMonitor()
        moveClampWorkItem?.cancel()
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
    }

    var isVisible: Bool {
        (panel?.isVisible ?? false) && !isDismissing
    }

    var rememberWorkspaceRuleChecked: Bool {
        model.rememberWorkspaceRule
    }

    /// Creates a crisp 9-slice rounded-rect mask image so `NSVisualEffectView`
    /// clips its behind-window backdrop cleanly at all 4 corners with zero white square halo.
    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = ceil(cornerRadius * 2 + 2)
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    func show(
        mode: ProactiveOverlayMode,
        formalTodos: [IntentionCandidate],
        recommendedCandidates: [IntentionCandidate],
        defaultVisibleRecommendedCount: Int = OverlayDirectionBLayout.defaultVisibleRecommendedLimit,
        pinnedIDs: Set<String> = [],
        suggestedRuleCondition: String? = nil,
        savedRules: [DeterministicTaskRule] = [],
        activeFocusTaskID: String? = nil,
        activeFocusTaskTitle: String? = nil,
        activeFocusCanonicalTitle: String? = nil,
        completedTasks: [CompletedTaskDisplayItem] = [],
        latestUndo: TaskTriageUndoEntry? = nil,
        undoCount: Int = 0
    ) {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previouslyActiveApp = front
        }

        deferredAsyncSnapshot = nil
        let initialUndo = Self.makeUndoBannerState(entry: latestUndo, count: undoCount)
        model.reset(
            mode: mode,
            formalTodos: formalTodos,
            recommendedCandidates: recommendedCandidates,
            defaultVisibleRecommendedCount: defaultVisibleRecommendedCount,
            pinnedIDs: pinnedIDs,
            suggestedRuleCondition: suggestedRuleCondition,
            savedRules: savedRules,
            activeFocusTaskID: activeFocusTaskID,
            activeFocusTaskTitle: activeFocusTaskTitle,
            activeFocusCanonicalTitle: activeFocusCanonicalTitle,
            completedTasks: completedTasks,
            undoBanner: initialUndo
        )

        let targetScreen = preferredDisplayScreen()
        let metrics = model.recomputeLayoutMetrics(maxAvailableScreenHeight: targetScreen.visibleFrame.height)

        let wasVisible = isVisible
        if let existing = panel, hostingView != nil {
            // Reuse existing NSPanel + NSHostingView without rebuilding SwiftUI root view tree.
            presentPanel(existing, on: targetScreen, animateEntrance: !wasVisible)
            return
        }

        let rootView = makeRootView()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: metrics.panelWidth, height: metrics.panelHeight))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let visualEffect = NSVisualEffectView()
        visualEffect.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.isEmphasized = true
        visualEffect.maskImage = Self.makeRoundedMaskImage(cornerRadius: OverlayDirectionBLayout.outerCornerRadius)
        visualEffect.wantsLayer = true
        visualEffect.layer?.backgroundColor = NSColor.clear.cgColor
        visualEffect.layer?.cornerRadius = OverlayDirectionBLayout.outerCornerRadius
        visualEffect.layer?.cornerCurve = .circular
        visualEffect.layer?.masksToBounds = true

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        visualEffect.addSubview(hosting)
        container.addSubview(visualEffect)

        NSLayoutConstraint.activate([
            visualEffect.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            visualEffect.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            visualEffect.topAnchor.constraint(equalTo: container.topAnchor),
            visualEffect.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            hosting.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
        ])

        let p = KeyableIntentionPanel(
            contentRect: NSRect(x: 0, y: 0, width: metrics.panelWidth, height: metrics.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.contentView = container

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: p,
            queue: .main
        ) { [weak self, weak p] _ in
            guard let self, let p, !self.isProgrammaticFrameUpdate else { return }
            self.customUserOrigin = p.frame.origin
            self.moveClampWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.clampAndRememberDraggedPosition()
            }
            self.moveClampWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        self.panel = p
        self.effectView = visualEffect
        self.hostingView = hosting

        presentPanel(p, on: targetScreen, animateEntrance: true)
    }

    func updateLiveState(
        formalTodos: [IntentionCandidate],
        recommendedCandidates: [IntentionCandidate],
        pinnedIDs: Set<String>,
        savedRules: [DeterministicTaskRule]? = nil,
        preferredFocusID: String? = nil,
        activeFocusTaskID: String? = nil,
        activeFocusTaskTitle: String? = nil,
        activeFocusCanonicalTitle: String? = nil,
        completedTasks: [CompletedTaskDisplayItem]? = nil
    ) {
        deferredAsyncSnapshot = nil
        let wasAddingTask = model.isAddingTask
        if activeFocusTaskID != nil || activeFocusTaskTitle != nil || activeFocusCanonicalTitle != nil {
            model.activeFocusTaskID = CycleIntentionOverlayModel.nonEmptyTrimmed(activeFocusTaskID)
            model.activeFocusTaskTitle = CycleIntentionOverlayModel.nonEmptyTrimmed(activeFocusTaskTitle)
            model.activeFocusCanonicalTitle = CycleIntentionOverlayModel.nonEmptyTrimmed(activeFocusCanonicalTitle)
        }
        model.refreshDualSections(
            formalTodos: formalTodos,
            recommendedCandidates: recommendedCandidates,
            pinnedIDs: pinnedIDs,
            savedRules: savedRules,
            preferredFocusID: preferredFocusID,
            completedTasks: completedTasks
        )
        resizeAndPositionPanel(on: preferredDisplayScreen(), animated: true)
        if wasAddingTask && model.isAddingTask {
            // Preserve continuous multi-task Enter entry without losing TextField focus during resize/refresh.
            model.addInputFocusRequestID &+= 1
        }
    }

    /// Builds a snapshot of the currently rendered Task Board state for flicker-free async diffing.
    func currentVisibleSnapshot() -> TaskBoardCachedSnapshot {
        TaskBoardCachedSnapshot(
            formalTodos: model.formalTodos,
            recommendedCandidates: model.recommendedCandidates,
            defaultVisibleRecommendedCount: model.defaultVisibleRecommendedCount,
            pinnedIDs: model.pinnedIDs,
            savedRules: model.savedRules,
            suggestedRuleCondition: model.suggestedRuleCondition,
            rhythmTip: model.rhythmTip,
            completedTasks: model.completedTasks
        )
    }

    /// Smoothly applies a background-refreshed snapshot in place without flickering or losing
    /// active keyboard focus, inline editing, or bottom add-task input.
    @discardableResult
    func applyAsyncRefresh(
        snapshot: TaskBoardCachedSnapshot,
        requestGeneration: UInt64,
        latestGeneration: UInt64
    ) -> TaskBoardAsyncRefreshAction {
        let action = TaskBoardAsyncRefreshPolicy.decide(
            requestGeneration: requestGeneration,
            latestGeneration: latestGeneration,
            currentSnapshot: currentVisibleSnapshot(),
            incomingSnapshot: snapshot,
            isEditingAnyRow: model.editingCandidateID != nil
        )
        switch action {
        case .skipStaleGeneration, .skipIdentical:
            return action
        case .deferUntilEditFinishes:
            deferredAsyncSnapshot = snapshot
            return action
        case .applyInPlace:
            deferredAsyncSnapshot = nil
            applySnapshotInPlace(snapshot)
            return action
        }
    }

    private func applySnapshotInPlace(_ snapshot: TaskBoardCachedSnapshot) {
        let prevMetrics = model.layoutMetrics
        if case .morningPlanner = model.mode, model.rhythmTip != snapshot.rhythmTip {
            model.mode = .morningPlanner(rhythmTip: snapshot.rhythmTip)
        }
        if model.suggestedRuleCondition != snapshot.suggestedRuleCondition {
            let hadSuggestion = model.suggestedRuleCondition != nil
            model.suggestedRuleCondition = snapshot.suggestedRuleCondition
            if !hadSuggestion && snapshot.suggestedRuleCondition != nil {
                model.rememberWorkspaceRule = true
            }
        }
        model.defaultVisibleRecommendedCount = snapshot.defaultVisibleRecommendedCount
        model.refreshDualSections(
            formalTodos: snapshot.formalTodos,
            recommendedCandidates: snapshot.recommendedCandidates,
            pinnedIDs: snapshot.pinnedIDs,
            savedRules: snapshot.savedRules,
            preferredFocusID: nil,
            completedTasks: snapshot.completedTasks
        )
        let targetScreen = preferredDisplayScreen()
        let nextMetrics = model.recomputeLayoutMetrics(maxAvailableScreenHeight: targetScreen.visibleFrame.height)
        if abs(nextMetrics.panelHeight - prevMetrics.panelHeight) > 0.5
            || abs(nextMetrics.panelWidth - prevMetrics.panelWidth) > 0.5 {
            resizeAndPositionPanel(on: targetScreen, animated: true)
        }
    }

    private func flushDeferredAsyncRefreshIfReady() {
        guard model.editingCandidateID == nil, let pending = deferredAsyncSnapshot else { return }
        deferredAsyncSnapshot = nil
        if !pending.hasEquivalentVisibleContent(to: currentVisibleSnapshot()) {
            applySnapshotInPlace(pending)
        }
    }

    /// Re-clamps any remembered user-dragged position (and visible panel) inside connected displays
    /// when external monitors are plugged or unplugged.
    func reconcileScreenBounds() {
        let (vfs, primary) = currentScreenVisibleFrames()
        guard let primary else { return }
        if let saved = customUserOrigin {
            let width = panel?.frame.width ?? model.layoutMetrics.panelWidth
            let height = panel?.frame.height ?? model.layoutMetrics.panelHeight
            let clamped = OverlayDirectionBLayout.clampedFrame(
                origin: saved,
                panelWidth: width,
                panelHeight: height,
                visibleFrames: vfs,
                primaryFrame: primary
            )
            customUserOrigin = clamped.origin
            if let panel, panel.isVisible {
                isProgrammaticFrameUpdate = true
                panel.setFrameOrigin(clamped.origin)
                isProgrammaticFrameUpdate = false
            }
        }
    }

    private func clampAndRememberDraggedPosition() {
        moveClampWorkItem?.cancel()
        moveClampWorkItem = nil
        guard let panel else { return }
        let (vfs, primary) = currentScreenVisibleFrames()
        guard let primary else {
            customUserOrigin = panel.frame.origin
            return
        }
        let clamped = OverlayDirectionBLayout.clampedFrame(
            origin: panel.frame.origin,
            panelWidth: panel.frame.width,
            panelHeight: panel.frame.height,
            visibleFrames: vfs,
            primaryFrame: primary
        )
        customUserOrigin = clamped.origin
        if abs(clamped.origin.x - panel.frame.origin.x) > 0.5 || abs(clamped.origin.y - panel.frame.origin.y) > 0.5 {
            isProgrammaticFrameUpdate = true
            panel.setFrameOrigin(clamped.origin)
            isProgrammaticFrameUpdate = false
        }
    }

    private func currentScreenVisibleFrames() -> (frames: [CGRect], primary: CGRect?) {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return ([], nil) }
        return (screens.map(\.visibleFrame), primary.visibleFrame)
    }

    private static func makeUndoBannerState(entry: TaskTriageUndoEntry?, count: Int) -> UndoBannerState? {
        guard let entry, count > 0 else { return nil }
        let calmMessage: String = {
            switch entry.action {
            case .promote: return "已加入今日"
            case .complete: return "已完成"
            case .snoozeToday: return "已改天"
            case .archive: return "已归档"
            case .restore: return "已还原"
            case .pin: return "已置顶"
            case .unpin: return "已取消置顶"
            }
        }()
        return UndoBannerState(id: entry.id, message: calmMessage, undoCount: count)
    }

    func syncUndoBanner(_ entry: TaskTriageUndoEntry?, count: Int) {
        model.undoBanner = Self.makeUndoBannerState(entry: entry, count: count)
    }

    func dismiss(external: Bool = false) {
        // Keep the multi-step Undo stack intact across board close/reopen; only remove the panel key monitor.
        removeKeyMonitor()
        guard let panel, panel.isVisible, !isDismissing else { return }

        visibilityAnimationToken &+= 1
        let token = visibilityAnimationToken
        isDismissing = true
        if external {
            lastExternalDismissAt = ProcessInfo.processInfo.systemUptime
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: TimeInterval = reduceMotion ? 0.10 : 0.12
        let returnApp = previouslyActiveApp
        previouslyActiveApp = nil

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            DispatchQueue.main.async {
                guard let self, self.visibilityAnimationToken == token else { return }
                self.isDismissing = false
                panel?.orderOut(nil)
                panel?.alphaValue = 1.0
                if let app = returnApp, !app.isTerminated {
                    app.activate(options: [])
                }
            }
        })
    }

    // MARK: - Root View Factory

    private func makeRootView() -> CycleIntentionOverlayView {
        CycleIntentionOverlayView(
            model: model,
            onSelectCandidate: { [weak self] id in self?.handleSelectCandidate(id) },
            onSwitchToCandidate: { [weak self] cand in self?.handleSwitchToCandidate(cand) },
            onConfirmSelection: { [weak self] in self?.handleConfirmSelection() },
            onKeepCurrentTask: { [weak self] in self?.handleKeepCurrentTask() },
            onSkip: { [weak self] in self?.handleCloseAction() },
            onClose: { [weak self] in self?.handleCloseAction() },
            onTriageAction: { [weak self] cand, action in
                self?.onUserInteraction?()
                self?.onTriageAction?(cand, action)
            },
            onTogglePin: { [weak self] cand in
                self?.onUserInteraction?()
                self?.onTogglePin?(cand)
            },
            onMoveCandidate: { [weak self] cand, delta in
                self?.handleMoveCandidate(cand, delta: delta)
            },
            onReorderCandidates: { [weak self] orderedIDs in
                self?.handleReorderCandidates(orderedIDs)
            },
            onAddCustomTask: { [weak self] title, priority in
                self?.onUserInteraction?()
                self?.onAddCustomTask?(title, priority)
            },
            onSaveEditTask: { [weak self] cand, newTitle, newNextStep in
                guard let self else { return }
                self.onUserInteraction?()
                self.onSaveEditTask?(cand, newTitle, newNextStep, self.model.rememberWorkspaceRule)
                self.flushDeferredAsyncRefreshIfReady()
            },
            onUndo: { [weak self] in
                self?.onUserInteraction?()
                self?.onUndoRequested?()
            },
            onRestoreCompleted: { [weak self] item in
                self?.onUserInteraction?()
                self?.onRestoreCompleted?(item)
            },
            onDeleteRule: { [weak self] rule in
                self?.onUserInteraction?()
                self?.onDeleteRuleRequested?(rule)
            },
            onUserInteraction: { [weak self] in
                self?.onUserInteraction?()
            },
            onWindowDragEnded: { [weak self] in
                self?.clampAndRememberDraggedPosition()
            },
            onLayoutChange: { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.resizeAndPositionPanel(on: self.preferredDisplayScreen(), animated: true)
                    self.flushDeferredAsyncRefreshIfReady()
                }
            }
        )
    }

    private func handleCloseAction() {
        if !model.isMorningPlanner, model.currentActiveTaskInChangeMode != nil {
            handleKeepCurrentTask()
        } else if let onCloseRequested {
            onCloseRequested()
        } else {
            onSkipped?()
        }
    }

    // MARK: - Presentation & Deterministic Sizing

    private func presentPanel(_ panel: KeyableIntentionPanel, on screen: NSScreen, animateEntrance: Bool) {
        visibilityAnimationToken &+= 1
        let token = visibilityAnimationToken
        isDismissing = false
        let targetFrame = computeTargetFrame(on: screen, preservingTopAnchorForResize: false)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Install key monitor & make key immediately so keypresses work even during entrance motion
        installKeyMonitorIfNeeded()

        if animateEntrance {
            panel.alphaValue = 0.0
            let startFrame = reduceMotion
                ? targetFrame
                : targetFrame.offsetBy(dx: 0, dy: -6)
            isProgrammaticFrameUpdate = true
            panel.setFrame(startFrame, display: true)
            panel.invalidateShadow()
            panel.orderFrontRegardless()
            panel.makeKey()
            NSApp.activate(ignoringOtherApps: true)

            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.12 : 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
                if !reduceMotion {
                    panel.animator().setFrame(targetFrame, display: true)
                }
            }, completionHandler: { [weak self, weak panel] in
                DispatchQueue.main.async {
                    if let self, self.visibilityAnimationToken == token {
                        self.isProgrammaticFrameUpdate = false
                    }
                    panel?.invalidateShadow()
                }
            })
        } else {
            isProgrammaticFrameUpdate = true
            panel.alphaValue = 1.0
            panel.setFrame(targetFrame, display: true)
            isProgrammaticFrameUpdate = false
            panel.invalidateShadow()
            panel.orderFrontRegardless()
            panel.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func computeTargetFrame(on screen: NSScreen, preservingTopAnchorForResize: Bool) -> NSRect {
        let metrics = model.recomputeLayoutMetrics(maxAvailableScreenHeight: screen.visibleFrame.height)
        if let savedOrigin = customUserOrigin {
            let (vfs, primary) = currentScreenVisibleFrames()
            let fallbackPrimary = primary ?? screen.visibleFrame
            let clamped: CGRect
            if preservingTopAnchorForResize, let existingFrame = panel?.frame {
                clamped = OverlayDirectionBLayout.resizedFramePreservingTopAnchor(
                    previousFrame: existingFrame,
                    newWidth: metrics.panelWidth,
                    newHeight: metrics.panelHeight,
                    visibleFrames: vfs,
                    primaryFrame: fallbackPrimary
                )
            } else {
                clamped = OverlayDirectionBLayout.clampedFrame(
                    origin: savedOrigin,
                    panelWidth: metrics.panelWidth,
                    panelHeight: metrics.panelHeight,
                    visibleFrames: vfs,
                    primaryFrame: fallbackPrimary
                )
            }
            customUserOrigin = clamped.origin
            return clamped
        }
        return OverlayDirectionBLayout.centeredUpperFrame(
            panelWidth: metrics.panelWidth,
            panelHeight: metrics.panelHeight,
            visibleScreenFrame: screen.visibleFrame
        )
    }

    private func resizeAndPositionPanel(on screen: NSScreen, animated: Bool) {
        guard let panel else { return }
        let targetFrame = computeTargetFrame(on: screen, preservingTopAnchorForResize: true)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated && !reduceMotion && panel.isVisible {
            isProgrammaticFrameUpdate = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak self, weak panel] in
                DispatchQueue.main.async {
                    self?.isProgrammaticFrameUpdate = false
                    panel?.invalidateShadow()
                }
            })
        } else {
            isProgrammaticFrameUpdate = true
            panel.setFrame(targetFrame, display: true)
            isProgrammaticFrameUpdate = false
            panel.invalidateShadow()
        }
    }

    // MARK: - Interaction Handlers

    private func handleSelectCandidate(_ id: String) {
        onUserInteraction?()
        model.hintMessage = nil
        model.isAddingTask = false
        model.focusedCandidateID = id
        model.selectedIDs = [id]
    }

    private func handleMoveCandidate(_ candidate: IntentionCandidate, delta: Int) {
        guard model.isMorningPlanner else { return }
        guard let idx = model.formalTodos.firstIndex(where: { $0.id == candidate.id }) else { return }
        let target = idx + delta
        guard model.formalTodos.indices.contains(target) else { return }
        var reordered = model.formalTodos
        let item = reordered.remove(at: idx)
        reordered.insert(item, at: target)
        model.formalTodos = reordered
        model.focusedCandidateID = candidate.id
        model.selectedIDs = [candidate.id]
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleReorderCandidates(_ orderedIDs: [String]) {
        guard model.isMorningPlanner else { return }
        let lookup = Dictionary(uniqueKeysWithValues: model.formalTodos.map { ($0.id, $0) })
        let reordered = orderedIDs.compactMap { lookup[$0] }
        guard reordered.count == model.formalTodos.count else { return }
        model.formalTodos = reordered
        if let first = reordered.first, model.focusedCandidateID == nil {
            model.focusedCandidateID = first.id
            model.selectedIDs = [first.id]
        }
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleSwitchToCandidate(_ candidate: IntentionCandidate) {
        onUserInteraction?()
        model.isAddingTask = false
        model.editingCandidateID = nil
        model.focusedCandidateID = candidate.id
        model.selectedIDs = [candidate.id]
        let orderedTaskIDs = model.formalTodos.map { $0.taskID ?? $0.id }
        if let onSwitchToCandidate {
            onSwitchToCandidate(candidate, orderedTaskIDs, model.rememberWorkspaceRule)
        } else {
            onSelectionConfirmed?([candidate.id], orderedTaskIDs, model.rememberWorkspaceRule)
        }
    }

    private func handleConfirmSelection() {
        onUserInteraction?()
        if model.allItems.isEmpty {
            onSkipped?()
            return
        }

        guard let focused = model.keyboardFocusedCandidate() else {
            onSkipped?()
            return
        }

        if model.isCandidateInRecommendedSection(focused) {
            onPromoteAndStart?(focused, model.rememberWorkspaceRule)
            return
        }

        if model.isCurrentActiveTask(focused) {
            if let activeInChangeMode = model.currentActiveTaskInChangeMode {
                onKeepCurrentTask?(activeInChangeMode)
            } else {
                handleSwitchToCandidate(focused)
            }
            return
        }

        handleSwitchToCandidate(focused)
    }

    private func handleKeepCurrentTask() {
        onUserInteraction?()
        guard let active = model.currentActiveTaskInChangeMode else {
            onSkipped?()
            return
        }
        onKeepCurrentTask?(active)
    }

    private func submitInlineAddFromController() {
        var raw = model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        var priority = model.newTaskIsP0 ? "P0" : "P1"
        if raw.lowercased().hasPrefix("p0 ") {
            priority = "P0"
            raw = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if raw.hasPrefix("!") && raw.count > 1 {
            priority = "P0"
            raw = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !raw.isEmpty else { return }
        onUserInteraction?()
        onAddCustomTask?(raw, priority)
        model.newTaskTitle = ""
        model.newTaskIsP0 = false
        model.isAddingTask = true
        model.addInputFocusRequestID &+= 1
    }

    private func saveInlineEditFromController() {
        guard let editID = model.editingCandidateID,
              let cand = model.allItems.first(where: { $0.id == editID }) else {
            return
        }
        let trimmed = model.editingTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onUserInteraction?()
        onSaveEditTask?(cand, trimmed, model.editingNextStepText, model.rememberWorkspaceRule)
        model.editingCandidateID = nil
        resizeAndPositionPanel(on: preferredDisplayScreen(), animated: true)
        flushDeferredAsyncRefreshIfReady()
    }

    // MARK: - Keyboard Navigation (Direction B / HIG — Enter strictly for New Task / Inline Edit)

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel { return event }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isEditingText = self.isFirstResponderTextInput(in: panel)
            let hasMarkedText = self.hasMarkedTextInFirstResponder(in: panel)
            let ctx = OverlayKeyboardContext(
                keyCode: event.keyCode,
                charactersLowercased: event.charactersIgnoringModifiers?.lowercased() ?? "",
                hasCommand: mods.contains(.command),
                hasOption: mods.contains(.option),
                hasControl: mods.contains(.control),
                hasShift: mods.contains(.shift),
                isAddingTask: self.model.isAddingTask,
                newTaskTitleTrimmedEmpty: self.model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                isEditingInlineRow: self.model.editingCandidateID != nil,
                isTextInputFirstResponder: isEditingText,
                hasMarkedText: hasMarkedText,
                isRulesDrawerExpanded: self.model.isRulesDrawerExpanded,
                hasUndoBanner: self.model.undoBanner != nil,
                isMorningPlanner: self.model.isMorningPlanner,
                isFocusedInRecommended: self.model.isFocusedInRecommendedSection()
            )

            switch OverlayKeyboardPolicy.decide(ctx) {
            case .passThroughToSystem:
                return event

            case .undo:
                self.onUndoRequested?()
                return nil

            case .openInlineAddTask:
                self.onUserInteraction?()
                self.model.editingCandidateID = nil
                self.model.isAddingTask = true
                self.model.addInputFocusRequestID &+= 1
                return nil

            case .submitInlineAddTask:
                self.submitInlineAddFromController()
                return nil

            case .ignoreEmptyAddTaskEnter:
                self.onUserInteraction?()
                self.model.addInputFocusRequestID &+= 1
                return nil

            case .submitInlineEditRow:
                self.saveInlineEditFromController()
                return nil

            case .cancelInlineEditRow:
                self.model.editingCandidateID = nil
                self.resizeAndPositionPanel(on: self.preferredDisplayScreen(), animated: true)
                self.flushDeferredAsyncRefreshIfReady()
                return nil

            case .exitInlineAddTask:
                self.onUserInteraction?()
                self.model.isAddingTask = false
                panel.makeFirstResponder(nil)
                return nil

            case .collapseRulesDrawer:
                self.model.isRulesDrawerExpanded = false
                return nil

            case .closeOverlay:
                self.handleCloseAction()
                return nil

            case .toggleInlineAddTask:
                self.onUserInteraction?()
                if self.model.isAddingTask {
                    self.model.isAddingTask = false
                    panel.makeFirstResponder(nil)
                } else {
                    self.model.isAddingTask = true
                    self.model.addInputFocusRequestID &+= 1
                }
                return nil

            case .moveFocus(let delta):
                self.onUserInteraction?()
                self.model.moveFocus(delta: delta)
                return nil

            case .reorderFormal(let delta):
                if let target = self.model.keyboardFocusedCandidate(),
                   self.model.isCandidateInFormalSection(target) {
                    self.handleMoveCandidate(target, delta: delta)
                    return nil
                }
                return event

            case .promoteFocusedCandidate:
                if let target = self.model.keyboardFocusedCandidate(),
                   self.model.isCandidateInRecommendedSection(target) {
                    self.onUserInteraction?()
                    self.onTriageAction?(target, .promote)
                    return nil
                }
                return event

            case .completeFocused:
                if let target = self.model.keyboardFocusedCandidate() {
                    self.onUserInteraction?()
                    self.onTriageAction?(target, .complete)
                    return nil
                }
                return event

            case .snoozeFocused:
                if let target = self.model.keyboardFocusedCandidate() {
                    self.onUserInteraction?()
                    self.onTriageAction?(target, .snoozeToday)
                    return nil
                }
                return event

            case .archiveFocused:
                if let target = self.model.keyboardFocusedCandidate() {
                    self.onUserInteraction?()
                    self.onTriageAction?(target, .archive)
                    return nil
                }
                return event

            case .selectByIndex(let idx):
                let nav = self.model.navigableItems
                if idx >= 0 && idx < nav.count {
                    self.handleSelectCandidate(nav[idx].id)
                    return nil
                }
                return event
            }
        }
    }

    private func isFirstResponderTextInput(in panel: NSPanel) -> Bool {
        if let responder = panel.firstResponder, responder is NSTextView || responder is NSTextField {
            return true
        }
        return false
    }

    private func hasMarkedTextInFirstResponder(in panel: NSPanel) -> Bool {
        if let inputClient = panel.firstResponder as? NSTextInputClient {
            return inputClient.hasMarkedText()
        }
        return false
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    private func preferredDisplayScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }
}
