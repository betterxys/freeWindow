import Foundation
import FreeWindowNextCore

func runBusyIntentClassifierTests() {
    print("--- BusyIntentClassifier & PostMeetingTracker Tests ---")

    // 1. AI / Editor long voice dictation (90s) MUST NOT pause pomodoro or hide PetHUD,
    //    and MUST ALWAYS keep shouldReleaseCamera == true (0s safety redline).
    let aiApps: [(name: String, bundle: String)] = [
        ("ChatGPT", "com.openai.chat"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Grok", "ai.x.grok"),
        ("Claude", "com.anthropic.claudefordesktop"),
        ("Visual Studio Code", "com.microsoft.vscode"),
        ("Typora", "abnerworks.typora"),
        ("Notes", "com.apple.Notes")
    ]
    var allAiDictationPass = true
    for app in aiApps {
        let dec = BusyIntentClassifier.classify(
            BusyIntentInput(
                rawMicActive: true,
                audioOutputActive: false,
                micSustainedSeconds: 90.0,
                hasDedicatedMeetingWindow: false,
                isScreenSharing: false,
                frontAppName: app.name,
                frontAppBundleId: app.bundle,
                frontWindowTitle: "Draft",
                isHybridIMCallWindow: false
            )
        )
        if dec.intent != .voiceDictation
            || dec.shouldPausePomodoro
            || dec.shouldHidePet
            || !dec.shouldReleaseCamera
            || dec.meetingReason != nil {
            allAiDictationPass = false
        }
    }
    check("BusyIntentClassifier AI/editor 90s voice dictation stays .voiceDictation (no pause/hide) with shouldReleaseCamera==true",
          allAiDictationPass)

    // Stateful 90s AI dictation timeline check
    let aiClassifier = BusyIntentClassifier()
    let aiT0 = aiClassifier.evaluate(
        now: 10_000,
        rawMicActive: true,
        audioOutputActive: false,
        hasDedicatedMeetingWindow: false,
        isScreenSharing: false,
        frontAppName: "ChatGPT",
        frontAppBundleId: "com.openai.chat"
    )
    let aiT90 = aiClassifier.evaluate(
        now: 10_090,
        rawMicActive: true,
        audioOutputActive: false,
        hasDedicatedMeetingWindow: false,
        isScreenSharing: false,
        frontAppName: "ChatGPT",
        frontAppBundleId: "com.openai.chat"
    )
    check("BusyIntentClassifier stateful 0s->90s ChatGPT dictation releases camera at 0s and never pauses at 90s",
          aiT0.intent == .voiceDictation && aiT0.shouldReleaseCamera && !aiT0.shouldPausePomodoro
          && aiT90.intent == .voiceDictation && aiT90.shouldReleaseCamera && !aiT90.shouldPausePomodoro && !aiT90.shouldHidePet
          && abs(aiT90.micSustainedSeconds - 90.0) < 0.01)

    // Browser AI tab dictation (Chrome + ChatGPT title, no audio output)
    let browserAI = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 95.0,
            frontAppName: "Google Chrome",
            frontAppBundleId: "com.google.Chrome",
            frontWindowTitle: "ChatGPT - Google Chrome"
        )
    )
    check("BusyIntentClassifier Chrome ChatGPT tab 95s voice dictation stays .voiceDictation with camera released",
          browserAI.intent == .voiceDictation && !browserAI.shouldPausePomodoro && !browserAI.shouldHidePet && browserAI.shouldReleaseCamera)

    // 2. Safety redline: rawMicActive == true -> shouldReleaseCamera ALWAYS true; audio output alone -> .idle
    let playbackOnly = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: false,
            audioOutputActive: true,
            micSustainedSeconds: 0,
            frontAppName: "Google Chrome",
            frontAppBundleId: "com.google.Chrome"
        )
    )
    check("BusyIntentClassifier playback-only audio output (music/video) stays .idle and does NOT release camera",
          playbackOnly.intent == .idle && !playbackOnly.shouldPausePomodoro && !playbackOnly.shouldHidePet && !playbackOnly.shouldReleaseCamera)

    let redlineInputs: [BusyIntentInput] = [
        BusyIntentInput(rawMicActive: true, micSustainedSeconds: 0, frontAppName: "Cursor"),
        BusyIntentInput(rawMicActive: true, micSustainedSeconds: 5, frontAppName: "微信"),
        BusyIntentInput(rawMicActive: true, micSustainedSeconds: 0, frontAppName: "UnknownApp"),
        BusyIntentInput(rawMicActive: true, audioOutputActive: true, micSustainedSeconds: 3, frontAppName: "Google Chrome"),
        BusyIntentInput(rawMicActive: true, micSustainedSeconds: 120, frontAppName: "Typora")
    ]
    check("BusyIntentClassifier safety redline: rawMicActive==true unconditionally enforces shouldReleaseCamera==true at 0s+",
          redlineInputs.allSatisfy { BusyIntentClassifier.classify($0).shouldReleaseCamera })

    // 3. WeChat / WeCom / Feishu short voice message (non-call window) vs IM call window
    let wechatShort = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 18.0,
            frontAppName: "微信",
            frontAppBundleId: "com.tencent.xinWeChat",
            frontWindowTitle: "产品研发群",
            isHybridIMCallWindow: false
        )
    )
    let wecomShort = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 35.0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            frontWindowTitle: "企业微信",
            isHybridIMCallWindow: false
        )
    )
    let feishuShort = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 45.0,
            frontAppName: "飞书",
            frontAppBundleId: "com.bytedance.feishu",
            frontWindowTitle: "飞书 - 消息",
            isHybridIMCallWindow: false
        )
    )
    check("BusyIntentClassifier WeChat/WeCom/Feishu non-call short voice classifies as .voiceMessage (no pause, camera released)",
          wechatShort.intent == .voiceMessage && !wechatShort.shouldPausePomodoro && !wechatShort.shouldHidePet && wechatShort.shouldReleaseCamera
          && wecomShort.intent == .voiceMessage && !wecomShort.shouldPausePomodoro && !wecomShort.shouldHidePet && wecomShort.shouldReleaseCamera
          && feishuShort.intent == .voiceMessage && !feishuShort.shouldPausePomodoro && !feishuShort.shouldHidePet && feishuShort.shouldReleaseCamera)

    let wechatCallWindow = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: false,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            frontAppName: "微信",
            frontAppBundleId: "com.tencent.xinWeChat",
            frontWindowTitle: "语音通话",
            isHybridIMCallWindow: false
        )
    )
    let explicitHybridCall = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: false,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            frontAppName: "企业微信",
            frontAppBundleId: "com.tencent.WeWorkMac",
            isHybridIMCallWindow: true
        )
    )
    check("BusyIntentClassifier IM call window triggers .liveCallOrMeeting immediately at 0s",
          wechatCallWindow.intent == .liveCallOrMeeting && wechatCallWindow.shouldPausePomodoro && wechatCallWindow.shouldHidePet && wechatCallWindow.shouldReleaseCamera
          && explicitHybridCall.intent == .liveCallOrMeeting && explicitHybridCall.shouldPausePomodoro && explicitHybridCall.shouldHidePet && explicitHybridCall.shouldReleaseCamera)

    // 4. Bidirectional audio web meeting (Chrome: mic + audio output >= 10s triggers .liveCallOrMeeting)
    let webMeetClassifier = BusyIntentClassifier()
    let web0 = webMeetClassifier.evaluate(
        now: 20_000,
        rawMicActive: true,
        audioOutputActive: true,
        hasDedicatedMeetingWindow: false,
        isScreenSharing: false,
        frontAppName: "Google Chrome",
        frontAppBundleId: "com.google.Chrome",
        frontWindowTitle: "Meet - Weekly Sync"
    )
    let web9 = webMeetClassifier.evaluate(
        now: 20_009,
        rawMicActive: true,
        audioOutputActive: true,
        hasDedicatedMeetingWindow: false,
        isScreenSharing: false,
        frontAppName: "Google Chrome",
        frontAppBundleId: "com.google.Chrome",
        frontWindowTitle: "Meet - Weekly Sync"
    )
    let web10 = webMeetClassifier.evaluate(
        now: 20_010,
        rawMicActive: true,
        audioOutputActive: true,
        hasDedicatedMeetingWindow: false,
        isScreenSharing: false,
        frontAppName: "Google Chrome",
        frontAppBundleId: "com.google.Chrome",
        frontWindowTitle: "Meet - Weekly Sync"
    )
    check("BusyIntentClassifier bidirectional audio web meeting waits <10s and triggers .liveCallOrMeeting at >=10s",
          web0.intent != .liveCallOrMeeting && web0.shouldReleaseCamera
          && web9.intent != .liveCallOrMeeting && !web9.shouldPausePomodoro && web9.shouldReleaseCamera
          && web10.intent == .liveCallOrMeeting && web10.shouldPausePomodoro && web10.shouldHidePet && web10.shouldReleaseCamera
          && web10.reason == "bidirectional_audio_sustained" && abs(web10.bidirectionalAudioSeconds - 10.0) < 0.01)

    // Bidirectional audio drop resets 10s timer
    let dropClassifier = BusyIntentClassifier()
    _ = dropClassifier.evaluate(now: 30_000, rawMicActive: true, audioOutputActive: true, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    _ = dropClassifier.evaluate(now: 30_008, rawMicActive: true, audioOutputActive: true, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    _ = dropClassifier.evaluate(now: 30_009, rawMicActive: true, audioOutputActive: false, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    _ = dropClassifier.evaluate(now: 30_010, rawMicActive: true, audioOutputActive: true, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    let afterDrop5s = dropClassifier.evaluate(now: 30_015, rawMicActive: true, audioOutputActive: true, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    let afterDrop10s = dropClassifier.evaluate(now: 30_020, rawMicActive: true, audioOutputActive: true, hasDedicatedMeetingWindow: false, isScreenSharing: false, frontAppName: "Safari")
    check("BusyIntentClassifier bidirectional audio timer resets when output stops and triggers after 10s continuous resume",
          afterDrop5s.intent != .liveCallOrMeeting && afterDrop10s.intent == .liveCallOrMeeting)

    // 5. Tencent Meeting 0s immediate trigger (frontmost app, visible dedicated window, and screen share)
    let tencentFront = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: false,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            hasDedicatedMeetingWindow: false,
            isScreenSharing: false,
            frontAppName: "腾讯会议",
            frontAppBundleId: "com.tencent.meeting"
        )
    )
    let tencentBgWin = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: true,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            hasDedicatedMeetingWindow: true,
            isScreenSharing: false,
            frontAppName: "Cursor",
            frontAppBundleId: "com.todesktop.230313mzl4w4u92"
        )
    )
    let screenShareOnly = BusyIntentClassifier.classify(
        BusyIntentInput(
            rawMicActive: false,
            audioOutputActive: false,
            micSustainedSeconds: 0,
            hasDedicatedMeetingWindow: false,
            isScreenSharing: true,
            frontAppName: "Cursor"
        )
    )
    check("BusyIntentClassifier Tencent Meeting (frontmost or visible window) & screen share trigger .liveCallOrMeeting at 0s",
          tencentFront.intent == .liveCallOrMeeting && tencentFront.shouldPausePomodoro && tencentFront.shouldHidePet && tencentFront.shouldReleaseCamera
          && tencentBgWin.intent == .liveCallOrMeeting && tencentBgWin.shouldPausePomodoro && tencentBgWin.shouldHidePet && tencentBgWin.shouldReleaseCamera
          && screenShareOnly.intent == .liveCallOrMeeting && screenShareOnly.shouldPausePomodoro && screenShareOnly.shouldHidePet && screenShareOnly.shouldReleaseCamera)

    // 6. Unknown app sustained mic >= 60s -> .liveCallOrMeeting; < 60s -> no pause
    let unknown59 = BusyIntentClassifier.classify(
        BusyIntentInput(rawMicActive: true, audioOutputActive: false, micSustainedSeconds: 59.0, frontAppName: "CustomVoiceTool")
    )
    let unknown60 = BusyIntentClassifier.classify(
        BusyIntentInput(rawMicActive: true, audioOutputActive: false, micSustainedSeconds: 60.0, frontAppName: "CustomVoiceTool")
    )
    check("BusyIntentClassifier unknown app does not pause at 59s and triggers .liveCallOrMeeting at >=60s",
          !unknown59.shouldPausePomodoro && unknown59.shouldReleaseCamera
          && unknown60.intent == .liveCallOrMeeting && unknown60.shouldPausePomodoro && unknown60.shouldHidePet && unknown60.shouldReleaseCamera
          && unknown60.reason == "mic_sustained_unknown_app")

    // 7. PostMeetingTracker: < 3 min does NOT trigger; >= 3 min auto-archives with sanitized title & post_meeting_capture telemetry
    let tmpLogDir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-busy-intent-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpLogDir) }
    let testLogger = EventLogger(logsDirectory: tmpLogDir)
    let tracker = PostMeetingTracker()

    let liveDecision = BusyIntentDecision(
        intent: .liveCallOrMeeting,
        shouldPausePomodoro: true,
        shouldHidePet: true,
        shouldReleaseCamera: true,
        reason: "dedicated_meeting_window",
        confidence: 0.98
    )
    let idleDecision = BusyIntentDecision.idle

    // 7a. Short meeting: 179s (< 180s) -> nil, no log written
    _ = tracker.update(now: 50_000, decision: liveDecision, meetingApp: "腾讯会议", meetingAppBundleId: "com.tencent.meeting", windowTitle: "快速同步", logger: testLogger, taskTag: "架构评审")
    let shortEnd = tracker.update(now: 50_179, decision: idleDecision, meetingApp: "Cursor", logger: testLogger, taskTag: "架构评审")
    let shortLogContent = (try? String(contentsOf: testLogger.logFileURL(for: Date(timeIntervalSince1970: 50_179)), encoding: .utf8)) ?? ""
    check("PostMeetingTracker <3 min (179s) meeting does NOT trigger summary or write post_meeting_capture",
          shortEnd == nil && shortLogContent.isEmpty)

    // 7b. Real meeting >= 3 min (180s exact boundary, plus title redaction & app priority preservation)
    _ = tracker.update(
        now: 60_000,
        decision: liveDecision,
        meetingApp: "腾讯会议",
        meetingAppBundleId: "com.tencent.meeting",
        windowTitle: "产品评审 sk-secretkey1234567890 alice@corp.com https://internal.example.com/doc",
        logger: testLogger,
        taskTag: "架构评审"
    )
    // User briefly alt-tabs to Notes while meeting continues -> tracker preserves dedicated meeting app "腾讯会议"
    _ = tracker.update(
        now: 60_090,
        decision: liveDecision,
        meetingApp: "Notes",
        meetingAppBundleId: "com.apple.Notes",
        windowTitle: "会议纪要",
        logger: testLogger,
        taskTag: "架构评审"
    )
    let boundaryEnd = tracker.update(
        now: 60_180,
        decision: idleDecision,
        meetingApp: "Cursor",
        logger: testLogger,
        taskTag: "架构评审"
    )
    let logDate = Date(timeIntervalSince1970: 60_180)
    let archivedLog = (try? String(contentsOf: testLogger.logFileURL(for: logDate), encoding: .utf8)) ?? ""
    check("PostMeetingTracker >=3 min (180s) emits auto-archived PostMeetingSummary, redacts secrets, and writes post_meeting_capture telemetry",
          boundaryEnd != nil
          && boundaryEnd!.durationSeconds == 180
          && boundaryEnd!.durationMinutes == 3
          && boundaryEnd!.meetingApp == "腾讯会议"
          && boundaryEnd!.autoArchived
          && boundaryEnd!.telemetryFeature == "post_meeting_capture"
          && !(boundaryEnd!.windowTitleSummary ?? "").contains("sk-secretkey1234567890")
          && !(boundaryEnd!.windowTitleSummary ?? "").contains("alice@corp.com")
          && !(boundaryEnd!.windowTitleSummary ?? "").contains("https://internal.example.com")
          && (boundaryEnd!.windowTitleSummary ?? "").contains("产品评审")
          && !boundaryEnd!.suggestedLogEntry.isEmpty
          && !boundaryEnd!.toastMessage.isEmpty
          && archivedLog.contains("\"event\":\"post_meeting_capture\"")
          && archivedLog.contains("\"event\":\"feature_exposed\"")
          && archivedLog.contains("\"feature\":\"post_meeting_capture\""))

    // 7c. Long voice dictation (5 min) NEVER triggers PostMeetingSummary
    let dictationDecision = BusyIntentDecision(
        intent: .voiceDictation,
        shouldPausePomodoro: false,
        shouldHidePet: false,
        shouldReleaseCamera: true,
        reason: "voice_dictation_ai_or_editor",
        confidence: 0.92
    )
    _ = tracker.update(now: 70_000, decision: dictationDecision, meetingApp: "ChatGPT", logger: testLogger)
    let afterLongDictation = tracker.update(now: 70_300, decision: idleDecision, meetingApp: "ChatGPT", logger: testLogger)
    check("PostMeetingTracker 5-min .voiceDictation never emits PostMeetingSummary",
          afterLongDictation == nil && !tracker.isTrackingMeeting)

    // 7d. Reset mid-meeting (e.g., Mac sleep) prevents spurious post-meeting summary on wake
    _ = tracker.update(now: 80_000, decision: liveDecision, meetingApp: "zoom.us", meetingAppBundleId: "us.zoom.xos")
    tracker.reset()
    let afterSleepReset = tracker.update(now: 83_600, decision: idleDecision, meetingApp: "Cursor")
    check("PostMeetingTracker reset() clears active session so sleep/wake does not emit spurious summary",
          afterSleepReset == nil && !tracker.isTrackingMeeting)
}
