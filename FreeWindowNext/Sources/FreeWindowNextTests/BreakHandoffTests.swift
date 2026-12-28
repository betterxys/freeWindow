import Foundation
import FreeWindowNextCore

func runBreakHandoffTests() {
    // --- 1. Context Sanitization (window titles, optional notes, prompt payload) ---
    let dirtyTitle = "BreakOverlayManager.swift — /Users/danneel/src/freewindow-next https://internal.corp/pr/42?token=abc999 sk-liveSecretKey1234567890 dev@corp.com 10.20.30.40"
    let cleanTitle = BreakContextSanitizer.sanitizeWindowTitle(dirtyTitle, maxLength: 140)
    check("Handoff sanitizer redacts sk- keys, URLs, emails, IPs, and /Users/<name> paths in window titles",
          !cleanTitle.contains("sk-liveSecretKey1234567890")
          && !cleanTitle.contains("https://internal.corp")
          && !cleanTitle.contains("dev@corp.com")
          && !cleanTitle.contains("10.20.30.40")
          && !cleanTitle.contains("/Users/danneel")
          && cleanTitle.contains("[REDACTED]")
          && cleanTitle.contains("[URL]")
          && cleanTitle.contains("[EMAIL]")
          && cleanTitle.contains("[IP]")
          && cleanTitle.contains("~/src/freewindow-next"))

    let bearerTitle = "Auth header Bearer eyJhbGciOiJIUzI1NiJ9.secret.sig api_key=topsecret999 deadbeef0123456789abcdef0123456789abcdef"
    let cleanBearer = BreakContextSanitizer.sanitizeWindowTitle(bearerTitle, maxLength: 160)
    check("Handoff sanitizer redacts Bearer tokens, key=value secrets, and long hex tokens",
          !cleanBearer.contains("eyJhbGciOiJIUzI1NiJ9")
          && !cleanBearer.contains("topsecret999")
          && !cleanBearer.contains("deadbeef0123456789abcdef0123456789abcdef")
          && cleanBearer.contains("[REDACTED]"))

    check("Handoff sanitizer treats nil and whitespace-only optional user notes as nil (zero-friction)",
          BreakContextSanitizer.sanitizeOptionalNote(nil) == nil
          && BreakContextSanitizer.sanitizeOptionalNote("   \n\t  ") == nil)

    let dirtyNote = BreakContextSanitizer.sanitizeOptionalNote("回来改 sk-mysecret9876543210 并通知 alice@example.com")
    check("Handoff sanitizer redacts sensitive tokens inside optionalUserNote",
          dirtyNote != nil
          && !dirtyNote!.contains("sk-mysecret9876543210")
          && !dirtyNote!.contains("alice@example.com")
          && dirtyNote!.contains("[REDACTED]")
          && dirtyNote!.contains("[EMAIL]"))

    let rawSnap = PreBreakContextSnapshot(
        primaryAppName: "Cursor",
        primaryBundleID: "com.todesktop.230313mzl4w4u92",
        windowTitle: "BreakContextHandoff.swift — Cursor",
        recentAppTrail: [
            AppTrailEntry(appName: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", durationSeconds: 210),
            AppTrailEntry(appName: "Safari", bundleID: "com.apple.Safari", durationSeconds: 90)
        ],
        taskTag: "AI上下文接续开发",
        optionalUserNote: nil
    )
    let promptPayload = rawSnap.sanitizedPromptPayload()
    check("Handoff sanitizedPromptPayload includes app, stripped title, trail, and task tag cleanly",
          promptPayload.contains("Cursor")
          && promptPayload.contains("BreakContextHandoff.swift")
          && !promptPayload.contains("BreakContextHandoff.swift — Cursor")
          && promptPayload.contains("Safari")
          && promptPayload.contains("AI上下文接续开发"))

    // --- 2. OpenAIChatRequestBuilder integration (hy4 no_think + non-hy4) ---
    let hy4Body = BreakContextHandoffService.buildRequestBody(snapshot: rawSnap, model: "hy4.1-flash")
    let hy4PrefixedBody = BreakContextHandoffService.buildRequestBody(snapshot: rawSnap, model: "tokenhub#hy4")
    let gptBody = BreakContextHandoffService.buildRequestBody(snapshot: rawSnap, model: "gpt-4o-mini")
    check("Handoff request builder reuses OpenAIChatRequestBuilder and injects no_think for hy4* models",
          (hy4Body["reasoning_effort"] as? String) == "no_think"
          && (hy4PrefixedBody["reasoning_effort"] as? String) == "no_think"
          && gptBody["reasoning_effort"] == nil)

    // --- 3. AI Refinement Parsing (JSON, fenced JSON, plain text, invalid) ---
    let jsonResp = """
    {"choices":[{"message":{"content":"{\\"headline\\":\\"休息前你在 Cursor 写 BreakContextHandoff.swift，回来继续补齐单测\\"}"}}]}
    """.data(using: .utf8)!
    let parsedJSON = BreakContextHandoffService.parseAIHeadline(from: jsonResp, snapshot: rawSnap)
    check("Handoff AI parser extracts headline from standard JSON content",
          parsedJSON == "休息前你在 Cursor 写 BreakContextHandoff.swift，回来继续补齐单测")

    let fencedResp = """
    ```json
    {"headline": "休息前你在处理上下文接续模块，回来接着验证桌宠卡片"}
    ```
    """
    let parsedFenced = BreakContextHandoffService.parseAIHeadline(fromRawContent: fencedResp, snapshot: rawSnap)
    check("Handoff AI parser extracts headline from markdown-fenced JSON",
          parsedFenced == "休息前你在处理上下文接续模块，回来接着验证桌宠卡片")

    let plainResp = "接续提示：「休息前你在改 BreakContextHandoff，回来直接跑单测」"
    let parsedPlain = BreakContextHandoffService.parseAIHeadline(fromRawContent: plainResp, snapshot: rawSnap)
    check("Handoff AI parser cleans prefixes and quotes on plain-text model output",
          parsedPlain == "「休息前你在改 BreakContextHandoff，回来直接跑单测」")

    let emptyResp = """
    {"choices":[{"message":{"content":"   "}}]}
    """.data(using: .utf8)!
    check("Handoff AI parser rejects empty or malformed responses cleanly",
          BreakContextHandoffService.parseAIHeadline(from: emptyResp, snapshot: rawSnap) == nil
          && BreakContextHandoffService.parseAIHeadline(from: Data("not-json".utf8), snapshot: rawSnap) == nil)

    // --- 4. Async AI Success, Hard <=8s Timeout Clamp, and Offline/Timeout Local Fallback ---
    var observedTimeout: TimeInterval = 0
    var observedHasNoThink = false
    let successService = BreakContextHandoffService(transport: { req, timeout, completion in
        observedTimeout = timeout
        if let bodyData = req.httpBody,
           let obj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
           (obj["reasoning_effort"] as? String) == "no_think" {
            observedHasNoThink = true
        }
        let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)
        completion(jsonResp, http, nil)
    })
    let hyConfig = AppConfig(openAIBaseURL: "https://tokenlink.woa.com/openapi/v1", openAIModel: "hy4", openAIApiKey: "sk-mock-key-123456")
    var successResult: HandoffRefinementResult?
    successService.refineCard(snapshot: rawSnap, config: hyConfig, timeoutSeconds: 30.0) { res in
        successResult = res
    }
    check("Handoff service refines via AI with hy4 no_think and clamps timeout to <= 8s",
          successResult != nil
          && successResult!.usedAI
          && successResult!.errorKind == nil
          && successResult!.card.targetBundleID == "com.todesktop.230313mzl4w4u92"
          && successResult!.card.headline.contains("BreakContextHandoff.swift")
          && observedTimeout == 8.0
          && observedHasNoThink)

    let timeoutService = BreakContextHandoffService(transport: { _, _, completion in
        completion(nil, nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
    })
    var timeoutResult: HandoffRefinementResult?
    timeoutService.refineCard(snapshot: rawSnap, config: hyConfig) { res in
        timeoutResult = res
    }
    check("Handoff service gracefully falls back to local template on timeout",
          timeoutResult != nil
          && !timeoutResult!.usedAI
          && timeoutResult!.errorKind == "timeout"
          && timeoutResult!.card.headline.contains("Cursor")
          && timeoutResult!.card.headline.contains("BreakContextHandoff.swift"))

    let noKeyCfg = AppConfig(openAIBaseURL: "https://tokenlink.woa.com/openapi/v1", openAIModel: "hy4", openAIApiKey: nil)
    let noKeyService = BreakContextHandoffService(envKeyProvider: { nil }) { _, _, completion in
        completion(nil, nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
    }
    var noKeyResult: HandoffRefinementResult?
    noKeyService.refineCard(snapshot: rawSnap, config: noKeyCfg, apiKey: nil) { res in
        noKeyResult = res
    }
    check("Handoff service falls back immediately with no_api_key when API key is missing",
          noKeyResult != nil
          && !noKeyResult!.usedAI
          && noKeyResult!.errorKind == "no_api_key"
          && !noKeyResult!.card.headline.isEmpty)

    // --- 5. Local Fallback Template Quality Across Context Shapes ---
    let tagOnlySnap = PreBreakContextSnapshot(
        primaryAppName: "Xcode",
        primaryBundleID: "com.apple.dt.Xcode",
        windowTitle: "",
        taskTag: "性能调优"
    )
    let tagOnlyCard = BreakContextHandoffService.buildLocalFallbackCard(from: tagOnlySnap)
    check("Handoff local fallback uses task tag when window title is absent",
          !tagOnlyCard.usedAI
          && tagOnlyCard.headline.contains("Xcode")
          && tagOnlyCard.headline.contains("性能调优"))

    let trailOnlySnap = PreBreakContextSnapshot(
        primaryAppName: "Cursor",
        primaryBundleID: "com.todesktop.230313mzl4w4u92",
        windowTitle: nil,
        recentAppTrail: [
            AppTrailEntry(appName: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", durationSeconds: 200),
            AppTrailEntry(appName: "Terminal", bundleID: "com.apple.Terminal", durationSeconds: 100)
        ],
        taskTag: "常规专注"
    )
    let trailCard = BreakContextHandoffService.buildLocalFallbackCard(from: trailOnlySnap)
    check("Handoff local fallback leverages recent app trail when title and custom tag are absent",
          trailCard.headline.contains("Cursor") && trailCard.headline.contains("Terminal"))

    let emptySnap = PreBreakContextSnapshot(primaryAppName: "", primaryBundleID: "")
    let emptyCard = BreakContextHandoffService.buildLocalFallbackCard(from: emptySnap)
    check("Handoff local fallback handles completely empty context without crashing",
          !emptyCard.headline.isEmpty && emptyCard.targetBundleID.isEmpty)

    // --- 6. Optional User Note Priority (Local, AI-override guard, and Mid-Break Race) ---
    let notedSnap = rawSnap.withOptionalUserNote("先修第42行空指针并提交PR")
    let notedLocal = BreakContextHandoffService.buildLocalFallbackCard(from: notedSnap)
    check("Handoff optional user note takes top priority in local fallback",
          notedLocal.usedUserNote
          && notedLocal.headline.contains("先修第42行空指针并提交PR"))

    // Even if LLM ignores the user's memo, parser enforces user note priority
    let ignoringMemoAI = """
    {"choices":[{"message":{"content":"{\\"headline\\":\\"休息前你在看 Cursor，回来继续编码\\"}"}}]}
    """.data(using: .utf8)!
    let enforcedHeadline = BreakContextHandoffService.parseAIHeadline(from: ignoringMemoAI, snapshot: notedSnap)
    check("Handoff AI parser enforces optional user note priority if LLM omits user memo",
          enforcedHeadline != nil && enforcedHeadline!.contains("先修第42行空指针并提交PR"))

    // Mid-break session race: AI finishes first without note, then user types note on break overlay
    let sessionService = BreakContextHandoffService(transport: { req, _, completion in
        let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)
        completion(jsonResp, http, nil)
    })
    sessionService.beginBreakSession(snapshot: rawSnap, config: hyConfig)
    sessionService.updateOptionalUserNote("回来看一下 CI 日志再合并")
    let resumedAfterLateNote = sessionService.finalizeCardForResume()
    check("Handoff mid-break optional note supersedes earlier note-less AI result on resume",
          resumedAfterLateNote != nil
          && resumedAfterLateNote!.usedUserNote
          && resumedAfterLateNote!.headline.contains("回来看一下 CI 日志再合并"))

    // Clearing the optional note gracefully falls back cleanly without stale memo text
    sessionService.updateOptionalUserNote("   ")
    let resumedAfterClear = sessionService.finalizeCardForResume()
    check("Handoff clearing optional note removes user memo cleanly",
          resumedAfterClear != nil
          && !resumedAfterClear!.usedUserNote
          && !resumedAfterClear!.headline.contains("CI 日志"))

    // --- 7. HandoffOutcomeTracker: 20s Return Acceptance & Telemetry Schema ---
    let baseCard = ResumeHandoffCard(
        headline: "休息前你在 Cursor 处理「BreakContextHandoff.swift」，回来直接接着做",
        targetAppName: "Cursor",
        targetBundleID: "com.todesktop.230313mzl4w4u92",
        usedAI: true,
        usedUserNote: false,
        sourceTaskTag: "编码"
    )

    // Case A: Clicked card within 20s -> feature_acted (single-shot idempotent)
    let clickTracker = HandoffOutcomeTracker(returnWindowSeconds: 20.0)
    let expEv = clickTracker.beginTracking(card: baseCard, now: 1000.0)
    let clickEv = clickTracker.recordCardClicked(now: 1005.5)
    let dupAfterClick = clickTracker.observeFrontmostApp(bundleID: "com.todesktop.230313mzl4w4u92", now: 1006.0)
    let dupTimeoutAfterClick = clickTracker.evaluateTimeout(now: 1030.0)
    check("HandoffOutcomeTracker emits feature_exposed and single-shot feature_acted on card click <= 20s",
          expEv.event == "feature_exposed"
          && expEv.payload["feature"] == "break_context_handoff"
          && clickEv?.event == "feature_acted"
          && clickEv?.payload["feature"] == "break_context_handoff"
          && clickEv?.payload["action"] == "card_clicked"
          && clickEv?.payload["latency_s"] == "5.5"
          && dupAfterClick == nil
          && dupTimeoutAfterClick == nil
          && !clickTracker.isTracking)

    // Case B: Natural return to targetBundleID within 20s (ignoring unrelated app & self app first) -> feature_acted
    let naturalTracker = HandoffOutcomeTracker(returnWindowSeconds: 20.0)
    _ = naturalTracker.beginTracking(card: baseCard, now: 2000.0)
    let selfEv = naturalTracker.observeFrontmostApp(bundleID: "com.freewindow.next", now: 2002.0)
    let otherEv = naturalTracker.observeFrontmostApp(bundleID: "com.apple.Safari", now: 2008.0)
    let returnEv = naturalTracker.observeFrontmostApp(bundleID: "com.todesktop.230313mzl4w4u92", now: 2020.0) // exact 20.0s boundary
    check("HandoffOutcomeTracker detects natural return to targetBundleID within 20s boundary as feature_acted",
          selfEv == nil
          && otherEv == nil
          && returnEv?.event == "feature_acted"
          && returnEv?.payload["feature"] == "break_context_handoff"
          && returnEv?.payload["action"] == "natural_return_to_target_app"
          && returnEv?.payload["latency_s"] == "20.0")

    // Case C: Returning to targetBundleID AFTER 20s (>20s) -> feature_ignored (timeout)
    let timeoutTracker = HandoffOutcomeTracker(returnWindowSeconds: 20.0)
    _ = timeoutTracker.beginTracking(card: baseCard, now: 3000.0)
    let lateReturnEv = timeoutTracker.observeFrontmostApp(bundleID: "com.todesktop.230313mzl4w4u92", now: 3020.5)
    check("HandoffOutcomeTracker marks return after >20s as feature_ignored(timeout)",
          lateReturnEv?.event == "feature_ignored"
          && lateReturnEv?.payload["feature"] == "break_context_handoff"
          && lateReturnEv?.payload["reason"] == "timeout")

    // Case D: Explicit dismiss vs 45s auto-fade -> feature_ignored
    let dismissTracker = HandoffOutcomeTracker(returnWindowSeconds: 20.0)
    _ = dismissTracker.beginTracking(card: baseCard, now: 4000.0)
    let dismissEv = dismissTracker.recordIgnored(reason: "dismissed", now: 4004.0)
    check("HandoffOutcomeTracker marks explicit card close as feature_ignored(dismissed)",
          dismissEv?.event == "feature_ignored"
          && dismissEv?.payload["reason"] == "dismissed")

    let fadeTracker = HandoffOutcomeTracker(returnWindowSeconds: 20.0)
    _ = fadeTracker.beginTracking(card: baseCard, now: 5000.0)
    let fadeEv = fadeTracker.recordIgnored(reason: "auto_faded", now: 5045.0)
    check("HandoffOutcomeTracker marks 45s auto-fade without return as feature_ignored(auto_faded)",
          fadeEv?.event == "feature_ignored"
          && fadeEv?.payload["reason"] == "auto_faded")

    // Case E: End-to-end JSONL telemetry write verification via EventLogger
    let handoffLogDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("fw-handoff-telemetry-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: handoffLogDir) }
    let handoffLogger = EventLogger(logsDirectory: handoffLogDir)
    let loggedEvents = [expEv, clickEv!].compactMap { $0 }
    for ev in loggedEvents {
        ev.write(to: handoffLogger, taskTag: baseCard.sourceTaskTag)
    }
    let written = (try? String(contentsOf: handoffLogger.logFileURL(), encoding: .utf8)) ?? ""
    check("HandoffTelemetryEvent writes compliant break_context_handoff JSONL records",
          written.contains("\"event\":\"feature_exposed\"")
          && written.contains("\"event\":\"feature_acted\"")
          && written.contains("\"feature\":\"break_context_handoff\""))
}
