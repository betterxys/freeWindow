import AppKit
import SwiftUI
import FreeWindowNextCore

struct QuickSwitcherItem: Identifiable {
    let id = UUID()
    let handle: AXWindowHandle
    let displayIndex: Int
    let displayName: String
}

final class QuickSwitcherModel: ObservableObject {
    @Published var items: [QuickSwitcherItem] = []
    @Published var selectedIndex: Int = 0
}

private struct QuickSwitcherView: View {
    @ObservedObject var model: QuickSwitcherModel
    let panelWidth: CGFloat
    let listHeight: CGFloat
    let panelHeight: CGFloat
    let onSelect: (QuickSwitcherItem) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("快速切窗（↑↓ 选择，Enter 聚焦，Esc 关闭）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(model.items.count) 个窗口")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Divider()
            if model.items.isEmpty {
                Text("当前没有可切换的标准窗口")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: listHeight, alignment: .center)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { idx, item in
                                HStack(spacing: 10) {
                                    Text("屏\(item.displayIndex + 1)")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(idx == model.selectedIndex ? Color.white.opacity(0.25) : Color.accentColor.opacity(0.18))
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
                                .id(item.id)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(minHeight: 44)
                                .background(idx == model.selectedIndex ? Color.accentColor : Color.clear)
                                .foregroundColor(idx == model.selectedIndex ? .white : .primary)
                                .cornerRadius(8)
                                .contentShape(Rectangle())
                                .onTapGesture { onSelect(item) }
                            }
                        }
                    }
                    .frame(height: listHeight)
                    .onChange(of: model.selectedIndex) { newIndex in
                        if model.items.indices.contains(newIndex) {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(model.items[newIndex].id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: panelWidth, height: panelHeight, alignment: .top)
        .background(.ultraThickMaterial)
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12), lineWidth: 1))
    }
}

final class KeyableSwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class QuickSwitcherController {
    private var panel: NSPanel?
    private let model = QuickSwitcherModel()
    private var keyMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?

    var onOpened: ((Int) -> Void)?
    var onPicked: ((QuickSwitcherItem) -> Void)?
    var onCancelled: ((Int) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(items: [QuickSwitcherItem], focusedKey: String? = nil) {
        if isVisible {
            dismiss(cancelled: true)
            return
        }
        model.items = items
        if items.count > 1,
           let fk = focusedKey,
           let curIdx = items.firstIndex(where: { $0.handle.identityKey == fk }) {
            model.selectedIndex = (curIdx + 1) % items.count
        } else {
            model.selectedIndex = items.count > 1 ? 1 : 0
        }
        showPanel()
        onOpened?(items.count)
    }

    private func showPanel() {
        let layout = WindowGeometry.quickSwitcherLayout(itemCount: model.items.count)
        let panelWidth = CGFloat(layout.panelWidth)
        let listHeight = CGFloat(layout.listHeight)
        let panelHeight = CGFloat(layout.panelHeight)

        let contentView = QuickSwitcherView(
            model: model,
            panelWidth: panelWidth,
            listHeight: listHeight,
            panelHeight: panelHeight,
            onSelect: { [weak self] item in self?.pick(item) },
            onDismiss: { [weak self] in self?.dismiss(cancelled: true) }
        )
        let hosting = NSHostingController(rootView: contentView)
        hosting.sizingOptions = []

        let p = KeyableSwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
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
            self.dismiss(cancelled: true)
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.dismiss(cancelled: true)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss(cancelled: true)
                return nil
            case 125, 48: // Down / Tab
                if !self.model.items.isEmpty {
                    self.model.selectedIndex = (self.model.selectedIndex + 1) % self.model.items.count
                }
                return nil
            case 126: // Up
                if !self.model.items.isEmpty {
                    self.model.selectedIndex = (self.model.selectedIndex - 1 + self.model.items.count) % self.model.items.count
                }
                return nil
            case 36, 76: // Return / Enter
                if self.model.items.indices.contains(self.model.selectedIndex) {
                    self.pick(self.model.items[self.model.selectedIndex])
                } else {
                    self.dismiss(cancelled: true)
                }
                return nil
            default:
                return event
            }
        }
        p.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    private func pick(_ item: QuickSwitcherItem) {
        dismiss(cancelled: false)
        item.handle.focusAndRaise()
        onPicked?(item)
    }

    func dismiss(cancelled: Bool = false) {
        let wasVisible = isVisible
        let count = model.items.count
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
        if cancelled && wasVisible {
            onCancelled?(count)
        }
    }
}
