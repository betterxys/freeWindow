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
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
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
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(idx == model.selectedIndex ? Color.accentColor : Color.clear)
                            .foregroundColor(idx == model.selectedIndex ? .white : .primary)
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelect(item) }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(14)
        .frame(width: 480)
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
    var onPicked: ((QuickSwitcherItem) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(items: [QuickSwitcherItem]) {
        if isVisible {
            dismiss()
            return
        }
        model.items = items
        model.selectedIndex = items.count > 1 ? 1 : 0
        showPanel()
    }

    private func showPanel() {
        let contentView = QuickSwitcherView(
            model: model,
            onSelect: { [weak self] item in self?.pick(item) },
            onDismiss: { [weak self] in self?.dismiss() }
        )
        let hosting = NSHostingController(rootView: contentView)
        let p = KeyableSwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 380),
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
        p.center()
        self.panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss()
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
                    self.dismiss()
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
        dismiss()
        item.handle.focusAndRaise()
        onPicked?(item)
    }

    func dismiss() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }
}
