import Foundation
import FreeWindowNextCore

func runAutoTaskTaggerTests() {
    // 1. TaskSegmentSnapshot sanitization & keyword extraction
    let rawTitles = [
        "Cursor - /Users/danneel/src/freewindow-next/CameraPostureService.swift - 摄像头功耗优化",
        "Chrome - https://internal.corp/secret?token=sk-secret9876543210abc - 文档评审",
        "Mail - Bearer eyJhbGciOiJIUzI1NiJ9.abcdef123456 user@example.com 订单 13800138000",
        "New Tab",
        "摄像头功耗优化",
    ]
    let snapshot = TaskSegmentSnapshot.fromRawWindowTitles(
        appSeconds: ["Cursor": 1800, "https://evil.com/path": 300, "Terminal": 0],
        rawWindowTitles: rawTitles,
        durationSeconds: 2100
    )
    let promptSummary = snapshot.sanitizedPromptSummary()
    check("AutoTaskTagger snapshot redacts secrets, URLs, emails, home paths & long digits",
          !promptSummary.contains("sk-secret9876543210abc")
          && !promptSummary.contains("danneel")
          && !promptSummary.contains("https://")
          && !promptSummary.contains("user@example.com")
          && !promptSummary.contains("13800138000")
          && !promptSummary.contains("eyJhbGciOiJIUzI1NiJ9")
          && promptSummary.contains("摄像头功耗优化")
          && promptSummary.contains("文档评审")
          && snapshot.appSeconds["Terminal"] == nil)

    // Deduplication check
    let dupCount = snapshot.windowTitleKeywords.filter { $0 == "摄像头功耗优化" }.count
    check("AutoTaskTagger deduplicates extracted window title keywords", dupCount == 1)

    // 2. OpenAIRequestBuilder reuse & hy4 no_think
    let hy4Payload = AutoTaskTagger.buildTagRequestPayload(snapshot: snapshot, model: "hy4")
    let hy4FlashPayload = AutoTaskTagger.buildTagRequestPayload(snapshot: snapshot, model: "tokenhub#hy4-flash")
    let gptPayload = AutoTaskTagger.buildTagRequestPayload(snapshot: snapshot, model: "gpt-4o-mini")
    check("AutoTaskTagger buildTagRequestPayload attaches reasoning_effort=no_think for hy4 models",
          (hy4Payload["reasoning_effort"] as? String) == "no_think"
          && (hy4FlashPayload["reasoning_effort"] as? String) == "no_think"
          && gptPayload["reasoning_effort"] == nil)

    // 3. AI response parsing (clean, quoted/prefixed, over-long, generic/empty, JSON)
    check("AutoTaskTagger parses clean Chinese tag",
          AutoTaskTagger.parseTagResponse("摄像头功耗优化", fallback: "代码开发调试") == "摄像头功耗优化")
    check("AutoTaskTagger strips prefix, quotes, markdown and trailing explanation",
          AutoTaskTagger.parseTagResponse("任务标签：**「文档评审」**。\n第二行说明", fallback: "代码开发调试") == "文档评审")
    let longParsed = AutoTaskTagger.parseTagResponse("跨天个人节律记忆与夜间复盘系统全面重构优化", fallback: "代码开发调试")
    check("AutoTaskTagger truncates over-long tag to <= 12 characters",
          longParsed.count <= AutoTaskTagger.maxTagLength && longParsed.count >= 2)
    check("AutoTaskTagger falls back on empty or generic placeholder response",
          AutoTaskTagger.parseTagResponse("", fallback: "代码开发调试") == "代码开发调试"
          && AutoTaskTagger.parseTagResponse("常规专注", fallback: "文档评审") == "文档评审"
          && AutoTaskTagger.parseTagResponse("无", fallback: "终端脚本调试") == "终端脚本调试")

    let sampleCompletionJSON = Data("""
    {"choices":[{"message":{"content":"「双屏排布调试」"}}]}
    """.utf8)
    check("AutoTaskTagger parses OpenAI chat completion JSON payload",
          AutoTaskTagger.parseTagFromCompletionJSON(sampleCompletionJSON, fallback: "代码开发调试") == "双屏排布调试")

    // 4. Local heuristic fallback coverage (never empty, always <= 12 chars)
    let cameraSnap = TaskSegmentSnapshot(
        appSeconds: ["Cursor": 1800],
        windowTitleKeywords: ["摄像头功耗优化"],
        durationSeconds: 1800
    )
    let reviewSnap = TaskSegmentSnapshot(
        appSeconds: ["Google Chrome": 1200],
        windowTitleKeywords: ["PRD 文档评审"],
        durationSeconds: 1200
    )
    let ideSnap = TaskSegmentSnapshot(
        appSeconds: ["Xcode": 2400],
        windowTitleKeywords: ["FreeWindow"],
        durationSeconds: 2400
    )
    let emptySnap = TaskSegmentSnapshot(appSeconds: [:], windowTitleKeywords: [], durationSeconds: 0)

    let hCam = AutoTaskTagger.heuristicTag(for: cameraSnap)
    let hRev = AutoTaskTagger.heuristicTag(for: reviewSnap)
    let hIde = AutoTaskTagger.heuristicTag(for: ideSnap)
    let hEmpty = AutoTaskTagger.heuristicTag(for: emptySnap)
    check("AutoTaskTagger heuristic produces accurate <=12-char tags and never returns empty",
          hCam == "摄像头功耗优化"
          && hRev == "文档评审"
          && hIde == "FreeWindow开发"
          && !hEmpty.isEmpty && hEmpty.count <= AutoTaskTagger.maxTagLength)

    // 5. Async fallback when no API key is configured
    let sem = DispatchSemaphore(value: 0)
    var asyncResult: AutoTaskTagResult?
    AutoTaskTagger.tagSegment(
        snapshot: cameraSnap,
        baseURL: "https://tokenlink.woa.com/openapi/v1",
        model: "hy4",
        apiKey: nil,
        timeoutSeconds: 8.0,
        callbackQueue: DispatchQueue.global(qos: .userInitiated)
    ) { res in
        asyncResult = res
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 2.0)
    check("AutoTaskTagger async tagSegment falls back cleanly without API key",
          asyncResult != nil
          && asyncResult!.usedAI == false
          && asyncResult!.source == "heuristic"
          && asyncResult!.errorKind == "no_api_key"
          && asyncResult!.tag == "摄像头功耗优化"
          && asyncResult!.telemetryPayload()["feature"] == "auto_task_tagger")

    // 6. RhythmMemoryStore daily once-per-day morningTipForToday deduplication & telemetry
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("fw-rhythm-test-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpDir.path)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let memURL = tmpDir.appendingPathComponent("rhythm-memory.json")
    let stateURL = tmpDir.appendingPathComponent("rhythm-memory-state.json")
    let tz = TimeZone(identifier: "Asia/Shanghai")!

    let storeMissing = RhythmMemoryStore(memoryURL: memURL, stateURL: stateURL, timeZone: tz)
    check("RhythmMemoryStore returns nil when rhythm-memory.json is absent",
          storeMissing.morningTipForToday(date: Date()) == nil)

    let memoryJSON = """
    {
      "schema_version": 1,
      "generated_at": "2026-12-25T21:35:00+08:00",
      "window_days": 14,
      "days_analyzed": 7,
      "morning_tip": "上午9-11点留给深度开发，14-16点先静音IM降低切屏打断。",
      "target_high_interrupt_hours": [14, 15],
      "best_focus_hours": [9, 10],
      "posture_risk_hours": [17, 18],
      "top_interrupt_sources": [{"source": "mic_sustained", "count": 6, "peak_hours": [14, 15]}],
      "project_time_bill": [{"tag": "摄像头功耗优化", "minutes": 180.0, "sessions": 4, "share_pct": 60.0}],
      "used_ai": true
    }
    """
    try! memoryJSON.write(to: memURL, atomically: true, encoding: .utf8)

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let day1Morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9, minute: 15))!
    let day1Afternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15, minute: 30))!
    let day2Morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 9, minute: 5))!

    let store1 = RhythmMemoryStore(memoryURL: memURL, stateURL: stateURL, timeZone: tz)
    let firstDelivery = store1.morningTipForToday(date: day1Morning)
    let secondDeliverySameInstance = store1.morningTipForToday(date: day1Afternoon)

    // Cross-restart deduplication with a fresh store instance pointing to the same state file
    let store2 = RhythmMemoryStore(memoryURL: memURL, stateURL: stateURL, timeZone: tz)
    let secondDeliveryFreshInstance = store2.morningTipForToday(date: day1Afternoon)
    let shownOnDay1 = store2.hasShownMorningTip(for: day1Afternoon)
    let nextDayDelivery = store2.morningTipForToday(date: day2Morning)
    let shownOnDay2 = store2.hasShownMorningTip(for: day2Morning)

    let stateMode = (try? FileManager.default.attributesOfItem(atPath: stateURL.path)[.posixPermissions] as? Int) ?? 0
    let dirMode = (try? FileManager.default.attributesOfItem(atPath: tmpDir.path)[.posixPermissions] as? Int) ?? 0

    check("RhythmMemoryStore delivers morning_tip once on first work start with morning_rhythm_tip telemetry",
          firstDelivery != nil
          && firstDelivery!.dayKey == "2026-12-26"
          && firstDelivery!.tip.contains("上午9-11点")
          && firstDelivery!.targetHighInterruptHours == [14, 15]
          && firstDelivery!.telemetryEvent == "feature_exposed"
          && firstDelivery!.telemetryPayload["feature"] == "morning_rhythm_tip"
          && firstDelivery!.telemetryPayload["target_high_interrupt_hours"] == "14,15"
          && firstDelivery!.telemetryPayload["best_focus_hours"] == "9,10")
    check("RhythmMemoryStore deduplicates same-day calls both in-memory and across restarts (0600 state)",
          secondDeliverySameInstance == nil
          && secondDeliveryFreshInstance == nil
          && shownOnDay1
          && (stateMode & 0o777) == 0o600
          && (dirMode & 0o777) == 0o755)
    check("RhythmMemoryStore delivers again on next calendar day",
          nextDayDelivery != nil && nextDayDelivery!.dayKey == "2026-12-27" && shownOnDay2)

    // 7. MidFocusAutoTagScheduler: 600s first trigger, re-entrancy lock, +900s periodic refresh, segment rotation, manual tag protection
    let scheduler = MidFocusAutoTagScheduler(initialSegmentID: "seg-alpha-01")
    check("MidFocusAutoTagScheduler stays idle below 600s or when not in active work",
          scheduler.tryBeginMidFocusTagging(workElapsed: 599, isActiveWorkPhase: true) == nil
          && scheduler.tryBeginMidFocusTagging(workElapsed: 700, isActiveWorkPhase: false) == nil)

    let t1 = scheduler.tryBeginMidFocusTagging(workElapsed: 600, isActiveWorkPhase: true)
    let concurrentDup = scheduler.tryBeginMidFocusTagging(workElapsed: 1600, isActiveWorkPhase: true)
    check("MidFocusAutoTagScheduler fires first mid_focus_periodic ticket at 600s and blocks re-entrant calls while in flight",
          t1 != nil
          && t1?.segmentID == "seg-alpha-01"
          && t1?.isInterim == true
          && t1?.trigger == "mid_focus_periodic"
          && t1?.elapsedSeconds == 600
          && scheduler.isInterimInFlight
          && concurrentDup == nil)

    scheduler.finishTagging(ticket: t1!)
    check("MidFocusAutoTagScheduler enforces 900s refresh interval after previous interim finishes",
          !scheduler.isInterimInFlight
          && scheduler.tryBeginMidFocusTagging(workElapsed: 1499, isActiveWorkPhase: true) == nil)

    let t2 = scheduler.tryBeginMidFocusTagging(workElapsed: 1500, isActiveWorkPhase: true)
    check("MidFocusAutoTagScheduler triggers silent refresh at +900s (1500s) on the same segmentID",
          t2 != nil
          && t2?.segmentID == "seg-alpha-01"
          && t2?.isInterim == true
          && t2?.generation == t1?.generation)
    let finalTicket = scheduler.beginFinalSegmentTagging(durationSeconds: 2700, trigger: "break_started")
    check("MidFocusAutoTagScheduler final ticket shares segmentID with isInterim=false",
          finalTicket.segmentID == "seg-alpha-01"
          && finalTicket.isInterim == false
          && finalTicket.trigger == "break_started")

    let nextSeg = scheduler.resetForNewSegment()
    check("MidFocusAutoTagScheduler segment rotation mints new segmentID, increments generation, and invalidates stale interim ticket",
          nextSeg != "seg-alpha-01"
          && !scheduler.isCurrentGeneration(t2!.generation)
          && !scheduler.isInterimInFlight)

    // Payload carries segment_id, is_interim, and trigger
    let midSnap = TaskSegmentSnapshot(
        appSeconds: ["Cursor": 600],
        windowTitleKeywords: ["QuickSwitcherPanel"],
        durationSeconds: 600
    )
    let interimPayload = AutoTaskTagResult(
        tag: "窗口布局开发",
        usedAI: true,
        source: "ai",
        latencyMs: 320,
        httpStatus: 200,
        model: "hy4"
    ).logPayload(
        for: midSnap,
        segmentID: t1!.segmentID,
        isInterim: t1!.isInterim,
        trigger: t1!.trigger
    )
    check("AutoTaskTagResult.logPayload includes segment_id, is_interim, and trigger when supplied",
          interimPayload["segment_id"] == "seg-alpha-01"
          && interimPayload["is_interim"] == "true"
          && interimPayload["trigger"] == "mid_focus_periodic")

    // Manual tag protection rules
    check("MidFocusAutoTagScheduler auto-adopts from default tag or prior auto tag, but NEVER overwrites manual user tag",
          MidFocusAutoTagScheduler.shouldAutoAdoptTag(currentTag: "常规专注", lastAutoAdoptedTag: nil, newTag: "窗口布局开发")
          && MidFocusAutoTagScheduler.shouldAutoAdoptTag(currentTag: "窗口布局开发", lastAutoAdoptedTag: "窗口布局开发", newTag: "文档评审")
          && !MidFocusAutoTagScheduler.shouldAutoAdoptTag(currentTag: "Q4评审准备", lastAutoAdoptedTag: nil, newTag: "窗口布局开发")
          && !MidFocusAutoTagScheduler.shouldAutoAdoptTag(currentTag: "Q4评审准备", lastAutoAdoptedTag: "窗口布局开发", newTag: "文档评审")
          && !MidFocusAutoTagScheduler.canRefreshAutoTag(currentTag: "Q4评审准备", lastAutoAdoptedTag: "窗口布局开发"))

    // 8. Persisted lastAutoTaskTag across restarts & manual override protection
    let cfgURL = tmpDir.appendingPathComponent("next-config-autotag.json")
    let legacyAutoTagJSON = """
    {
      "openAIBaseURL": "https://tokenlink.woa.com/openapi/v1",
      "openAIModel": "hy4",
      "workMinutes": 45,
      "shortBreakMinutes": 5,
      "longBreakMinutes": 15,
      "currentTaskTag": "旧手动标签"
    }
    """
    try! Data(legacyAutoTagJSON.utf8).write(to: cfgURL)
    let decodedLegacyCfg = AppConfigStore.load(from: cfgURL)
    check("AppConfig without lastAutoTaskTag decodes cleanly to nil and protects existing tag",
          decodedLegacyCfg.lastAutoTaskTag == nil
          && decodedLegacyCfg.effectiveLastAutoTaskTag == nil
          && !MidFocusAutoTagScheduler.canRefreshAutoTag(config: decodedLegacyCfg))

    // Simulate AutoTaskTagger adopting "班车分工对齐" and persisting lastAutoTaskTag
    _ = try! AppConfigStore.update(at: cfgURL) { cfg in
        cfg.currentTaskTag = "班车分工对齐"
        cfg.lastAutoTaskTag = "班车分工对齐"
    }
    // Simulated restart: fresh AppConfigStore.load with nil in-memory lastAutoTagInfo
    let reloadedAfterRestart = AppConfigStore.load(from: cfgURL)
    let restoredAutoTag = MidFocusAutoTagScheduler.restoredAutoAdoptedTag(from: reloadedAfterRestart)
    let cfgMode = (try? FileManager.default.attributesOfItem(atPath: cfgURL.path)[.posixPermissions] as? Int) ?? 0
    check("Restart restores lastAutoTaskTag when matching currentTaskTag so auto-tagging refreshes seamlessly (0600)",
          (cfgMode & 0o777) == 0o600
          && reloadedAfterRestart.lastAutoTaskTag == "班车分工对齐"
          && restoredAutoTag == "班车分工对齐"
          && MidFocusAutoTagScheduler.canRefreshAutoTag(config: reloadedAfterRestart, inMemoryLastAutoTag: nil)
          && MidFocusAutoTagScheduler.shouldAutoAdoptTag(
              currentTag: reloadedAfterRestart.currentTaskTag,
              lastAutoAdoptedTag: restoredAutoTag,
              newTag: "核心接口联调"
          )
          && !MidFocusAutoTagScheduler.canRefreshAutoTag(
              config: reloadedAfterRestart,
              inMemoryLastAutoTag: restoredAutoTag,
              hasLockedCycleIntention: true
          ))

    // Editing unrelated preferences preserves lastAutoTaskTag
    var prefNoTagChange = reloadedAfterRestart
    prefNoTagChange.workMinutes = 50
    let afterUnrelatedPref = try! AppConfigStore.savePreferences(from: prefNoTagChange, trimmedAPIKey: "", at: cfgURL)
    check("Saving unrelated Preferences fields preserves persisted lastAutoTaskTag",
          afterUnrelatedPref.workMinutes == 50
          && afterUnrelatedPref.lastAutoTaskTag == "班车分工对齐"
          && MidFocusAutoTagScheduler.canRefreshAutoTag(config: afterUnrelatedPref))

    // Manually changing currentTaskTag via Preferences clears lastAutoTaskTag -> protected across restart
    var prefManualTag = afterUnrelatedPref
    prefManualTag.currentTaskTag = "季度评审筹备"
    _ = try! AppConfigStore.savePreferences(from: prefManualTag, trimmedAPIKey: "", at: cfgURL)
    let reloadedManualPref = AppConfigStore.load(from: cfgURL)
    check("Manual tag change in Preferences clears lastAutoTaskTag and protects manual tag across restart",
          reloadedManualPref.currentTaskTag == "季度评审筹备"
          && reloadedManualPref.lastAutoTaskTag == nil
          && MidFocusAutoTagScheduler.restoredAutoAdoptedTag(from: reloadedManualPref) == nil
          && !MidFocusAutoTagScheduler.canRefreshAutoTag(config: reloadedManualPref)
          && !MidFocusAutoTagScheduler.shouldAutoAdoptTag(
              currentTag: reloadedManualPref.currentTaskTag,
              lastAutoAdoptedTag: reloadedManualPref.effectiveLastAutoTaskTag,
              newTag: "自动覆盖尝试"
          ))

    // Mismatched persisted lastAutoTaskTag != currentTaskTag is never trusted as auto-tag
    _ = try! AppConfigStore.update(at: cfgURL) { cfg in
        cfg.currentTaskTag = "外部手改标签"
        cfg.lastAutoTaskTag = "班车分工对齐"
    }
    let reloadedMismatch = AppConfigStore.load(from: cfgURL)
    check("Mismatched lastAutoTaskTag != currentTaskTag is ignored and preserves manual protection",
          reloadedMismatch.effectiveLastAutoTaskTag == nil
          && !MidFocusAutoTagScheduler.canRefreshAutoTag(config: reloadedMismatch))
}
