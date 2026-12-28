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
    @Published var isRejectInputExpanded: Bool = false
    @Published var customGoalText: String = ""
    @Published var hintMessage: String? = nil

    // Inline add / edit state
    @Published var isAddTaskExpanded: Bool = false
    @Published var newTaskTitle: String = ""
    @Published var newTaskPriority: String = "P1"
    @Published var editingCandidateID: String? = nil
    @Published var editingTitleText: String = ""
    @Published var editingNextStepText: String = ""

    // 5-second Undo bar state
    @Published var undoBanner: UndoBannerState? = nil
    @Published var undoRemainingSeconds: Int = 5

    // Deterministic workspace rule learning & light management drawer
    @Published var suggestedRuleCondition: String? = nil
    @Published var rememberWorkspaceRule: Bool = true
    @Published var isRulesDrawerExpanded: Bool = false
    @Published var savedRules: [DeterministicTaskRule] = []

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
        self.isRejectInputExpanded = newCandidates.isEmpty
        self.customGoalText = ""
        self.hintMessage = nil
        self.isAddTaskExpanded = false
        self.newTaskTitle = ""
        self.newTaskPriority = "P1"
        self.editingCandidateID = nil
        self.editingTitleText = ""
        self.editingNextStepText = ""
        self.undoBanner = nil
        self.undoRemainingSeconds = 5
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
        self.candidates = updated
        self.pinnedIDs = pinnedIDs
        if let savedRules {
            self.savedRules = savedRules
        }
        let validIDs = Set(updated.map(\.id))
        self.selectedIDs = self.selectedIDs.filter { validIDs.contains($0) }
        if self.selectedIDs.isEmpty, let first = updated.first {
            self.selectedIDs = [first.id]
        }
        if let currentFocus = focusedCandidateID, !validIDs.contains(currentFocus) {
            self.focusedCandidateID = updated.first?.id
        } else if focusedCandidateID == nil {
            self.focusedCandidateID = updated.first?.id
        }
        if updated.isEmpty {
            self.isRejectInputExpanded = true
        }
    }

    func effectiveFocusedCandidate() -> IntentionCandidate? {
        if let hovered = hoveredCandidateID, let cand = candidates.first(where: { $0.id == hovered }) {
            return cand
        }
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
        focusedCandidateID = candidates[nextIdx].id
    }
}

private struct VisualEffectBlurView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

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

private struct CycleIntentionOverlayView: View {
    @ObservedObject var model: CycleIntentionOverlayModel
    let panelWidth: CGFloat
    let onToggleCandidate: (String) -> Void
    let onConfirmSelection: () -> Void
    let onKeepCurrentTask: () -> Void
    let onExpandRejectMode: (Bool) -> Void
    let onSubmitRejection: () -> Void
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

    @FocusState private var rejectInputFocused: Bool
    @FocusState private var addTaskFocused: Bool
    @FocusState private var editTitleFocused: Bool
    @State private var draggedCandidateID: String? = nil

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow)

            VStack(alignment: .leading, spacing: 10) {
                headerSection
                contextBannerSection
                if model.isAddTaskExpanded {
                    addTaskSection
                }
                candidateListSection
                if let hint = model.hintMessage, !hint.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(.orange)
                        Text(hint)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                    }
                    .padding(.horizontal, 2)
                }
                if let undo = model.undoBanner {
                    undoBannerView(undo)
                }
                if model.suggestedRuleCondition != nil {
                    rememberRuleBar
                }
                if model.isRulesDrawerExpanded {
                    rulesDrawerView
                }
                footerSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
        .frame(width: panelWidth)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    // MARK: - Header & Trigger Badges

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: model.isMorningPlanner ? "sun.max.fill" : "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(model.isMorningPlanner ? .orange : .accentColor)

            if model.isMorningPlanner {
                Text("今日晨间排期 · 调整优先级与顺序")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
            } else {
                Text("本轮专注 · 检测到新动态")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
            }

            if !model.candidates.isEmpty {
                Text("\(model.candidates.count) 项")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
            }

            Spacer(minLength: 6)

            Button {
                onUserInteraction()
                model.isAddTaskExpanded.toggle()
                if model.isAddTaskExpanded {
                    DispatchQueue.main.async { addTaskFocused = true }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: model.isAddTaskExpanded ? "minus.circle" : "plus.circle.fill")
                        .font(.system(size: 11))
                    Text("新增")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.14))
                .foregroundColor(.accentColor)
                .cornerRadius(6)
            }
            .buttonStyle(.plain)

            Text("E完成 · H延后 · X归档")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var contextBannerSection: some View {
        if let tip = model.rhythmTip, !tip.isEmpty {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.top, 1)
                Text("今日节律建议：\(tip)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.primary.opacity(0.88))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.10))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.orange.opacity(0.24), lineWidth: 0.8)
            )
        } else if !model.triggerReasons.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ForEach(Array(model.triggerReasons.enumerated()), id: \.offset) { _, reason in
                        let badgeColor: Color = {
                            switch reason {
                            case .workspaceChanged: return .blue
                            case .highPriorityInserted: return .red
                            case .activeTaskUnavailable: return .orange
                            }
                        }()
                        Text(reason.badgeTitle)
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.18))
                            .foregroundColor(badgeColor)
                            .clipShape(Capsule())
                    }
                    if let first = model.triggerReasons.first {
                        Text(first.detailText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.primary.opacity(0.88))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.08))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.8)
            )
        }
    }

    // MARK: - Inline Add Task

    private var addTaskSection: some View {
        HStack(spacing: 7) {
            TextField("输入新任务标题（回车添加到首位）…", text: $model.newTaskTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($addTaskFocused)
                .onChange(of: model.newTaskTitle) { _ in onUserInteraction() }
                .onSubmit {
                    submitNewTask()
                }

            Picker("", selection: $model.newTaskPriority) {
                Text("P0").tag("P0")
                Text("P1").tag("P1")
                Text("P2").tag("P2")
            }
            .pickerStyle(.segmented)
            .frame(width: 96)

            Button("添加") {
                submitNewTask()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.accentColor)
            .foregroundColor(.white)
            .cornerRadius(6)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    private func submitNewTask() {
        let title = model.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        onAddCustomTask(title, model.newTaskPriority)
        model.newTaskTitle = ""
        model.isAddTaskExpanded = false
    }

    // MARK: - Candidate List (Top 5-8 with Reorder, Pin, Inline Edit, E/H/X/Delete)

    @ViewBuilder
    private var candidateListSection: some View {
        if !model.candidates.isEmpty {
            let maxListHeight: CGFloat = model.isMorningPlanner ? 330 : 250
            ScrollView(.vertical, showsIndicators: model.candidates.count > 5) {
                VStack(spacing: 6) {
                    ForEach(Array(model.candidates.enumerated()), id: \.element.id) { idx, cand in
                        candidateRow(index: idx, candidate: cand)
                            .onDrag {
                                draggedCandidateID = cand.id
                                onUserInteraction()
                                return NSItemProvider(object: cand.id as NSString)
                            }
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
                .padding(.vertical, 1)
            }
            .frame(maxHeight: maxListHeight)
        }
    }

    private func candidateRow(index: Int, candidate: IntentionCandidate) -> some View {
        let isSelected = model.selectedIDs.contains(candidate.id)
        let isFocused = model.focusedCandidateID == candidate.id
        let isHovered = model.hoveredCandidateID == candidate.id
        let isPinned = model.pinnedIDs.contains(TaskTriageState.normalizeKey(candidate.taskID ?? candidate.id))
        let isEditing = model.editingCandidateID == candidate.id
        let isFirst = index == 0
        let isLast = index == model.candidates.count - 1

        return VStack(alignment: .leading, spacing: 6) {
            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("任务标题", text: $model.editingTitleText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                            .focused($editTitleFocused)
                            .onSubmit { saveInlineEdit(for: candidate) }
                        Button("保存") {
                            saveInlineEdit(for: candidate)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("取消") {
                            model.editingCandidateID = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    TextField("可选：下一步动作", text: $model.editingNextStepText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit { saveInlineEdit(for: candidate) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                .cornerRadius(9)
            } else {
                HStack(alignment: .center, spacing: 8) {
                    // Rank / drag indicator
                    VStack(spacing: 1) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .frame(width: 21, height: 21)
                            .background(isSelected ? Color.accentColor : Color.primary.opacity(0.09))
                            .foregroundColor(isSelected ? .white : .secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }

                    // Main title & metadata
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(alignment: .center, spacing: 5) {
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.orange)
                            }
                            Text(candidate.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if let pri = candidate.priority, !pri.isEmpty {
                                Text(pri)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(pri == "P0" ? Color.red.opacity(0.18) : Color.secondary.opacity(0.14))
                                    .foregroundColor(pri == "P0" ? .red : .secondary)
                                    .clipShape(Capsule())
                            }

                            if isFirst && model.isMorningPlanner {
                                Text("首位开工")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.15))
                                    .foregroundColor(.green)
                                    .clipShape(Capsule())
                            }
                        }

                        HStack(spacing: 6) {
                            Text(candidate.reason)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(isSelected ? .accentColor : .secondary)
                                .lineLimit(1)

                            if let proj = candidate.project, !proj.isEmpty {
                                Text("· \(proj)")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary.opacity(0.9))
                                    .lineLimit(1)
                            }

                            if let nextStep = candidate.nextStep, !nextStep.isEmpty {
                                Text("· \(nextStep)")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    // Inline hover / focused micro-actions: reorder, pin, edit, E(complete), H(snooze), X(archive), delete
                    HStack(spacing: 3) {
                        if isHovered || isFocused || model.isMorningPlanner {
                            iconActionButton(
                                systemName: "arrow.up",
                                help: "上移优先级",
                                tint: .secondary,
                                disabled: isFirst
                            ) {
                                onMoveCandidate(candidate, -1)
                            }
                            iconActionButton(
                                systemName: "arrow.down",
                                help: "下移优先级",
                                tint: .secondary,
                                disabled: isLast
                            ) {
                                onMoveCandidate(candidate, 1)
                            }
                            iconActionButton(
                                systemName: isPinned ? "pin.slash.fill" : "pin",
                                help: isPinned ? "取消置顶" : "置顶（豁免 TTL 自动沉底）",
                                tint: isPinned ? .orange : .secondary
                            ) {
                                onTogglePin(candidate)
                            }
                            iconActionButton(
                                systemName: "pencil",
                                help: "编辑标题/下一步",
                                tint: .secondary
                            ) {
                                onUserInteraction()
                                model.editingCandidateID = candidate.id
                                model.editingTitleText = candidate.title
                                model.editingNextStepText = candidate.nextStep ?? ""
                                DispatchQueue.main.async { editTitleFocused = true }
                            }
                        }

                        // Three-key triage micro-actions (always accessible cleanly)
                        pillActionButton(label: "E", help: "标为已完成 (E)", tint: .green) {
                            onTriageAction(candidate, .complete)
                        }
                        pillActionButton(label: "H", help: "今日先不做 (H)", tint: .orange) {
                            onTriageAction(candidate, .snoozeToday)
                        }
                        pillActionButton(label: "X", help: "归档不再推荐 (X)", tint: .red) {
                            onTriageAction(candidate, .archive)
                        }
                        if isHovered || isFocused {
                            iconActionButton(
                                systemName: "trash",
                                help: "删除/移除任务",
                                tint: .red.opacity(0.85)
                            ) {
                                onTriageAction(candidate, .delete)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            isSelected
                                ? Color.accentColor.opacity(0.15)
                                : (isFocused || isHovered ? Color.primary.opacity(0.07) : Color.primary.opacity(0.04))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(
                            isSelected
                                ? Color.accentColor.opacity(0.6)
                                : (isFocused ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08)),
                            lineWidth: isSelected ? 1.2 : 0.8
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    model.focusedCandidateID = candidate.id
                    onToggleCandidate(candidate.id)
                }
                .onHover { hovering in
                    if hovering {
                        model.hoveredCandidateID = candidate.id
                    } else if model.hoveredCandidateID == candidate.id {
                        model.hoveredCandidateID = nil
                    }
                }
            }
        }
    }

    private func saveInlineEdit(for candidate: IntentionCandidate) {
        let trimmed = model.editingTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSaveEditTask(candidate, trimmed, model.editingNextStepText)
        model.editingCandidateID = nil
    }

    private func iconActionButton(
        systemName: String,
        help: String,
        tint: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(0.06))
                .foregroundColor(disabled ? .secondary.opacity(0.35) : tint)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func pillActionButton(
        label: String,
        help: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .frame(width: 20, height: 20)
                .background(tint.opacity(0.14))
                .foregroundColor(tint)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - 5-Second Undo Banner

    private func undoBannerView(_ undo: UndoBannerState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 12.5))
                .foregroundColor(.accentColor)
            Text(undo.message)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer()
            Button {
                onUndo()
            } label: {
                Text("撤销 Undo (\(max(1, model.undoRemainingSeconds))s · ⌘Z)")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.12))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Deterministic Rule Checkbox & Light Drawer

    private var rememberRuleBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $model.rememberWorkspaceRule) {
                Text("记住此工作区映射（\(model.suggestedRuleCondition ?? "")）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .toggleStyle(.checkbox)
            .onChange(of: model.rememberWorkspaceRule) { _ in onUserInteraction() }

            Spacer(minLength: 4)

            Button {
                onUserInteraction()
                model.isRulesDrawerExpanded.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 10.5))
                    Text("规则 (\(model.savedRules.count))")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06))
                .cornerRadius(5)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }

    private var rulesDrawerView: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("本地确定性规则（~/.freewindow/task-rules.json · 优先级高于 LLM）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button("收起") {
                    model.isRulesDrawerExpanded = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundColor(.accentColor)
            }
            if model.savedRules.isEmpty {
                Text("暂无已保存规则；勾选上方复选框并确认/改标即可自动沉淀。")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 2)
            } else {
                ScrollView(.vertical, showsIndicators: model.savedRules.count > 3) {
                    VStack(spacing: 4) {
                        ForEach(model.savedRules) { rule in
                            HStack(spacing: 6) {
                                Text(rule.kind.displayLabel)
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.accentColor.opacity(0.14))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(4)
                                Text(rule.ruleConditionDescription)
                                    .font(.system(size: 10.5))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                                Text(rule.targetTaskTitle)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if rule.hitCount > 0 {
                                    Text("\(rule.hitCount)次")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Button {
                                    onDeleteRule(rule)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundColor(.red.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                                .help("删除此规则")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(6)
                        }
                    }
                }
                .frame(maxHeight: 105)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(8)
    }

    // MARK: - Footer Actions

    @ViewBuilder
    private var footerSection: some View {
        if model.isRejectInputExpanded {
            let isMinimalEmptyMode = model.candidates.isEmpty
            let hasGoalText = !model.customGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(isMinimalEmptyMode ? .accentColor : .orange)
                    TextField(
                        isMinimalEmptyMode
                            ? "直接输入本轮焦点（回车开始）"
                            : "可选：简短填 1 个当前实际目标（留空直接记「都不准」并开工）",
                        text: $model.customGoalText
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($rejectInputFocused)
                    .onChange(of: model.customGoalText) { _ in onUserInteraction() }
                    .onSubmit {
                        if isMinimalEmptyMode && !hasGoalText {
                            onSkip()
                        } else {
                            onSubmitRejection()
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.07))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke((isMinimalEmptyMode ? Color.accentColor : Color.orange).opacity(0.45), lineWidth: 1)
                )

                HStack(spacing: 8) {
                    if !isMinimalEmptyMode {
                        Button("返回推荐") {
                            onExpandRejectMode(false)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("跳过 (Esc)") {
                        onSkip()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(7)

                    Button {
                        if isMinimalEmptyMode && !hasGoalText {
                            onSkip()
                        } else {
                            onSubmitRejection()
                        }
                    } label: {
                        Text(
                            isMinimalEmptyMode
                                ? (hasGoalText ? "开始专注 ↵" : "直接开始 ↵")
                                : (hasGoalText ? "按此目标开工 ↵" : "记都不准并开工 ↵")
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isMinimalEmptyMode ? Color.accentColor : Color.orange)
                        .foregroundColor(.white)
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
            .onAppear {
                DispatchQueue.main.async { rejectInputFocused = true }
            }
        } else {
            HStack(spacing: 8) {
                Button {
                    onExpandRejectMode(true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.thumbsdown")
                            .font(.system(size: 11, weight: .medium))
                        Text("都不准 / 做别的")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(.orange)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.12))
                    .cornerRadius(7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.orange.opacity(0.28), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)

                if model.suggestedRuleCondition == nil {
                    Button {
                        onUserInteraction()
                        model.isRulesDrawerExpanded.toggle()
                    } label: {
                        Text("规则(\(model.savedRules.count))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if let activeTask = model.currentActiveTaskInChangeMode, !model.isMorningPlanner {
                    Button {
                        onKeepCurrentTask()
                    } label: {
                        Text("保持「\(activeTask.shortLabel)」")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.08))
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onSkip()
                } label: {
                    Text("跳过 (Esc)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.06))
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)

                Button {
                    onConfirmSelection()
                } label: {
                    let title: String = {
                        if model.isMorningPlanner {
                            return "确认今日排期并开工 ↵"
                        }
                        return "确认切换并开工 ↵"
                    }()
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(model.selectedIDs.isEmpty && model.candidates.isEmpty ? Color.secondary.opacity(0.35) : Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)
                .disabled(model.selectedIDs.isEmpty && model.candidates.isEmpty)
            }
        }
    }
}

private final class KeyableIntentionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class CycleIntentionOverlayController {
    private var panel: KeyableIntentionPanel?
    private let model = CycleIntentionOverlayModel()
    private var keyMonitor: Any?
    private var undoCountdownTimer: Timer?
    private let panelWidth: CGFloat = 620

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

    func show(
        mode: ProactiveOverlayMode,
        candidates: [IntentionCandidate],
        pinnedIDs: Set<String> = [],
        suggestedRuleCondition: String? = nil,
        savedRules: [DeterministicTaskRule] = []
    ) {
        model.reset(
            mode: mode,
            candidates: candidates,
            pinnedIDs: pinnedIDs,
            suggestedRuleCondition: suggestedRuleCondition,
            savedRules: savedRules
        )
        let targetScreen = preferredDisplayScreen()

        let rootView = CycleIntentionOverlayView(
            model: model,
            panelWidth: panelWidth,
            onToggleCandidate: { [weak self] id in self?.handleToggleCandidate(id) },
            onConfirmSelection: { [weak self] in self?.handleConfirmSelection() },
            onKeepCurrentTask: { [weak self] in self?.handleKeepCurrentTask() },
            onExpandRejectMode: { [weak self] expanded in
                guard let self else { return }
                self.onUserInteraction?()
                self.model.isRejectInputExpanded = expanded
                self.model.hintMessage = nil
                self.resizeAndPositionPanel(on: self.preferredDisplayScreen())
            },
            onSubmitRejection: { [weak self] in self?.handleSubmitRejection() },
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
            }
        )

        if let existing = panel, let hosting = existing.contentViewController as? NSHostingController<CycleIntentionOverlayView> {
            hosting.rootView = rootView
            resizeAndPositionPanel(on: targetScreen)
            existing.orderFrontRegardless()
            existing.makeKey()
            NSApp.activate(ignoringOtherApps: true)
            installKeyMonitorIfNeeded()
            return
        }

        let hosting = NSHostingController(rootView: rootView)
        let fitting = hosting.view.fittingSize
        let height = max(210, min(640, fitting.height))

        let p = KeyableIntentionPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.contentViewController = hosting

        panel = p
        resizeAndPositionPanel(on: targetScreen)
        p.orderFrontRegardless()
        p.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        installKeyMonitorIfNeeded()
    }

    func updateLiveState(
        candidates: [IntentionCandidate],
        pinnedIDs: Set<String>,
        savedRules: [DeterministicTaskRule]? = nil
    ) {
        model.refreshCandidates(candidates, pinnedIDs: pinnedIDs, savedRules: savedRules)
        resizeAndPositionPanel(on: preferredDisplayScreen())
    }

    func showUndoBanner(_ entry: TaskTriageUndoEntry) {
        model.undoBanner = UndoBannerState(id: entry.id, message: entry.message, expiresAt: entry.expiresAt)
        model.undoRemainingSeconds = max(1, Int(ceil(entry.remainingSeconds(at: Date()))))
        undoCountdownTimer?.invalidate()
        undoCountdownTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard let banner = self.model.undoBanner else {
                timer.invalidate()
                return
            }
            let remaining = banner.expiresAt.timeIntervalSinceNow
            if remaining <= 0 {
                self.clearUndoBanner()
                timer.invalidate()
            } else {
                self.model.undoRemainingSeconds = max(1, Int(ceil(remaining)))
            }
        }
        resizeAndPositionPanel(on: preferredDisplayScreen())
    }

    func clearUndoBanner() {
        undoCountdownTimer?.invalidate()
        undoCountdownTimer = nil
        if model.undoBanner != nil {
            model.undoBanner = nil
            resizeAndPositionPanel(on: preferredDisplayScreen())
        }
    }

    func dismiss() {
        clearUndoBanner()
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    // MARK: - Interaction Handlers

    private func handleToggleCandidate(_ id: String) {
        onUserInteraction?()
        model.hintMessage = nil
        if model.isMorningPlanner {
            // In Morning Planner mode, clicking selects the primary focus task cleanly while keeping full queue order.
            model.selectedIDs = [id]
            model.focusedCandidateID = id
            return
        }
        if let idx = model.selectedIDs.firstIndex(of: id) {
            model.selectedIDs.remove(at: idx)
            return
        }
        if model.selectedIDs.count >= 2 {
            model.hintMessage = "每轮最多锁定 2 件焦点任务（再点已选项可取消）"
            return
        }
        model.selectedIDs.append(id)
    }

    private func handleMoveCandidate(_ candidate: IntentionCandidate, delta: Int) {
        guard let idx = model.candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        let target = idx + delta
        guard model.candidates.indices.contains(target) else { return }
        var reordered = model.candidates
        let item = reordered.remove(at: idx)
        reordered.insert(item, at: target)
        model.candidates = reordered
        model.focusedCandidateID = candidate.id
        if model.isMorningPlanner && target == 0 {
            model.selectedIDs = [candidate.id]
        }
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleReorderCandidates(_ orderedIDs: [String]) {
        let lookup = Dictionary(uniqueKeysWithValues: model.candidates.map { ($0.id, $0) })
        let reordered = orderedIDs.compactMap { lookup[$0] }
        guard reordered.count == model.candidates.count else { return }
        model.candidates = reordered
        if model.isMorningPlanner, let first = reordered.first {
            model.selectedIDs = [first.id]
        }
        onUserInteraction?()
        onReorderCandidates?(reordered.map { $0.taskID ?? $0.id })
    }

    private func handleConfirmSelection() {
        onUserInteraction?()
        if model.isRejectInputExpanded {
            handleSubmitRejection()
            return
        }
        let orderedTaskIDs = model.candidates.map { $0.taskID ?? $0.id }
        var chosenIDs = model.selectedIDs
        if chosenIDs.isEmpty, let first = model.candidates.first {
            chosenIDs = [first.id]
        }
        guard !chosenIDs.isEmpty else {
            model.hintMessage = "请先选定至少 1 项焦点，或点击「跳过」"
            return
        }
        onSelectionConfirmed?(chosenIDs, orderedTaskIDs, model.rememberWorkspaceRule)
    }

    private func handleKeepCurrentTask() {
        onUserInteraction?()
        guard let active = model.currentActiveTaskInChangeMode else {
            onSkipped?()
            return
        }
        onKeepCurrentTask?(active)
    }

    private func handleSubmitRejection() {
        onUserInteraction?()
        let trimmed = model.customGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.candidates.isEmpty && trimmed.isEmpty {
            onSkipped?()
            return
        }
        onRejectionSubmitted?(trimmed.isEmpty ? nil : trimmed, model.rememberWorkspaceRule)
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel { return event }

            let isEditingText = self.isFirstResponderTextInput(in: panel)

            // Cmd+Z triggers 5-second Undo whenever banner is visible
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "z",
               self.model.undoBanner != nil {
                self.onUndoRequested?()
                return nil
            }

            switch event.keyCode {
            case 53: // Esc
                if self.model.editingCandidateID != nil {
                    self.model.editingCandidateID = nil
                    return nil
                }
                if self.model.isAddTaskExpanded {
                    self.model.isAddTaskExpanded = false
                    return nil
                }
                if self.model.isRejectInputExpanded && !self.model.candidates.isEmpty {
                    self.model.isRejectInputExpanded = false
                    self.resizeAndPositionPanel(on: self.preferredDisplayScreen())
                    return nil
                }
                self.onSkipped?()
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
                // Single-key micro-actions & quick number selection when not typing in a text field
                if let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty {
                    switch chars {
                    case "e":
                        if let target = self.model.effectiveFocusedCandidate() {
                            self.onTriageAction?(target, .complete)
                            return nil
                        }
                    case "h":
                        if let target = self.model.effectiveFocusedCandidate() {
                            self.onTriageAction?(target, .snoozeToday)
                            return nil
                        }
                    case "x":
                        if let target = self.model.effectiveFocusedCandidate() {
                            self.onTriageAction?(target, .archive)
                            return nil
                        }
                    case "1", "2", "3", "4", "5", "6", "7", "8":
                        if let digit = Int(chars) {
                            let idx = digit - 1
                            if idx < self.model.candidates.count {
                                let cand = self.model.candidates[idx]
                                self.model.focusedCandidateID = cand.id
                                self.handleToggleCandidate(cand.id)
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
        if model.editingCandidateID != nil || model.isAddTaskExpanded || model.isRejectInputExpanded {
            if let responder = panel.firstResponder, responder is NSTextView || responder is NSTextField {
                return true
            }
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

    private func resizeAndPositionPanel(on screen: NSScreen) {
        guard let panel, let hosting = panel.contentViewController as? NSHostingController<CycleIntentionOverlayView> else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let fitting = hosting.view.fittingSize
        let height = max(210, min(680, fitting.height))
        let visible = screen.visibleFrame
        let x = round(visible.midX - panelWidth / 2.0)
        let y = round(visible.maxY - height - min(72, visible.height * 0.08))
        let clampedY = max(visible.minY + 24, y)
        panel.setFrame(NSRect(x: x, y: clampedY, width: panelWidth, height: height), display: true)
    }
}
