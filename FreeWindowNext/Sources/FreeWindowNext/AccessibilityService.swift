import AppKit
import ApplicationServices
import CoreGraphics
import FreeWindowNextCore

struct AXWindowHandle {
    let element: AXUIElement
    let pid: pid_t
    let appName: String
    let bundleId: String
    let title: String
    let frame: WMRect
    let isFullScreen: Bool
    let isResizable: Bool

    var identityKey: String {
        "\(pid)|\(title)|\(frame.x),\(frame.y),\(frame.w),\(frame.h)"
    }

    func focusAndRaise() {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    func setFrame(_ rect: WMRect, constrainTo bounds: WMRect? = nil) {
        let finalRect = bounds.map { WindowGeometry.clamp(rect, to: $0) } ?? rect
        let appEl = AXUIElementCreateApplication(pid)
        var enhancedVal: AnyObject?
        let hadEnhanced = (AXUIElementCopyAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, &enhancedVal) == .success) && ((enhancedVal as? Bool) == true)
        if hadEnhanced {
            AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        defer {
            if hadEnhanced {
                AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }

        // Move -> Resize -> Move (handles cross-display DPI transitions cleanly)
        setPosition(x: CGFloat(finalRect.x), y: CGFloat(finalRect.y))
        if isResizable {
            setSize(w: CGFloat(finalRect.w), h: CGFloat(finalRect.h))
        }
        setPosition(x: CGFloat(finalRect.x), y: CGFloat(finalRect.y))
    }

    private func setPosition(x: CGFloat, y: CGFloat) {
        var pt = CGPoint(x: x, y: y)
        if let val = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, val)
        }
    }

    private func setSize(w: CGFloat, h: CGFloat) {
        var sz = CGSize(width: w, height: h)
        if let val = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, val)
        }
    }
}

final class AccessibilityService {
    static let shared = AccessibilityService()

    var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Explicitly request Accessibility trust with macOS system prompt so FreeWindowNext registers in System Settings.
    @discardableResult
    func requestTrustWithPrompt() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func focusedWindow() -> AXWindowHandle? {
        guard isTrusted, let frontApp = NSWorkspace.shared.frontmostApplication else { return nil }
        if frontApp.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }
        let appEl = AXUIElementCreateApplication(frontApp.processIdentifier)
        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winObj,
              let winEl = Self.asAXUIElement(winObj) else {
            return nil
        }
        return makeHandle(winEl, app: frontApp)
    }

    /// Lightweight title-only AX lookup for a single frontmost process (used solely for local boolean IM meeting classification; never logged).
    func focusedWindowTitle(for pid: pid_t) -> String? {
        guard isTrusted else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winObj,
              let winEl = Self.asAXUIElement(winObj) else {
            return nil
        }
        var titleObj: AnyObject?
        guard AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleObj) == .success else {
            return nil
        }
        return titleObj as? String
    }

    /// Lightweight read-only AXDocument lookup for extracting a sanitized workspace/repo name in memory (raw path is never logged or sent).
    func focusedWindowDocumentPath(for pid: pid_t) -> String? {
        guard isTrusted else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winObj,
              let winEl = Self.asAXUIElement(winObj) else {
            return nil
        }
        var docObj: AnyObject?
        guard AXUIElementCopyAttributeValue(winEl, kAXDocumentAttribute as CFString, &docObj) == .success else {
            return nil
        }
        if let str = docObj as? String, !str.isEmpty {
            return str
        }
        if let url = docObj as? URL {
            return url.absoluteString
        }
        return nil
    }

    /// Enumerates visible standard windows sorted by real front-to-back CGWindowList Z-order.
    func visibleStandardWindows() -> [AXWindowHandle] {
        guard isTrusted else { return [] }
        var handles: [AXWindowHandle] = []
        let ownBundle = Bundle.main.bundleIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if app.isHidden || app.bundleIdentifier == ownBundle { continue }
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            var winsObj: AnyObject?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsObj) == .success,
                  let rawWins = winsObj as? [AnyObject] else { continue }
            for raw in rawWins {
                guard let w = Self.asAXUIElement(raw) else { continue }
                if let h = makeHandle(w, app: app) {
                    handles.append(h)
                }
            }
        }
        let zEntries = Self.onscreenWindowZOrder()
        return handles.sorted { a, b in
            let ra = Self.zRank(for: a, in: zEntries)
            let rb = Self.zRank(for: b, in: zEntries)
            if ra != rb { return ra < rb }
            if a.appName != b.appName { return a.appName < b.appName }
            return a.title < b.title
        }
    }

    private struct CGZEntry {
        let rank: Int
        let pid: pid_t
        let rect: WMRect
    }

    private static func onscreenWindowZOrder() -> [CGZEntry] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var out: [CGZEntry] = []
        for (idx, info) in list.enumerated() {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard layer == 0, alpha > 0,
                  let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            var cgRect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &cgRect) else { continue }
            let rect = WMRect(
                x: Int(round(cgRect.origin.x)),
                y: Int(round(cgRect.origin.y)),
                w: Int(round(cgRect.size.width)),
                h: Int(round(cgRect.size.height))
            )
            out.append(CGZEntry(rank: idx, pid: pid_t(pidNum.int32Value), rect: rect))
        }
        return out
    }

    private static func zRank(for handle: AXWindowHandle, in entries: [CGZEntry]) -> Int {
        var pidFallback = Int.max
        var bestMatchRank = Int.max
        var bestMatchDist = Int.max
        for e in entries where e.pid == handle.pid {
            if e.rank < pidFallback {
                pidFallback = e.rank
            }
            let dx = abs(e.rect.x - handle.frame.x) + abs(e.rect.w - handle.frame.w)
            let dy = abs(e.rect.y - handle.frame.y) + abs(e.rect.h - handle.frame.h)
            let dist = dx + dy
            if dist <= 120 && (dist < bestMatchDist || (dist == bestMatchDist && e.rank < bestMatchRank)) {
                bestMatchDist = dist
                bestMatchRank = e.rank
            }
        }
        return bestMatchRank != Int.max ? bestMatchRank : pidFallback
    }

    private static func asAXUIElement(_ obj: AnyObject) -> AXUIElement? {
        guard CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(obj, to: AXUIElement.self)
    }

    private static func asAXValue(_ obj: AnyObject) -> AXValue? {
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(obj, to: AXValue.self)
    }

    private func makeHandle(_ el: AXUIElement, app: NSRunningApplication) -> AXWindowHandle? {
        var roleObj: AnyObject?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleObj)
        guard (roleObj as? String) == kAXWindowRole else { return nil }

        var subroleObj: AnyObject?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleObj)
        let subrole = subroleObj as? String ?? ""
        if subrole != kAXStandardWindowSubrole && subrole != kAXDialogSubrole { return nil }

        var minObj: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXMinimizedAttribute as CFString, &minObj) == .success,
           (minObj as? Bool) == true {
            return nil
        }

        var posObj: AnyObject?
        var sizeObj: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posObj) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeObj) == .success,
              let posObj, let sizeObj,
              let posVal = Self.asAXValue(posObj),
              let sizeVal = Self.asAXValue(sizeObj) else { return nil }

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &pt),
              AXValueGetValue(sizeVal, .cgSize, &sz) else { return nil }
        if sz.width < 60 || sz.height < 40 { return nil }

        var titleObj: AnyObject?
        AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleObj)
        let title = (titleObj as? String) ?? ""

        var fsObj: AnyObject?
        let isFS = (AXUIElementCopyAttributeValue(el, "AXFullScreen" as CFString, &fsObj) == .success) && ((fsObj as? Bool) == true)

        var sizeSettable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(el, kAXSizeAttribute as CFString, &sizeSettable)

        return AXWindowHandle(
            element: el,
            pid: app.processIdentifier,
            appName: app.localizedName ?? "App",
            bundleId: app.bundleIdentifier ?? "",
            title: title,
            frame: WMRect(x: Int(round(pt.x)), y: Int(round(pt.y)), w: Int(round(sz.width)), h: Int(round(sz.height))),
            isFullScreen: isFS,
            isResizable: sizeSettable.boolValue
        )
    }
}
