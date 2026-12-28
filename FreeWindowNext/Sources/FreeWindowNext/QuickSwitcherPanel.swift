import AppKit
import SwiftUI
import FreeWindowNextCore

struct QuickSwitcherItem: Identifiable {
    let id = UUID()
    let handle: AXWindowHandle
    let displayIndex: Int
    let displayName: String
}

enum QuickSwitcherEntry: Identifiable {
    case window(QuickSwitcherItem)
    case task(SearchableTaskItem)
    case openMorningPlanner

    var id: String {
        switch self {
        case .window(let item): return "win:\(item.id.uuidString)"
        case .task(let task): return "task:\(task.id)"
        case .openMorningPlanner: return "action:morning_planner"
        }
    }
}

final class QuickSwitcherModel: ObservableObject {
    var allItems: [QuickSwitcherItem] = []
    var allTasks: [SearchableTaskItem] = []
    @Published var query: String = "" {
        didSet {
            recomputeFilteredState()
        }
    }
    @Published var items: [QuickSwitcherItem] = []
    @Published var matchedTasks: [SearchableTaskItem] = []
    @Published var entries: [QuickSwitcherEntry] = []
    @Published var selectedIndex: Int = 0
    @Published var isNaturalLanguageMode: Bool = false
    @Published var naturalLanguageQuery: String = ""
    @Published var isExecutingLayout: Bool = false
    @Published var statusMessage: String? = nil
    @Published var statusIsError: Bool = false
    @Published var suggestedRuleCondition: String? = nil
    @Published var rememberWorkspaceRule: Bool = true

    func reset(
        with sourceItems: [QuickSwitcherItem],
        tasks: [SearchableTaskItem],
        suggestedRuleCondition: String?,
        initialSelectedIndex: Int
    ) {
        allItems = sourceItems
        allTasks = tasks
        self.suggestedRuleCondition = suggestedRuleCondition
        self.rememberWorkspaceRule = suggestedRuleCondition != nil
        isExecutingLayout = false
        statusMessage = nil
        statusIsError = false
        query = ""
        items = sourceItems
        matchedTasks = []
        entries = sourceItems.map { .window($0) }
        isNaturalLanguageMode = false
        naturalLanguageQuery = ""
        if entries.indices.contains(initialSelectedIndex) {
            selectedIndex = initialSelectedIndex
        } else {
            selectedIndex = 0
        }
    }

    private func recomputeFilteredState() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            items = allItems
            matchedTasks = []
            entries = allItems.map { .window($0) }
            isNaturalLanguageMode = false
            naturalLanguageQuery = ""
            if !entries.indices.contains(selectedIndex) {
                selectedIndex = entries.isEmpty ? 0 : min(selectedIndex, entries.count - 1)
            }
            return
        }

        if WorkspaceQuickSwitcherIntent.hasExplicitPrefix(trimmed) {
            items = []
            matchedTasks = []
            entries = []
            naturalLanguageQuery = WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery(trimmed)
            isNaturalLanguageMode = !naturalLanguageQuery.isEmpty
            selectedIndex = 0
            return
        }

        let lower = trimmed.lowercased()
        let isPlannerCommand = ["plan", "planner", "排期", "规划", "晨间", "排序", "优先级"].contains { lower == $0 || lower.contains($0) }
        let isExplicitTaskSearch = trimmed.hasPrefix("#") || trimmed.hasPrefix("@")
        let taskQuery = isExplicitTaskSearch
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed

        // 1. Match tasks (including active, snoozed, and TTL/manually archived tasks for on-demand recall)
        let filteredTasks: [SearchableTaskItem] = {
            if isExplicitTaskSearch && taskQuery.isEmpty {
                return Array(allTasks.prefix(12))
            }
            let qLower = taskQuery.lowercased()
            guard !qLower.isEmpty else { return [] }
            return allTasks.filter { task in
                task.title.lowercased().contains(qLower)
                    || task.compactTitle.lowercased().contains(qLower)
                    || task.compactSummary.lowercased().contains(qLower)
                    || task.project.lowercased().contains(qLower)
                    || task.nextStep.lowercased().contains(qLower)
                    || task.status.badgeText.lowercased().contains(qLower)
                    || (qLower.contains("归档") && (task.status == .archivedTTL || task.status == .archivedManual))
                    || (qLower.contains("沉底") && task.status == .archivedTTL)
            }
        }()

        // 2. Match windows unless user explicitly typed `#` task search
        let filteredWindows: [QuickSwitcherItem]
        if isExplicitTaskSearch {
            filteredWindows = []
        } else {
            let scored: [(index: Int, score: Int, item: QuickSwitcherItem)] = allItems.enumerated().compactMap { idx, item in
                guard let s = WorkspaceQuickSwitcherIntent.fuzzyScore(
                    query: trimmed,
                    appName: item.handle.appName,
                    title: item.handle.title
                ) else {
                    return nil
                }
                return (idx, s, item)
            }.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.index < b.index
            }
            filteredWindows = scored.map(\.item)
        }

        items = filteredWindows
        matchedTasks = Array(filteredTasks.prefix(10))

        var builtEntries: [QuickSwitcherEntry] = []
        if isPlannerCommand {
            builtEntries.append(.openMorningPlanner)
        }
        builtEntries.append(contentsOf: filteredWindows.map { .window($0) })
        builtEntries.append(contentsOf: matchedTasks.map { .task($0) })
        entries = builtEntries

        isNaturalLanguageMode = builtEntries.isEmpty && WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery(
            trimmed,
            matchedWindowCount: filteredWindows.count
        )
        naturalLanguageQuery = isNaturalLanguageMode
            ? WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery(trimmed)
            : ""
        selectedIndex = 0
    }
}

private struct QuickSwitcherView: View {
    @ObservedObject var model: QuickSwitcherModel
    let panelWidth: CGFloat
    let listHeight: CGFloat
    let panelHeight: CGFloat
    let onSelectWindow: (QuickSwitcherItem) -> Void
    let onSelectTask: (SearchableTaskItem) -> Void
    let onOpenMorningPlanner: () -> Void
    let onExecuteNaturalLanguage: (String) -> Void
    let onSubmitCurrent: () -> Void
    let onDismiss: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("快速切窗 / 任务搜回 / 双屏编排（↑↓ 选择，Enter 执行，Esc 关闭）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    onOpenMorningPlanner()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                        Text("今日排期 (⌃⌥P)")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .foregroundColor(.primary)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Image(systemName: model.isNaturalLanguageMode ? "sparkles" : "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(model.isNaturalLanguageMode ? .accentColor : .secondary)
                TextField("搜索窗口，输入「#」搜回沉底/归档任务，「排期」打开晨间规划，「>」AI 编排…", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onSubmit {
                        onSubmitCurrent()
                    }
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06))
            .cornerRadius(8)

            Divider()

            if model.isNaturalLanguageMode {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("AI 双屏编排")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.25))
                            .cornerRadius(4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("执行：「\(model.naturalLanguageQuery)」")
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(model.isExecutingLayout ? "正在计算并移动双屏窗口…" : "回车一键编排在线窗口（本地快配 / AI 规划）")
                                .font(.system(size: 11))
                                .opacity(0.85)
                                .lineLimit(1)
                        }
                        Spacer()
                        if model.isExecutingLayout {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Text("↵")
                                .font(.system(size: 12, weight: .bold))
                                .opacity(0.85)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 52)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(9)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !model.isExecutingLayout {
                            onExecuteNaturalLanguage(model.naturalLanguageQuery)
                        }
                    }

                    if let status = model.statusMessage, !status.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: model.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(model.statusIsError ? .orange : .green)
                            Text(status)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(model.statusIsError ? .orange : .secondary)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 4)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: listHeight, alignment: .top)
            } else if model.entries.isEmpty {
                VStack(spacing: 6) {
                    Text(WorkspaceQuickSwitcherIntent.hasExplicitPrefix(model.query)
                         ? "继续输入双屏指令，例如：左屏代码右屏文档 / 写代码布局"
                         : (model.query.isEmpty ? "当前没有可切换的标准窗口（输入 # 可搜任务）" : "未找到匹配窗口或任务，输入「> 指令」可用 AI 双屏编排"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: listHeight, alignment: .center)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(model.entries.enumerated()), id: \.element.id) { idx, entry in
                                entryRow(entry: entry, isSelected: idx == model.selectedIndex)
                                    .id(entry.id)
                            }
                        }
                    }
                    .frame(height: listHeight)
                    .onChange(of: model.selectedIndex) { newIndex in
                        if model.entries.indices.contains(newIndex) {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(model.entries[newIndex].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            if !model.matchedTasks.isEmpty, let cond = model.suggestedRuleCondition {
                HStack(spacing: 6) {
                    Toggle(isOn: $model.rememberWorkspaceRule) {
                        Text("切换/唤回任务时记住工作区映射（\(cond)）")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .toggleStyle(.checkbox)
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(width: panelWidth, height: panelHeight, alignment: .top)
        .background(.ultraThickMaterial)
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12), lineWidth: 1))
        .onAppear {
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
    }

    @ViewBuilder
    private func entryRow(entry: QuickSwitcherEntry, isSelected: Bool) -> some View {
        switch entry {
        case .window(let item):
            HStack(spacing: 10) {
                Text("屏\(item.displayIndex + 1)")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isSelected ? Color.white.opacity(0.25) : Color.accentColor.opacity(0.18))
                    .cornerRadius(4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.handle.appName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if !item.handle.title.isEmpty {
                        Text(item.handle.title)
                            .font(.system(size: 11))
                            .opacity(0.8)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(isSelected ? Color.accentColor : Color.clear)
            .foregroundColor(isSelected ? .white : .primary)
            .cornerRadius(8)
            .contentShape(Rectangle())
            .onTapGesture { onSelectWindow(item) }

        case .task(let task):
            HStack(spacing: 10) {
                Text(task.status == .active ? "任务" : "唤回")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected
                            ? Color.white.opacity(0.25)
                            : (task.status == .archivedTTL || task.status == .archivedManual
                               ? Color.orange.opacity(0.18)
                               : Color.green.opacity(0.18))
                    )
                    .foregroundColor(
                        isSelected
                            ? .white
                            : (task.status == .archivedTTL || task.status == .archivedManual ? .orange : .green)
                    )
                    .cornerRadius(4)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(task.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(task.priority)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .opacity(0.85)
                    }
                    Text("\(task.status.badgeText)\(task.project.isEmpty ? "" : " · \(task.project)")")
                        .font(.system(size: 11))
                        .opacity(0.82)
                        .lineLimit(1)
                }
                Spacer()
                Text("↵")
                    .font(.system(size: 11, weight: .bold))
                    .opacity(0.75)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(isSelected ? Color.accentColor : Color.clear)
            .foregroundColor(isSelected ? .white : .primary)
            .cornerRadius(8)
            .contentShape(Rectangle())
            .onTapGesture { onSelectTask(task) }

        case .openMorningPlanner:
            HStack(spacing: 10) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 13))
                    .foregroundColor(isSelected ? .white : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("打开今日晨间排期与优先级排序")
                        .font(.system(size: 13, weight: .semibold))
                    Text("调整今日任务顺序、状态、新增任务或管理确定性规则")
                        .font(.system(size: 11))
                        .opacity(0.82)
                }
                Spacer()
                Text("↵")
                    .font(.system(size: 12, weight: .bold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(isSelected ? Color.accentColor : Color.orange.opacity(0.10))
            .foregroundColor(isSelected ? .white : .primary)
            .cornerRadius(8)
            .contentShape(Rectangle())
            .onTapGesture { onOpenMorningPlanner() }
        }
    }
}

final class KeyableSwitcherPanel: NSPanel {
    var onCancelRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancelRequested?()
    }
}

final class QuickSwitcherController {
    private var panel: NSPanel?
    private let model = QuickSwitcherModel()
    private let sessionTracker = QuickSwitcherSessionTracker()
    private var keyMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var autoDismissWorkItem: DispatchWorkItem?

    var onOpened: ((Int) -> Void)?
    var onPicked: ((QuickSwitcherItem) -> Void)?
    var onTaskSelected: ((SearchableTaskItem, Bool) -> Void)?
    var onOpenMorningPlannerRequested: (() -> Void)?
    var onCancelled: ((Int) -> Void)?
    var onNaturalLanguageLayoutRequested: ((String) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(
        items: [QuickSwitcherItem],
        tasks: [SearchableTaskItem] = [],
        suggestedRuleCondition: String? = nil,
        focusedKey: String? = nil
    ) {
        if isVisible {
            dismiss(reason: .hotkeyToggle)
            return
        }
        let initialSelected: Int
        if items.count > 1,
           let fk = focusedKey,
           let curIdx = items.firstIndex(where: { $0.handle.identityKey == fk }) {
            initialSelected = (curIdx + 1) % items.count
        } else {
            initialSelected = items.count > 1 ? 1 : 0
        }
        model.reset(
            with: items,
            tasks: tasks,
            suggestedRuleCondition: suggestedRuleCondition,
            initialSelectedIndex: initialSelected
        )
        sessionTracker.beginSession(windowCount: items.count)
        showPanel()
        onOpened?(items.count)
    }

    func updateNaturalLanguageStatus(
        _ message: String,
        isError: Bool = false,
        autoDismissAfter: TimeInterval? = 1.1
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sessionTracker.finishNaturalLanguageLayout(succeeded: !isError)
            guard self.isVisible else { return }
            self.model.isExecutingLayout = false
            self.model.statusMessage = message
            self.model.statusIsError = isError
            self.autoDismissWorkItem?.cancel()
            if !isError, let delay = autoDismissAfter {
                let work = DispatchWorkItem { [weak self] in
                    self?.dismiss(reason: .naturalLanguageAutoDismiss)
                }
                self.autoDismissWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private func showPanel() {
        let layout = WindowGeometry.quickSwitcherLayout(itemCount: max(2, model.allItems.count))
        let searchBarExtraHeight: CGFloat = 70
        let panelWidth = max(560, CGFloat(layout.panelWidth))
        let listHeight = CGFloat(layout.listHeight)
        let panelHeight = CGFloat(layout.panelHeight) + searchBarExtraHeight

        let contentView = QuickSwitcherView(
            model: model,
            panelWidth: panelWidth,
            listHeight: listHeight,
            panelHeight: panelHeight,
            onSelectWindow: { [weak self] item in self?.pickWindow(item) },
            onSelectTask: { [weak self] task in self?.pickTask(task) },
            onOpenMorningPlanner: { [weak self] in self?.triggerMorningPlanner() },
            onExecuteNaturalLanguage: { [weak self] query in self?.triggerNaturalLanguageLayout(query) },
            onSubmitCurrent: { [weak self] in self?.submitCurrentSelection() },
            onDismiss: { [weak self] in self?.dismiss(reason: .userEscape) }
        )
        let hosting = NSHostingController(rootView: contentView)
        hosting.sizingOptions = []

        let p = KeyableSwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        p.onCancelRequested = { [weak self] in
            self?.dismiss(reason: .userEscape)
        }
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentViewController = hosting
        p.setContentSize(NSSize(width: panelWidth, height: panelHeight))

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.origin.x + (vf.size.width - panelWidth) / 2.0
            let y = vf.origin.y + (vf.size.height - panelHeight) / 2.0
            p.setFrame(NSRect(x: round(x), y: round(y), width: panelWidth, height: panelHeight), display: true)
        } else {
            p.center()
        }
        self.panel = p

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: p,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.dismiss(reason: .resignKey)
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.dismiss(reason: .resignActive)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
                return event
            }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss(reason: .userEscape)
                return nil
            case 125, 48: // Down / Tab
                if !self.model.entries.isEmpty {
                    self.model.selectedIndex = (self.model.selectedIndex + 1) % self.model.entries.count
                }
                return nil
            case 126: // Up
                if !self.model.entries.isEmpty {
                    self.model.selectedIndex = (self.model.selectedIndex - 1 + self.model.entries.count) % self.model.entries.count
                }
                return nil
            case 36, 76: // Return / Enter
                self.submitCurrentSelection()
                return nil
            default:
                return event
            }
        }
        p.orderFrontRegardless()
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        p.makeKeyAndOrderFront(nil)
    }

    private func submitCurrentSelection() {
        if model.isNaturalLanguageMode {
            if !model.isExecutingLayout {
                triggerNaturalLanguageLayout(model.naturalLanguageQuery)
            }
            return
        }
        if model.entries.indices.contains(model.selectedIndex) {
            switch model.entries[model.selectedIndex] {
            case .window(let item):
                pickWindow(item)
            case .task(let task):
                pickTask(task)
            case .openMorningPlanner:
                triggerMorningPlanner()
            }
        } else if WorkspaceQuickSwitcherIntent.hasExplicitPrefix(model.query) {
            return
        } else {
            dismiss(reason: .userEscape)
        }
    }

    private func triggerNaturalLanguageLayout(_ query: String) {
        let cleaned = WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery(query)
        guard !cleaned.isEmpty else { return }
        guard sessionTracker.beginNaturalLanguageLayout() else { return }
        autoDismissWorkItem?.cancel()
        model.isExecutingLayout = true
        model.statusIsError = false
        model.statusMessage = "正在编排：「\(cleaned)」…"
        if let handler = onNaturalLanguageLayoutRequested {
            handler(cleaned)
        } else {
            updateNaturalLanguageStatus("双屏编排能力尚未接线", isError: true, autoDismissAfter: nil)
        }
    }

    private func pickWindow(_ item: QuickSwitcherItem) {
        guard sessionTracker.markPicked() else { return }
        dismiss(reason: .picked)
        item.handle.focusAndRaise()
        onPicked?(item)
    }

    private func pickTask(_ task: SearchableTaskItem) {
        guard sessionTracker.markPicked() else { return }
        let remember = model.rememberWorkspaceRule
        dismiss(reason: .picked)
        onTaskSelected?(task, remember)
    }

    private func triggerMorningPlanner() {
        guard sessionTracker.markPicked() else { return }
        dismiss(reason: .picked)
        onOpenMorningPlannerRequested?()
    }

    func dismiss(cancelled: Bool = false) {
        dismiss(reason: cancelled ? .userEscape : .programmatic)
    }

    func dismiss(reason: QuickSwitcherDismissReason) {
        let decision = sessionTracker.dismiss(reason: reason)
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        if let obs = resignActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            resignActiveObserver = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        if decision.shouldEmitCancelled {
            onCancelled?(decision.windowCount)
        }
    }
}
