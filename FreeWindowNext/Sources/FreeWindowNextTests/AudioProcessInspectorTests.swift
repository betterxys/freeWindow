import Foundation
import FreeWindowNextCore

private final class MockAudioProcessInspector: AudioProcessInspecting {
    var nextSnapshot: AudioOwnershipSnapshot
    init(_ snapshot: AudioOwnershipSnapshot) {
        self.nextSnapshot = snapshot
    }
    func snapshot() -> AudioOwnershipSnapshot {
        nextSnapshot
    }
}

func runAudioProcessInspectorTests() {
    print("--- AudioProcessInspector & Process-Level Meeting Detection Tests ---")

    // 1. AudioOwnerClassifier: built-in `.dictationOrIME`, `.meetingOrCall`, `.other`, and custom whitelist
    let wetype = AudioProcessOwner(
        pid: 20784,
        bundleID: "com.tencent.inputmethod.wetype",
        executableName: "WeType",
        localizedName: "微信输入法",
        isRunningInput: true,
        isRunningOutput: false
    )
    let corespeech = AudioProcessOwner(
        pid: 959,
        bundleID: "com.apple.CoreSpeech",
        executableName: "corespeechd",
        localizedName: "",
        isRunningInput: true,
        isRunningOutput: false
    )
    let appleIME = AudioProcessOwner(
        pid: 1200,
        bundleID: "com.apple.inputmethod.SCIM",
        executableName: "SCIM",
        localizedName: "简体中文",
        isRunningInput: true,
        isRunningOutput: false
    )
    let dictationIM = AudioProcessOwner(
        pid: 1201,
        bundleID: "com.apple.inputmethod.DictationIM",
        executableName: "DictationIM",
        localizedName: "",
        isRunningInput: true,
        isRunningOutput: false
    )
    let typeless = AudioProcessOwner(
        pid: 3100,
        bundleID: "now.typeless.desktop",
        executableName: "Typeless",
        localizedName: "Typeless",
        isRunningInput: true,
        isRunningOutput: false
    )
    let wispr = AudioProcessOwner(
        pid: 3101,
        bundleID: "com.electron.wispr",
        executableName: "Wispr Flow",
        localizedName: "Wispr Flow",
        isRunningInput: true,
        isRunningOutput: false
    )
    let superwhisper = AudioProcessOwner(
        pid: 3102,
        bundleID: "com.superduper.superwhisper",
        executableName: "superwhisper",
        localizedName: "Superwhisper",
        isRunningInput: true,
        isRunningOutput: false
    )
    let voiceInk = AudioProcessOwner(
        pid: 3103,
        bundleID: "com.prakashjoshipax.voiceink",
        executableName: "VoiceInk",
        localizedName: "VoiceInk",
        isRunningInput: true,
        isRunningOutput: false
    )
    let sogou = AudioProcessOwner(
        pid: 3104,
        bundleID: "com.sogou.inputmethod.sogou",
        executableName: "SogouInput",
        localizedName: "搜狗输入法",
        isRunningInput: true,
        isRunningOutput: false
    )
    let doubao = AudioProcessOwner(
        pid: 3105,
        bundleID: "com.bytedance.doubao",
        executableName: "Doubao",
        localizedName: "豆包",
        isRunningInput: true,
        isRunningOutput: false
    )

    let dictationOwners = [wetype, corespeech, appleIME, dictationIM, typeless, wispr, superwhisper, voiceInk, sogou, doubao]
    check("AudioOwnerClassifier classifies WeType/CoreSpeech/AppleIME/Typeless/Wispr/Superwhisper/VoiceInk/Sogou/Doubao as .dictationOrIME",
          dictationOwners.allSatisfy {
              AudioOwnerClassifier.classify($0) == .dictationOrIME
              && !AudioOwnerClassifier.isVoiceMessageCapableIM($0)
          })

    let tencentMeeting = AudioProcessOwner(
        pid: 4001,
        bundleID: "com.tencent.meeting",
        executableName: "TencentMeeting",
        localizedName: "腾讯会议",
        isRunningInput: true,
        isRunningOutput: false
    )
    let wecomMeeting = AudioProcessOwner(
        pid: 37626,
        bundleID: "com.tencent.wwmapp",
        executableName: "wwmapp",
        localizedName: "企业微信·会议",
        isRunningInput: true,
        isRunningOutput: true
    )
    let zoomBidi = AudioProcessOwner(
        pid: 4002,
        bundleID: "us.zoom.xos",
        executableName: "zoom.us",
        localizedName: "zoom.us",
        isRunningInput: true,
        isRunningOutput: true
    )
    let teams = AudioProcessOwner(
        pid: 4003,
        bundleID: "com.microsoft.teams2",
        executableName: "MSTeams",
        localizedName: "Microsoft Teams",
        isRunningInput: true,
        isRunningOutput: true
    )
    let avconf = AudioProcessOwner(
        pid: 858,
        bundleID: "com.apple.avconferenced",
        executableName: "avconferenced",
        localizedName: "",
        isRunningInput: true,
        isRunningOutput: true
    )
    let wecomIM = AudioProcessOwner(
        pid: 706,
        bundleID: "com.tencent.WeWorkMac",
        executableName: "企业微信",
        localizedName: "企业微信",
        isRunningInput: true,
        isRunningOutput: false
    )
    let wecomIMBidi = AudioProcessOwner(
        pid: 706,
        bundleID: "com.tencent.WeWorkMac",
        executableName: "企业微信",
        localizedName: "企业微信",
        isRunningInput: true,
        isRunningOutput: true
    )
    let wechatIM = AudioProcessOwner(
        pid: 710,
        bundleID: "com.tencent.xinWeChat",
        executableName: "WeChat",
        localizedName: "WeChat",
        isRunningInput: true,
        isRunningOutput: false
    )
    let spotify = AudioProcessOwner(
        pid: 5001,
        bundleID: "com.spotify.client",
        executableName: "Spotify",
        localizedName: "Spotify",
        isRunningInput: false,
        isRunningOutput: true
    )
    let chromeHelper = AudioProcessOwner(
        pid: 5002,
        bundleID: "com.google.Chrome.helper",
        executableName: "Google Chrome Helper (Audio)",
        localizedName: "",
        isRunningInput: true,
        isRunningOutput: true
    )

    check("AudioOwnerClassifier classifies TencentMeeting/wwmapp/Zoom/Teams/avconferenced as dedicated .meetingOrCall",
          [tencentMeeting, wecomMeeting, zoomBidi, teams, avconf].allSatisfy {
              AudioOwnerClassifier.classify($0) == .meetingOrCall
              && AudioOwnerClassifier.isDedicatedMeetingOrCall($0)
          })
    check("AudioOwnerClassifier classifies WeWorkMac/WeChat as voice-message-capable .meetingOrCall IM",
          [wecomIM, wechatIM].allSatisfy {
              AudioOwnerClassifier.classify($0) == .meetingOrCall
              && AudioOwnerClassifier.isVoiceMessageCapableIM($0)
          })
    check("AudioOwnerClassifier classifies Spotify as .other and Chrome helper contextually by meeting page",
          AudioOwnerClassifier.classify(spotify) == .other
          && AudioOwnerClassifier.classify(chromeHelper, frontAppBundleId: "com.google.Chrome", frontWindowTitle: "GitHub - Issues") == .other
          && AudioOwnerClassifier.classify(chromeHelper, frontAppBundleId: "com.google.Chrome", frontWindowTitle: "Google Meet - Weekly Sync") == .meetingOrCall)

    let customVoiceTool = AudioProcessOwner(
        pid: 6001,
        bundleID: "io.custom.myvoiceime",
        executableName: "MyVoiceIME",
        localizedName: "MyVoiceIME",
        isRunningInput: true,
        isRunningOutput: false
    )
    check("AudioOwnerClassifier supports optional AppConfig extraDictationWhitelist",
          AudioOwnerClassifier.classify(customVoiceTool) == .other
          && AudioOwnerClassifier.classify(customVoiceTool, extraDictationWhitelist: ["io.custom.myvoiceime"]) == .dictationOrIME)

    // Verify legacy next-config.json decodes cleanly without audioDictationWhitelist, and with it
    let legacyConfigJSON = """
    {
      "openAIBaseURL": "https://api.openai.com/v1",
      "openAIModel": "gpt-4o-mini",
      "workMinutes": 45,
      "shortBreakMinutes": 5,
      "longBreakMinutes": 15,
      "cameraPostureEnabled": false,
      "thrashAlertEnabled": false,
      "launchAtLogin": false,
      "currentTaskTag": "常规专注"
    }
    """
    let decodedLegacy = try? JSONDecoder().decode(AppConfig.self, from: Data(legacyConfigJSON.utf8))
    let customConfigJSON = """
    {
      "openAIBaseURL": "https://api.openai.com/v1",
      "openAIModel": "gpt-4o-mini",
      "workMinutes": 45,
      "shortBreakMinutes": 5,
      "longBreakMinutes": 15,
      "cameraPostureEnabled": false,
      "thrashAlertEnabled": false,
      "launchAtLogin": false,
      "currentTaskTag": "常规专注",
      "audioDictationWhitelist": ["io.custom.myvoiceime"]
    }
    """
    let decodedCustom = try? JSONDecoder().decode(AppConfig.self, from: Data(customConfigJSON.utf8))
    check("AppConfig remains backward-compatible with legacy JSON and decodes optional audioDictationWhitelist",
          decodedLegacy != nil && decodedLegacy?.audioDictationWhitelist == nil
          && decodedCustom?.audioDictationWhitelist == ["io.custom.myvoiceime"])

    // 2. Voice dictation / IME holding mic for 180s and 600s -> ALWAYS voice_dictation_ime, NEVER pauses focus!
    let wetypeSnapWithBgMusic = AudioOwnershipSnapshot(
        inputOwners: [wetype],
        outputOwners: [spotify],
        isAvailable: true
    )
    let wetype180InWeCom = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 180.0,
            bidirectionalAudioSeconds: 180.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            frontWindowTitle: "产品研发群",
            audioOwnership: wetypeSnapWithBgMusic
        )
    )
    let wetype600InUnknown = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 600.0,
            bidirectionalAudioSeconds: 600.0,
            frontAppName: "CustomEditor",
            frontAppBundleId: "com.example.customeditor",
            audioOwnership: wetypeSnapWithBgMusic
        )
    )
    let typeless600 = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 600.0,
            frontAppName: "Grok Build",
            frontAppBundleId: "com.anysphere.sand",
            audioOwnership: AudioOwnershipSnapshot(inputOwners: [typeless], outputOwners: [], isAvailable: true)
        )
    )
    let corespeech600 = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 600.0,
            frontAppName: "Google Chrome",
            frontAppBundleId: "com.google.Chrome",
            frontWindowTitle: "Documentation",
            audioOwnership: AudioOwnershipSnapshot(inputOwners: [corespeech], outputOwners: [], isAvailable: true)
        )
    )
    check("IME/dictation holding mic for 180s/600s (even in WeCom/unknown app with background music) ALWAYS returns voice_dictation_ime and never pauses",
          wetype180InWeCom.intent == .voiceDictation
          && wetype180InWeCom.reason == "voice_dictation_ime"
          && !wetype180InWeCom.shouldPausePomodoro
          && !wetype180InWeCom.shouldHidePet
          && wetype180InWeCom.shouldReleaseCamera
          && wetype180InWeCom.micOwnersSummary == "com.tencent.inputmethod.wetype"
          && wetype180InWeCom.audioOutOwnersSummary == "com.spotify.client"
          && wetype600InUnknown.intent == .voiceDictation
          && wetype600InUnknown.reason == "voice_dictation_ime"
          && !wetype600InUnknown.shouldPausePomodoro
          && typeless600.intent == .voiceDictation && typeless600.reason == "voice_dictation_ime" && !typeless600.shouldPausePomodoro
          && corespeech600.intent == .voiceDictation && corespeech600.reason == "voice_dictation_ime" && !corespeech600.shouldPausePomodoro)

    // 2b. End-to-end AutoPomodoroEngine: 600s continuous voice dictation with zero mouse/keyboard movement
    //     and camera released MUST NOT trigger paused_meeting OR paused_away!
    let pomEngine = AutoPomodoroEngine(settings: AutoPomodoroSettings(workSeconds: 45 * 60, idlePauseThresholdSeconds: 60))
    var pt: TimeInterval = 9_000_000
    _ = pomEngine.tick(nowWallTime: pt, signals: PresenceSnapshot(idleSeconds: 0))
    var anyPauseDuringDictation = false
    for sec in 1...600 {
        pt += 1
        let evs = pomEngine.tick(
            nowWallTime: pt,
            signals: PresenceSnapshot(
                idleSeconds: TimeInterval(sec),
                cameraEnabled: true,
                cameraFacePresent: false,
                audioInputInUse: false,
                voiceDictationActive: true
            )
        )
        if evs.contains(.pausedForMeeting) || evs.contains(.pausedAway) {
            anyPauseDuringDictation = true
        }
    }
    check("AutoPomodoroEngine 600s continuous voice dictation with no HID & camera released never triggers paused_meeting or paused_away",
          !anyPauseDuringDictation && pomEngine.phase == .working && Int(pomEngine.workElapsed) == 600)

    // 3. Dedicated meeting apps (Tencent Meeting / Zoom / WeCom Meeting wwmapp) holding mic -> immediate pause
    let tencentMicOnly = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            frontAppName: "Cursor",
            frontAppBundleId: "com.todesktop.230313mzl4w4u92",
            audioOwnership: AudioOwnershipSnapshot(inputOwners: [tencentMeeting], outputOwners: [], isAvailable: true)
        )
    )
    let zoomBidirectional = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 0,
            frontAppName: "Cursor",
            frontAppBundleId: "com.todesktop.230313mzl4w4u92",
            audioOwnership: AudioOwnershipSnapshot(inputOwners: [zoomBidi], outputOwners: [zoomBidi], isAvailable: true)
        )
    )
    let wecomDedicatedMeeting = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 0,
            frontAppName: "Notes",
            frontAppBundleId: "com.apple.Notes",
            audioOwnership: AudioOwnershipSnapshot(inputOwners: [wecomMeeting], outputOwners: [wecomMeeting], isAvailable: true)
        )
    )
    let tencentTelemetry = tencentMicOnly.telemetryPayload(frontApp: "Cursor")
    let zoomTelemetry = zoomBidirectional.telemetryPayload(frontApp: "Cursor")
    check("TencentMeeting/Zoom/wwmapp holding mic immediately classifies as .liveCallOrMeeting with sanitized telemetry owners",
          tencentMicOnly.intent == .liveCallOrMeeting && tencentMicOnly.shouldPausePomodoro && tencentMicOnly.reason == "meeting_process_mic"
          && zoomBidirectional.intent == .liveCallOrMeeting && zoomBidirectional.shouldPausePomodoro && zoomBidirectional.reason == "meeting_process_bidirectional"
          && wecomDedicatedMeeting.intent == .liveCallOrMeeting && wecomDedicatedMeeting.shouldPausePomodoro
          && tencentTelemetry["mic_owners"] == "com.tencent.meeting"
          && tencentTelemetry["audio_out_owners"] == "none"
          && zoomTelemetry["mic_owners"] == "us.zoom.xos"
          && zoomTelemetry["audio_out_owners"] == "us.zoom.xos")

    // 4. Mixed scenario: IME + Real Meeting App simultaneously holding mic -> Meeting wins!
    let mixedMic = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 5.0,
            frontAppName: "Grok Build",
            frontAppBundleId: "com.anysphere.sand",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wetype, tencentMeeting],
                outputOwners: [tencentMeeting],
                isAvailable: true
            )
        )
    )
    // Mixed scenario: IME holding mic while muted video meeting occupies external camera & output -> 0s pause!
    let mixedCameraMeeting = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 2.0,
            frontAppName: "Notes",
            frontAppBundleId: "com.apple.Notes",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wetype],
                outputOwners: [tencentMeeting],
                isAvailable: true
            ),
            externalCameraInUse: true
        )
    )
    check("Mixed scenario (IME + TencentMeeting mic OR IME mic + meeting camera) prioritizes meeting and pauses immediately",
          mixedMic.intent == .liveCallOrMeeting && mixedMic.shouldPausePomodoro && mixedMic.shouldHidePet && mixedMic.shouldReleaseCamera
          && mixedMic.micOwnersSummary == "com.tencent.inputmethod.wetype,com.tencent.meeting"
          && mixedCameraMeeting.intent == .liveCallOrMeeting && mixedCameraMeeting.shouldPausePomodoro && mixedCameraMeeting.reason.contains("camera_meeting_active"))

    // 5. WeCom short voice message vs bidirectional voice call vs video call
    let wecomShortVoiceWithMusic = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 25.0,
            bidirectionalAudioSeconds: 25.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            frontWindowTitle: "研发群",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wecomIM],
                outputOwners: [spotify],
                isAvailable: true
            )
        )
    )
    let wecomBidirectionalCall = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: true,
            micSustainedSeconds: 2.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            frontWindowTitle: "企业微信",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wecomIMBidi],
                outputOwners: [wecomIMBidi],
                isAvailable: true
            )
        )
    )
    let wecomVideoCall = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 0.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            frontWindowTitle: "企业微信",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wecomIM],
                outputOwners: [],
                isAvailable: true
            ),
            externalCameraInUse: true
        )
    )
    let wecomSustained60 = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 60.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            audioOwnership: AudioOwnershipSnapshot(
                inputOwners: [wecomIM],
                outputOwners: [],
                isAvailable: true
            )
        )
    )
    check("WeCom short voice (even with background Spotify) stays .voiceMessage while WeCom bidirectional/video/60s call triggers .liveCallOrMeeting",
          wecomShortVoiceWithMusic.intent == .voiceMessage && !wecomShortVoiceWithMusic.shouldPausePomodoro && wecomShortVoiceWithMusic.shouldReleaseCamera
          && wecomBidirectionalCall.intent == .liveCallOrMeeting && wecomBidirectionalCall.shouldPausePomodoro && wecomBidirectionalCall.reason == "im_bidirectional_audio_call"
          && wecomVideoCall.intent == .liveCallOrMeeting && wecomVideoCall.shouldPausePomodoro && wecomVideoCall.reason.contains("camera_meeting_active")
          && wecomSustained60.intent == .liveCallOrMeeting && wecomSustained60.shouldPausePomodoro && wecomSustained60.reason == "mic_sustained_im_long")

    // 6. CoreAudio unavailable -> safe fallback to legacy heuristics
    let mockUnavailable = MockAudioProcessInspector(.unavailable)
    let unavailableSnap = mockUnavailable.snapshot()
    let fallbackUnknown60 = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 60.0,
            frontAppName: "SomeApp",
            audioOwnership: unavailableSnap
        )
    )
    let fallbackAI120 = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 120.0,
            frontAppName: "ChatGPT",
            frontAppBundleId: "com.openai.chat",
            audioOwnership: unavailableSnap
        )
    )
    check("Unavailable CoreAudio snapshot falls back safely to legacy rules and logs unavailable owners",
          !unavailableSnap.isAvailable
          && fallbackUnknown60.intent == .liveCallOrMeeting && fallbackUnknown60.reason == "mic_sustained_unknown_app"
          && fallbackUnknown60.micOwnersSummary == "unavailable" && fallbackUnknown60.audioOutOwnersSummary == "unavailable"
          && fallbackAI120.intent == .voiceDictation && !fallbackAI120.shouldPausePomodoro)

    // 7. Real local CoreAudioProcessInspector live probe (macOS 14.2+)
    let liveInspector = CoreAudioProcessInspector()
    let liveSnapshot = liveInspector.snapshot()
    if #available(macOS 14.2, *) {
        let validEntries = (liveSnapshot.inputOwners + liveSnapshot.outputOwners).allSatisfy {
            $0.pid > 0 && !$0.telemetryIdentifier.isEmpty
        }
        check("CoreAudioProcessInspector live probe succeeds on macOS 14.2+ with valid non-blocking snapshot",
              liveSnapshot.isAvailable && validEntries)
    } else {
        check("CoreAudioProcessInspector gracefully returns .unavailable below macOS 14.2",
              !liveSnapshot.isAvailable)
    }
}
