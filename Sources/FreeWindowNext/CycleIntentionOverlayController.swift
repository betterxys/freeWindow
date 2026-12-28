import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FreeWindowNextCore

struct UndoBannerState: Equatable {
    let id: String
    let message: String
    let expiresAt: Date
}

final class CycleIntentionOverlayModel: ObservableObject {
    @Published var mode: ProactiveOverlayMode = .morningPlanner(rhythmTip: nil)
    @Published var candidates: [IntentionCandidate] = []
    @Published var pinnedIDs: Set<String> = []
    @Published var selectedIDs: [String] = []
    @Published var focusedCandidateID: String? = nil
    @Published var hoveredCandidateID: String? = nil
    @Published var hintMessage: String? = nil

    // Inline bottom light-add row state (Things 3 / Sunsama style, no modal form)
    @Published var isAddingTask: Bool = false
    @Published var newTaskTitle: String = ""
    @Published var newTaskIsP0: Bool = false

    // Inline row edit state (triggered via double-click or context menu)
    @Published var editingCandidateID: String? = nil
    @Published var editingTitleText: String = ""
    @Published var editingNextStepText: String = ""

    // 5-second Undo state hosted inside the unified bottom bar (pauses on hover)
    @Published var undoBanner: UndoBannerState? = nil
    @Published var undoRemainingSeconds: Int = 5
    @Published var isHoveringUndo: Bool = false

    // Quiet deterministic workspace rule toggle & collapsible drawer
    @Published var suggestedRuleCondition: String? = nil
    @Published var rememberWorkspaceRule: Bool = true
    @Published var isRulesDrawerExpanded: Bool = false
    @Published var savedRules: [DeterministicTaskRule] = []

    // Deterministic viewport/panel metrics kept in sync with NSPanel frame
    @Published var layoutMetrics: OverlayDirectionBMetrics = OverlayDirectionBLayout.computeMetrics(
        isMorningPlanner: true,
        itemCount: 0,
        hasSubtitle: false
    )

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
        let metrics = OverlayDirectionBLayout.computeMetrics(
            isMorningPlanner: isMorningPlanner,
            itemCount: candidates.count,
            hasSubtitle: subtitleText != nil,
            hasHint: !(hintMessage?.isEmpty ?? true),
            isEditingAnyRow: editingCandidateID != nil,
            isRulesDrawerExpanded: isRulesDrawerExpanded,
            savedRuleCount: savedRules.count,
            maxAvailableScreenHeight: maxAvailableScreenHeight
        )
        self.layoutMetrics = metrics
        return metrics
    }

    func reset(
        mode: ProactiveOverlayMode,
        candidates newCandidates: [IntentionCandidate],
        pinnedIDs: Set<String>,
        suggestedRuleCondition: String?,
        savedRules: [DeterministicTaskRule]
    ) {
        self.mode = mode
        self.candidates = newCandidates
        self.pinnedIDs = pinnedIDs
        self.selectedIDs = newCandidates.first.map { [$0.id] } ?? []
        self.focusedCandidateID = newCandidates.first?.id
        self.hoveredCandidateID = nil
        self.hintMessage = nil
        self.isAddingTask = newCandidates.isEmpty
        self.newTaskTitle = ""
        self.newTaskIsP0 = false
        self.editingCandidateID = nil
        self.editingTitleText = ""
        self.editingNextStepText = ""
        self.undoBanner = nil
        self.undoRemainingSeconds = 5
        self.isHoveringUndo = false
        self.suggestedRuleCondition = suggestedRuleCondition
        self.rememberWorkspaceRule = suggestedRuleCondition != nil
        self.isRulesDrawerExpanded = false
        self.savedRules = savedRules
    }

    func refreshCandidates(
        _ updated: [IntentionCandidate],
        pinnedIDs: Set<String>,
        savedRules: [DeterministicTaskRule]? = nil
    ) {
        let prevFocusIndex = candidates.firstIndex(where: { $0.id == focusedCandidateID })
        self.candidates = updated
        self.pinnedIDs = pinnedIDs
        if let savedRules {
            self.savedRules = savedRules
        }
        let validIDs = Set(updated.map(\.id))
        self.selectedIDs = self.selectedIDs.filter { validIDs.contains($0) }
        if let currentFocus = focusedCandidateID, validIDs.contains(currentFocus) {
            if self.selectedIDs.isEmpty {
                self.selectedIDs = [currentFocus]
            }
        } else if let prevIdx = prevFocusIndex, !updated.isEmpty {
            let clamped = max(0, min(updated.count - 1, prevIdx))
            let nextID = updated[clamped].id
            self.focusedCandidateID = nextID
            if self.selectedIDs.isEmpty {
                self.selectedIDs = [nextID]
            }
        } else {
            self.focusedCandidateID = updated.first?.id
            if self.selectedIDs.isEmpty, let first = updated.first {
                self.selectedIDs = [first.id]
            }
        }
    }

    /// Keyboard actions strictly follow keyboard focus (mouse hover never steals keyboard selection).
    func keyboardFocusedCandidate() -> IntentionCandidate? {
        if let focused = focusedCandidateID, let cand = candidates.first(where: { $0.id == focused }) {
            return cand
        }
        if let sel = selectedIDs.first, let cand = candidates.first(where: { $0.id == sel }) {
            return cand
        }
        return candidates.first
    }

    func moveFocus(delta: Int) {
        guard !candidates.isEmpty else { return }
        let curIdx = candidates.firstIndex(where: { $0.id == focusedCandidateID }) ?? 0
        let nextIdx = max(0, min(candidates.count - 1, curIdx + delta))
        let targetID = candidates[nextIdx].id
        focusedCandidateID = targetID
        selectedIDs = [targetID]
    }

    func isCurrentActiveTask(_ candidate: IntentionCandidate) -> Bool {
        guard let active = currentActiveTaskInChangeMode else { return false }
        let cKey = TaskTriageState.normalizeKey(candidate.taskID ?? candidate.id)
        let aKey = TaskTriageState.normalizeKey(active.taskID ?? active.id)
        return cKey == aKey
    }

    func calmMetaLabel(for candidate: IntentionCandidate) -> String? {
        guard !isMorningPlanner else { return nil }
        if isCurrentActiveTask(candidate) { return "当前" }
        if candidate.priority?.uppercased() == "P0" { return "高优" }
        return "建议"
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
    let onConfirmSelection: () -> Void
    let onKeepCurrentTask: () -> Void
    let onSkip: () -> Void
    let onTriageAction: (IntentionCandidate, TaskTriageActionKind) -> Void
    let onTogglePin: (IntentionCandidate) -> Void
    let onMoveCandidate: (IntentionCandidate, Int) -> Void
    let onReorderCandidates: ([String]) -> Void
    let onAddCustomTask: (String, String) -> Void
    let onSaveEditTask: (IntentionCandidate, String, String) -> Void
    let onUndo: () -> Void
    let onDeleteRule: (DeterministicTaskRule) -> Void
    let onUserInteraction: () -> Void
    let onLayoutChange: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @FocusState private var addInputFocused: Bool
    @FocusState private var editTitleFocused: Bool
    @State private var draggedCandidateID: String? = nil
    @State private var hoveredCircleID: String? = nil
    @State private var hoveredActionKey: String? = nil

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
        .background(palette.warmSurfaceTint)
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
        .onChange(of: model.isRulesDrawerExpanded) { _ in
            onLayoutChange()
        }
    }

    // MARK: - Spacious Minimal Header (Direction B)

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.isMorningPlanner ? "今日顺序" : "开局确认")
                    .font(.system(size: OverlayDirectionBLayout.titleFontSize, weight: .semibold))
                    .foregroundColor(palette.primaryText)

                Spacer(minLength: 8)

                Text("\(model.candidates.count) 项")
                    .font(.system(size: OverlayDirectionBLayout.metaFontSize, weight: .regular))
                    .foregroundColor(palette.tertiaryText)
            }

            if let subtitle = model.subtitleText {
                let tooltip = model.isMorningPlanner
                    ? subtitle
                    : model.triggerReasons.map(\.detailText).joined(separator: "；")
                Text(subtitle)
                    .font(.system(size: OverlayDirectionBLayout.metaFontSize, weight: .regular))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(tooltip)
            }
        }
        .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    // MARK: - Deterministic Unclipped Task List

    @ViewBuilder
    private var listSection: some View {
        if model.candidates.isEmpty {
            HStack {
                Text("还没有今日事项")
                    .font(.system(size: OverlayDirectionBLayout.rowFontSize, weight: .regular))
                    .foregroundColor(palette.secondaryText)
                Spacer()
            }
            .frame(height: OverlayDirectionBLayout.rowHeight)
            .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
            .padding(.vertical, 2)
        } else if metrics.needsListScroll {
            ScrollView(.vertical, showsIndicators: true) {
                taskListStack
            }
            .frame(height: metrics.listViewportHeight)
        } else {
            taskListStack
                .frame(height: metrics.listViewportHeight, alignment: .top)
        }
    }

    private var taskListStack: some View {
        VStack(spacing: OverlayDirectionBLayout.rowSpacing) {
            ForEach(Array(model.candidates.enumerated()), id: \.element.id) { idx, cand in
                taskRow(index: idx, candidate: cand)
                    .if(model.isMorningPlanner && model.candidates.count > 1) { view in
                        view
                            .onDrop(
                                of: [UTType.text],
                                delegate: CandidateDropDelegate(
                                    targetCandidate: cand,
                                    draggedID: $draggedCandidateID,
                                    candidates: model.candidates,
                                    onReorder: onReorderCandidates
                                )
                            )
                    }
            }
        }
        .padding(.horizontal, OverlayDirectionBLayout.rowHorizontalInset)
        .padding(.vertical, 2)
    }

    private func taskRow(index: Int, candidate: IntentionCandidate) -> some View {
        let isFocused = model.focusedCandidateID == candidate.id
        let isHovered = model.hoveredCandidateID == candidate.id
        let showActions = isFocused || isHovered
        let isPinned = model.pinnedIDs.contains(TaskTriageState.normalizeKey(candidate.taskID ?? candidate.id))
        let isEditing = model.editingCandidateID == candidate.id
        let isFirst = index == 0
        let isLast = index == model.candidates.count - 1
        let isCircleHovered = hoveredCircleID == candidate.id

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
                        // Things 3 light circular check control (18pt; click to complete + 5s Undo)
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

                        // Single-line spacious Chinese/English system typography (14.5pt)
                        // Selection, double-click inline edit, and morning drag live strictly on this
                        // content area so leading circle & trailing action buttons never have clicks swallowed.
                        HStack(spacing: 6) {
                            Text(candidate.title)
                                .font(.system(
                                    size: OverlayDirectionBLayout.rowFontSize,
                                    weight: isFocused ? .medium : .regular
                                ))
                                .foregroundColor(palette.primaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if isPinned {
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
                        .if(model.isMorningPlanner && model.candidates.count > 1) { view in
                            view.onDrag {
                                draggedCandidateID = candidate.id
                                onUserInteraction()
                                return NSItemProvider(object: candidate.id as NSString)
                            }
                        }

                        // Right trailing slot: zero button wall at rest; monochrome SF Symbols on hover/focus
                        if showActions {
                            HStack(spacing: 3) {
                                rowSymbolButton(
                                    key: "\(candidate.id)-complete",
                                    systemName: "checkmark.circle",
                                    hoverSymbolName: "checkmark.circle.fill",
                                    help: "已完成 (E)",
                                    isDestructive: false
                                ) {
                                    onTriageAction(candidate, .complete)
                                }

                                rowSymbolButton(
                                    key: "\(candidate.id)-snooze",
                                    systemName: "clock",
                                    hoverSymbolName: nil,
                                    help: "今日不做 (H)",
                                    isDestructive: false
                                ) {
                                    onTriageAction(candidate, .snoozeToday)
                                }

                                rowSymbolButton(
                                    key: "\(candidate.id)-archive",
                                    systemName: "archivebox",
                                    hoverSymbolName: nil,
                                    help: "归档不再推荐 (X)",
                                    isDestructive: true
                                ) {
                                    onTriageAction(candidate, .archive)
                                }

                                if model.isMorningPlanner && model.candidates.count > 1 {
                                    rowSymbolButton(
                                        key: "\(candidate.id)-up",
                                        systemName: "chevron.up",
                                        hoverSymbolName: nil,
                                        help: "上移优先级 (⌥↑)",
                                        isDestructive: false,
                                        disabled: isFirst,
                                        compactWidth: 20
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
                                        compactWidth: 20
                                    ) {
                                        onMoveCandidate(candidate, 1)
                                    }
                                }
                            }
                        } else if let calmMeta = model.calmMetaLabel(for: candidate) {
                            Text(calmMeta)
                                .font(.system(size: OverlayDirectionBLayout.metaFontSize, weight: .regular))
                                .foregroundColor(palette.tertiaryText)
                        } else if model.isMorningPlanner && model.candidates.count > 1 {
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
                    Button("编辑标题与下一步…") {
                        beginInlineEdit(for: candidate)
                    }
                    Button(isPinned ? "取消置顶" : "置顶（豁免 TTL 自动沉底）") {
                        onTogglePin(candidate)
                    }
                    if model.isMorningPlanner && model.candidates.count > 1 {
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
                    Button("今日先不做 (H)") {
                        onTriageAction(candidate, .snoozeToday)
                    }
                    Button("归档不再推荐 (X)") {
                        onTriageAction(candidate, .archive)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(candidate.title)
                .accessibilityHint("回车开始，E 完成，H 今日不做，X 归档")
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
                    .onSubmit { saveInlineEdit(for: candidate) }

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
                .onSubmit { saveInlineEdit(for: candidate) }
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

    private func beginInlineEdit(for candidate: IntentionCandidate) {
        onUserInteraction()
        model.isAddingTask = false
        model.editingCandidateID = candidate.id
        model.editingTitleText = candidate.title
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
        var parts: [String] = [candidate.title]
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
                TextField("添加今日事项", text: $model.newTaskTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: OverlayDirectionBLayout.rowFontSize, weight: .regular))
                    .foregroundColor(palette.primaryText)
                    .focused($addInputFocused)
                    .onChange(of: model.newTaskTitle) { _ in onUserInteraction() }
                    .onSubmit {
                        submitInlineAdd()
                    }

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

    private func submitInlineAdd() {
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
        onAddCustomTask(raw, priority)
        model.newTaskTitle = ""
        model.newTaskIsP0 = false
        DispatchQueue.main.async { addInputFocused = true }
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
                            Text("撤销")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(palette.accent)
                        }
                        .buttonStyle(.plain)

                        kbdBadge("⌘Z")
                    }
                    .onHover { hovering in
                        model.isHoveringUndo = hovering
                    }
                    .transition(.opacity)
                } else {
                    HStack(spacing: 8) {
                        kbdPair("↑↓", "选择")
                        kbdPair("↵", primaryEnterHintLabel)
                        kbdPair("E", "完成")
                        if model.isMorningPlanner && model.candidates.count > 1 {
                            kbdPair("⌥↑↓", "排序")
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

                    Button(model.isMorningPlanner ? "开始" : "确认") {
                        onConfirmSelection()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(model.candidates.isEmpty ? palette.tertiaryText : palette.accent)
                    .disabled(model.candidates.isEmpty)
                }
            }
            .padding(.horizontal, OverlayDirectionBLayout.panelHorizontalPadding)
            .frame(height: OverlayDirectionBLayout.footerHeight - 1)
        }
    }

    private var primaryEnterHintLabel: String {
        if model.isMorningPlanner { return "确认" }
        if let focused = model.keyboardFocusedCandidate(), model.isCurrentActiveTask(focused) {
            return "保持"
        }
        return "切换"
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
    private var undoCountdownTimer: Timer?
    private var undoRemainingTime: TimeInterval = 0
    private var lastUndoTickDate: Date?
    private weak var previouslyActiveApp: NSRunningApplication?

    var onSelectionConfirmed: (([String], [String], Bool) -> Void)?
    var onKeepCurrentTask: ((IntentionCandidate) -> Void)?
    var onRejectionSubmitted: ((String?, Bool) -> Void)?
    var onSkipped: (() -> Void)?
    var onUserInteraction: (() -> Void)?
    var onTriageAction: ((IntentionCandidate, TaskTriageActionKind) -> Void)?
    var onTogglePin: ((IntentionCandidate) -> Void)?
    var onReorderCandidates: (([String]) -> Void)?
    var onAddCustomTask: ((String, String) -> Void)?
    var onSaveEditTask: ((IntentionCandidate, String, String, Bool) -> Void)?
    var onUndoRequested: (() -> Void)?
    var onDeleteRuleRequested: ((DeterministicTaskRule) -> Void)?

    var isVisible: Bool {
        panel?.isVisible ?? false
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
        candidates: [IntentionCandidate],
        pinnedIDs: Set<String> = [],
        suggestedRuleCondition: String? = nil,
        savedRules: [DeterministicTaskRule] = []
    ) {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previouslyActiveApp = front
        }

        clearUndoBanner(shouldResize: false)
        model.reset(
            mode: mode,
            candidates: candidates,
            pinnedIDs: pinnedIDs,
            suggestedRuleCondition: suggestedRuleCondition,
            savedRules: savedRules
        )

        let targetScreen = preferredDisplayScreen()
        let metrics = model.recomputeLayoutMetrics(maxAvailableScreenHeight: targetScreen.visibleFrame.height)
        let rootView = makeRootView()

        let wasVisible = panel?.isVisible ?? false
        if let existing = panel, let hosting = hostingView {
            hosting.rootView = rootView
            presentPanel(existing, on: targetScreen, animateEntrance: !wasVisible)
            return
        }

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

        self.panel = p
        self.effectView = visualEffect
        self.hostingView = hosting

        presentPanel(p, on: targetScreen, animateEntrance: true)
    }

    func updateLiveState(
        candidates: [IntentionCandidate],
        pinnedIDs: Set<String>,
        savedRules: [DeterministicTaskRule]? = nil
    ) {
        model.refreshCandidates(candidates, pinnedIDs: pinnedIDs, savedRules: savedRules)
        resizeAndPositionPanel(on: preferredDisplayScreen(), animated: true)
    }

    func showUndoBanner(_ entry: TaskTriageUndoEntry) {
        let calmMessage: String = {
            switch entry.action {
            case .complete: return "已完成"
            case .snoozeToday: return "已移出今日"
            case .archive: return "已归档"
            case .restore: return "已恢复"
            case .pin: return "已置顶"
            case .unpin: return "已取消置顶"
            }
        }()
        let duration = max(1.0, entry.remainingSeconds(at: Date()))
        undoRemainingTime = duration
        lastUndoTickDate = Date()
        model.isHoveringUndo = false
        model.undoBanner = UndoBannerState(id: entry.id, message: calmMessage, expiresAt: entry.expiresAt)
        model.undoRemainingSeconds = max(1, Int(ceil(duration)))

        undoCountdownTimer?.invalidate()
        undoCountdownTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard self.model.undoBanner != nil else {
                timer.invalidate()
                return
            }
            let now = Date()
            let delta = self.lastUndoTickDate.map { now.timeIntervalSince($0) } ?? 0.15
            self.lastUndoTickDate = now
            // Pause 5s countdown while user hovers over the Undo area
            if !self.model.isHoveringUndo {
                self.undoRemainingTime -= max(0, delta)
            }
            if self.undoRemainingTime <= 0 {
                self.clearUndoBanner(shouldResize: false)
                timer.invalidate()
            } else {
                self.model.undoRemainingSeconds = max(1, Int(ceil(self.undoRemainingTime)))
            }
        }
    }

    func clearUndoBanner(shouldResize: Bool = false) {
        undoCountdownTimer?.invalidate()
        undoCountdownTimer = nil
        undoRemainingTime = 0
        lastUndoTickDate = nil
        model.isHoveringUndo = false
        if model.undoBanner != nil {
            model.undoBanner = nil
            if shouldResize {
                resizeAndPositionPanel(on: preferredDisplayScreen(), animated: false)
            }
        }
    }

    func dismiss() {
        clearUndoBanner(shouldResize: false)
        removeKeyMonitor()
        guard let panel, panel.isVisible else { return }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: TimeInterval = reduceMotion ? 0.10 : 0.12
        let returnApp = previouslyActiveApp
        previouslyActiveApp = nil

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak panel] in
            panel?.orderOut(nil)
            panel?.alphaValue = 1.0
            if let app = returnApp, !app.isTerminated {
                app.activate(options: [])
            }
        })
    }

    // MARK: - Root View Factory

    private func makeRootView() -> CycleIntentionOverlayView {
        CycleIntentionOverlayView(
            model: model,
            onSelectCandidate: { [weak self] id in self?.handleSelectCandidate(id) },
            onConfirmSelection: { [weak self] in self?.handleConfirmSelection() },
            onKeepCurrentTask: { [weak self] in self?.handleKeepCurrentTask() },
            onSkip: { [weak self] in self?.onSkipped?() },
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
            },
            onUndo: { [weak self] in
                self?.onUserInteraction?()
                self?.onUndoRequested?()
            },
            onDeleteRule: { [weak self] rule in
                self?.onUserInteraction?()
                self?.onDeleteRuleRequested?(rule)
            },
            onUserInteraction: { [weak self] in
                self?.onUserInteraction?()
            },
            onLayoutChange: { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.resizeAndPositionPanel(on: self.preferredDisplayScreen(), animated: true)
                }
            }
        )
    }

    // MARK: - Presentation & Deterministic Sizing

    private func presentPanel(_ panel: KeyableIntentionPanel, on screen: NSScreen, animateEntrance: Bool) {
        let targetFrame = computeTargetFrame(on: screen)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Install key monitor & make key immediately so keypresses work even during entrance motion
        installKeyMonitorIfNeeded()

        if animateEntrance {
            panel.alphaValue = 0.0
            let startFrame = reduceMotion
                ? targetFrame
                : targetFrame.offsetBy(dx: 0, dy: -6)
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
            }, completionHandler: { [weak panel] in
                panel?.invalidateShadow()
            })
        } else {
            panel.alphaValue = 1.0
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
            panel.orderFrontRegardless()
            panel.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func computeTargetFrame(on screen: NSScreen) -> NSRect {
        let metrics = model.recomputeLayoutMetrics(maxAvailableScreenHeight: screen.visibleFrame.height)
        return OverlayDirectionBLayout.centeredUpperFrame(
            panelWidth: metrics.panelWidth,
            panelHeight: metrics.panelHeight,
            visibleScreenFrame: screen.visibleFrame
        )
    }

    private func resizeAndPositionPanel(on screen: NSScreen, animated: Bool) {
        guard let panel else { return }
        let targetFrame = computeTargetFrame(on: screen)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated && !reduceMotion && panel.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak panel] in
                panel?.invalidateShadow()
            })
        } else {
            panel.setFrame(targetFrame, display: true)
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
        guard let idx = model.candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        let target = idx + delta
        guard model.candidates.indices.contains(target) else { return }
        var reordered = model.candidates
        let item = reordered.remove(at: idx)
        reordered.insert(item, at: target)
        model.candidates = reordered
        model.focusedCandidateID = candidate.id
        model.selectedIDs = [candidate.id]
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleReorderCandidates(_ orderedIDs: [String]) {
        guard model.isMorningPlanner else { return }
        let lookup = Dictionary(uniqueKeysWithValues: model.candidates.map { ($0.id, $0) })
        let reordered = orderedIDs.compactMap { lookup[$0] }
        guard reordered.count == model.candidates.count else { return }
        model.candidates = reordered
        if let first = reordered.first, model.focusedCandidateID == nil {
            model.focusedCandidateID = first.id
            model.selectedIDs = [first.id]
        }
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleConfirmSelection(preferSuggestedInChangeMode: Bool = false) {
        onUserInteraction?()
        if model.candidates.isEmpty {
            onSkipped?()
            return
        }

        if !model.isMorningPlanner {
            if preferSuggestedInChangeMode,
               let suggested = model.candidates.first(where: { !model.isCurrentActiveTask($0) }) {
                let orderedTaskIDs = model.candidates.map { $0.taskID ?? $0.id }
                onSelectionConfirmed?([suggested.id], orderedTaskIDs, model.rememberWorkspaceRule)
                return
            }
            if let focused = model.keyboardFocusedCandidate(),
               model.isCurrentActiveTask(focused) {
                handleKeepCurrentTask()
                return
            }
        }

        let orderedTaskIDs = model.candidates.map { $0.taskID ?? $0.id }
        let primaryID = model.focusedCandidateID ?? model.selectedIDs.first ?? model.candidates.first?.id
        guard let chosen = primaryID else {
            onSkipped?()
            return
        }
        onSelectionConfirmed?([chosen], orderedTaskIDs, model.rememberWorkspaceRule)
    }

    private func handleKeepCurrentTask() {
        onUserInteraction?()
        guard let active = model.currentActiveTaskInChangeMode else {
            onSkipped?()
            return
        }
        onKeepCurrentTask?(active)
    }

    // MARK: - Keyboard Navigation (Direction B / HIG Complete Matrix)

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel { return event }

            let isEditingText = self.isFirstResponderTextInput(in: panel)
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Cmd+Z: 5-second Undo whenever Undo is active
            if mods.contains(.command),
               !mods.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "z",
               self.model.undoBanner != nil {
                self.onUndoRequested?()
                return nil
            }

            // Cmd+Enter: Morning -> confirm & start #1; Change prompt -> switch to top suggested/high-pri item
            if mods.contains(.command), (event.keyCode == 36 || event.keyCode == 76) {
                if !isEditingText {
                    if self.model.isMorningPlanner, let first = self.model.candidates.first {
                        self.model.focusedCandidateID = first.id
                        self.model.selectedIDs = [first.id]
                    }
                    self.handleConfirmSelection(preferSuggestedInChangeMode: true)
                    return nil
                }
            }

            // Option+Up / Option+Down: Morning Planner priority reorder
            if mods.contains(.option), !isEditingText, self.model.isMorningPlanner {
                if event.keyCode == 126, let target = self.model.keyboardFocusedCandidate() {
                    self.handleMoveCandidate(target, delta: -1)
                    return nil
                }
                if event.keyCode == 125, let target = self.model.keyboardFocusedCandidate() {
                    self.handleMoveCandidate(target, delta: 1)
                    return nil
                }
            }

            switch event.keyCode {
            case 53: // Esc
                if self.model.editingCandidateID != nil {
                    self.model.editingCandidateID = nil
                    self.resizeAndPositionPanel(on: self.preferredDisplayScreen(), animated: true)
                    return nil
                }
                if self.model.isAddingTask {
                    if !self.model.newTaskTitle.isEmpty {
                        self.model.newTaskTitle = ""
                        return nil
                    }
                    self.model.isAddingTask = false
                    panel.makeFirstResponder(nil)
                    return nil
                }
                if self.model.isRulesDrawerExpanded {
                    self.model.isRulesDrawerExpanded = false
                    return nil
                }
                if !self.model.isMorningPlanner, self.model.currentActiveTaskInChangeMode != nil {
                    self.handleKeepCurrentTask()
                } else {
                    self.onSkipped?()
                }
                return nil

            case 48: // Tab: toggle smoothly between task list and bottom "+ 添加今日事项" light input
                if self.model.editingCandidateID != nil { return event }
                self.onUserInteraction?()
                if self.model.isAddingTask {
                    self.model.isAddingTask = false
                    panel.makeFirstResponder(nil)
                } else {
                    self.model.isAddingTask = true
                }
                return nil

            case 36, 76: // Return / Enter
                if isEditingText { return event }
                self.handleConfirmSelection()
                return nil

            case 126: // Up arrow
                if isEditingText { return event }
                self.onUserInteraction?()
                self.model.moveFocus(delta: -1)
                return nil

            case 125: // Down arrow
                if isEditingText { return event }
                self.onUserInteraction?()
                self.model.moveFocus(delta: 1)
                return nil

            default:
                if isEditingText { return event }
                if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
                    return event
                }
                if let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
                    switch chars {
                    case "e":
                        if let target = self.model.keyboardFocusedCandidate() {
                            self.onUserInteraction?()
                            self.onTriageAction?(target, .complete)
                            return nil
                        }
                    case "h":
                        if let target = self.model.keyboardFocusedCandidate() {
                            self.onUserInteraction?()
                            self.onTriageAction?(target, .snoozeToday)
                            return nil
                        }
                    case "x":
                        if let target = self.model.keyboardFocusedCandidate() {
                            self.onUserInteraction?()
                            self.onTriageAction?(target, .archive)
                            return nil
                        }
                    case "1", "2", "3", "4", "5", "6", "7", "8":
                        if let digit = Int(chars) {
                            let idx = digit - 1
                            if idx < self.model.candidates.count {
                                let cand = self.model.candidates[idx]
                                self.handleSelectCandidate(cand.id)
                                return nil
                            }
                        }
                    default:
                        break
                    }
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
