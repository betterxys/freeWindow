import AppKit
import ApplicationServices
import Carbon
import FreeWindowNextCore

public struct HotkeyRegistrationResult: Equatable {
    public let name: String
    public let shortcutDisplay: String
    public let succeeded: Bool
    public let osStatus: OSStatus
}

private struct TapHotkeyEntry {
    let id: UInt32
    let keyCode: Int64
    let requiredFlags: CGEventFlags
    let handler: () -> Void
}

final class HotkeyService {
    static let shared = HotkeyService()

    private static let relevantMask: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
    private static let arrowKeyCodes: Set<UInt32> = [
        UInt32(kVK_LeftArrow),
        UInt32(kVK_RightArrow),
        UInt32(kVK_UpArrow),
        UInt32(kVK_DownArrow)
    ]

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var tapEntries: [TapHotkeyEntry] = []
    private var lastFiredAt: [UInt32: TimeInterval] = [:]
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var nextId: UInt32 = 1
    private(set) var results: [HotkeyRegistrationResult] = []

    var conflicts: [HotkeyRegistrationResult] {
        results.filter { !$0.succeeded }
    }

    func start() {
        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, eventRef, userData -> OSStatus in
                    guard let eventRef, let userData else { return noErr }
                    let svc = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
                    var hkID = EventHotKeyID()
                    let status = GetEventParameter(
                        eventRef,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hkID
                    )
                    if status == noErr {
                        svc.fireIfNotDebounced(id: hkID.id)
                    }
                    return noErr
                },
                1,
                &eventType,
                selfPtr,
                &eventHandlerRef
            )
        }
        ensureEventTapIfTrusted()
    }

    /// On macOS 15+/26+/27+, WindowServer tags arrow keys with SecondaryFn (0x800000),
    /// causing Carbon RegisterEventHotKey to silently skip arrow-key combos.
    /// Installing an AX-backed CGEventTap on .cgSessionEventTap captures arrow hotkeys reliably
    /// without requiring Input Monitoring or Screen Recording permissions.
    func ensureEventTapIfTrusted() {
        guard AXIsProcessTrusted() else { return }
        if let tap = eventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userData -> Unmanaged<CGEvent>? in
                guard let userData else { return Unmanaged.passUnretained(event) }
                let svc = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let t = svc.eventTap {
                        CGEvent.tapEnable(tap: t, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown else { return Unmanaged.passUnretained(event) }
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                let pressed = event.flags.intersection(HotkeyService.relevantMask)
                for entry in svc.tapEntries where entry.keyCode == code && entry.requiredFlags == pressed {
                    svc.fireIfNotDebounced(id: entry.id)
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = source
    }

    private func fireIfNotDebounced(id: UInt32) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastFiredAt[id], now - last < 0.09 {
            return
        }
        lastFiredAt[id] = now
        guard let handler = handlers[id] else { return }
        DispatchQueue.main.async { handler() }
    }

    private static func cgFlags(fromCarbonModifiers modifiers: UInt32) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (modifiers & UInt32(controlKey)) != 0 { flags.insert(.maskControl) }
        if (modifiers & UInt32(optionKey)) != 0 { flags.insert(.maskAlternate) }
        if (modifiers & UInt32(cmdKey)) != 0 { flags.insert(.maskCommand) }
        if (modifiers & UInt32(shiftKey)) != 0 { flags.insert(.maskShift) }
        return flags
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
        tapEntries.removeAll()
        lastFiredAt.removeAll()
        results.removeAll()
        nextId = 1
    }

    @discardableResult
    func register(
        name: String,
        shortcutDisplay: String,
        keyCode: UInt32,
        modifiers: UInt32,
        handler: @escaping () -> Void
    ) -> HotkeyRegistrationResult {
        let id = nextId
        nextId += 1
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x46574E58), id: id) // 'FWNX'
        let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        let ok = (status == noErr && ref != nil)
        if ok, let r = ref {
            hotKeyRefs[id] = r
            handlers[id] = handler
            if HotkeyService.arrowKeyCodes.contains(keyCode) {
                let flags = HotkeyService.cgFlags(fromCarbonModifiers: modifiers)
                tapEntries.append(TapHotkeyEntry(id: id, keyCode: Int64(keyCode), requiredFlags: flags, handler: handler))
                ensureEventTapIfTrusted()
            }
        }
        let res = HotkeyRegistrationResult(name: name, shortcutDisplay: shortcutDisplay, succeeded: ok, osStatus: status)
        results.append(res)
        return res
    }
}
