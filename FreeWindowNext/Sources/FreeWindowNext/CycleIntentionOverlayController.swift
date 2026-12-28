import AppKit
import SwiftUI
import FreeWindowNextCore

final class CycleIntentionOverlayModel: ObservableObject {
    @Published var candidates: [IntentionCandidate] = []
    @Published var selectedIDs: [String] = []
    @Published var isRejectInputExpanded: Bool = false
    @Published var customGoalText: String = ""
    @Published var hintMessage: String? = nil

    func reset(with newCandidates: [IntentionCandidate]) {
        candidates = newCandidates
        // Pre-select the top-ranked candidate so user can press Enter immediately or toggle 1-4
        selectedIDs = newCandidates.first.map { [$0.id] } ?? []
        isRejectInputExpanded = newCandidates.isEmpty
        customGoalText = ""
        hintMessage = nil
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

private struct CycleIntentionOverlayView: View {
    @ObservedObject var model: CycleIntentionOverlayModel
    let panelWidth: CGFloat
    let onToggleCandidate: (String) -> Void
    let onConfirmSelection: () -> Void
    let onExpandRejectMode: (Bool) -> Void
    let onSubmitRejection: () -> Void
    let onSkip: () -> Void
    let onUserInteraction: () -> Void

    @FocusState private var rejectInputFocused: Bool

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow)

            VStack(alignment: .leading, spacing: 11) {
                // Header
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "target")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.accentColor)

                    if model.candidates.isEmpty {
                        Text("本轮专注")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)

                        Spacer(minLength: 8)

                        Text("↵ 开始 · Esc 跳过")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                    } else {
                        let maxPick = min(2, model.candidates.count)
                        Text(maxPick == 1 ? "本轮专注 · 确认焦点" : "本轮专注 · 选 1–2 件焦点")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)

                        Text("\(model.selectedIDs.count)/\(maxPick)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                model.selectedIDs.isEmpty
                                    ? Color.secondary.opacity(0.16)
                                    : Color.accentColor.opacity(0.18)
                            )
                            .foregroundColor(model.selectedIDs.isEmpty ? .secondary : .accentColor)
                            .clipShape(Capsule())

                        Spacer(minLength: 8)

                        Text(model.candidates.count == 1
                             ? "1 选择 · ↵ 开始 · Esc 跳过"
                             : "1–\(model.candidates.count) 多选 · ↵ 开始 · Esc 跳过")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }

                // Candidate cards (1–4 fresh recommendations; omit entirely when 0 fresh candidates)
                if !model.candidates.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(model.candidates.enumerated()), id: \.element.id) { idx, cand in
                            candidateCard(index: idx, candidate: cand)
                        }
                    }
                }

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

                // Single-line custom goal input (clean minimal mode when 0 candidates, or inline reject mode)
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
                            .onChange(of: model.customGoalText) { _ in
                                onUserInteraction()
                            }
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
                        DispatchQueue.main.async {
                            rejectInputFocused = true
                        }
                    }
                } else {
                    // Standard footer actions
                    HStack(spacing: 8) {
                        Button {
                            onExpandRejectMode(true)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "hand.thumbsdown")
                                    .font(.system(size: 11, weight: .medium))
                                Text("都不准 / 做别的")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundColor(.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color.orange.opacity(0.28), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            onSkip()
                        } label: {
                            Text("跳过 (Esc)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.06))
                                .cornerRadius(7)
                        }
                        .buttonStyle(.plain)

                        Button {
                            onConfirmSelection()
                        } label: {
                            HStack(spacing: 4) {
                                Text("开始专注")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("↵")
                                    .font(.system(size: 11, weight: .bold))
                                    .opacity(0.85)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(model.selectedIDs.isEmpty ? Color.secondary.opacity(0.28) : Color.accentColor)
                            .foregroundColor(model.selectedIDs.isEmpty ? .secondary : .white)
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.selectedIDs.isEmpty)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .frame(width: panelWidth)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func candidateCard(index: Int, candidate: IntentionCandidate) -> some View {
        let isSelected = model.selectedIDs.contains(candidate.id)
        Button {
            onToggleCandidate(candidate.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.09))
                        .frame(width: 22, height: 22)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                    } else {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(candidate.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        if let prio = candidate.priority, !prio.isEmpty {
                            Text(prio)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(prio == "P0" ? Color.red.opacity(0.18) : Color.accentColor.opacity(0.15))
                                .foregroundColor(prio == "P0" ? .red : .accentColor)
                                .cornerRadius(4)
                        }

                        Text(candidate.reason)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07))
                            .foregroundColor(isSelected ? .accentColor : .secondary)
                            .clipShape(Capsule())
                    }

                    if let next = candidate.nextStep, !next.isEmpty {
                        Text("下一步：\(next)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if let proj = candidate.project, !proj.isEmpty {
                        Text(proj)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 1.2 : 0.8
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
    private let panelWidth: CGFloat = 520

    var onSelectionConfirmed: (([String]) -> Void)?
    var onRejectionSubmitted: ((String?) -> Void)?
    var onSkipped: (() -> Void)?
    var onUserInteraction: (() -> Void)?
    var onToggleLimitReached: (() -> Void)?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func present(candidates: [IntentionCandidate]) {
        dismiss()
        model.reset(with: candidates)

        let view = CycleIntentionOverlayView(
            model: model,
            panelWidth: panelWidth,
            onToggleCandidate: { [weak self] id in self?.toggleCandidate(id: id) },
            onConfirmSelection: { [weak self] in self?.confirmCurrentSelection() },
            onExpandRejectMode: { [weak self] expand in self?.setRejectMode(expand) },
            onSubmitRejection: { [weak self] in self?.submitRejection() },
            onSkip: { [weak self] in self?.skip() },
            onUserInteraction: { [weak self] in self?.onUserInteraction?() }
        )

        let hosting = NSHostingController(rootView: view)
        let fitted = hosting.sizeThatFits(in: CGSize(width: panelWidth, height: 640))
        let panelHeight = max(116, min(520, ceil(fitted.height)))

        let p = KeyableIntentionPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentViewController = hosting
        p.setContentSize(NSSize(width: panelWidth, height: panelHeight))
        positionCentered(panel: p, width: panelWidth, height: panelHeight)
        self.panel = p

        installKeyMonitor()
        p.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    private func positionCentered(panel: NSPanel, width: CGFloat, height: CGFloat) {
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.origin.x + (vf.size.width - width) / 2.0
            let y = vf.origin.y + (vf.size.height - height) / 2.0 + 24.0
            panel.setFrame(NSRect(x: round(x), y: round(y), width: width, height: height), display: true)
        } else {
            panel.center()
        }
    }

    private func resizePanelIfNeeded() {
        guard let panel, let hosting = panel.contentViewController as? NSHostingController<CycleIntentionOverlayView> else {
            return
        }
        let fitted = hosting.sizeThatFits(in: CGSize(width: panelWidth, height: 640))
        let newHeight = max(116, min(520, ceil(fitted.height)))
        let old = panel.frame
        if abs(old.height - newHeight) > 1.5 {
            let newY = old.midY - newHeight / 2.0
            panel.setFrame(NSRect(x: old.origin.x, y: round(newY), width: panelWidth, height: newHeight), display: true)
        }
    }

    private func toggleCandidate(id: String) {
        onUserInteraction?()
        if let idx = model.selectedIDs.firstIndex(of: id) {
            model.selectedIDs.remove(at: idx)
            model.hintMessage = nil
        } else if model.selectedIDs.count >= 2 {
            model.hintMessage = "每轮最多锁定 2 件焦点（先取消 1 件再换选）"
            onToggleLimitReached?()
        } else {
            model.selectedIDs.append(id)
            model.hintMessage = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.resizePanelIfNeeded()
        }
    }

    private func setRejectMode(_ expanded: Bool) {
        onUserInteraction?()
        model.isRejectInputExpanded = expanded
        model.hintMessage = nil
        DispatchQueue.main.async { [weak self] in
            self?.resizePanelIfNeeded()
        }
    }

    private func confirmCurrentSelection() {
        onUserInteraction?()
        guard !model.selectedIDs.isEmpty else {
            model.hintMessage = "请先选 1–2 件焦点，或按 Esc 跳过 / 点「都不准」"
            DispatchQueue.main.async { [weak self] in
                self?.resizePanelIfNeeded()
            }
            return
        }
        let picked = model.selectedIDs
        dismiss()
        onSelectionConfirmed?(picked)
    }

    private func submitRejection() {
        onUserInteraction?()
        let text = model.customGoalText.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        onRejectionSubmitted?(text.isEmpty ? nil : text)
    }

    private func skip() {
        onUserInteraction?()
        dismiss()
        onSkipped?()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.panel?.isKeyWindow == true else {
                return event
            }
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isEditingText = self.model.isRejectInputExpanded && (NSApp.keyWindow?.firstResponder is NSTextView)

            switch event.keyCode {
            case 53: // Esc
                if self.model.isRejectInputExpanded && !self.model.candidates.isEmpty {
                    self.setRejectMode(false)
                } else {
                    self.skip()
                }
                return nil

            case 36, 76: // Return / Enter
                if self.model.isRejectInputExpanded {
                    let hasGoal = !self.model.customGoalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if self.model.candidates.isEmpty && !hasGoal {
                        self.skip()
                    } else {
                        self.submitRejection()
                    }
                } else {
                    self.confirmCurrentSelection()
                }
                return nil

            default:
                break
            }

            // Number keys 1-4 toggle candidates when not typing in custom goal text field
            if !isEditingText && flags.isEmpty,
               let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let num = Int(chars),
               (1...4).contains(num) {
                let idx = num - 1
                if self.model.candidates.indices.contains(idx) {
                    self.toggleCandidate(id: self.model.candidates[idx].id)
                    return nil
                }
            }

            return event
        }
    }
}
