import Foundation
import FreeWindowNextCore

func runProactivityFixesTests() {
    print("=== Running Proactivity Fixes Tests (4 Fixes) ===")

    // ------------------------------------------------------------------
    // Fix 1a: DirectHTTPPolicy / DirectHTTPErrorClassifier / DirectHTTPTransport
    // ------------------------------------------------------------------
    let timeoutErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
    let timeoutCls = DirectHTTPErrorClassifier.classify(timeoutErr)
    check("Fix1a: timedOut classifies to timeout + timedOut",
          timeoutCls.errorKind == "timeout" && timeoutCls.urlErrorCode == "timedOut" && timeoutCls.telemetryCode == "timedOut")

    let dnsErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, userInfo: nil)
    let dnsCls = DirectHTTPErrorClassifier.classify(dnsErr)
    check("Fix1a: cannotFindHost classifies cleanly",
          dnsCls.errorKind == "network_error" && dnsCls.urlErrorCode == "cannotFindHost")

    let ioaErr = NSError(
        domain: NSURLErrorDomain,
        code: NSURLErrorSecureConnectionFailed,
        userInfo: [
            "_kCFStreamErrorDomainKey": NSNumber(value: 3),
            "_kCFStreamErrorCodeKey": NSNumber(value: -9836),
        ]
    )
    let ioaCls = DirectHTTPErrorClassifier.classify(ioaErr)
    check("Fix1a: iOA TLS -1200/-9836 classifies to secureConnectionFailed(cf_-9836)",
          ioaCls.errorKind == "network_error"
          && ioaCls.urlErrorCode == "secureConnectionFailed"
          && ioaCls.cfStreamErrorCode == -9836
          && ioaCls.telemetryCode == "secureConnectionFailed(cf_-9836)")

    let tokenlinkURL = URL(string: "https://tokenlink.woa.com/v1/chat/completions")
    let localURL = URL(string: "http://127.0.0.1:18888/v1/default/banks/personal/memories/recall")
    check("Fix1a: shouldFallbackToSystemCurl true for tokenlink.woa.com on -1200/-9836, false for loopback or timeout",
          DirectHTTPErrorClassifier.shouldFallbackToSystemCurl(error: ioaErr, for: tokenlinkURL)
          && !DirectHTTPErrorClassifier.shouldFallbackToSystemCurl(error: timeoutErr, for: tokenlinkURL)
          && !DirectHTTPErrorClassifier.shouldFallbackToSystemCurl(error: ioaErr, for: localURL))

    var curlReq = URLRequest(url: tokenlinkURL!)
    curlReq.httpMethod = "POST"
    curlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
    curlReq.setValue("Bearer sk-dummy-header-value", forHTTPHeaderField: "Authorization")
    let curlCfg = DirectHTTPTransport.buildCurlConfigContent(for: curlReq) ?? ""
    check("Fix1a: buildCurlConfigContent formats url/method/headers cleanly for ephemeral -K file",
          curlCfg.contains("url = \"https://tokenlink.woa.com/v1/chat/completions\"")
          && curlCfg.contains("request = \"POST\"")
          && curlCfg.contains("header = \"Authorization: Bearer sk-dummy-header-value\""))

    let rawCurlOut = Data("{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}\n__FW_CURL_HTTP_STATUS__:200".utf8)
    let parsedCurl = DirectHTTPTransport.parseCurlStdoutWithStatusMarker(rawCurlOut)
    check("Fix1a: parseCurlStdoutWithStatusMarker extracts body and HTTP 200 status",
          parsedCurl?.statusCode == 200
          && String(data: parsedCurl?.body ?? Data(), encoding: .utf8) == "{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}")

    check("Fix1a: mapCurlExitCodeToURLError maps standard curl exit codes to URLError",
          DirectHTTPTransport.mapCurlExitCodeToURLError(6).code == .cannotFindHost
          && DirectHTTPTransport.mapCurlExitCodeToURLError(7).code == .cannotConnectToHost
          && DirectHTTPTransport.mapCurlExitCodeToURLError(28).code == .timedOut
          && DirectHTTPTransport.mapCurlExitCodeToURLError(35).code == .secureConnectionFailed
          && DirectHTTPTransport.mapCurlExitCodeToURLError(56).code == .networkConnectionLost)

    // Verify Hindsight & BreakContextHandoff emit url_error_code on network failure
    let hsFailClient = HindsightRecallClient(
        config: HindsightClientConfig(baseURL: "http://127.0.0.1:18888", bankID: "personal", apiToken: nil, timeoutSeconds: 1.0, enabled: true),
        transport: { _, _, completion in
            completion(nil, nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: nil))
        }
    )
    let hsSem = DispatchSemaphore(value: 0)
    var hsOutcome: HindsightRecallOutcome?
    hsFailClient.recall(query: "FreeWindow") { outcome in
        hsOutcome = outcome
        hsSem.signal()
    }
    _ = hsSem.wait(timeout: .now() + 2)
    check("Fix1a: HindsightRecallOutcome records sanitized hindsight_url_error_code",
          hsOutcome?.errorKind == "network_error"
          && hsOutcome?.urlErrorCode == "cannotConnectToHost"
          && hsOutcome?.metadataLogPayload()["hindsight_url_error_code"] == "cannotConnectToHost")

    let handoffErrSvc = BreakContextHandoffService(
        transport: { _, _, completion in
            completion(nil, nil, ioaErr)
        }
    )
    var testAppCfg = AppConfig()
    testAppCfg.openAIBaseURL = "https://tokenlink.woa.com/v1"
    testAppCfg.openAIModel = "hy4"
    let preSnap = PreBreakContextSnapshot(
        primaryAppName: "ChatGPT",
        primaryBundleID: "com.openai.chat",
        windowTitle: "方案讨论",
        recentAppTrail: [],
        taskTag: "AI方案协作"
    )
    let hfSem = DispatchSemaphore(value: 0)
    var hfRes: HandoffRefinementResult?
    handoffErrSvc.refineCard(snapshot: preSnap, config: testAppCfg, apiKey: "sk-test-only") { res in
        hfRes = res
        hfSem.signal()
    }
    _ = hfSem.wait(timeout: .now() + 2)
    check("Fix1a: BreakContextHandoffService records sanitized url_error_code in log payload",
          hfRes?.errorKind == "network_error"
          && hfRes?.urlErrorCode == "secureConnectionFailed(cf_-9836)"
          && hfRes?.sanitizedLogPayload()["url_error_code"] == "secureConnectionFailed(cf_-9836)")

    // ------------------------------------------------------------------
    // Fix 1b: Graceful semantic-boundary task tag abbreviation
    // ------------------------------------------------------------------
    let candAgent = MemoryHubTaskCandidate(
        id: "t-agent-1",
        title: "Agent 高打断用户个性化实验",
        project: "Yuanbao"
    )
    let tagAgent = candAgent.compactDisplayTag(maxLength: 12)
    check("Fix1b: compactDisplayTag never chops Chinese word mid-term ('Agent 高打断用户个性化实验' -> 'Agent 高打断用户')",
          tagAgent == "Agent 高打断用户" && tagAgent.count <= 12 && !tagAgent.hasSuffix("个"))

    let candFW = MemoryHubTaskCandidate(
        id: "t-fw-1",
        title: "FreeWindow AI 架构落地与验证",
        project: "FreeWindow"
    )
    let tagFW = candFW.compactDisplayTag(maxLength: 12)
    check("Fix1b: compactDisplayTag respects English/Chinese word boundaries ('FreeWindow AI 架构落地与验证')",
          tagFW == "FreeWindow" && tagFW.count <= 12 && !tagFW.hasSuffix("A"))

    let candConnector = MemoryHubTaskCandidate(
        id: "t-conn-1",
        title: "跨天个人节律记忆与夜间复盘",
        project: "FreeWindow"
    )
    let tagConn = candConnector.compactDisplayTag(maxLength: 10)
    check("Fix1b: compactDisplayTag strips trailing dangling connector ('与')",
          !tagConn.hasSuffix("与") && tagConn.count <= 10 && tagConn.count >= 4)

    let candShort = MemoryHubTaskCandidate(id: "t-short", title: "摄像头功耗优化", project: "FreeWindow")
    check("Fix1b: compactDisplayTag keeps short <=12 titles intact",
          candShort.compactDisplayTag(maxLength: 12) == "摄像头功耗优化")

    let candSingleLong = MemoryHubTaskCandidate(id: "t-long", title: "SuperLongSingleTokenIdentifier", project: "P")
    check("Fix1b: compactDisplayTag falls back safely when first token exceeds maxLength",
          candSingleLong.compactDisplayTag(maxLength: 12).count == 12)

    // ------------------------------------------------------------------
    // Fix 2: Pending Break Context Handoff (suspend while away, show on return)
    // ------------------------------------------------------------------
    var pendingEvents: [HandoffTelemetryEvent] = []
    let pendingTracker = HandoffOutcomeTracker { ev in pendingEvents.append(ev) }
    let pendingSvc = BreakContextHandoffService(outcomeTracker: pendingTracker)
    let t0 = Date(timeIntervalSince1970: 1_766_900_000)

    // 2a. User away at break_completed (idleSeconds = 299s >= 30s) -> defer, NO feature_exposed, NO 20s timeout
    pendingSvc.beginBreakSession(snapshot: preSnap, config: testAppCfg, apiKey: nil)
    let deferDecision = pendingSvc.completeBreakAndDecideDelivery(idleSeconds: 299.0, isAwayPhase: false, now: t0)
    var deferredOK = false
    if case .deferredUntilReturn(let p) = deferDecision {
        deferredOK = (p.card.targetAppName == "ChatGPT" && Int(p.expiresAt - p.breakCompletedAt) == 2700)
    }
    check("Fix2a: break_completed while idle>=30s suspends card without exposing or starting 20s timer",
          deferredOK
          && pendingSvc.pendingResumeHandoff != nil
          && !pendingTracker.isTracking
          && pendingEvents.isEmpty)

    // 2b. User sits back down 11 minutes later (within 45m window) -> immediately present & start 20s tracking
    let tReturn = t0.addingTimeInterval(11 * 60)
    let returnDecision = pendingSvc.consumePendingHandoffOnUserReturn(now: tReturn)
    var resumedCard: ResumeHandoffCard?
    var resumedTrigger: String?
    if case .presentNow(let card, let trigger) = returnDecision {
        resumedCard = card
        resumedTrigger = trigger
        _ = pendingTracker.beginTracking(card: card, trigger: trigger, now: tReturn.timeIntervalSince1970)
    }
    check("Fix2b: user return within 45m pops card with trigger=resumed_working and starts 20s tracking",
          resumedCard != nil
          && resumedTrigger == "resumed_working"
          && pendingSvc.pendingResumeHandoff == nil
          && pendingTracker.isTracking
          && pendingEvents.count == 1
          && pendingEvents.first?.event == "feature_exposed"
          && pendingEvents.first?.payload["trigger"] == "resumed_working")

    // Natural return to ChatGPT within 6s of sitting back down -> feature_acted
    _ = pendingTracker.observeFrontmostApp(bundleID: "com.openai.chat", now: tReturn.timeIntervalSince1970 + 6.0)
    check("Fix2b: returning to target app within 20s after desk return logs feature_acted",
          pendingEvents.count == 2
          && pendingEvents.last?.event == "feature_acted"
          && pendingEvents.last?.payload["action"] == "natural_return_to_target_app")

    // 2c. User away for > 45 minutes (46m) -> silently discarded, ZERO exposed/ignored events
    pendingEvents.removeAll()
    pendingTracker.reset()
    pendingSvc.beginBreakSession(snapshot: preSnap, config: testAppCfg, apiKey: nil)
    _ = pendingSvc.completeBreakAndDecideDelivery(idleSeconds: 120.0, isAwayPhase: true, now: t0)
    let expiredDecision = pendingSvc.consumePendingHandoffOnUserReturn(now: t0.addingTimeInterval(46 * 60))
    check("Fix2c: pending handoff expired after >45m is silently discarded with zero telemetry noise",
          expiredDecision == .expiredAndDiscarded
          && pendingSvc.pendingResumeHandoff == nil
          && pendingEvents.isEmpty)

    // 2d. User already at desk at break_completed (idleSeconds = 4s < 30s) -> immediate present
    pendingSvc.beginBreakSession(snapshot: preSnap, config: testAppCfg, apiKey: nil)
    let immediateDecision = pendingSvc.completeBreakAndDecideDelivery(idleSeconds: 4.0, isAwayPhase: false, now: t0)
    var immediateOK = false
    if case .presentNow(_, let trigger) = immediateDecision {
        immediateOK = (trigger == "break_completed")
    }
    check("Fix2d: break_completed while present (idle<30s) presents immediately",
          immediateOK && pendingSvc.pendingResumeHandoff == nil)

    // 2e. clearPendingHandoff removes suspended card on new break
    pendingSvc.beginBreakSession(snapshot: preSnap, config: testAppCfg, apiKey: nil)
    _ = pendingSvc.completeBreakAndDecideDelivery(idleSeconds: 90.0, isAwayPhase: false, now: t0)
    pendingSvc.clearPendingHandoff()
    check("Fix2e: clearPendingHandoff cleans up suspended card across break cycles",
          pendingSvc.pendingResumeHandoff == nil)

    // ------------------------------------------------------------------
    // Fix 3: Modern AI Collaboration Apps in Deep Work & Semantic Classifiers
    // ------------------------------------------------------------------
    let aiApps: [(name: String, bundle: String?)] = [
        ("ChatGPT", "com.openai.chat"),
        ("Grok Build", "com.xai.grok.build"),
        ("Claude", "com.anthropic.claudefordesktop"),
        ("Codex", "com.openai.codex"),
        ("Perplexity", "ai.perplexity.mac"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Windsurf", "com.exafunction.windsurf"),
    ]
    let allAIRecognized = aiApps.allSatisfy {
        DeepCreativeAppClassifier.isAICollaborationApp(appName: $0.name, bundleId: $0.bundle)
        && DeepCreativeAppClassifier.isDeepCreativeApp(appName: $0.name, bundleId: $0.bundle)
    }
    let imAppsExcluded = ["WeChat", "企业微信", "Slack", "飞书", "钉钉", "Messages", "Mail"].allSatisfy {
        !DeepCreativeAppClassifier.isAICollaborationApp(appName: $0)
        && !DeepCreativeAppClassifier.isDeepCreativeApp(appName: $0)
    }
    check("Fix3a: modern AI collaboration apps classified as deep creative work while IM apps stay excluded",
          allAIRecognized && imAppsExcluded)

    // FlowStateDetector reaches Deep Flow in ChatGPT
    let aiFlow = FlowStateDetector()
    var ft: TimeInterval = 5_000_000
    var reachedDeepFlowInChatGPT = false
    for _ in 0..<260 {
        let assessment = aiFlow.observe(
            now: ft,
            frontmostAppName: "ChatGPT",
            frontmostBundleId: "com.openai.chat",
            idleSeconds: 2.0,
            inFlowGrace: false,
            isActiveWork: true
        )
        if assessment.isDeepFlow {
            reachedDeepFlowInChatGPT = true
        }
        ft += 1.0
    }
    check("Fix3b: sustained work in ChatGPT triggers Deep Flow protection", reachedDeepFlowInChatGPT)

    // WorkspaceContextExtractor handles AI IDEs / collaboration apps while ignoring bare app names
    let wsWindsurf = WorkspaceContextExtractor.extractFromWindowTitle(
        "AppDelegate.swift — freewindow-next — Windsurf",
        appName: "Windsurf"
    )
    let wsGrokPath = WorkspaceContextExtractor.extractFromWindowTitle(
        "~/src/freewindow-next — Grok Build",
        appName: "Grok Build"
    )
    let wsBareChatGPT = WorkspaceContextExtractor.extractFromWindowTitle("ChatGPT", appName: "ChatGPT")
    check("Fix3c: WorkspaceContextExtractor extracts workspace from Windsurf/Grok Build and ignores bare AI app names",
          wsWindsurf == "freewindow-next" && wsGrokPath == "freewindow-next" && wsBareChatGPT == nil)

    // AutoTaskTagger heuristic classifies AI collaboration distinctly from IM & generic fallback
    let snapChatGPT = TaskSegmentSnapshot(
        appSeconds: ["ChatGPT": 1200, "Grok Build": 600],
        windowTitleKeywords: [],
        workspaceNames: [],
        durationSeconds: 1800,
        fallbackTaskTag: "常规专注"
    )
    let snapClaudeWs = TaskSegmentSnapshot(
        appSeconds: ["Claude": 1500],
        windowTitleKeywords: [],
        workspaceNames: ["freewindow"],
        durationSeconds: 1500,
        fallbackTaskTag: "常规专注"
    )
    let snapWindsurf = TaskSegmentSnapshot(
        appSeconds: ["Windsurf": 1500],
        windowTitleKeywords: [],
        workspaceNames: ["freewindow"],
        durationSeconds: 1500,
        fallbackTaskTag: "常规专注"
    )
    let snapIM = TaskSegmentSnapshot(
        appSeconds: ["企业微信": 1200],
        windowTitleKeywords: [],
        workspaceNames: [],
        durationSeconds: 1200,
        fallbackTaskTag: "常规专注"
    )
    check("Fix3d: AutoTaskTagger distinguishes AI collaboration, Windsurf IDE, and IM apps cleanly",
          AutoTaskTagger.heuristicTag(for: snapChatGPT) == "AI深度协作"
          && AutoTaskTagger.heuristicTag(for: snapClaudeWs) == "freewindow协作"
          && AutoTaskTagger.heuristicTag(for: snapWindsurf) == "freewindow开发"
          && AutoTaskTagger.heuristicTag(for: snapIM) == "沟通协作跟进")

    // ------------------------------------------------------------------
    // Fix 4: Single-Screen app_switches & top transition pairs in PhaseStats
    // ------------------------------------------------------------------
    var ps = PhaseStats(
        taskTag: "Agent 高打断用户",
        canonicalTaskTitle: "Agent 高打断用户个性化实验",
        focusMinutes: 45,
        appSeconds: ["ChatGPT": 1200, "Grok Build": 900, "企业微信": 300],
        crossScreenSwitches: 0
    )
    check("Fix4a: recordAppSwitch ignores self-transitions, UnknownApp, and FreeWindowNext",
          !ps.recordAppSwitch(from: "ChatGPT", to: "ChatGPT")
          && !ps.recordAppSwitch(from: "FreeWindowNext", to: "ChatGPT")
          && !ps.recordAppSwitch(from: "ChatGPT", to: "UnknownApp")
          && ps.appSwitches == 0)

    for _ in 0..<15 {
        ps.recordAppSwitch(from: "ChatGPT", to: "企业微信")
        ps.recordAppSwitch(from: "企业微信", to: "ChatGPT")
    }
    ps.recordAppSwitch(from: "ChatGPT", to: "Grok Build")
    check("Fix4b: PhaseStats aggregates single-screen appSwitches and sorted top pairs",
          ps.appSwitches == 31
          && ps.topAppSwitchPairs(limit: 2).first?.count == 15
          && ps.compactAppSwitchPairsJSON().contains("ChatGPT -> 企业微信"))

    let promptText = ps.sanitizedPromptPayload()
    check("Fix4c: sanitizedPromptPayload exposes both single-screen appSwitches and cross-screen switches",
          promptText.contains("单屏应用切换次数: 31")
          && promptText.contains("跨屏热键切窗次数: 0")
          && promptText.contains("Agent 高打断用户个性化实验"))

    let fallbackAdvice = ps.localFallbackAdvice()
    check("Fix4d: localFallbackAdvice reports frequent single-screen switching honestly when crossScreenSwitches==0",
          fallbackAdvice.contains("单屏应用切换较频繁（31 次")
          && !fallbackAdvice.contains("切换节奏平稳"))

    // Backward-compatible decoding of legacy PhaseStats JSON without appSwitches/appSwitchPairs/canonicalTaskTitle
    let legacyJSON = Data("{\"taskTag\":\"编码\",\"focusMinutes\":45,\"appSeconds\":{\"Cursor\":2700},\"crossScreenSwitches\":3,\"windowActions\":1,\"meetingPauses\":0,\"awayPauses\":0,\"snoozeCount\":0,\"postureAlerts\":0}".utf8)
    let decodedLegacy = try? JSONDecoder().decode(PhaseStats.self, from: legacyJSON)
    check("Fix4e: PhaseStats decodes legacy JSON safely with default appSwitches=0",
          decodedLegacy?.taskTag == "编码"
          && decodedLegacy?.appSwitches == 0
          && decodedLegacy?.appSwitchPairs.isEmpty == true
          && decodedLegacy?.canonicalTaskTitle == nil)
}
