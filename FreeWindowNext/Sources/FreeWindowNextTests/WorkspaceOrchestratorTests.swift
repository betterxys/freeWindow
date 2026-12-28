import Foundation
import FreeWindowNextCore

func runWorkspaceOrchestratorTests() {
    print("--- Workstream E: WorkspaceSceneLearner & NL Dual-Screen Orchestration Tests ---")

    let testDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("fw-workspace-tests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
    try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: testDir.path)
    defer { try? FileManager.default.removeItem(at: testDir) }

    let scenesURL = testDir.appendingPathComponent("workspace-scenes.json")

    // Standard dual-screen topology: primary on left (MacBook), secondary on right (4K)
    let primaryLeft = DisplayInfo(id: "d1", name: "MacBook", visibleFrame: WMRect(x: 0, y: 25, w: 1512, h: 957), isMain: true)
    let secondaryRight = DisplayInfo(id: "d2", name: "External 4K", visibleFrame: WMRect(x: 1512, y: 0, w: 2560, h: 1440), isMain: false)
    let dualDisplays = [primaryLeft, secondaryRight]

    // Clean coding dual-screen snapshot: Cursor full on primary, Chrome full on secondary
    let cleanCursor = WorkspaceLiveWindow(
        id: "w-cursor",
        appName: "Cursor",
        bundleId: "com.todesktop.230313mzl4w4u92",
        title: "WorkspaceOrchestrator.swift — freewindow-next",
        frame: WMRect(x: 0, y: 25, w: 1512, h: 957),
        displayId: "d1"
    )
    let cleanChrome = WorkspaceLiveWindow(
        id: "w-chrome",
        appName: "Google Chrome",
        bundleId: "com.google.Chrome",
        title: "Swift Documentation",
        frame: WMRect(x: 1512, y: 0, w: 2560, h: 1440),
        displayId: "d2"
    )
    let cleanNotion = WorkspaceLiveWindow(
        id: "w-notion",
        appName: "Notion",
        bundleId: "notion.id",
        title: "AI Native v2 方案文档",
        frame: WMRect(x: 1512, y: 0, w: 1280, h: 1440),
        displayId: "d2"
    )
    let cleanTerminal = WorkspaceLiveWindow(
        id: "w-term",
        appName: "Terminal",
        bundleId: "com.apple.Terminal",
        title: "zsh — /Users/danneel/src/freewindow-next",
        frame: WMRect(x: 756, y: 25, w: 756, h: 957),
        displayId: "d1"
    )

    // 1. Scene clustering & 0600 persistence
    let learner = WorkspaceSceneLearner(
        storageURL: scenesURL,
        minClusterObservations: 3,
        maxIgnoreBeforeMute: 3,
        nudgeCooldownSeconds: 1800
    )
    let t0 = Date(timeIntervalSince1970: 1_766_600_000)

    // Single-display snapshot must NOT create a dual-screen preset
    let singleRes = learner.recordSnapshot(windows: [cleanCursor, cleanTerminal], displays: [primaryLeft], now: t0)
    check("WS-E single-display snapshot does not pollute dual-screen presets",
          singleRes == nil && learner.allPresets().isEmpty)

    // Messy heavily overlapping snapshot on same display must NOT be learned as clean template
    let messyA = WorkspaceLiveWindow(id: "m1", appName: "Cursor", frame: WMRect(x: 100, y: 100, w: 1000, h: 700), displayId: "d1")
    let messyB = WorkspaceLiveWindow(id: "m2", appName: "Google Chrome", frame: WMRect(x: 140, y: 120, w: 1000, h: 700), displayId: "d1")
    let messyRes = learner.recordSnapshot(windows: [messyA, messyB], displays: dualDisplays, now: t0)
    check("WS-E heavily overlapping snapshot is skipped during clean template learning",
          messyRes == nil && WorkspaceSceneLearner.maxIntraDisplayOverlapRatio(windows: [messyA, messyB], displays: dualDisplays) > 0.8)

    // Record 3 clean dual-screen observations to form a learned cluster
    _ = learner.recordSnapshot(windows: [cleanCursor, cleanChrome], displays: dualDisplays, now: t0)
    _ = learner.recordSnapshot(windows: [cleanCursor, cleanChrome], displays: dualDisplays, now: t0.addingTimeInterval(120))
    check("WS-E cluster not yet promoted before minClusterObservations=3", learner.learnedPresets().isEmpty)

    let third = learner.recordSnapshot(windows: [cleanCursor, cleanChrome], displays: dualDisplays, now: t0.addingTimeInterval(240))
    let fileMode = (try? FileManager.default.attributesOfItem(atPath: scenesURL.path)[.posixPermissions] as? Int) ?? 0
    let parentMode = (try? FileManager.default.attributesOfItem(atPath: testDir.path)[.posixPermissions] as? Int) ?? 0

    // Reload from disk in a fresh learner instance
    let reloadedLearner = WorkspaceSceneLearner(
        storageURL: scenesURL,
        minClusterObservations: 3,
        maxIgnoreBeforeMute: 3,
        nudgeCooldownSeconds: 1800
    )
    let learned = reloadedLearner.learnedPresets()
    check("WS-E 3 clean dual-screen snapshots cluster, persist with 0600 (without mutating parent dir), and reload cleanly",
          third != nil
          && learned.count == 1
          && learned[0].observationCount == 3
          && learned[0].name == "写代码布局"
          && learned[0].placements.contains(WorkspaceWindowPlacement(appName: "Cursor", screen: .primary, region: .full))
          && learned[0].placements.contains(WorkspaceWindowPlacement(appName: "Google Chrome", screen: .secondary, region: .full))
          && (fileMode & 0o777) == 0o600
          && (parentMode & 0o777) == 0o755)

    // 2. Overlap / Drift detection & 3-consecutive-ignore backoff
    // Neatly aligned windows -> no nudge
    let noNudge = reloadedLearner.evaluateNudge(windows: [cleanCursor, cleanChrome], displays: dualDisplays, now: t0.addingTimeInterval(300))
    check("WS-E aligned workspace produces nil nudge (no spam)", noNudge == nil)

    // Overlapped & drifted windows on primary display -> emits nudge
    let driftedCursor = WorkspaceLiveWindow(id: "d-cur", appName: "Cursor", frame: WMRect(x: 80, y: 60, w: 1100, h: 800), displayId: "d1")
    let driftedChrome = WorkspaceLiveWindow(id: "d-chr", appName: "Google Chrome", frame: WMRect(x: 150, y: 100, w: 1100, h: 800), displayId: "d1")
    let nudge1 = reloadedLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(400))
    check("WS-E overlapping/drifted anchor apps trigger restrained alignment nudge",
          nudge1 != nil
          && nudge1?.reason == "overlap"
          && (nudge1?.overlapRatio ?? 0) >= 0.35
          && (nudge1?.message.contains("写代码布局") ?? false))

    // Cooldown suppresses immediate repeat nudge
    let suppressedByCooldown = reloadedLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(500))
    check("WS-E nudge cooldown suppresses repeat prompt within 30 minutes", suppressedByCooldown == nil)

    // 3 consecutive ignores -> auto-muted & persisted across reload
    let presetId = learned[0].id
    reloadedLearner.recordNudgeIgnored(presetId: presetId, now: t0.addingTimeInterval(405))
    let nudge2 = reloadedLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(2500))
    reloadedLearner.recordNudgeIgnored(presetId: presetId, now: t0.addingTimeInterval(2505))
    let nudge3 = reloadedLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(5000))
    reloadedLearner.recordNudgeIgnored(presetId: presetId, now: t0.addingTimeInterval(5005))

    let afterThreeIgnores = reloadedLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(10000))
    let thirdLearner = WorkspaceSceneLearner(storageURL: scenesURL, minClusterObservations: 3, maxIgnoreBeforeMute: 3, nudgeCooldownSeconds: 1800)
    let afterReloadMuted = thirdLearner.evaluateNudge(windows: [driftedCursor, driftedChrome], displays: dualDisplays, now: t0.addingTimeInterval(20000))
    check("WS-E 3 consecutive ignores auto-mute scene nudge and persist mute across reload",
          nudge2 != nil
          && nudge3 != nil
          && afterThreeIgnores == nil
          && afterReloadMuted == nil
          && thirdLearner.preset(id: presetId)?.consecutiveIgnoreCount == 3
          && (thirdLearner.preset(id: presetId)?.isAutoNudgeMuted(maxIgnoreBeforeMute: 3) ?? false))

    // Accepting a preset resets ignore count & increments appliedCount
    thirdLearner.recordNudgeAccepted(presetId: presetId, now: t0.addingTimeInterval(21000))
    check("WS-E accepting preset resets consecutiveIgnoreCount and increments appliedCount",
          thirdLearner.preset(id: presetId)?.consecutiveIgnoreCount == 0
          && thirdLearner.preset(id: presetId)?.appliedCount == 1)

    // 3. Local Chinese natural-language parsing
    let liveSet = [cleanCursor, cleanChrome, cleanNotion, cleanTerminal]

    let planCode = thirdLearner.parseLocalNaturalLanguagePlan(query: "写代码布局", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse '写代码布局' maps Cursor primary + Chrome secondary",
          planCode != nil
          && planCode?.actions.contains(WorkspaceLayoutAction(appName: "Cursor", screen: .primary, region: .full)) == true
          && planCode?.actions.contains(WorkspaceLayoutAction(appName: "Google Chrome", screen: .secondary, region: .full)) == true)

    let planBrowserRight = thirdLearner.parseLocalNaturalLanguagePlan(query: "把浏览器放右屏", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse '把浏览器放右屏' moves Google Chrome to secondary full",
          planBrowserRight?.actions == [WorkspaceLayoutAction(appName: "Google Chrome", screen: .secondary, region: .full)])

    let planCodeDoc = thirdLearner.parseLocalNaturalLanguagePlan(query: "左屏代码右屏文档", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse '左屏代码右屏文档' maps Cursor left/primary + Notion right/secondary",
          planCodeDoc?.actions == [
              WorkspaceLayoutAction(appName: "Cursor", screen: .primary, region: .full),
              WorkspaceLayoutAction(appName: "Notion", screen: .secondary, region: .full)
          ])

    let planBottomHalf = thirdLearner.parseLocalNaturalLanguagePlan(query: "把终端放右屏下半屏", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse '把终端放右屏下半屏' keeps screen + region in single clause",
          planBottomHalf?.actions == [WorkspaceLayoutAction(appName: "Terminal", screen: .secondary, region: .bottomHalf)])

    let planSideBySide = thirdLearner.parseLocalNaturalLanguagePlan(query: "Cursor 和 Terminal 并排", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse 'Cursor 和 Terminal 并排' splits leftHalf/rightHalf",
          planSideBySide?.actions == [
              WorkspaceLayoutAction(appName: "Cursor", screen: .primary, region: .leftHalf),
              WorkspaceLayoutAction(appName: "Terminal", screen: .primary, region: .rightHalf)
          ])

    let planReset = thirdLearner.parseLocalNaturalLanguagePlan(query: "归位", windows: liveSet, displays: dualDisplays)
    check("WS-E NL local parse '归位' matches learned preset",
          planReset?.source == .localPreset && planReset?.matchedPresetId == presetId)

    // Reverse display topology: secondary on left (-1920), primary on right (0)
    let secondaryOnLeft = DisplayInfo(id: "dL", name: "Left External", visibleFrame: WMRect(x: -1920, y: 0, w: 1920, h: 1080), isMain: false)
    let primaryOnRight = DisplayInfo(id: "dR", name: "Main Right", visibleFrame: WMRect(x: 0, y: 0, w: 2560, h: 1440), isMain: true)
    let planReversed = thirdLearner.parseLocalNaturalLanguagePlan(
        query: "左屏代码右屏浏览器",
        windows: [cleanCursor, cleanChrome],
        displays: [primaryOnRight, secondaryOnLeft]
    )
    check("WS-E NL local parse respects physical left/right when primary display is on the right",
          planReversed?.actions == [
              WorkspaceLayoutAction(appName: "Cursor", screen: .secondary, region: .full),
              WorkspaceLayoutAction(appName: "Google Chrome", screen: .primary, region: .full)
          ])

    // 4. Prompt sanitization & hy4 no_think payload
    let sensitiveWin = WorkspaceLiveWindow(
        id: "w-sec",
        appName: "Cursor",
        title: "sk-secretToken9876543210 alice@corp.com /Users/danneel/private.env https://internal.corp/doc",
        frame: WMRect(x: 0, y: 25, w: 1512, h: 957),
        displayId: "d1"
    )
    let prompt = thirdLearner.buildNaturalLanguagePrompt(
        query: "左屏代码右屏文档",
        windows: [sensitiveWin, cleanNotion],
        displays: dualDisplays
    )
    let hy4Payload = OpenAIChatRequestBuilder.buildAdvicePayload(
        model: "hy4",
        systemPrompt: prompt.systemPrompt,
        userContent: prompt.userContent,
        temperature: 0.1,
        maxTokens: 320
    )
    check("WS-E NL prompt redacts tokens/emails/paths/URLs and hy4 attaches reasoning_effort=no_think",
          !prompt.userContent.contains("sk-secretToken9876543210")
          && !prompt.userContent.contains("alice@corp.com")
          && !prompt.userContent.contains("/Users/danneel/private.env")
          && !prompt.userContent.contains("https://internal.corp/doc")
          && (hy4Payload["reasoning_effort"] as? String) == "no_think")

    // 5. Strict JSON validation & illegal window / screen / region filtering
    let fullscreenWin = WorkspaceLiveWindow(
        id: "w-fs",
        appName: "Safari",
        title: "Fullscreen Video",
        frame: WMRect(x: 1512, y: 0, w: 2560, h: 1440),
        displayId: "d2",
        isFullScreen: true
    )
    let validationPool = [cleanCursor, cleanChrome, cleanNotion, fullscreenWin]

    let mixedAIJSON = """
    ```json
    {
      "summary": "左屏代码，右屏文档",
      "actions": [
        {"appName": "Cursor", "windowTitleHint": "freewindow", "screen": "primary", "region": "full"},
        {"appName": "Photoshop", "windowTitleHint": null, "screen": "secondary", "region": "full"},
        {"appName": "Safari", "windowTitleHint": null, "screen": "secondary", "region": "leftHalf"},
        {"appName": "Google Chrome", "windowTitleHint": "不存在的标题", "screen": "secondary", "region": "leftHalf"},
        {"appName": "Notion", "windowTitleHint": "方案文档", "screen": "third", "region": "full"},
        {"appName": "Notion", "windowTitleHint": "方案文档", "screen": "secondary", "region": "quarter"},
        {"appName": "Cursor", "windowTitleHint": null, "screen": "secondary", "region": "rightHalf"},
        {"appName": "Notion", "windowTitleHint": "方案文档", "screen": "secondary", "region": "rightHalf"}
      ]
    }
    ```
    """
    let validatedPlan = thirdLearner.parseAndValidateAIResponse(
        mixedAIJSON,
        liveWindows: validationPool,
        displays: dualDisplays
    )
    check("WS-E strict JSON validation keeps only real non-fullscreen windows with legal screen/region and rejects 6 illegal actions",
          validatedPlan != nil
          && validatedPlan?.source == .aiValidated
          && validatedPlan?.actions == [
              WorkspaceLayoutAction(appName: "Cursor", windowTitleHint: "freewindow", screen: .primary, region: .full),
              WorkspaceLayoutAction(appName: "Notion", windowTitleHint: "方案文档", screen: .secondary, region: .rightHalf)
          ]
          && validatedPlan?.rejectedActionCount == 6)

    // Single-display rejects secondary actions
    let singleDisplayPlan = thirdLearner.parseAndValidateAIResponse(
        #"{"summary":"x","actions":[{"appName":"Google Chrome","screen":"secondary","region":"full"}]}"#,
        liveWindows: validationPool,
        displays: [primaryLeft]
    )
    check("WS-E strict JSON validation rejects secondary screen on single-display setup", singleDisplayPlan == nil)

    // Pure hallucination returns nil
    let hallucinatedPlan = thirdLearner.parseAndValidateAIResponse(
        #"{"summary":"x","actions":[{"appName":"NotInstalledApp","screen":"primary","region":"full"}]}"#,
        liveWindows: validationPool,
        displays: dualDisplays
    )
    check("WS-E strict JSON validation returns nil when all actions are hallucinated", hallucinatedPlan == nil)

    // 6. QuickSwitcher intent detection & fuzzy search
    check("WS-E QuickSwitcher detects explicit '>' prefix even with app names",
          WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("> 左屏 Cursor 右屏 Chrome", matchedWindowCount: 2)
          && WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery("> 左屏 Cursor") == "左屏 Cursor")
    check("WS-E QuickSwitcher detects Chinese layout keywords when no direct window matched",
          WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("写代码布局", matchedWindowCount: 0)
          && WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("把浏览器放右屏", matchedWindowCount: 0)
          && WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("归位", matchedWindowCount: 0))
    check("WS-E QuickSwitcher keeps direct fuzzy window match intact when matchedWindowCount > 0 or no layout keyword",
          !WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("Cursor", matchedWindowCount: 1)
          && !WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("右屏", matchedWindowCount: 1)
          && !WorkspaceQuickSwitcherIntent.isNaturalLanguageLayoutQuery("foobar", matchedWindowCount: 0))
    let exactScore = WorkspaceQuickSwitcherIntent.fuzzyScore(query: "cursor", appName: "Cursor", title: "main.swift") ?? -1
    let subseqScore = WorkspaceQuickSwitcherIntent.fuzzyScore(query: "csr", appName: "Cursor", title: "main.swift") ?? -1
    check("WS-E QuickSwitcher fuzzyScore ranks exact/prefix higher than subsequence and rejects non-match",
          exactScore > subseqScore
          && subseqScore > 0
          && WorkspaceQuickSwitcherIntent.fuzzyScore(query: "zzzz", appName: "Cursor", title: "main.swift") == nil)

    // 7. 30-second manual override tracker
    let tracker = WorkspaceOverrideTracker(windowDurationSeconds: 30.0, tolerancePx: 48)
    let expectedRect = WMRect(x: 1512, y: 0, w: 2560, h: 1440)
    tracker.beginTracking(
        feature: "workspace_nl_layout",
        appliedAt: 1000.0,
        expectedFrames: ["win-chrome": expectedRect],
        appNamesByWindowId: ["win-chrome": "Google Chrome"]
    )
    let tick10 = tracker.evaluate(currentFrames: ["win-chrome": WMRect(x: 1520, y: 4, w: 2560, h: 1440)], now: 1010.0)
    let tick12Moved = tracker.evaluate(currentFrames: ["win-chrome": WMRect(x: 1800, y: 120, w: 1200, h: 900)], now: 1012.0)
    check("WS-E 30s override tracker ignores minor jitter and detects manual drag within 30s",
          tick10 == nil
          && tick12Moved == .overridden(feature: "workspace_nl_layout", movedAppName: "Google Chrome", withinSeconds: 12.0))

    tracker.beginTracking(
        feature: "workspace_scene_nudge",
        appliedAt: 2000.0,
        expectedFrames: ["win-cursor": WMRect(x: 0, y: 25, w: 1512, h: 957)],
        appNamesByWindowId: ["win-cursor": "Cursor"]
    )
    let tick31Retained = tracker.evaluate(currentFrames: ["win-cursor": WMRect(x: 0, y: 25, w: 1512, h: 957)], now: 2031.0)
    check("WS-E 30s override tracker reports retained after 30s without manual drag",
          tick31Retained == .retained(feature: "workspace_scene_nudge", elapsedSeconds: 31.0))

    // 8. QuickSwitcherSessionTracker: strict mutual exclusion between pick/NL-layout and cancelled telemetry
    let qs = QuickSwitcherSessionTracker()

    // Case A: Pick window -> subsequent resignKey / resignActive / Esc MUST NOT emit cancelled
    qs.beginSession(windowCount: 8)
    let pickedOnce = qs.markPicked()
    let pickedTwice = qs.markPicked()
    let pickDismiss = qs.dismiss(reason: .picked)
    let lateResignKey = qs.dismiss(reason: .resignKey)
    let lateResignActive = qs.dismiss(reason: .resignActive)
    check("WS-E QuickSwitcher pick emits no cancelled and suppresses duplicate picks and post-pick resigns",
          pickedOnce
          && !pickedTwice
          && pickDismiss.shouldClosePanel
          && !pickDismiss.shouldEmitCancelled
          && pickDismiss.outcome == .picked
          && !lateResignKey.shouldClosePanel
          && !lateResignKey.shouldEmitCancelled
          && !lateResignActive.shouldEmitCancelled)

    // Case B: NL layout succeeds -> resignKey during the 1.1s post-success banner MUST NOT emit cancelled
    qs.beginSession(windowCount: 5)
    let nlStarted = qs.beginNaturalLanguageLayout()
    let nlDoubleStart = qs.beginNaturalLanguageLayout()
    qs.finishNaturalLanguageLayout(succeeded: true)
    let resignAfterNLSuccess = qs.dismiss(reason: .resignKey)
    let autoDismissAfterResign = qs.dismiss(reason: .naturalLanguageAutoDismiss)
    check("WS-E QuickSwitcher NL layout success + resignKey during status banner NEVER emits cancelled",
          nlStarted
          && !nlDoubleStart
          && resignAfterNLSuccess.shouldClosePanel
          && !resignAfterNLSuccess.shouldEmitCancelled
          && resignAfterNLSuccess.outcome == .naturalLanguageExecuted
          && !autoDismissAfterResign.shouldClosePanel
          && !autoDismissAfterResign.shouldEmitCancelled)

    // Case C: NL layout resignKey while still in-flight MUST NOT emit cancelled
    qs.beginSession(windowCount: 4)
    _ = qs.beginNaturalLanguageLayout()
    let resignInFlight = qs.dismiss(reason: .resignActive)
    check("WS-E QuickSwitcher resignActive while NL layout is executing NEVER emits cancelled",
          resignInFlight.shouldClosePanel
          && !resignInFlight.shouldEmitCancelled)

    // Case D: NL layout fails -> user can still cancel cleanly once
    qs.beginSession(windowCount: 4)
    _ = qs.beginNaturalLanguageLayout()
    qs.finishNaturalLanguageLayout(succeeded: false)
    let cancelAfterFail = qs.dismiss(reason: .userEscape)
    let duplicateCancel = qs.dismiss(reason: .resignKey)
    check("WS-E QuickSwitcher NL layout failure returns to pending and allows single clean cancel",
          cancelAfterFail.shouldClosePanel
          && cancelAfterFail.shouldEmitCancelled
          && cancelAfterFail.windowCount == 4
          && cancelAfterFail.outcome == .cancelled
          && !duplicateCancel.shouldEmitCancelled)

    // Case E: Genuine Esc / hotkey toggle emits cancelled exactly once
    qs.beginSession(windowCount: 6)
    let genuineEsc = qs.dismiss(reason: .userEscape)
    let afterEscToggle = qs.dismiss(reason: .hotkeyToggle)
    check("WS-E QuickSwitcher genuine cancel emits cancelled once with accurate windowCount",
          genuineEsc.shouldClosePanel
          && genuineEsc.shouldEmitCancelled
          && genuineEsc.windowCount == 6
          && !afterEscToggle.shouldEmitCancelled)
}
