import AppKit
import Carbon
import FreeWindowNextCore

public struct HotkeyRegistrationResult: Equatable {
    public let name: String
    public let shortcutDisplay: String
    public let succeeded: Bool
    public let osStatus: OSStatus
}

final class HotkeyService {
    static let shared = HotkeyService()

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var nextId: UInt32 = 1
    private(set) var results: [HotkeyRegistrationResult] = []

    var conflicts: [HotkeyRegistrationResult] {
        results.filter { !$0.succeeded }
    }

    func start() {
        guard eventHandlerRef == nil else { return }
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
                if status == noErr, let handler = svc.handlers[hkID.id] {
                    DispatchQueue.main.async { handler() }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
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
        }
        let res = HotkeyRegistrationResult(name: name, shortcutDisplay: shortcutDisplay, succeeded: ok, osStatus: status)
        results.append(res)
        return res
    }
}
