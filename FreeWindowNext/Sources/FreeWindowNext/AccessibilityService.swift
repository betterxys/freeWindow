import AppKit
import ApplicationServices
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
              let winObj else {
            return nil
        }
        let winEl = winObj as! AXUIElement
        return makeHandle(winEl, app: frontApp)
    }

    func visibleStandardWindows() -> [AXWindowHandle] {
        guard isTrusted else { return [] }
        var result: [AXWindowHandle] = []
        let ownBundle = Bundle.main.bundleIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if app.isHidden || app.bundleIdentifier == ownBundle { continue }
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            var winsObj: AnyObject?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsObj) == .success,
                  let wins = winsObj as? [AXUIElement] else { continue }
            for w in wins {
                if let h = makeHandle(w, app: app) {
                    result.append(h)
                }
            }
        }
        return result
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
              let posObj, let sizeObj else { return nil }

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posObj as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeObj as! AXValue, .cgSize, &sz) else { return nil }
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
