import AppKit
import CoreAudio
import CoreGraphics
import FreeWindowNextCore

struct LiveSystemSignals {
    let idleSeconds: TimeInterval
    let audioInputInUse: Bool
    let screenShareActive: Bool
    let frontmostMeetingApp: Bool
    let frontmostAppName: String
    let meetingReason: String?
}

/// Collects live meeting & HID idle signals with ZERO EventKit and NEVER treating background meeting apps as active meetings (B2/B4).
final class BusySignalService {
    static let shared = BusySignalService()

    /// Dedicated meeting app owner names whose elevated floating toolbars indicate active screen sharing/in-call overlay.
    private let screenShareOverlayOwners = [
        "screensharingagent", "screensharing",
        "tencentmeeting", "腾讯会议", "wemeet", "voov",
        "zoom.us", "microsoft teams", "webex"
    ]

    private var lastHardwarePollTime: TimeInterval = 0
    private var cachedAudioInUse: Bool = false
    private var cachedScreenShare: Bool = false

    func collect(highFrequencyHardwareCheck: Bool = false) -> LiveSystemSignals {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let now = Date().timeIntervalSince1970
        let pollInterval: TimeInterval = highFrequencyHardwareCheck ? 0.9 : 2.0
        if (now - lastHardwarePollTime) >= pollInterval {
            lastHardwarePollTime = now
            cachedAudioInUse = isAudioInputInUse()
            cachedScreenShare = isScreenShareOverlayActive()
        }

        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front?.localizedName ?? "Unknown"
        let frontBundle = front?.bundleIdentifier ?? ""

        // Only perform lightweight AX title check for hybrid IM+meeting apps (never for ordinary apps or dedicated meeting apps)
        let appKind = MeetingSignalMatcher.classifyFrontmostApp(bundleId: frontBundle, appName: frontName)
        let focusedTitle: String? = (appKind == .hybridIM && front != nil)
            ? AccessibilityService.shared.focusedWindowTitle(for: front!.processIdentifier)
            : nil
        let frontDecision = MeetingSignalMatcher.isFrontmostMeeting(
            bundleId: frontBundle,
            appName: frontName,
            focusedWindowTitle: focusedTitle
        )

        var reasons: [String] = []
        if cachedAudioInUse { reasons.append("mic") }
        if cachedScreenShare { reasons.append("screen_share") }
        if let frontReason = frontDecision.reason { reasons.append(frontReason) }

        return LiveSystemSignals(
            idleSeconds: max(0, idle),
            audioInputInUse: cachedAudioInUse,
            screenShareActive: cachedScreenShare,
            frontmostMeetingApp: frontDecision.active,
            frontmostAppName: frontName,
            meetingReason: reasons.isEmpty ? nil : reasons.joined(separator: "+")
        )
    }

    /// Detects active online screen-sharing overlays/agents via onscreen window layers (ZERO Screen Recording permission needed;
    /// deliberately does NOT treat CGDisplayIsInMirrorSet as screen sharing to avoid projector false positives & online share misses).
    private func isScreenShareOverlayActive() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 0
            // Elevated overlay layer (exclude normal layer 0 and menu bar status icon layer 25)
            guard layer > 0, layer != 25, alpha > 0 else { continue }
            guard let owner = (info[kCGWindowOwnerName as String] as? String)?.lowercased() else { continue }
            guard screenShareOverlayOwners.contains(where: { owner.contains($0) }) else { continue }
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
                var rect = CGRect.zero
                if CGRectMakeWithDictionaryRepresentation(boundsDict, &rect) {
                    if rect.width >= 100 && rect.height >= 24 {
                        return true
                    }
                }
            }
        }
        return false
    }

    private func isAudioInputInUse() -> Bool {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize, &devices) == noErr else {
            return false
        }
        for dev in devices {
            if hasInputStreams(dev) && isDeviceRunningSomewhere(dev) {
                return true
            }
        }
        return false
    }

    private func hasInputStreams(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func isDeviceRunningSomewhere(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
