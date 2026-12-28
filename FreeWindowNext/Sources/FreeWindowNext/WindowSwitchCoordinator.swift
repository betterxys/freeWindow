import AppKit
import Carbon
import FreeWindowNextCore

final class WindowSwitchCoordinator {
    private let ax = AccessibilityService.shared
    private let screens = ScreenService.shared
    private let hotkeys = HotkeyService.shared
    private let switcher = QuickSwitcherController()
    private var lastAXPromptTime: TimeInterval = 0
    private var displayDebounceWorkItem: DispatchWorkItem?

    var onToast: ((String) -> Void)?
    var onCrossScreenSwitch: (() -> Void)?
    var onWindowAction: ((String, [String: String]) -> Void)?
    var onDisplayTopologyChanged: (() -> Void)?
    var onNaturalLanguageLayoutRequested: ((String) -> Void)?
    var onOpenMorningPlannerRequested: (() -> Void)?
    var searchableTasksProvider: (() -> [SearchableTaskItem])?
    var suggestedRuleConditionProvider: (() -> String?)?
    var onTaskSelectedFromQuickSwitcher: ((SearchableTaskItem, Bool) -> Void)?

    private var layoutURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".freewindow/layouts/next-default.json")
    }

    func start() {
        hotkeys.start()
        registerCoreHotkeys()
        screens.startWatching { [weak self] in
            guard let self else { return }
            self.displayDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.onDisplayTopologyChanged?()
                self.onWindowAction?("display_topology_changed", ["displays": "\(self.screens.displays().count)"])
            }
            self.displayDebounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        switcher.onOpened = { [weak self] count in
            self?.onWindowAction?("quick_switch_opened", ["window_count": "\(count)"])
        }
        switcher.onPicked = { [weak self] item in
            self?.onWindowAction?("quick_switch_pick", ["app": item.handle.appName, "display": "\(item.displayIndex + 1)"])
        }
        switcher.onCancelled = { [weak self] count in
            self?.onWindowAction?("quick_switch_cancelled", ["window_count": "\(count)"])
        }
        switcher.onNaturalLanguageLayoutRequested = { [weak self] query in
            self?.onNaturalLanguageLayoutRequested?(query)
        }
        switcher.onTaskSelected = { [weak self] task, rememberRule in
            self?.onTaskSelectedFromQuickSwitcher?(task, rememberRule)
        }
        switcher.onOpenMorningPlannerRequested = { [weak self] in
            self?.onOpenMorningPlannerRequested?()
        }
    }

    func updateQuickSwitcherNLStatus(
        _ message: String,
        isError: Bool = false,
        autoDismissAfter: TimeInterval? = 1.1
    ) {
        switcher.updateNaturalLanguageStatus(message, isError: isError, autoDismissAfter: autoDismissAfter)
    }

    /// Activates the top-most visible window matching `bundleID` (or fallback `appName`) for post-break handoff.
    @discardableResult
    func focusWindow(bundleID: String, appName: String) -> Bool {
        let cleanBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if ax.isTrusted {
            let wins = ax.visibleStandardWindows()
            if !cleanBundle.isEmpty,
               let match = wins.first(where: { $0.bundleId.caseInsensitiveCompare(cleanBundle) == .orderedSame }) {
                match.focusAndRaise()
                return true
            }
            if !cleanApp.isEmpty,
               let match = wins.first(where: { $0.appName.caseInsensitiveCompare(cleanApp) == .orderedSame }) {
                match.focusAndRaise()
                return true
            }
        }
        if !cleanBundle.isEmpty,
           let running = NSWorkspace.shared.runningApplications.first(where: {
               ($0.bundleIdentifier ?? "").caseInsensitiveCompare(cleanBundle) == .orderedSame
           }) {
            return running.activate(options: [.activateIgnoringOtherApps])
        }
        if !cleanApp.isEmpty,
           let running = NSWorkspace.shared.runningApplications.first(where: {
               ($0.localizedName ?? "").caseInsensitiveCompare(cleanApp) == .orderedSame
           }) {
            return running.activate(options: [.activateIgnoringOtherApps])
        }
        return false
    }

    private func registerCoreHotkeys() {
        hotkeys.unregisterAll()
        let ctrlOpt = UInt32(controlKey | optionKey)

        // 1. Focus other display active window: Ctrl+Opt+Tab
        hotkeys.register(name: "跨屏切焦点", shortcutDisplay: "⌃⌥Tab", keyCode: UInt32(kVK_Tab), modifiers: ctrlOpt) { [weak self] in
            self?.focusOtherDisplayWindow()
        }
        // 2. Quick window switcher HUD: Ctrl+Opt+Space
        hotkeys.register(name: "快速切窗列表", shortcutDisplay: "⌃⌥Space", keyCode: UInt32(kVK_Space), modifiers: ctrlOpt) { [weak self] in
            self?.toggleQuickSwitcher()
        }
        // 3. Throw focused window to next display: Ctrl+Opt+N
        hotkeys.register(name: "当前窗甩到另一屏", shortcutDisplay: "⌃⌥N", keyCode: UInt32(kVK_ANSI_N), modifiers: ctrlOpt) { [weak self] in
            self?.performSnap(.moveNextDisplay)
        }
        // 4. High-frequency snap actions: Left/Right/Max/Center
        hotkeys.register(name: "左半屏", shortcutDisplay: "⌃⌥←", keyCode: UInt32(kVK_LeftArrow), modifiers: ctrlOpt) { [weak self] in
            self?.performSnap(.leftHalf)
        }
        hotkeys.register(name: "右半屏", shortcutDisplay: "⌃⌥→", keyCode: UInt32(kVK_RightArrow), modifiers: ctrlOpt) { [weak self] in
            self?.performSnap(.rightHalf)
        }
        hotkeys.register(name: "最大化", shortcutDisplay: "⌃⌥↑", keyCode: UInt32(kVK_UpArrow), modifiers: ctrlOpt) { [weak self] in
            self?.performSnap(.maximize)
        }
        hotkeys.register(name: "居中", shortcutDisplay: "⌃⌥C", keyCode: UInt32(kVK_ANSI_C), modifiers: ctrlOpt) { [weak self] in
            self?.performSnap(.center)
        }
        // 5. Default layout save / restore
        hotkeys.register(name: "保存默认布局", shortcutDisplay: "⌃⌥S", keyCode: UInt32(kVK_ANSI_S), modifiers: ctrlOpt) { [weak self] in
            self?.saveLayout()
        }
        hotkeys.register(name: "恢复默认布局", shortcutDisplay: "⌃⌥R", keyCode: UInt32(kVK_ANSI_R), modifiers: ctrlOpt) { [weak self] in
            self?.restoreLayout()
        }
        // 6. Morning Priority & Order Planner: Ctrl+Opt+P
        hotkeys.register(name: "今日任务排期", shortcutDisplay: "⌃⌥P", keyCode: UInt32(kVK_ANSI_P), modifiers: ctrlOpt) { [weak self] in
            self?.onOpenMorningPlannerRequested?()
        }

        if !hotkeys.conflicts.isEmpty {
            let names = hotkeys.conflicts.map { "\($0.name)(\($0.shortcutDisplay))" }.joined(separator: "、")
            onToast?("⚠️ 热键冲突：\(names)，请在偏好设置查看")
            onWindowAction?("hotkey_conflict", ["conflicts": names])
        }
    }

    private func ensureAXOrNotifyOnce() -> Bool {
        if ax.isTrusted { return true }
        let now = Date().timeIntervalSince1970
        if now - lastAXPromptTime > 15 {
            lastAXPromptTime = now
            onToast?("需要「辅助功能」权限才能切换窗口，请在菜单栏点击授权引导")
            onWindowAction?("ax_permission_missing", [:])
        }
        return false
    }

    /// Action 1: Focus most-recently-active (top Z-order) window on the other display.
    func focusOtherDisplayWindow() {
        guard ensureAXOrNotifyOnce() else { return }
        let displays = screens.displays()
        guard displays.count >= 2 else {
            onToast?("当前仅检测到 1 块显示器")
            return
        }
        // visibleStandardWindows() is sorted front-to-back by real CGWindowList Z-order
        let allWins = ax.visibleStandardWindows()
        let focused = ax.focusedWindow()
        let curDisplayIdx: Int = {
            if let f = focused, let idx = WindowGeometry.displayIndex(for: f.frame, in: displays) {
                return idx
            }
            return 0
        }()
        let targetIdx = (curDisplayIdx + 1) % displays.count
        let candidates = allWins.filter { w in
            WindowGeometry.displayIndex(for: w.frame, in: displays) == targetIdx
        }
        if let pick = candidates.first {
            pick.focusAndRaise()
            onCrossScreenSwitch?()
            onWindowAction?("focus_other_display", ["target_app": pick.appName, "to_display": "\(targetIdx + 1)"])
        } else {
            onToast?("屏 \(targetIdx + 1) 暂无可聚焦窗口（空桌面或全屏空间）")
            onWindowAction?("focus_other_display_empty", ["to_display": "\(targetIdx + 1)"])
        }
    }

    /// Action 2: Quick window switcher across displays (sorted by real Z-order).
    func toggleQuickSwitcher() {
        guard ensureAXOrNotifyOnce() else { return }
        let displays = screens.displays()
        let wins = ax.visibleStandardWindows()
        let focusedKey = ax.focusedWindow()?.identityKey
        let items: [QuickSwitcherItem] = wins.map { w in
            let idx = WindowGeometry.displayIndex(for: w.frame, in: displays) ?? 0
            let dName = displays.indices.contains(idx) ? displays[idx].name : "主屏"
            return QuickSwitcherItem(handle: w, displayIndex: idx, displayName: dName)
        }
        switcher.toggle(
            items: items,
            tasks: searchableTasksProvider?() ?? [],
            suggestedRuleCondition: suggestedRuleConditionProvider?(),
            focusedKey: focusedKey
        )
    }

    /// Actions 3 & 4: Move to other display or snap (left/right/maximize/center).
    func performSnap(_ action: WindowSnapAction) {
        guard ensureAXOrNotifyOnce() else { return }
        let displays = screens.displays()
        guard !displays.isEmpty else { return }
        guard let win = ax.focusedWindow() else {
            onToast?("当前无聚焦标准窗口")
            return
        }
        if win.isFullScreen {
            onToast?("原生全屏窗口不支持排布，请先退出全屏")
            onWindowAction?("snap_skipped_fullscreen", ["action": action.rawValue, "app": win.appName])
            return
        }
        guard let target = WindowGeometry.computeTarget(
            action: action,
            windowFrame: win.frame,
            displays: displays,
            isResizable: win.isResizable
        ) else {
            if action == .moveNextDisplay || action == .movePrevDisplay {
                onToast?("仅单屏模式，无需跨屏移动")
            }
            return
        }
        let targetDisplayIdx = WindowGeometry.displayIndex(for: target, in: displays) ?? 0
        let bounds = displays.indices.contains(targetDisplayIdx) ? displays[targetDisplayIdx].visibleFrame : nil
        win.setFrame(target, constrainTo: bounds)

        if action == .moveNextDisplay || action == .movePrevDisplay {
            onCrossScreenSwitch?()
        }
        onWindowAction?("window_snap", ["action": action.rawValue, "app": win.appName, "resizable": "\(win.isResizable)"])
    }

    /// Action 5a: Save default layout safely to next-default.json (never overwrites legacy default.json).
    func saveLayout() {
        guard ensureAXOrNotifyOnce() else { return }
        let displays = screens.displays()
        let wins = ax.visibleStandardWindows().filter { !$0.isFullScreen }
        let entries: [SavedWindowEntry] = wins.map { w in
            let idx = WindowGeometry.displayIndex(for: w.frame, in: displays) ?? 0
            let dId = displays.indices.contains(idx) ? displays[idx].id : "0"
            return SavedWindowEntry(
                appBundleId: w.bundleId,
                appName: w.appName,
                titleHint: String(w.title.prefix(32)),
                frame: w.frame,
                displayId: dId
            )
        }
        let snap = SavedLayoutSnapshot(
            savedAtISO: ISO8601DateFormatter().string(from: Date()),
            displays: displays,
            windows: entries
        )
        let dir = layoutURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: layoutURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: layoutURL.path)
            onToast?("已保存默认布局（\(entries.count) 个窗口）")
            onWindowAction?("layout_saved", ["count": "\(entries.count)"])
        }
    }

    /// Action 5b: Restore default layout clamped safely inside currently connected displays (B1 hotplug safe).
    /// Matches by bundleId + titleHint first, consuming each live window at most once.
    func restoreLayout() {
        guard ensureAXOrNotifyOnce() else { return }
        guard let data = try? Data(contentsOf: layoutURL),
              let snap = try? JSONDecoder().decode(SavedLayoutSnapshot.self, from: data) else {
            onToast?("尚未保存默认布局（按 ⌃⌥S 保存）")
            return
        }
        let displays = screens.displays()
        guard let fallbackBounds = displays.first?.visibleFrame else { return }
        var remaining = ax.visibleStandardWindows().filter { !$0.isFullScreen }
        var restored = 0
        for entry in snap.windows {
            let matchIdx: Int? = {
                if !entry.titleHint.isEmpty {
                    if let exact = remaining.firstIndex(where: { $0.bundleId == entry.appBundleId && $0.title.hasPrefix(entry.titleHint) }) {
                        return exact
                    }
                    if let partial = remaining.firstIndex(where: { $0.bundleId == entry.appBundleId && $0.title.localizedCaseInsensitiveContains(entry.titleHint) }) {
                        return partial
                    }
                }
                return remaining.firstIndex(where: { $0.bundleId == entry.appBundleId })
            }()
            if let idx = matchIdx {
                let match = remaining.remove(at: idx)
                let targetBounds = displays.first(where: { $0.id == entry.displayId })?.visibleFrame ?? fallbackBounds
                match.setFrame(entry.frame, constrainTo: targetBounds)
                restored += 1
            }
        }
        onToast?("已恢复布局（\(restored) 个窗口）")
        onWindowAction?("layout_restored", ["count": "\(restored)"])
    }
}
