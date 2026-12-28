import Foundation

public enum BusyIntent: String, Codable, Equatable, Hashable, Sendable {
    case idle = "idle"
    case voiceDictation = "voice_dictation"
    case voiceMessage = "voice_message"
    case liveCallOrMeeting = "live_call_or_meeting"
}

public struct BusyIntentInput: Equatable, Sendable {
    public var rawMicActive: Bool
    public var audioOutputActive: Bool
    public var micSustainedSeconds: TimeInterval
    /// Optional explicit continuous duration where both mic and audio output are active simultaneously.
    /// When nil, falls back to `micSustainedSeconds` if both `rawMicActive` and `audioOutputActive` are true.
    public var bidirectionalAudioSeconds: TimeInterval?
    public var hasDedicatedMeetingWindow: Bool
    public var isScreenSharing: Bool
    public var frontAppName: String
    public var frontAppBundleId: String
    public var frontWindowTitle: String?
    public var isHybridIMCallWindow: Bool
    /// Optional process-level CoreAudio ownership snapshot (nil or `isAvailable == false` safely falls back).
    public var audioOwnership: AudioOwnershipSnapshot?
    /// True when an external app (other than FreeWindowNext's own posture sampler) is using a camera device.
    public var externalCameraInUse: Bool
    /// Optional user-configured extra dictation/IME whitelist entries from `AppConfig`.
    public var extraDictationWhitelist: [String]

    public init(
        rawMicActive: Bool = false,
        audioOutputActive: Bool = false,
        micSustainedSeconds: TimeInterval = 0,
        bidirectionalAudioSeconds: TimeInterval? = nil,
        hasDedicatedMeetingWindow: Bool = false,
        isScreenSharing: Bool = false,
        frontAppName: String = "Unknown",
        frontAppBundleId: String = "",
        frontWindowTitle: String? = nil,
        isHybridIMCallWindow: Bool = false,
        audioOwnership: AudioOwnershipSnapshot? = nil,
        externalCameraInUse: Bool = false,
        extraDictationWhitelist: [String] = []
    ) {
        self.rawMicActive = rawMicActive
        self.audioOutputActive = audioOutputActive
        self.micSustainedSeconds = max(0, micSustainedSeconds)
        self.bidirectionalAudioSeconds = bidirectionalAudioSeconds.map { max(0, $0) }
        self.hasDedicatedMeetingWindow = hasDedicatedMeetingWindow
        self.isScreenSharing = isScreenSharing
        self.frontAppName = frontAppName
        self.frontAppBundleId = frontAppBundleId
        self.frontWindowTitle = frontWindowTitle
        self.isHybridIMCallWindow = isHybridIMCallWindow
        self.audioOwnership = audioOwnership
        self.externalCameraInUse = externalCameraInUse
        self.extraDictationWhitelist = extraDictationWhitelist
    }
}

public struct BusyIntentDecision: Codable, Equatable, Sendable {
    public static let telemetryFeature = "busy_intent_classifier"

    public let intent: BusyIntent
    public let shouldPausePomodoro: Bool
    public let shouldHidePet: Bool
    /// Safety redline: MUST always be true whenever `rawMicActive == true` (0s camera release)
    /// or when an active call/meeting/screen-share is in progress.
    public let shouldReleaseCamera: Bool
    public let reason: String
    public let confidence: Double
    public let micSustainedSeconds: TimeInterval
    public let bidirectionalAudioSeconds: TimeInterval
    /// Sanitized comma-separated mic process identifiers (Bundle ID / executable name), "none", or "unavailable".
    public let micOwnersSummary: String
    /// Sanitized comma-separated audio output process identifiers (Bundle ID / executable name), "none", or "unavailable".
    public let audioOutOwnersSummary: String

    public init(
        intent: BusyIntent,
        shouldPausePomodoro: Bool,
        shouldHidePet: Bool,
        shouldReleaseCamera: Bool,
        reason: String,
        confidence: Double,
        micSustainedSeconds: TimeInterval = 0,
        bidirectionalAudioSeconds: TimeInterval = 0,
        micOwnersSummary: String = "unavailable",
        audioOutOwnersSummary: String = "unavailable"
    ) {
        self.intent = intent
        self.shouldPausePomodoro = shouldPausePomodoro
        self.shouldHidePet = shouldHidePet
        self.shouldReleaseCamera = shouldReleaseCamera
        self.reason = reason
        self.confidence = max(0.0, min(1.0, confidence))
        self.micSustainedSeconds = max(0, micSustainedSeconds)
        self.bidirectionalAudioSeconds = max(0, bidirectionalAudioSeconds)
        self.micOwnersSummary = micOwnersSummary
        self.audioOutOwnersSummary = audioOutOwnersSummary
    }

    public static let idle = BusyIntentDecision(
        intent: .idle,
        shouldPausePomodoro: false,
        shouldHidePet: false,
        shouldReleaseCamera: false,
        reason: "idle",
        confidence: 1.0
    )

    /// Meeting reason compatible with existing `LiveSystemSignals.meetingReason` (`nil` when not a meeting).
    public var meetingReason: String? {
        intent == .liveCallOrMeeting ? reason : nil
    }

    public func telemetryPayload(frontApp: String) -> [String: String] {
        [
            "feature": Self.telemetryFeature,
            "trigger": reason,
            "context": "\(intent.rawValue):\(PhaseStats.sanitizeAppName(frontApp))",
            "intent": intent.rawValue,
            "confidence": String(format: "%.2f", confidence),
            "should_pause": "\(shouldPausePomodoro)",
            "should_hide_pet": "\(shouldHidePet)",
            "should_release_camera": "\(shouldReleaseCamera)",
            "mic_sustained_s": "\(Int(round(micSustainedSeconds)))",
            "bidirectional_audio_s": "\(Int(round(bidirectionalAudioSeconds)))",
            "mic_owners": micOwnersSummary,
            "audio_out_owners": audioOutOwnersSummary
        ]
    }
}

/// Context-fused busy intent classifier separating AI/editor voice dictation and IM short voice messages
/// from real live calls/meetings while strictly enforcing the 0s camera hardware release redline.
public final class BusyIntentClassifier {
    public static let defaultBidirectionalThresholdSeconds: TimeInterval = 10.0
    public static let defaultUnknownAppMicThresholdSeconds: TimeInterval = 60.0
    public static let defaultVoiceMessageMaxSeconds: TimeInterval = 60.0

    public let bidirectionalThresholdSeconds: TimeInterval
    public let unknownAppMicThresholdSeconds: TimeInterval
    public let voiceMessageMaxSeconds: TimeInterval

    private var micActiveSince: TimeInterval?
    private var bidirectionalActiveSince: TimeInterval?

    public init(
        bidirectionalThresholdSeconds: TimeInterval = BusyIntentClassifier.defaultBidirectionalThresholdSeconds,
        unknownAppMicThresholdSeconds: TimeInterval = BusyIntentClassifier.defaultUnknownAppMicThresholdSeconds,
        voiceMessageMaxSeconds: TimeInterval = BusyIntentClassifier.defaultVoiceMessageMaxSeconds
    ) {
        self.bidirectionalThresholdSeconds = max(1.0, bidirectionalThresholdSeconds)
        self.unknownAppMicThresholdSeconds = max(1.0, unknownAppMicThresholdSeconds)
        self.voiceMessageMaxSeconds = max(1.0, voiceMessageMaxSeconds)
    }

    public func reset() {
        micActiveSince = nil
        bidirectionalActiveSince = nil
    }

    /// Stateful wall-clock evaluation tracking continuous mic duration and continuous bidirectional audio duration.
    public func evaluate(
        now: TimeInterval,
        rawMicActive: Bool,
        audioOutputActive: Bool,
        hasDedicatedMeetingWindow: Bool,
        isScreenSharing: Bool,
        frontAppName: String,
        frontAppBundleId: String = "",
        frontWindowTitle: String? = nil,
        isHybridIMCallWindow: Bool = false,
        audioOwnership: AudioOwnershipSnapshot? = nil,
        externalCameraInUse: Bool = false,
        extraDictationWhitelist: [String] = []
    ) -> BusyIntentDecision {
        let effectiveMicActive = rawMicActive
            || (audioOwnership?.isAvailable == true && !(audioOwnership?.inputOwners.isEmpty ?? true))
        let effectiveOutputActive = audioOutputActive
            || (audioOwnership?.isAvailable == true && !(audioOwnership?.outputOwners.isEmpty ?? true))

        let micSustained: TimeInterval
        if effectiveMicActive {
            if let start = micActiveSince, now >= start {
                micSustained = now - start
            } else {
                micActiveSince = now
                micSustained = 0
            }
        } else {
            micActiveSince = nil
            micSustained = 0
        }

        let bidirectionalSustained: TimeInterval
        if effectiveMicActive && effectiveOutputActive {
            if let start = bidirectionalActiveSince, now >= start {
                bidirectionalSustained = now - start
            } else {
                bidirectionalActiveSince = now
                bidirectionalSustained = 0
            }
        } else {
            bidirectionalActiveSince = nil
            bidirectionalSustained = 0
        }

        let input = BusyIntentInput(
            rawMicActive: effectiveMicActive,
            audioOutputActive: effectiveOutputActive,
            micSustainedSeconds: micSustained,
            bidirectionalAudioSeconds: bidirectionalSustained,
            hasDedicatedMeetingWindow: hasDedicatedMeetingWindow,
            isScreenSharing: isScreenSharing,
            frontAppName: frontAppName,
            frontAppBundleId: frontAppBundleId,
            frontWindowTitle: frontWindowTitle,
            isHybridIMCallWindow: isHybridIMCallWindow,
            audioOwnership: audioOwnership,
            externalCameraInUse: externalCameraInUse,
            extraDictationWhitelist: extraDictationWhitelist
        )
        return classify(input)
    }

    public func classify(_ input: BusyIntentInput) -> BusyIntentDecision {
        Self.classify(
            input,
            bidirectionalThresholdSeconds: bidirectionalThresholdSeconds,
            unknownAppMicThresholdSeconds: unknownAppMicThresholdSeconds,
            voiceMessageMaxSeconds: voiceMessageMaxSeconds
        )
    }

    /// Pure stateless classifier suitable for deterministic unit tests and one-shot evaluations.
    public static func classify(
        _ input: BusyIntentInput,
        bidirectionalThresholdSeconds: TimeInterval = defaultBidirectionalThresholdSeconds,
        unknownAppMicThresholdSeconds: TimeInterval = defaultUnknownAppMicThresholdSeconds,
        voiceMessageMaxSeconds: TimeInterval = defaultVoiceMessageMaxSeconds
    ) -> BusyIntentDecision {
        let ownership: AudioOwnershipSnapshot? = (input.audioOwnership?.isAvailable == true) ? input.audioOwnership : nil
        let micOwnersSummary = input.audioOwnership?.micOwnersSummary ?? "unavailable"
        let audioOutOwnersSummary = input.audioOwnership?.audioOutOwnersSummary ?? "unavailable"

        let effectiveMicActive = input.rawMicActive || !(ownership?.inputOwners.isEmpty ?? true)
        let effectiveOutputActive = input.audioOutputActive || !(ownership?.outputOwners.isEmpty ?? true)

        let micSeconds = max(0, input.micSustainedSeconds)
        let bidirectionalSeconds: TimeInterval = {
            guard effectiveMicActive && effectiveOutputActive else { return 0 }
            if let explicit = input.bidirectionalAudioSeconds {
                return max(0, explicit)
            }
            return micSeconds
        }()

        func makeDecision(
            intent: BusyIntent,
            shouldPause: Bool,
            shouldHidePet: Bool,
            shouldReleaseCamera: Bool,
            reason: String,
            confidence: Double,
            micS: TimeInterval = micSeconds,
            bidiS: TimeInterval = bidirectionalSeconds
        ) -> BusyIntentDecision {
            BusyIntentDecision(
                intent: intent,
                shouldPausePomodoro: shouldPause,
                shouldHidePet: shouldHidePet,
                shouldReleaseCamera: shouldReleaseCamera,
                reason: reason,
                confidence: confidence,
                micSustainedSeconds: micS,
                bidirectionalAudioSeconds: bidiS,
                micOwnersSummary: micOwnersSummary,
                audioOutOwnersSummary: audioOutOwnersSummary
            )
        }

        let frontKind = MeetingSignalMatcher.classifyFrontmostApp(
            bundleId: input.frontAppBundleId,
            appName: input.frontAppName
        )
        let isFrontDedicatedMeeting = (frontKind == .dedicatedMeeting)
        let isIM = isIMApp(bundleId: input.frontAppBundleId, appName: input.frontAppName)
        let hasIMCallTitle = isIM && MeetingSignalMatcher.isHybridMeetingWindowTitle(input.frontWindowTitle)
        let isIMCall = input.isHybridIMCallWindow || hasIMCallTitle

        // Partition process-level audio owners when CoreAudio process inspection is available
        var dictationInputOwners: [AudioProcessOwner] = []
        var dedicatedMeetingInputOwners: [AudioProcessOwner] = []
        var imInputOwners: [AudioProcessOwner] = []
        var otherInputOwners: [AudioProcessOwner] = []
        var meetingOutputOwners: [AudioProcessOwner] = []

        if let ownership {
            for owner in ownership.inputOwners {
                let category = AudioOwnerClassifier.classify(
                    owner,
                    frontAppBundleId: input.frontAppBundleId,
                    frontWindowTitle: input.frontWindowTitle,
                    extraDictationWhitelist: input.extraDictationWhitelist
                )
                switch category {
                case .dictationOrIME:
                    dictationInputOwners.append(owner)
                case .meetingOrCall:
                    if AudioOwnerClassifier.isVoiceMessageCapableIM(owner) {
                        imInputOwners.append(owner)
                    } else {
                        dedicatedMeetingInputOwners.append(owner)
                    }
                case .other:
                    otherInputOwners.append(owner)
                }
            }
            for owner in ownership.outputOwners {
                let category = AudioOwnerClassifier.classify(
                    owner,
                    frontAppBundleId: input.frontAppBundleId,
                    frontWindowTitle: input.frontWindowTitle,
                    extraDictationWhitelist: input.extraDictationWhitelist
                )
                if category == .meetingOrCall {
                    meetingOutputOwners.append(owner)
                }
            }
        }

        let isFrontBrowserOnMeetingTab = isBrowserOnMeetingTab(
            bundleId: input.frontAppBundleId,
            appName: input.frontAppName,
            windowTitle: input.frontWindowTitle
        )
        let cameraOccupiedByMeeting = input.externalCameraInUse && (
            input.hasDedicatedMeetingWindow
            || isFrontDedicatedMeeting
            || isIMCall
            || isIM
            || isFrontBrowserOnMeetingTab
            || !dedicatedMeetingInputOwners.isEmpty
            || !imInputOwners.isEmpty
            || !meetingOutputOwners.isEmpty
        )

        // 1. Immediate hard meeting signals (0s trigger)
        if input.isScreenSharing
            || input.hasDedicatedMeetingWindow
            || isFrontDedicatedMeeting
            || isIMCall
            || cameraOccupiedByMeeting {
            var reasons: [String] = []
            if cameraOccupiedByMeeting {
                reasons.append("camera_meeting_active")
            }
            if effectiveMicActive && input.hasDedicatedMeetingWindow {
                reasons.append("mic_with_meeting_window")
            } else if input.hasDedicatedMeetingWindow {
                reasons.append("dedicated_meeting_window")
            }
            if input.isScreenSharing {
                reasons.append("screen_share")
            }
            if isFrontDedicatedMeeting && !input.hasDedicatedMeetingWindow {
                reasons.append("frontmost_meeting_app")
            }
            if isIMCall {
                reasons.append("hybrid_im_call_window")
            }
            let confidence: Double = (input.isScreenSharing || input.hasDedicatedMeetingWindow || isFrontDedicatedMeeting || cameraOccupiedByMeeting) ? 0.98 : 0.95
            return makeDecision(
                intent: .liveCallOrMeeting,
                shouldPause: true,
                shouldHidePet: true,
                shouldReleaseCamera: true,
                reason: reasons.isEmpty ? "live_meeting" : reasons.joined(separator: "+"),
                confidence: confidence
            )
        }

        // 2. No mic & no hard meeting signal -> idle (playback-only music/video never triggers meeting)
        guard effectiveMicActive else {
            return makeDecision(
                intent: .idle,
                shouldPause: false,
                shouldHidePet: false,
                shouldReleaseCamera: input.externalCameraInUse,
                reason: "idle",
                confidence: 1.0,
                micS: 0,
                bidiS: 0
            )
        }

        // From here on, effectiveMicActive == true -> SAFETY REDLINE: shouldReleaseCamera MUST ALWAYS be true!

        // 3. Process-level CoreAudio ownership classification (highest precision when available)
        if let ownership, !ownership.inputOwners.isEmpty {
            // 3a. Mixed or pure dedicated meeting/call process holding mic -> meeting ALWAYS wins immediately
            if !dedicatedMeetingInputOwners.isEmpty {
                let hasBidirectional = dedicatedMeetingInputOwners.contains {
                    AudioOwnerClassifier.hasMatchingOutputOwner($0, in: ownership.outputOwners)
                }
                return makeDecision(
                    intent: .liveCallOrMeeting,
                    shouldPause: true,
                    shouldHidePet: true,
                    shouldReleaseCamera: true,
                    reason: hasBidirectional ? "meeting_process_bidirectional" : "meeting_process_mic",
                    confidence: 0.96
                )
            }

            // 3b. IM process (WeCom / WeChat / Feishu / etc.) holding mic:
            //     distinguish short voice message vs live bidirectional voice call (also wins over IME in mixed scenarios)
            if !imInputOwners.isEmpty {
                let hasBidirectionalIMCall = imInputOwners.contains {
                    AudioOwnerClassifier.hasMatchingOutputOwner($0, in: ownership.outputOwners)
                }
                if hasBidirectionalIMCall {
                    return makeDecision(
                        intent: .liveCallOrMeeting,
                        shouldPause: true,
                        shouldHidePet: true,
                        shouldReleaseCamera: true,
                        reason: "im_bidirectional_audio_call",
                        confidence: 0.94
                    )
                }
                if micSeconds < voiceMessageMaxSeconds {
                    return makeDecision(
                        intent: .voiceMessage,
                        shouldPause: false,
                        shouldHidePet: false,
                        shouldReleaseCamera: true,
                        reason: "voice_message_im_short",
                        confidence: 0.90
                    )
                }
                return makeDecision(
                    intent: .liveCallOrMeeting,
                    shouldPause: true,
                    shouldHidePet: true,
                    shouldReleaseCamera: true,
                    reason: "mic_sustained_im_long",
                    confidence: 0.82
                )
            }

            // 3c. ALL active mic owners belong to `.dictationOrIME` -> unconditional allow regardless of duration (60s/180s/600s+)
            if !dictationInputOwners.isEmpty && otherInputOwners.isEmpty {
                return makeDecision(
                    intent: .voiceDictation,
                    shouldPause: false,
                    shouldHidePet: false,
                    shouldReleaseCamera: true,
                    reason: "voice_dictation_ime",
                    confidence: 0.97
                )
            }

            // 3d. `.other` process(es) holding mic: require same-app-family bidirectional audio when outputOwners is populated
            let otherHasMatchingOutput = otherInputOwners.contains {
                AudioOwnerClassifier.hasMatchingOutputOwner($0, in: ownership.outputOwners)
            }
            let canTrustBidirectional = otherHasMatchingOutput || (ownership.outputOwners.isEmpty && effectiveOutputActive)
            if canTrustBidirectional && bidirectionalSeconds >= bidirectionalThresholdSeconds {
                return makeDecision(
                    intent: .liveCallOrMeeting,
                    shouldPause: true,
                    shouldHidePet: true,
                    shouldReleaseCamera: true,
                    reason: "bidirectional_audio_sustained",
                    confidence: 0.90
                )
            }

            return classifyFrontmostFallback(
                input: input,
                isIM: isIM,
                audioOutputActiveForPrompt: canTrustBidirectional && effectiveOutputActive,
                micSeconds: micSeconds,
                bidirectionalSeconds: bidirectionalSeconds,
                unknownAppMicThresholdSeconds: unknownAppMicThresholdSeconds,
                voiceMessageMaxSeconds: voiceMessageMaxSeconds,
                micOwnersSummary: micOwnersSummary,
                audioOutOwnersSummary: audioOutOwnersSummary
            )
        }

        // 4. Fallback when CoreAudio process ownership is unavailable (or inputOwners empty)
        // 4a. Global bidirectional audio sustained >= threshold (mic + audio output simultaneously -> live web/app call)
        if effectiveOutputActive && bidirectionalSeconds >= bidirectionalThresholdSeconds {
            return makeDecision(
                intent: .liveCallOrMeeting,
                shouldPause: true,
                shouldHidePet: true,
                shouldReleaseCamera: true,
                reason: "bidirectional_audio_sustained",
                confidence: 0.88
            )
        }

        return classifyFrontmostFallback(
            input: input,
            isIM: isIM,
            audioOutputActiveForPrompt: effectiveOutputActive,
            micSeconds: micSeconds,
            bidirectionalSeconds: bidirectionalSeconds,
            unknownAppMicThresholdSeconds: unknownAppMicThresholdSeconds,
            voiceMessageMaxSeconds: voiceMessageMaxSeconds,
            micOwnersSummary: micOwnersSummary,
            audioOutOwnersSummary: audioOutOwnersSummary
        )
    }

    private static func classifyFrontmostFallback(
        input: BusyIntentInput,
        isIM: Bool,
        audioOutputActiveForPrompt: Bool,
        micSeconds: TimeInterval,
        bidirectionalSeconds: TimeInterval,
        unknownAppMicThresholdSeconds: TimeInterval,
        voiceMessageMaxSeconds: TimeInterval,
        micOwnersSummary: String,
        audioOutOwnersSummary: String
    ) -> BusyIntentDecision {
        // Known AI / Editor / Writing / Input app without meeting window, screen share, or sustained bidirectional output
        if isKnownDictationApp(
            bundleId: input.frontAppBundleId,
            appName: input.frontAppName,
            windowTitle: input.frontWindowTitle
        ) {
            let reason = audioOutputActiveForPrompt ? "voice_dictation_pending_bidirectional" : "voice_dictation_ai_or_editor"
            let confidence = audioOutputActiveForPrompt ? 0.70 : 0.92
            return BusyIntentDecision(
                intent: .voiceDictation,
                shouldPausePomodoro: false,
                shouldHidePet: false,
                shouldReleaseCamera: true,
                reason: reason,
                confidence: confidence,
                micSustainedSeconds: micSeconds,
                bidirectionalAudioSeconds: bidirectionalSeconds,
                micOwnersSummary: micOwnersSummary,
                audioOutOwnersSummary: audioOutOwnersSummary
            )
        }

        // Known IM app (WeChat / WeCom / Feishu / Slack / DingTalk / Teams) non-call window
        if isIM {
            if micSeconds < voiceMessageMaxSeconds {
                return BusyIntentDecision(
                    intent: .voiceMessage,
                    shouldPausePomodoro: false,
                    shouldHidePet: false,
                    shouldReleaseCamera: true,
                    reason: "voice_message_im_short",
                    confidence: 0.88,
                    micSustainedSeconds: micSeconds,
                    bidirectionalAudioSeconds: bidirectionalSeconds,
                    micOwnersSummary: micOwnersSummary,
                    audioOutOwnersSummary: audioOutOwnersSummary
                )
            }
            return BusyIntentDecision(
                intent: .liveCallOrMeeting,
                shouldPausePomodoro: true,
                shouldHidePet: true,
                shouldReleaseCamera: true,
                reason: "mic_sustained_im_long",
                confidence: 0.80,
                micSustainedSeconds: micSeconds,
                bidirectionalAudioSeconds: bidirectionalSeconds,
                micOwnersSummary: micOwnersSummary,
                audioOutOwnersSummary: audioOutOwnersSummary
            )
        }

        // Unknown / other app: sustained mic >= 60s -> live call/meeting; short mic -> transient voice dictation
        if micSeconds >= unknownAppMicThresholdSeconds {
            return BusyIntentDecision(
                intent: .liveCallOrMeeting,
                shouldPausePomodoro: true,
                shouldHidePet: true,
                shouldReleaseCamera: true,
                reason: "mic_sustained_unknown_app",
                confidence: 0.78,
                micSustainedSeconds: micSeconds,
                bidirectionalAudioSeconds: bidirectionalSeconds,
                micOwnersSummary: micOwnersSummary,
                audioOutOwnersSummary: audioOutOwnersSummary
            )
        }

        return BusyIntentDecision(
            intent: .voiceDictation,
            shouldPausePomodoro: false,
            shouldHidePet: false,
            shouldReleaseCamera: true,
            reason: "short_voice_input",
            confidence: 0.65,
            micSustainedSeconds: micSeconds,
            bidirectionalAudioSeconds: bidirectionalSeconds,
            micOwnersSummary: micOwnersSummary,
            audioOutOwnersSummary: audioOutOwnersSummary
        )
    }

    private static func isBrowserOnMeetingTab(bundleId: String, appName: String, windowTitle: String?) -> Bool {
        let b = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let n = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isBrowser = (!b.isEmpty && browserBundleKeywords.contains(where: { b.contains($0) }))
            || (!n.isEmpty && browserNameKeywords.contains(where: { n == $0 || n.contains($0) }))
        guard isBrowser,
              let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !title.isEmpty else {
            return false
        }
        return MeetingSignalMatcher.isHybridMeetingWindowTitle(title)
            || title.contains("google meet")
            || title.contains("zoom")
            || title.contains("tencent meeting")
            || title.contains("腾讯会议")
    }

    // MARK: - App & Title Classification Helpers

    private static let dictationBundleKeywords = [
        "com.openai.chat",
        "com.anthropic.claudefordesktop",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.vscode",
        "com.vscodium",
        "com.apple.dt.xcode",
        "com.apple.notes",
        "com.apple.textedit",
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp",
        "com.mitchellh.ghostty",
        "abnerworks.typora",
        "md.obsidian",
        "notion.id",
        "com.raycast.macos",
        "com.runningwithcrayons.alfred",
        "dev.zed.zed",
        "com.exafunction.windsurf",
        "com.sublimetext",
        "com.jetbrains.",
        "com.bytedance.doubao",
        "com.tencent.yuanbao",
        "com.electron.wispr",
        "com.superduper.superwhisper",
        "com.goodsnooze.macwhisper"
    ]

    private static let dictationNameKeywords = [
        "chatgpt",
        "cursor",
        "grok",
        "claude",
        "vs code",
        "vscode",
        "visual studio code",
        "typora",
        "notes",
        "备忘录",
        "obsidian",
        "notion",
        "xcode",
        "windsurf",
        "zed",
        "trae",
        "codex",
        "perplexity",
        "poe",
        "copilot",
        "doubao",
        "豆包",
        "yuanbao",
        "元宝",
        "kimi",
        "deepseek",
        "cherry studio",
        "terminal",
        "终端",
        "iterm",
        "warp",
        "ghostty",
        "raycast",
        "alfred",
        "textedit",
        "文本编辑",
        "pages",
        "sublime text",
        "intellij",
        "pycharm",
        "webstorm",
        "goland",
        "wispr",
        "superwhisper",
        "macwhisper",
        "typeless",
        "voice memos",
        "语音备忘录"
    ]

    private static let browserBundleKeywords = [
        "com.google.chrome",
        "com.apple.safari",
        "company.thebrowser.browser", // Arc
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.browser",
        "com.operasoftware.opera"
    ]

    private static let browserNameKeywords = [
        "google chrome",
        "chrome",
        "safari",
        "arc",
        "microsoft edge",
        "edge",
        "firefox",
        "brave"
    ]

    private static let browserDictationTitleKeywords = [
        "chatgpt",
        "claude",
        "grok",
        "gemini",
        "perplexity",
        "deepseek",
        "kimi",
        "豆包",
        "元宝",
        "notion",
        "google docs",
        "飞书文档",
        "腾讯文档"
    ]

    private static let extraIMBundleKeywords = [
        "com.tencent.xinwechat",
        "com.tencent.qq",
        "ru.keepcoder.telegram",
        "net.whatsapp.whatsapp",
        "com.hnc.discord"
    ]

    private static let extraIMNameKeywords = [
        "微信",
        "wechat",
        "qq",
        "telegram",
        "whatsapp",
        "discord"
    ]

    public static func isKnownDictationApp(bundleId: String, appName: String, windowTitle: String? = nil) -> Bool {
        let b = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let n = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !b.isEmpty && dictationBundleKeywords.contains(where: { b.contains($0) }) {
            return true
        }
        if !n.isEmpty && dictationNameKeywords.contains(where: { n.contains($0) }) {
            return true
        }

        // Browser tabs explicitly focused on known AI chat / doc editors (and not a meeting tab)
        let isBrowser = (!b.isEmpty && browserBundleKeywords.contains(where: { b.contains($0) }))
            || (!n.isEmpty && browserNameKeywords.contains(where: { n == $0 || n.contains($0) }))
        if isBrowser, let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !title.isEmpty {
            let isMeetingTab = MeetingSignalMatcher.isHybridMeetingWindowTitle(title)
                || title.contains("google meet")
                || title.contains("zoom")
                || title.contains("tencent meeting")
                || title.contains("腾讯会议")
            if !isMeetingTab && browserDictationTitleKeywords.contains(where: { title.contains($0) }) {
                return true
            }
        }
        return false
    }

    public static func isIMApp(bundleId: String, appName: String) -> Bool {
        if MeetingSignalMatcher.classifyFrontmostApp(bundleId: bundleId, appName: appName) == .hybridIM {
            return true
        }
        let b = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let n = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !b.isEmpty && extraIMBundleKeywords.contains(where: { b.contains($0) }) {
            return true
        }
        if !n.isEmpty && extraIMNameKeywords.contains(where: { n == $0 || n.contains($0) }) {
            return true
        }
        return false
    }

    /// Sanitizes window title for post-meeting archive summary (redacts secrets/emails/URLs and truncates).
    public static func sanitizeWindowTitleSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let redacted = trimmed
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9_\-\.]+"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
            .replacingOccurrences(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, with: "[EMAIL]", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !redacted.isEmpty else { return nil }
        return String(redacted.prefix(48))
    }
}

// MARK: - Post-Meeting Lightweight Auto-Archiver

public struct PostMeetingSummary: Codable, Equatable, Sendable {
    public static let telemetryFeature = "post_meeting_capture"

    public let id: String
    public let startedAt: TimeInterval
    public let endedAt: TimeInterval
    public let durationSeconds: Int
    public let durationMinutes: Int
    public let meetingApp: String
    public let windowTitleSummary: String?
    public let triggerReason: String
    public let autoArchived: Bool
    public let suggestedLogEntry: String
    public let toastMessage: String
    public let telemetryFeature: String

    public init(
        id: String = UUID().uuidString,
        startedAt: TimeInterval,
        endedAt: TimeInterval,
        durationSeconds: Int,
        meetingApp: String,
        windowTitleSummary: String?,
        triggerReason: String,
        autoArchived: Bool = true
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        let clampedSeconds = max(0, durationSeconds)
        self.durationSeconds = clampedSeconds
        let mins = max(1, Int(round(Double(clampedSeconds) / 60.0)))
        self.durationMinutes = mins
        let safeApp = PhaseStats.sanitizeAppName(meetingApp)
        self.meetingApp = safeApp
        let safeTitle = BusyIntentClassifier.sanitizeWindowTitleSummary(windowTitleSummary)
        self.windowTitleSummary = safeTitle
        self.triggerReason = triggerReason
        self.autoArchived = autoArchived
        self.telemetryFeature = Self.telemetryFeature

        if let safeTitle {
            self.suggestedLogEntry = "会议归档：\(safeApp)（\(mins) 分钟）· \(safeTitle)"
            self.toastMessage = "刚结束 \(mins) 分钟会议（\(safeApp) · \(safeTitle)），已自动归档"
        } else {
            self.suggestedLogEntry = "会议归档：\(safeApp)（\(mins) 分钟）"
            self.toastMessage = "刚结束 \(mins) 分钟会议（\(safeApp)），已自动归档"
        }
    }

    public func archiveLogPayload() -> [String: String] {
        var payload: [String: String] = [
            "feature": Self.telemetryFeature,
            "meeting_id": id,
            "meeting_app": meetingApp,
            "duration_s": "\(durationSeconds)",
            "duration_min": "\(durationMinutes)",
            "trigger": triggerReason,
            "auto_archived": "\(autoArchived)",
            "summary": suggestedLogEntry
        ]
        if let title = windowTitleSummary {
            payload["window_title_summary"] = title
        }
        return payload
    }

    public func telemetryExposedPayload() -> [String: String] {
        [
            "feature": Self.telemetryFeature,
            "trigger": triggerReason,
            "context": "\(meetingApp):\(durationMinutes)m",
            "duration_s": "\(durationSeconds)",
            "auto_archived": "\(autoArchived)"
        ]
    }

    /// Writes the zero-input auto-archived meeting record and standard `feature_exposed` telemetry to JSONL.
    public func recordToLogger(_ logger: EventLogger, taskTag: String, now: Date = Date()) {
        logger.log(
            event: "post_meeting_capture",
            taskTag: taskTag,
            payload: archiveLogPayload(),
            now: now
        )
        logger.log(
            event: "feature_exposed",
            taskTag: taskTag,
            payload: telemetryExposedPayload(),
            now: now
        )
    }
}

/// Tracks active `.liveCallOrMeeting` sessions and automatically emits a zero-input `PostMeetingSummary`
/// when a real meeting lasting >= `minimumDurationSeconds` (default 180s / 3 min) finishes.
public final class PostMeetingTracker {
    public static let defaultMinimumDurationSeconds: TimeInterval = 180.0

    public let minimumDurationSeconds: TimeInterval
    public private(set) var lastCompletedSummary: PostMeetingSummary?

    private struct ActiveSession {
        var startedAt: TimeInterval
        var lastSeenAt: TimeInterval
        var meetingApp: String
        var meetingAppPriority: Int
        var windowTitleSummary: String?
        var triggerReason: String
    }

    private var activeSession: ActiveSession?

    public init(minimumDurationSeconds: TimeInterval = PostMeetingTracker.defaultMinimumDurationSeconds) {
        self.minimumDurationSeconds = max(1.0, minimumDurationSeconds)
    }

    public var isTrackingMeeting: Bool {
        activeSession != nil
    }

    public func currentMeetingElapsedSeconds(at now: TimeInterval) -> TimeInterval {
        guard let session = activeSession, now >= session.startedAt else { return 0 }
        return now - session.startedAt
    }

    public func reset() {
        activeSession = nil
    }

    /// Updates meeting session tracking from the latest `BusyIntentDecision`.
    /// Returns a `PostMeetingSummary` on the tick a >= 3 min meeting completes (nil otherwise).
    @discardableResult
    public func update(
        now: TimeInterval,
        decision: BusyIntentDecision,
        meetingApp: String,
        meetingAppBundleId: String = "",
        windowTitle: String? = nil,
        logger: EventLogger? = nil,
        taskTag: String = "常规专注"
    ) -> PostMeetingSummary? {
        if decision.intent == .liveCallOrMeeting {
            let safeApp = PhaseStats.sanitizeAppName(meetingApp)
            let priority = Self.appPriority(bundleId: meetingAppBundleId, appName: safeApp)
            let sanitizedTitle = BusyIntentClassifier.sanitizeWindowTitleSummary(windowTitle)

            if var session = activeSession {
                session.lastSeenAt = max(session.lastSeenAt, now)
                if priority > session.meetingAppPriority || (priority == session.meetingAppPriority && session.meetingApp == "UnknownApp") {
                    session.meetingApp = safeApp
                    session.meetingAppPriority = priority
                }
                if let sanitizedTitle, (session.windowTitleSummary == nil || priority >= session.meetingAppPriority) {
                    session.windowTitleSummary = sanitizedTitle
                }
                activeSession = session
            } else {
                activeSession = ActiveSession(
                    startedAt: now,
                    lastSeenAt: now,
                    meetingApp: safeApp,
                    meetingAppPriority: priority,
                    windowTitleSummary: sanitizedTitle,
                    triggerReason: decision.reason
                )
            }
            return nil
        }

        guard let finished = activeSession else {
            return nil
        }
        activeSession = nil

        let duration = max(0, now - finished.startedAt)
        guard duration >= minimumDurationSeconds else {
            return nil
        }

        let summary = PostMeetingSummary(
            startedAt: finished.startedAt,
            endedAt: now,
            durationSeconds: Int(round(duration)),
            meetingApp: finished.meetingApp,
            windowTitleSummary: finished.windowTitleSummary,
            triggerReason: finished.triggerReason,
            autoArchived: true
        )
        lastCompletedSummary = summary
        if let logger {
            summary.recordToLogger(logger, taskTag: taskTag, now: Date(timeIntervalSince1970: now))
        }
        return summary
    }

    private static func appPriority(bundleId: String, appName: String) -> Int {
        if MeetingSignalMatcher.classifyFrontmostApp(bundleId: bundleId, appName: appName) == .dedicatedMeeting {
            return 3
        }
        if BusyIntentClassifier.isIMApp(bundleId: bundleId, appName: appName) {
            return 2
        }
        return appName == "Unknown" || appName == "UnknownApp" ? 0 : 1
    }
}
