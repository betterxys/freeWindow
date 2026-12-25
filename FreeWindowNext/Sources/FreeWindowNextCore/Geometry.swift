import Foundation

public struct WMRect: Codable, Equatable, Hashable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var centerX: Int { x + w / 2 }
    public var centerY: Int { y + h / 2 }
    public var maxX: Int { x + w }
    public var maxY: Int { y + h }
}

public struct DisplayInfo: Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let visibleFrame: WMRect
    public let isMain: Bool

    public init(id: String, name: String, visibleFrame: WMRect, isMain: Bool) {
        self.id = id
        self.name = name
        self.visibleFrame = visibleFrame
        self.isMain = isMain
    }
}

public enum WindowSnapAction: String, Codable, CaseIterable {
    case leftHalf
    case rightHalf
    case maximize
    case center
    case moveNextDisplay
    case movePrevDisplay
}

public enum WindowGeometry {
    /// Sort displays deterministically from physical left to right (then top to bottom).
    public static func sortLeftToRight(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.sorted {
            if $0.visibleFrame.x != $1.visibleFrame.x {
                return $0.visibleFrame.x < $1.visibleFrame.x
            }
            return $0.visibleFrame.y < $1.visibleFrame.y
        }
    }

    /// Find which display contains a window's center (or closest display fallback).
    public static func displayIndex(for windowFrame: WMRect, in displays: [DisplayInfo]) -> Int? {
        guard !displays.isEmpty else { return nil }
        let cx = windowFrame.centerX
        let cy = windowFrame.centerY
        if let exact = displays.firstIndex(where: { d in
            let f = d.visibleFrame
            return cx >= f.x && cx <= f.maxX && cy >= f.y && cy <= f.maxY
        }) {
            return exact
        }
        // Fallback: closest display center
        var bestIdx = 0
        var bestDist = Int.max
        for (i, d) in displays.enumerated() {
            let dx = d.visibleFrame.centerX - cx
            let dy = d.visibleFrame.centerY - cy
            let dist = dx * dx + dy * dy
            if dist < bestDist {
                bestDist = dist
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Clamp a rect strictly inside a display's visible bounds so a window can never be flung off-screen.
    public static func clamp(_ rect: WMRect, to bounds: WMRect) -> WMRect {
        let w = max(120, min(rect.w, bounds.w))
        let h = max(80, min(rect.h, bounds.h))
        let x = max(bounds.x, min(rect.x, bounds.maxX - w))
        let y = max(bounds.y, min(rect.y, bounds.maxY - h))
        return WMRect(x: x, y: y, w: w, h: h)
    }

    /// Ensure a floating panel origin stays visible on at least one connected screen; otherwise fall back to primary screen.
    public static func safePanelOrigin(
        origin: (x: Int, y: Int)?,
        panelSize: (w: Int, h: Int),
        visibleFrames: [WMRect],
        primaryFrame: WMRect
    ) -> (x: Int, y: Int) {
        let defaultOrigin = (
            x: max(primaryFrame.x, primaryFrame.maxX - panelSize.w - 15),
            y: primaryFrame.y + 24
        )
        guard let origin, !visibleFrames.isEmpty else {
            return defaultOrigin
        }
        let panelRect = WMRect(x: origin.x, y: origin.y, w: panelSize.w, h: panelSize.h)
        // Accept origin if at least half of the panel overlaps any connected screen's visibleFrame
        for vf in visibleFrames {
            let interX = max(0, min(panelRect.maxX, vf.maxX) - max(panelRect.x, vf.x))
            let interY = max(0, min(panelRect.maxY, vf.maxY) - max(panelRect.y, vf.y))
            if interX * 2 >= panelSize.w && interY * 2 >= panelSize.h {
                let clampedX = max(vf.x, min(origin.x, vf.maxX - panelSize.w))
                let clampedY = max(vf.y, min(origin.y, vf.maxY - panelSize.h))
                return (x: clampedX, y: clampedY)
            }
        }
        return defaultOrigin
    }

    /// Deterministic layout metrics for QuickSwitcherPanel so ScrollView never collapses to 0pt inside NSHostingController.
    public static func quickSwitcherLayout(itemCount: Int) -> (panelWidth: Int, listHeight: Int, panelHeight: Int) {
        let panelWidth = 480
        let headerAndPadding = 68
        let rowPitch = 50
        let maxListHeight = 340
        let listHeight: Int
        if itemCount <= 0 {
            listHeight = 48
        } else {
            listHeight = min(maxListHeight, max(54, itemCount * rowPitch))
        }
        return (panelWidth: panelWidth, listHeight: listHeight, panelHeight: headerAndPadding + listHeight)
    }

    /// Deterministic dimensions for PetHUDPanel so NSHostingView never collapses the clock countdown capsule + cycle badge.
    public static func petHUDLayout(expanded: Bool) -> (width: Int, height: Int) {
        if expanded {
            return (width: 256, height: 180)
        }
        return (width: 228, height: 98)
    }

    /// Time Timer pie countdown sweep angle in degrees [0, 360], sweeping clockwise from 12 o'clock.
    /// As remainingFraction drops from 1.0 to 0.0, the trailing edge recedes counter-clockwise back toward 12 o'clock.
    public static func pieCountdownSweepDegrees(remainingFraction: Double) -> Double {
        let clamped = max(0.0, min(1.0, remainingFraction))
        return clamped * 360.0
    }

    /// Compute target rect for a snap or cross-display move action.
    /// Returns nil when action is a graceful no-op (e.g., single display for cross-display move).
    public static func computeTarget(
        action: WindowSnapAction,
        windowFrame: WMRect,
        displays: [DisplayInfo],
        isResizable: Bool = true
    ) -> WMRect? {
        let sorted = sortLeftToRight(displays)
        guard let curIdx = displayIndex(for: windowFrame, in: sorted) else { return nil }
        let cur = sorted[curIdx].visibleFrame

        switch action {
        case .leftHalf:
            if !isResizable {
                return clamp(WMRect(x: cur.x, y: cur.y + (cur.h - windowFrame.h) / 2, w: windowFrame.w, h: windowFrame.h), to: cur)
            }
            return WMRect(x: cur.x, y: cur.y, w: cur.w / 2, h: cur.h)

        case .rightHalf:
            if !isResizable {
                return clamp(WMRect(x: cur.maxX - windowFrame.w, y: cur.y + (cur.h - windowFrame.h) / 2, w: windowFrame.w, h: windowFrame.h), to: cur)
            }
            let half = cur.w / 2
            return WMRect(x: cur.x + half, y: cur.y, w: cur.w - half, h: cur.h)

        case .maximize:
            if !isResizable {
                return clamp(WMRect(x: cur.x + (cur.w - windowFrame.w) / 2, y: cur.y + (cur.h - windowFrame.h) / 2, w: windowFrame.w, h: windowFrame.h), to: cur)
            }
            return cur

        case .center:
            let targetW = isResizable ? min(windowFrame.w, cur.w) : windowFrame.w
            let targetH = isResizable ? min(windowFrame.h, cur.h) : windowFrame.h
            let x = cur.x + (cur.w - targetW) / 2
            let y = cur.y + (cur.h - targetH) / 2
            return clamp(WMRect(x: x, y: y, w: targetW, h: targetH), to: cur)

        case .moveNextDisplay, .movePrevDisplay:
            guard sorted.count >= 2 else { return nil }
            let delta = (action == .moveNextDisplay) ? 1 : -1
            let targetIdx = (curIdx + delta + sorted.count) % sorted.count
            let dst = sorted[targetIdx].visibleFrame

            // Preserve proportional placement and size on destination display, clamped safely inside visible bounds.
            let relX = cur.w > 0 ? Double(windowFrame.x - cur.x) / Double(cur.w) : 0.0
            let relY = cur.h > 0 ? Double(windowFrame.y - cur.y) / Double(cur.h) : 0.0
            let relW = cur.w > 0 ? Double(windowFrame.w) / Double(cur.w) : 0.6
            let relH = cur.h > 0 ? Double(windowFrame.h) / Double(cur.h) : 0.7

            let newW = isResizable ? max(200, Int(round(relW * Double(dst.w)))) : windowFrame.w
            let newH = isResizable ? max(150, Int(round(relH * Double(dst.h)))) : windowFrame.h
            let newX = dst.x + Int(round(relX * Double(dst.w)))
            let newY = dst.y + Int(round(relY * Double(dst.h)))
            return clamp(WMRect(x: newX, y: newY, w: newW, h: newH), to: dst)
        }
    }
}

public struct SavedWindowEntry: Codable, Equatable {
    public let appBundleId: String
    public let appName: String
    public let titleHint: String
    public let frame: WMRect
    public let displayId: String

    public init(appBundleId: String, appName: String, titleHint: String, frame: WMRect, displayId: String) {
        self.appBundleId = appBundleId
        self.appName = appName
        self.titleHint = titleHint
        self.frame = frame
        self.displayId = displayId
    }
}

public struct SavedLayoutSnapshot: Codable, Equatable {
    public let savedAtISO: String
    public let displays: [DisplayInfo]
    public let windows: [SavedWindowEntry]

    public init(savedAtISO: String, displays: [DisplayInfo], windows: [SavedWindowEntry]) {
        self.savedAtISO = savedAtISO
        self.displays = displays
        self.windows = windows
    }
}
