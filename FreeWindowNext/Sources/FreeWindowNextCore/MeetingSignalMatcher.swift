import Foundation

public enum FrontmostAppMeetingKind: Equatable {
    case dedicatedMeeting
    case hybridIM
    case other
}

/// Pure, testable classifier distinguishing dedicated meeting apps from hybrid IM+meeting apps
/// so ordinary IM chatting (WeCom/Feishu/Slack/DingTalk/Teams) never falsely pauses pomodoro or flickers PetHUD.
public enum MeetingSignalMatcher {
    private static let dedicatedBundleKeywords = [
        "com.tencent.meeting",
        "com.tencent.wemeet",
        "com.tencent.voov",
        "com.tencent.wwmapp",
        "us.zoom.",
        "com.cisco.webex",
        "com.apple.facetime",
        "com.google.meet"
    ]

    private static let dedicatedNameKeywords = [
        "tencentmeeting",
        "腾讯会议",
        "wemeet",
        "voov",
        "企业微信·会议",
        "wwmapp",
        "zoom.us",
        "zoom workplace",
        "webex",
        "facetime"
    ]

    private static let hybridIMBundleKeywords = [
        "com.tencent.weworkmac",
        "com.electron.lark",
        "com.bytedance.feishu",
        "com.alibaba.dingtalkmac",
        "com.tinyspeck.slackmacgap",
        "com.microsoft.teams"
    ]

    private static let hybridIMNameKeywords = [
        "企业微信",
        "wecom",
        "wework",
        "飞书",
        "feishu",
        "lark",
        "钉钉",
        "dingtalk",
        "slack",
        "microsoft teams",
        "teams"
    ]

    private static let meetingTitleKeywords = [
        "会议",
        "语音通话",
        "视频通话",
        "通话",
        "屏幕共享",
        "正在共享",
        "meeting",
        "call",
        "huddle",
        "screen share",
        "sharing screen"
    ]

    public static func classifyFrontmostApp(bundleId: String, appName: String) -> FrontmostAppMeetingKind {
        let b = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let n = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if dedicatedBundleKeywords.contains(where: { b.contains($0) })
            || dedicatedNameKeywords.contains(where: { n.contains($0) })
            || n == "zoom" {
            return .dedicatedMeeting
        }

        if hybridIMBundleKeywords.contains(where: { b.contains($0) })
            || hybridIMNameKeywords.contains(where: { n.contains($0) }) {
            return .hybridIM
        }

        return .other
    }

    /// Returns true only when a hybrid IM app's focused window title explicitly indicates an active call/meeting/screen share.
    /// Safely returns false for nil/empty titles (e.g. when AX permission is absent or on standard chat windows).
    public static func isHybridMeetingWindowTitle(_ title: String?) -> Bool {
        guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        return meetingTitleKeywords.contains(where: { lower.contains($0) })
    }

    /// End-to-end decision for frontmost app meeting detection (never logs or exposes window title).
    public static func isFrontmostMeeting(bundleId: String, appName: String, focusedWindowTitle: String?) -> (active: Bool, reason: String?) {
        switch classifyFrontmostApp(bundleId: bundleId, appName: appName) {
        case .dedicatedMeeting:
            return (true, "frontmost_meeting_app")
        case .hybridIM:
            if isHybridMeetingWindowTitle(focusedWindowTitle) {
                return (true, "frontmost_im_meeting_window")
            }
            return (false, nil)
        case .other:
            return (false, nil)
        }
    }
}

public struct MeetingSignalDecision: Equatable {
    /// Immediate hardware-release signal for CameraPostureService (<= 1s redline, never debounced).
    public let shouldReleaseCameraImmediately: Bool
    /// Debounced meeting-state signal for Pomodoro paused_meeting & hiding PetHUD.
    public let isMeetingActive: Bool
    /// True when microphone usage qualifies as an active meeting (visible meeting window or sustained >= threshold).
    public let effectiveMicMeeting: Bool
    /// Continuous microphone usage duration in seconds (0 when mic is inactive).
    public let micSustainedSeconds: TimeInterval
    /// Structured reason string for JSONL telemetry.
    public let reason: String?
}

/// Pure, testable debouncer that separates immediate camera hardware release from sustained-mic meeting detection
/// so brief voice-input dictation (< 60s with no meeting window) never hides PetHUD or pauses focus.
public final class MeetingSignalDebouncer {
    public let micSustainedThreshold: TimeInterval
    private var micActiveSince: TimeInterval?

    public init(micSustainedThreshold: TimeInterval = 60.0) {
        self.micSustainedThreshold = micSustainedThreshold
    }

    public func reset() {
        micActiveSince = nil
    }

    public func evaluate(
        now: TimeInterval,
        rawMicActive: Bool,
        hasVisibleDedicatedMeetingWindow: Bool,
        screenShareActive: Bool,
        frontmostMeetingActive: Bool,
        frontmostMeetingReason: String? = nil
    ) -> MeetingSignalDecision {
        let sustained: TimeInterval
        if rawMicActive {
            if let start = micActiveSince, now >= start {
                sustained = now - start
            } else {
                micActiveSince = now
                sustained = 0
            }
        } else {
            micActiveSince = nil
            sustained = 0
        }

        let effectiveMicMeeting: Bool
        let micReason: String?
        if rawMicActive {
            if hasVisibleDedicatedMeetingWindow {
                effectiveMicMeeting = true
                micReason = "mic_with_meeting_window"
            } else if sustained >= micSustainedThreshold {
                effectiveMicMeeting = true
                micReason = "mic_sustained"
            } else {
                effectiveMicMeeting = false
                micReason = nil
            }
        } else {
            effectiveMicMeeting = false
            micReason = nil
        }

        let isMeetingActive = effectiveMicMeeting || screenShareActive || frontmostMeetingActive
        let releaseCamera = rawMicActive || isMeetingActive

        var reasons: [String] = []
        if let mr = micReason { reasons.append(mr) }
        if screenShareActive { reasons.append("screen_share") }
        if frontmostMeetingActive { reasons.append(frontmostMeetingReason ?? "frontmost_meeting_app") }

        return MeetingSignalDecision(
            shouldReleaseCameraImmediately: releaseCamera,
            isMeetingActive: isMeetingActive,
            effectiveMicMeeting: effectiveMicMeeting,
            micSustainedSeconds: sustained,
            reason: reasons.isEmpty ? nil : reasons.joined(separator: "+")
        )
    }
}
