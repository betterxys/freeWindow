import AppKit
import CoreGraphics
import FreeWindowNextCore

final class ScreenService {
    static let shared = ScreenService()
    private var observer: NSObjectProtocol?

    func startWatching(_ onChange: @escaping () -> Void) {
        stopWatching()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            onChange()
        }
    }

    func stopWatching() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    /// Returns NSScreen visibleFrames converted into Accessibility/Quartz top-left coordinates, sorted left-to-right.
    func displays() -> [DisplayInfo] {
        guard let primary = NSScreen.screens.first else { return [] }
        let primaryHeight = primary.frame.height
        let infos: [DisplayInfo] = NSScreen.screens.enumerated().map { idx, screen in
            let vf = screen.visibleFrame
            // Convert AppKit bottom-left origin to Quartz/AX top-left origin relative to primary screen
            let axY = primaryHeight - (vf.origin.y + vf.size.height)
            let rect = WMRect(
                x: Int(round(vf.origin.x)),
                y: Int(round(axY)),
                w: Int(round(vf.size.width)),
                h: Int(round(vf.size.height))
            )
            let displayNum = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? UInt32(idx)
            let name = screen.localizedName
            return DisplayInfo(id: "\(displayNum)", name: name, visibleFrame: rect, isMain: idx == 0)
        }
        return WindowGeometry.sortLeftToRight(infos)
    }
}
