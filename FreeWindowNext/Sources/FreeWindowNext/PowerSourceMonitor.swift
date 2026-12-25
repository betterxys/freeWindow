import Foundation
import IOKit.ps

/// Monitors macOS AC vs battery power source via IOKit Power Sources API.
/// Calls `onPowerSourceChanged` on the main run loop whenever power transitions between AC and battery.
final class PowerSourceMonitor {
    private var runLoopSource: CFRunLoopSource?
    private(set) var isOnACPower: Bool
    var onPowerSourceChanged: ((Bool) -> Void)?

    init() {
        self.isOnACPower = Self.queryIsOnACPower()
    }

    deinit {
        stop()
    }

    func start() {
        guard runLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handlePowerSourceNotification()
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        _ = refresh()
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = nil
        }
    }

    @discardableResult
    func refresh() -> Bool {
        let current = Self.queryIsOnACPower()
        if current != isOnACPower {
            isOnACPower = current
            onPowerSourceChanged?(current)
        }
        return current
    }

    private func handlePowerSourceNotification() {
        if Thread.isMainThread {
            _ = refresh()
        } else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.refresh()
            }
        }
    }

    static func queryIsOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return true
        }
        if let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? {
            return type == kIOPSACPowerValue
        }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            // Desktop Macs without internal battery report an empty list -> AC power
            return true
        }
        for ps in list {
            if let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
               let state = desc[kIOPSPowerSourceStateKey] as? String {
                return state == kIOPSACPowerValue
            }
        }
        return true
    }
}
