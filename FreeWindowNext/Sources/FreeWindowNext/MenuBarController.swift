import AppKit

final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var lastTitle: String = ""

    var onSwitchOtherDisplay: (() -> Void)?
    var onOpenQuickSwitcher: (() -> Void)?
    var onTogglePet: (() -> Void)?
    var onToggleDND: (() -> Void)?
    var onSetTaskTag: (() -> Void)?
    var onToggleCycleIntention: (() -> Void)?
    var onOpenCycleIntention: (() -> Void)?
    var onTriggerTestBreak: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onOpenLogsFolder: (() -> Void)?
    var onRequestAXTrust: (() -> Void)?
    var onQuit: (() -> Void)?

    var isDND: Bool = false
    var isPetHidden: Bool = false
    var isAXTrusted: Bool = true
    var isCycleIntentionEnabled: Bool = true
    var currentTag: String = "常规专注"
    var todayFullFocusCycles: Int = 0

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FreeWindowNextStatusItem"
        if let btn = item.button {
            lastTitle = "FW 45:00"
            btn.title = lastTitle
            btn.target = self
            btn.action = #selector(openMenu)
        }
        statusItem = item
    }

    func updateTitle(_ title: String) {
        guard title != lastTitle else { return }
        lastTitle = title
        statusItem?.button?.title = title
    }

    @objc private func openMenu() {
        let menu = NSMenu()
        if !isAXTrusted {
            let warn = NSMenuItem(title: "⚠️ 授权辅助功能权限（点此弹窗引导并开启切窗）", action: #selector(actRequestAX), keyEquivalent: "")
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        let focusCountItem = NSMenuItem(
            title: "今日完整 45 分钟专注：\(todayFullFocusCycles) 次",
            action: nil,
            keyEquivalent: ""
        )
        focusCountItem.isEnabled = false
        menu.addItem(focusCountItem)

        let tagItem = NSMenuItem(title: "任务标签：\(currentTag)（点击修改）", action: #selector(actTag), keyEquivalent: "")
        tagItem.target = self
        menu.addItem(tagItem)

        let openIntentionItem = NSMenuItem(title: "今日任务排期与优先级 (⌃⌥P)…", action: #selector(actOpenCycleIntention), keyEquivalent: "")
        openIntentionItem.target = self
        menu.addItem(openIntentionItem)

        let toggleIntentionItem = NSMenuItem(title: "开局焦点推荐", action: #selector(actToggleCycleIntention), keyEquivalent: "")
        toggleIntentionItem.target = self
        toggleIntentionItem.state = isCycleIntentionEnabled ? .on : .off
        menu.addItem(toggleIntentionItem)

        let dndItem = NSMenuItem(title: isDND ? "关闭勿扰模式（恢复自动计时）" : "开启勿扰模式（暂停计时）", action: #selector(actDND), keyEquivalent: "")
        dndItem.target = self
        menu.addItem(dndItem)

        let petItem = NSMenuItem(title: isPetHidden ? "显示悬浮桌宠" : "隐藏悬浮桌宠", action: #selector(actPet), keyEquivalent: "")
        petItem.target = self
        menu.addItem(petItem)

        menu.addItem(.separator())
        let m1 = NSMenuItem(title: "跨屏切焦点 (⌃⌥Tab)", action: #selector(actSwitch), keyEquivalent: "")
        m1.target = self
        menu.addItem(m1)
        let m2 = NSMenuItem(title: "快速切窗列表 (⌃⌥Space)", action: #selector(actQuick), keyEquivalent: "")
        m2.target = self
        menu.addItem(m2)

        menu.addItem(.separator())
        let brk = NSMenuItem(title: "立即进入强制休息预览", action: #selector(actBreak), keyEquivalent: "")
        brk.target = self
        menu.addItem(brk)

        let pref = NSMenuItem(title: "偏好设置…", action: #selector(actPref), keyEquivalent: ",")
        pref.target = self
        menu.addItem(pref)

        let logs = NSMenuItem(title: "打开日志与日报目录 (~/.freewindow)", action: #selector(actLogs), keyEquivalent: "")
        logs.target = self
        menu.addItem(logs)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 FreeWindowNext", action: #selector(actQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func actSwitch() { onSwitchOtherDisplay?() }
    @objc private func actQuick() { onOpenQuickSwitcher?() }
    @objc private func actPet() { onTogglePet?() }
    @objc private func actDND() { onToggleDND?() }
    @objc private func actTag() { onSetTaskTag?() }
    @objc private func actToggleCycleIntention() { onToggleCycleIntention?() }
    @objc private func actOpenCycleIntention() { onOpenCycleIntention?() }
    @objc private func actBreak() { onTriggerTestBreak?() }
    @objc private func actPref() { onOpenPreferences?() }
    @objc private func actLogs() { onOpenLogsFolder?() }
    @objc private func actRequestAX() { onRequestAXTrust?() }
    @objc private func actQuit() { onQuit?() }
}
