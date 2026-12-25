import AppKit
import CoreAudio
import CoreGraphics
import FreeWindowNextCore

typealias BusySignalState = LiveSystemSignals

struct LiveSystemSignals {
    let idleSeconds: TimeInterval
    /// Immediate raw microphone occupancy (used to release camera hardware <= 1s).
    let rawAudioInputInUse: Bool
    /// Debounced/intent-classified microphone meeting signal (true only for real live call/meeting).
    let effectiveMicMeeting: Bool
    /// Safety redline: ALWAYS true whenever rawAudioInputInUse == true or a live call/meeting is active.
    let shouldReleaseCameraImmediately: Bool
    let isMeetingActive: Bool
    let micSustainedSeconds: TimeInterval
    let screenShareActive: Bool
    let frontmostMeetingApp: Bool
    let frontmostAppName: String
    let meetingReason: String?
    /// True when any CoreAudio output device has an active running output stream.
    let audioOutputActive: Bool
    /// Context-fused busy intent (idle / voiceDictation / voiceMessage / liveCallOrMeeting).
    let busyIntent: BusyIntent
    /// Full intent classification decision with confidence and action flags.
    let busyDecision: BusyIntentDecision
    /// One-shot summary emitted on the tick a >= 3 min real meeting finishes (nil otherwise).
    let postMeetingSummary: PostMeetingSummary?

    init(
        idleSeconds: TimeInterval,
        rawAudioInputInUse: Bool,
        effectiveMicMeeting: Bool,
        shouldReleaseCameraImmediately: Bool,
        isMeetingActive: Bool,
        micSustainedSeconds: TimeInterval,
        screenShareActive: Bool,
        frontmostMeetingApp: Bool,
        frontmostAppName: String,
        meetingReason: String?,
        audioOutputActive: Bool = false,
        busyIntent: BusyIntent = .idle,
        busyDecision: BusyIntentDecision = .idle,
        postMeetingSummary: PostMeetingSummary? = nil
    ) {
        self.idleSeconds = idleSeconds
        self.rawAudioInputInUse = rawAudioInputInUse
        self.effectiveMicMeeting = effectiveMicMeeting
        self.shouldReleaseCameraImmediately = shouldReleaseCameraImmediately
        self.isMeetingActive = isMeetingActive
        self.micSustainedSeconds = micSustainedSeconds
        self.screenShareActive = screenShareActive
        self.frontmostMeetingApp = frontmostMeetingApp
        self.frontmostAppName = frontmostAppName
        self.meetingReason = meetingReason
        self.audioOutputActive = audioOutputActive
        self.busyIntent = busyIntent
        self.busyDecision = busyDecision
        self.postMeetingSummary = postMeetingSummary
    }
}

/// Collects live meeting, bidirectional CoreAudio & HID idle signals with ZERO EventKit and
/// NEVER treating background meeting apps or AI voice dictation as active meetings (B2/B4/v2-F).
final class BusySignalService {
    static let shared = BusySignalService()

    /// Optional callback fired whenever a >= 3 min real meeting finishes and auto-archives.
    var onPostMeetingSummary: ((PostMeetingSummary) -> Void)?

    /// Most recently completed post-meeting summary (for UI/MenuBar inspection).
    var lastPostMeetingSummary: PostMeetingSummary? {
        postMeetingTracker.lastCompletedSummary
    }

    /// Dedicated meeting app owner names whose elevated floating toolbars indicate active screen sharing/in-call overlay.
    private let screenShareOverlayOwners = [
        "screensharingagent", "screensharing",
        "tencentmeeting", "腾讯会议", "wemeet", "voov",
        "zoom.us", "microsoft teams", "webex"
    ]

    private let classifier = BusyIntentClassifier()
    private let postMeetingTracker = PostMeetingTracker()
    private var eventLogger: EventLogger?
    private var taskTagProvider: (() -> String)?

    private var lastHardwarePollTime: TimeInterval = 0
    private var cachedAudioInUse: Bool = false
    private var cachedAudioOutputRunning: Bool = false
    private var cachedScreenShare: Bool = false
    private var cachedVisibleMeetingWindow: Bool = false
    private var cachedVisibleMeetingAppName: String?
    private var cachedVisibleMeetingBundleId: String = ""

    /// Optionally binds EventLogger so >= 3 min completed meetings auto-archive with zero user input.
    func configurePostMeetingArchiver(logger: EventLogger, taskTagProvider: @escaping () -> String) {
        self.eventLogger = logger
        self.taskTagProvider = taskTagProvider
    }

    func resetDebouncer() {
        classifier.reset()
        postMeetingTracker.reset()
        cachedAudioInUse = false
        cachedAudioOutputRunning = false
        cachedScreenShare = false
        cachedVisibleMeetingWindow = false
        cachedVisibleMeetingAppName = nil
        cachedVisibleMeetingBundleId = ""
        lastHardwarePollTime = 0
    }

    func collect(highFrequencyHardwareCheck: Bool = false) -> BusySignalState {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let now = Date().timeIntervalSince1970
        let pollInterval: TimeInterval = (highFrequencyHardwareCheck || cachedAudioInUse) ? 0.9 : 2.0
        if (now - lastHardwarePollTime) >= pollInterval {
            lastHardwarePollTime = now
            let audio = pollAudioActivity()
            cachedAudioInUse = audio.inputRunning
            cachedAudioOutputRunning = audio.outputRunning
            let winSignals = inspectOnScreenMeetingWindows()
            cachedScreenShare = winSignals.screenShareOverlay
            cachedVisibleMeetingWindow = winSignals.visibleDedicatedMeetingWindow
            cachedVisibleMeetingAppName = winSignals.visibleDedicatedMeetingAppName
            cachedVisibleMeetingBundleId = winSignals.visibleDedicatedMeetingBundleId
        }

        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front?.localizedName ?? "Unknown"
        let frontBundle = front?.bundleIdentifier ?? ""

        let frontKind = MeetingSignalMatcher.classifyFrontmostApp(bundleId: frontBundle, appName: frontName)
        let isIM = BusyIntentClassifier.isIMApp(bundleId: frontBundle, appName: frontName)
        // Only perform lightweight AX title check when context actually needs it (IM app, active mic, or meeting window).
        let shouldReadTitle = (front != nil) && (isIM || frontKind == .dedicatedMeeting || cachedVisibleMeetingWindow || cachedAudioInUse)
        let focusedTitle: String? = shouldReadTitle
            ? AccessibilityService.shared.focusedWindowTitle(for: front!.processIdentifier)
            : nil
        let isHybridIMCallWindow = isIM && MeetingSignalMatcher.isHybridMeetingWindowTitle(focusedTitle)

        let decision = classifier.evaluate(
            now: now,
            rawMicActive: cachedAudioInUse,
            audioOutputActive: cachedAudioOutputRunning,
            hasDedicatedMeetingWindow: cachedVisibleMeetingWindow,
            isScreenSharing: cachedScreenShare,
            frontAppName: frontName,
            frontAppBundleId: frontBundle,
            frontWindowTitle: focusedTitle,
            isHybridIMCallWindow: isHybridIMCallWindow
        )

        let trackedMeetingApp: String
        let trackedMeetingBundle: String
        let trackedWindowTitle: String?
        if cachedVisibleMeetingWindow, let dedicatedApp = cachedVisibleMeetingAppName, !dedicatedApp.isEmpty {
            trackedMeetingApp = dedicatedApp
            trackedMeetingBundle = cachedVisibleMeetingBundleId
            trackedWindowTitle = (frontKind == .dedicatedMeeting) ? focusedTitle : nil
        } else {
            trackedMeetingApp = frontName
            trackedMeetingBundle = frontBundle
            trackedWindowTitle = focusedTitle
        }

        let postSummary = postMeetingTracker.update(
            now: now,
            decision: decision,
            meetingApp: trackedMeetingApp,
            meetingAppBundleId: trackedMeetingBundle,
            windowTitle: trackedWindowTitle,
            logger: eventLogger,
            taskTag: taskTagProvider?() ?? "常规专注"
        )
        if let postSummary {
            onPostMeetingSummary?(postSummary)
        }

        let frontmostMeeting = (frontKind == .dedicatedMeeting) || isHybridIMCallWindow
        let effectiveMicMeeting = decision.shouldPausePomodoro && (cachedAudioInUse || cachedVisibleMeetingWindow)

        return BusySignalState(
            idleSeconds: max(0, idle),
            rawAudioInputInUse: cachedAudioInUse,
            effectiveMicMeeting: effectiveMicMeeting,
            shouldReleaseCameraImmediately: decision.shouldReleaseCamera,
            isMeetingActive: decision.shouldPausePomodoro,
            micSustainedSeconds: decision.micSustainedSeconds,
            screenShareActive: cachedScreenShare,
            frontmostMeetingApp: frontmostMeeting,
            frontmostAppName: frontName,
            meetingReason: decision.meetingReason,
            audioOutputActive: cachedAudioOutputRunning,
            busyIntent: decision.intent,
            busyDecision: decision,
            postMeetingSummary: postSummary
        )
    }

    /// Lightweight CoreAudio check for any active audio output stream (zero extra permissions).
    func isAnyAudioOutputRunning() -> Bool {
        for dev in allAudioDevices() {
            if hasStreams(dev, scope: kAudioObjectPropertyScopeOutput)
                && isDeviceRunningSomewhere(dev, scope: kAudioObjectPropertyScopeOutput) {
                return true
            }
        }
        return false
    }

    /// Single-pass CGWindowList inspection (ZERO Screen Recording permission needed):
    /// 1. Detects active online screen-sharing overlays/agents at elevated window layers.
    /// 2. Detects genuinely visible on-screen standard windows of dedicated meeting clients (ignores silent background/tray-only daemons).
    private func inspectOnScreenMeetingWindows() -> (
        screenShareOverlay: Bool,
        visibleDedicatedMeetingWindow: Bool,
        visibleDedicatedMeetingAppName: String?,
        visibleDedicatedMeetingBundleId: String
    ) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (false, false, nil, "")
        }
        var shareOverlay = false
        var visibleMeetingWin = false
        var visibleMeetingApp: String?
        var visibleMeetingBundle = ""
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
                    visibleMeetingApp = ownerName
                    visibleMeetingBundle = bundleId
                }
            }

            if shareOverlay && visibleMeetingWin {
                break
            }
        }
        return (shareOverlay, visibleMeetingWin, visibleMeetingApp, visibleMeetingBundle)
    }

    private func pollAudioActivity() -> (inputRunning: Bool, outputRunning: Bool) {
        var inputRunning = false
        var outputRunning = false
        for dev in allAudioDevices() {
            if !inputRunning
                && hasStreams(dev, scope: kAudioObjectPropertyScopeInput)
                && isDeviceRunningSomewhere(dev, scope: kAudioObjectPropertyScopeInput) {
                inputRunning = true
            }
            if !outputRunning
                && hasStreams(dev, scope: kAudioObjectPropertyScopeOutput)
                && isDeviceRunningSomewhere(dev, scope: kAudioObjectPropertyScopeOutput) {
                outputRunning = true
            }
            if inputRunning && outputRunning {
                break
            }
        }
        return (inputRunning, outputRunning)
    }

    private func allAudioDevices() -> [AudioDeviceID] {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize, &devices) == noErr else {
            return []
        }
        return devices
    }

    private func hasStreams(_ dev: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func isDeviceRunningSomewhere(_ dev: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
