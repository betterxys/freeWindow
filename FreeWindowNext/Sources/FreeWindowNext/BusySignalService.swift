import AppKit
import CoreAudio
import CoreGraphics
import FreeWindowNextCore

struct LiveSystemSignals {
    let idleSeconds: TimeInterval
    /// Immediate raw microphone occupancy (used to release camera hardware <= 1s).
    let rawAudioInputInUse: Bool
    /// Debounced microphone meeting signal (visible meeting window OR continuous >= 15s).
    let effectiveMicMeeting: Bool
    let shouldReleaseCameraImmediately: Bool
    let isMeetingActive: Bool
    let micSustainedSeconds: TimeInterval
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

    private let debouncer = MeetingSignalDebouncer(micSustainedThreshold: 15.0)
    private var lastHardwarePollTime: TimeInterval = 0
    private var cachedAudioInUse: Bool = false
    private var cachedScreenShare: Bool = false
    private var cachedVisibleMeetingWindow: Bool = false

    func resetDebouncer() {
        debouncer.reset()
        cachedAudioInUse = false
        cachedScreenShare = false
        cachedVisibleMeetingWindow = false
        lastHardwarePollTime = 0
    }

    func collect(highFrequencyHardwareCheck: Bool = false) -> LiveSystemSignals {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let now = Date().timeIntervalSince1970
        let pollInterval: TimeInterval = (highFrequencyHardwareCheck || cachedAudioInUse) ? 0.9 : 2.0
        if (now - lastHardwarePollTime) >= pollInterval {
            lastHardwarePollTime = now
            cachedAudioInUse = isAudioInputInUse()
            let winSignals = inspectOnScreenMeetingWindows()
            cachedScreenShare = winSignals.screenShareOverlay
            cachedVisibleMeetingWindow = winSignals.visibleDedicatedMeetingWindow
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

        let decision = debouncer.evaluate(
            now: now,
            rawMicActive: cachedAudioInUse,
            hasVisibleDedicatedMeetingWindow: cachedVisibleMeetingWindow,
            screenShareActive: cachedScreenShare,
            frontmostMeetingActive: frontDecision.active,
            frontmostMeetingReason: frontDecision.reason
        )

        return LiveSystemSignals(
            idleSeconds: max(0, idle),
            rawAudioInputInUse: cachedAudioInUse,
            effectiveMicMeeting: decision.effectiveMicMeeting,
            shouldReleaseCameraImmediately: decision.shouldReleaseCameraImmediately,
            isMeetingActive: decision.isMeetingActive,
            micSustainedSeconds: decision.micSustainedSeconds,
            screenShareActive: cachedScreenShare,
            frontmostMeetingApp: frontDecision.active,
            frontmostAppName: frontName,
            meetingReason: decision.reason
        )
    }

    /// Single-pass CGWindowList inspection (ZERO Screen Recording permission needed):
    /// 1. Detects active online screen-sharing overlays/agents at elevated window layers.
    /// 2. Detects genuinely visible on-screen standard windows of dedicated meeting clients (ignores silent background/tray-only daemons).
    private func inspectOnScreenMeetingWindows() -> (screenShareOverlay: Bool, visibleDedicatedMeetingWindow: Bool) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (false, false)
        }
        var shareOverlay = false
        var visibleMeetingWin = false
        var bundleByPID: [Int32: String] = [:]

        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 0
            guard alpha > 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect) else { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let ownerLower = ownerName.lowercased()

            // 1. Elevated overlay layer (exclude normal layer 0 and menu bar status icon layer 25)
            if !shareOverlay && layer > 0 && layer != 25 && rect.width >= 100 && rect.height >= 24 {
                if screenShareOverlayOwners.contains(where: { ownerLower.contains($0) }) {
                    shareOverlay = true
                }
            }

            // 2. Real visible standard window of a dedicated meeting app (e.g. Tencent Meeting / Zoom / Webex / FaceTime)
            if !visibleMeetingWin && layer == 0 && rect.width >= 200 && rect.height >= 120 {
                let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
                let bundleId: String
                if let cached = bundleByPID[pid] {
                    bundleId = cached
                } else {
                    let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                    bundleByPID[pid] = resolved
                    bundleId = resolved
                }
                if MeetingSignalMatcher.classifyFrontmostApp(bundleId: bundleId, appName: ownerName) == .dedicatedMeeting {
                    visibleMeetingWin = true
                }
            }

            if shareOverlay && visibleMeetingWin {
                break
            }
        }
        return (shareOverlay, visibleMeetingWin)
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
