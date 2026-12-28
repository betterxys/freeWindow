import Foundation
import FreeWindowNextCore

func runMemoryIntegrationTests() {
    print("--- Phase 1 & 2: Memory Hub + Workspace/Weight + Hindsight REST Recall Tests ---")

    let tmpRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("fw-next-memint-\(UUID().uuidString)", isDirectory: true)
    let stateDir = tmpRoot.appendingPathComponent("state", isDirectory: true)
    let rulesDir = tmpRoot.appendingPathComponent("app/memory_hub", isDirectory: true)
    try! FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: rulesDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpRoot) }

    // 1. Memory Hub tasks.json + task_rules.json parsing, filtering, priority sorting, silent degradation
    let tasksURL = stateDir.appendingPathComponent("tasks.json")
    let rulesURL = rulesDir.appendingPathComponent("task_rules.json")
    let sampleTasksJSON: [String: Any] = [
        "t-closed": [
            "id": "t-closed",
            "title": "已完成旧任务",
            "project": "legacy",
            "status": "CLOSED",
            "updated_at": "2026-12-25T19:00:00+08:00"
        ],
        "t-excluded": [
            "id": "t-excluded",
            "title": "被排除的外部任务",
            "project": "external-ops",
            "status": "OPEN",
            "updated_at": "2026-12-25T18:50:00+08:00"
        ],
        "t-recent": [
            "id": "t-recent",
            "title": "评测集口径整理",
            "project": "eval-pipeline",
            "project_label": "评测体系",
            "status": "OPEN",
            "aliases": ["eval-pipeline", "评测口径"],
            "next_step": "补充负样本并核对基线指标",
            "updated_at": "2026-12-25T18:00:00+08:00"
        ],
        "t-focus": [
            "id": "t-focus",
            "title": "FreeWindow AI 架构落地",
            "project": "freewindow-next",
            "project_label": "FreeWindowNext",
            "status": "OPEN",
            "aliases": ["freewindow-next", "freeWindow"],
            "next_step": "完成 Phase 1+2 单测验证并检查 sk-secret1234567890abcd 脱敏",
            "updated_at": "2026-12-24T12:00:00+08:00"
        ]
    ]
    let sampleRulesJSON: [String: Any] = [
        "focus": [
            ["status": "priority", "ids": ["t-focus"], "match": ["freewindow-next"]],
            ["status": "excluded", "ids": ["t-excluded"], "match": ["external-ops"]]
        ]
    ]
    try! JSONSerialization.data(withJSONObject: sampleTasksJSON).write(to: tasksURL)
    try! JSONSerialization.data(withJSONObject: sampleRulesJSON).write(to: rulesURL)

    let loader = MemoryHubContextLoader(tasksFileURL: tasksURL)
    let candidates = loader.loadActiveTasks(limit: 30)
    check("Phase1 MemoryHubContextLoader filters CLOSED & excluded and ranks priority first",
          candidates.count == 2
          && candidates[0].id == "t-focus"
          && candidates[0].personalFocus == "priority"
          && candidates[0].project == "FreeWindowNext"
          && candidates[1].id == "t-recent")
    check("Phase1 MemoryHubContextLoader sanitizes secrets in next_step",
          (candidates[0].nextStep?.contains("[REDACTED]") ?? false)
          && !(candidates[0].nextStep?.contains("sk-secret1234567890abcd") ?? true))

    // Missing & malformed JSON degrade silently
    let missingLoader = MemoryHubContextLoader(tasksFileURL: tmpRoot.appendingPathComponent("does-not-exist.json"))
    check("Phase1 MemoryHubContextLoader degrades silently on missing file", missingLoader.loadActiveTasks().isEmpty)
    let brokenURL = tmpRoot.appendingPathComponent("broken.json")
    try! Data("{not valid json".utf8).write(to: brokenURL)
    let brokenLoader = MemoryHubContextLoader(tasksFileURL: brokenURL)
    check("Phase1 MemoryHubContextLoader degrades silently on malformed JSON", brokenLoader.loadActiveTasks().isEmpty)

    // 2. Workspace / Git repo extraction & weighted title keyword sorting
    let fakeRepo = tmpRoot.appendingPathComponent("src/freewindow-next", isDirectory: true)
    try! FileManager.default.createDirectory(at: fakeRepo.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
    let fakeSources = fakeRepo.appendingPathComponent("Sources", isDirectory: true)
    try! FileManager.default.createDirectory(at: fakeSources, withIntermediateDirectories: true)
    let fakeFile = fakeSources.appendingPathComponent("AppDelegate.swift")
    try! Data("// test".utf8).write(to: fakeFile)

    let wsFromDoc = WorkspaceContextExtractor.extractWorkspaceName(
        appName: "Cursor",
        windowTitle: "AppDelegate.swift — Cursor",
        documentPath: fakeFile.absoluteString
    )
    let wsFromTitle = WorkspaceContextExtractor.extractWorkspaceName(
        appName: "Cursor",
        windowTitle: "AutoTaskTagger.swift — freewindow-next",
        documentPath: nil
    )
    let wsFromTerminal = WorkspaceContextExtractor.extractWorkspaceName(
        appName: "Terminal",
        windowTitle: "danneel@mac: ~/src/eval-pipeline — zsh",
        documentPath: nil
    )
    check("Phase1 WorkspaceContextExtractor extracts sanitized repo name from AXDocument .git, IDE title, and terminal path",
          wsFromDoc == "freewindow-next"
          && wsFromTitle == "freewindow-next"
          && wsFromTerminal == "eval-pipeline")

    let weightedSnap = TaskSegmentSnapshot.fromWeightedSamples(
        appSeconds: ["Cursor": 1800, "Terminal": 600],
        titleWeights: [
            "偶尔看一眼网页": 10,
            "AutoTaskTagger.swift — freewindow-next": 120,
            "BreakContextHandoff.swift — freewindow-next": 80
        ],
        workspaceNames: ["freewindow-next"],
        durationSeconds: 2400,
        fallbackTaskTag: "常规专注",
        memoryHubCandidates: candidates
    )
    let promptSummary = weightedSnap.sanitizedPromptSummary()
    let idxAuto = weightedSnap.windowTitleKeywords.firstIndex(where: { $0.contains("AutoTaskTagger") }) ?? 99
    let idxLow = weightedSnap.windowTitleKeywords.firstIndex(where: { $0.contains("偶尔看一眼") }) ?? 99
    check("Phase1 TaskSegmentSnapshot ranks keywords by dwell weight and injects workspace & Memory Hub candidates",
          weightedSnap.windowTitleKeywords.first == "freewindow-next"
          && idxAuto < idxLow
          && promptSummary.contains("脱敏工作区/仓库名: freewindow-next")
          && promptSummary.contains("t-focus"))

    // 3. AutoTaskTagger canonical alignment (AI JSON + local heuristic + free tag fallback)
    let heuristicCanonical = AutoTaskTagger.heuristicTagOutcome(for: weightedSnap)
    check("Phase1 AutoTaskTagger heuristic aligns to Memory Hub canonical_task_id when workspace matches",
          heuristicCanonical.canonicalTask?.id == "t-focus"
          && heuristicCanonical.canonicalTask?.project == "FreeWindowNext"
          && heuristicCanonical.matchSource == "memory_hub_heuristic")

    let aiCanonicalBody = """
    {"choices":[{"message":{"content":"{\\"task_id\\":\\"t-recent\\",\\"tag\\":\\"评测口径整理\\"}"}}]}
    """
    let aiCanonicalParsed = AutoTaskTagger.parseCanonicalTagFromCompletionJSON(
        Data(aiCanonicalBody.utf8),
        snapshot: weightedSnap,
        fallback: heuristicCanonical
    )
    check("Phase1 AutoTaskTagger parses hy4 canonical task_id JSON and attaches authoritative project/title",
          aiCanonicalParsed?.canonicalTask?.id == "t-recent"
          && aiCanonicalParsed?.canonicalTask?.project == "评测体系"
          && aiCanonicalParsed?.tag == "评测口径整理"
          && aiCanonicalParsed?.matchSource == "memory_hub_ai")

    let aiFreeBody = """
    {"choices":[{"message":{"content":"{\\"task_id\\":null,\\"tag\\":\\"临时排障脚本\\"}"}}]}
    """
    let aiFreeParsed = AutoTaskTagger.parseCanonicalTagFromCompletionJSON(
        Data(aiFreeBody.utf8),
        snapshot: weightedSnap,
        fallback: heuristicCanonical
    )
    check("Phase1 AutoTaskTagger allows free 2-12 char Chinese tag when no active task matches",
          aiFreeParsed?.canonicalTask == nil
          && aiFreeParsed?.tag == "临时排障脚本"
          && aiFreeParsed?.matchSource == "free_text_ai")

    let tagResult = AutoTaskTagResult(
        tag: "FreeWindow架构",
        usedAI: true,
        source: "ai",
        latencyMs: 320,
        model: "hy4",
        canonicalTaskID: "t-focus",
        canonicalTaskTitle: "FreeWindow AI 架构落地",
        canonicalProject: "FreeWindowNext",
        tagMatchSource: "memory_hub_ai"
    )
    let logPayload = tagResult.logPayload(for: weightedSnap)
    check("Phase1 auto_task_tagged logPayload includes canonical fields and preserves legacy fields",
          logPayload["tag"] == "FreeWindow架构"
          && logPayload["canonical_task_id"] == "t-focus"
          && logPayload["canonical_task_title"] == "FreeWindow AI 架构落地"
          && logPayload["canonical_project"] == "FreeWindowNext"
          && logPayload["tag_match_source"] == "memory_hub_ai")

    // 4. Phase 2 DirectHTTPPolicy proxy bypass rules
    check("Phase2 DirectHTTPPolicy bypasses proxy for localhost/127.0.0.1/::1/*.woa.com and preserves default for public hosts",
          DirectHTTPPolicy.shouldBypassProxy(for: URL(string: "http://127.0.0.1:18888/v1/default/banks/personal/memories/recall")!)
          && DirectHTTPPolicy.shouldBypassProxy(for: URL(string: "http://localhost:28888/v1/default/banks/personal/memories/recall")!)
          && DirectHTTPPolicy.shouldBypassProxy(for: URL(string: "https://tokenlink.woa.com/openapi/v1/chat/completions")!)
          && !DirectHTTPPolicy.shouldBypassProxy(for: URL(string: "https://api.openai.com/v1/chat/completions")!))
    let directCfg = DirectHTTPPolicy.makeSessionConfiguration(timeout: 2.5, bypassProxy: true)
    check("Phase2 DirectHTTPPolicy sets empty connectionProxyDictionary and 2.5s timeout",
          directCfg.connectionProxyDictionary != nil
          && directCfg.connectionProxyDictionary!.isEmpty
          && abs(directCfg.timeoutIntervalForRequest - 2.5) < 0.001)

    // 5. Phase 2 HindsightRecallClient REST success + timeout/disconnect degradation + strict read-only
    let hsCfg = HindsightClientConfig(
        baseURL: "http://127.0.0.1:18888",
        bankID: "personal",
        apiToken: "hs-unit-test-secret-token",
        timeoutSeconds: 2.5,
        enabled: true
    )
    func makeHTTP200(_ url: URL?) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url ?? URL(string: "http://127.0.0.1:18888")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
    }
    var capturedRecallURL = ""
    var capturedAuthHeader = ""
    var capturedRecallBody: [String: Any] = [:]
    let successClient = HindsightRecallClient(
        configProvider: { hsCfg },
        transport: { req, _, done in
            capturedRecallURL = req.url?.absoluteString ?? ""
            capturedAuthHeader = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if let body = req.httpBody,
               let parsed = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedRecallBody = parsed
            }
            let respJSON = """
            {"results":[{"id":"m1","text":"昨天完成了 FreeWindowNext Phase 1 词表接入，下一步补齐单测。token=sk-leak1234567890abcd","type":"experience"}]}
            """
            done(Data(respJSON.utf8), makeHTTP200(req.url), nil)
        }
    )

    let recallSem = DispatchSemaphore(value: 0)
    var recallOutcome: HindsightRecallOutcome?
    successClient.recall(query: "FreeWindowNext 词表接入") { outcome in
        recallOutcome = outcome
        recallSem.signal()
    }
    _ = recallSem.wait(timeout: .now() + 2.0)

    let metaPayload = recallOutcome?.metadataLogPayload() ?? [:]
    check("Phase2 HindsightRecallClient hits standard REST recall endpoint with Bearer auth, low budget, and sanitizes snippets",
          capturedRecallURL == "http://127.0.0.1:18888/v1/default/banks/personal/memories/recall"
          && capturedAuthHeader == "Bearer hs-unit-test-secret-token"
          && (capturedRecallBody["budget"] as? String) == "low"
          && (capturedRecallBody["max_tokens"] as? Int) == 400
          && recallOutcome?.used == true
          && recallOutcome?.hits == 1
          && (recallOutcome?.snippets.first?.contains("[REDACTED]") == true)
          && !(recallOutcome?.snippets.first?.contains("sk-leak1234567890abcd") ?? true))
    check("Phase2 Hindsight metadataLogPayload never logs raw snippets or tokens",
          metaPayload["hindsight_used"] == "true"
          && metaPayload["hindsight_hits"] == "1"
          && !metaPayload.values.joined(separator: " ").contains("hs-unit-test-secret-token")
          && !metaPayload.values.joined(separator: " ").contains("词表接入"))

    // Timeout / connection error degrades silently
    let timeoutClient = HindsightRecallClient(
        configProvider: { hsCfg },
        transport: { _, _, done in
            done(nil, nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil))
        }
    )
    let timeoutSem = DispatchSemaphore(value: 0)
    var timeoutOutcome: HindsightRecallOutcome?
    timeoutClient.recall(query: "FreeWindowNext") { outcome in
        timeoutOutcome = outcome
        timeoutSem.signal()
    }
    _ = timeoutSem.wait(timeout: .now() + 2.0)
    check("Phase2 HindsightRecallClient silently degrades on timeout",
          timeoutOutcome?.used == false
          && timeoutOutcome?.hits == 0
          && timeoutOutcome?.errorKind == "timeout")

    // 6. BreakContextHandoff with Memory Hub next_step + Hindsight recall injection & fallback
    let snapWithTask = PreBreakContextSnapshot(
        primaryAppName: "Cursor",
        primaryBundleID: "com.todesktop.230313mzl4w4u92",
        windowTitle: "AppDelegate.swift — freewindow-next",
        recentAppTrail: [AppTrailEntry(appName: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", durationSeconds: 240)],
        taskTag: "FreeWindow架构",
        optionalUserNote: nil,
        workspaceName: "freewindow-next",
        matchedTask: candidates[0]
    )
    let localTaskCard = BreakContextHandoffService.buildLocalFallbackCard(from: snapWithTask)
    check("Phase1 BreakContextHandoff local fallback card directly incorporates Memory Hub next_step",
          localTaskCard.headline.contains("完成 Phase 1+2 单测验证")
          && !localTaskCard.headline.contains("sk-secret1234567890abcd"))

    var aiUserPromptSeen = ""
    let handoffSvcWithHS = BreakContextHandoffService(
        hindsightClient: successClient,
        transport: { req, _, done in
            if let body = req.httpBody,
               let parsed = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let msgs = parsed["messages"] as? [[String: Any]] {
                aiUserPromptSeen = (msgs.last?["content"] as? String) ?? ""
            }
            let reply = """
            {"choices":[{"message":{"content":"{\\"headline\\":\\"刚在 Cursor 推进 FreeWindow AI 架构落地\\",\\"nextStepHint\\":\\"回到 freewindow-next 跑通单测并验证绕代理直连\\"}"}}]}
            """
            done(Data(reply.utf8), makeHTTP200(req.url), nil)
        }
    )
    let handoffSem = DispatchSemaphore(value: 0)
    var handoffRes: HandoffRefinementResult?
    handoffSvcWithHS.refineCard(
        snapshot: snapWithTask,
        config: AppConfig(openAIBaseURL: "https://tokenlink.woa.com/openapi/v1", openAIModel: "hy4"),
        apiKey: "test-key"
    ) { res in
        handoffRes = res
        handoffSem.signal()
    }
    _ = handoffSem.wait(timeout: .now() + 2.0)
    check("Phase2 BreakContextHandoff injects Memory Hub next_step + Hindsight recall snippets into hy4 prompt",
          handoffRes?.usedAI == true
          && handoffRes?.hindsightUsed == true
          && handoffRes?.hindsightHits == 1
          && aiUserPromptSeen.contains("权威活跃任务:")
          && aiUserPromptSeen.contains("任务下一步(来自MemoryHub):")
          && aiUserPromptSeen.contains("近期相关记忆背景(脱敏摘要):")
          && aiUserPromptSeen.contains("昨天完成了 FreeWindowNext Phase 1"))

    // Verify BreakContextHandoff still succeeds cleanly when Hindsight times out (graceful fallback to Phase 1)
    let handoffSvcTimeoutHS = BreakContextHandoffService(
        hindsightClient: timeoutClient,
        transport: { req, _, done in
            let reply = """
            {"choices":[{"message":{"content":"{\\"headline\\":\\"继续推进 FreeWindow AI 架构落地\\",\\"nextStepHint\\":\\"先完成 Phase 1+2 单测验证\\"}"}}]}
            """
            done(Data(reply.utf8), makeHTTP200(req.url), nil)
        }
    )
    let handoffTimeoutSem = DispatchSemaphore(value: 0)
    var handoffTimeoutRes: HandoffRefinementResult?
    handoffSvcTimeoutHS.refineCard(
        snapshot: snapWithTask,
        config: AppConfig(openAIBaseURL: "https://tokenlink.woa.com/openapi/v1", openAIModel: "hy4"),
        apiKey: "test-key"
    ) { res in
        handoffTimeoutRes = res
        handoffTimeoutSem.signal()
    }
    _ = handoffTimeoutSem.wait(timeout: .now() + 2.0)
    check("Phase2 BreakContextHandoff gracefully falls back to Phase 1 when Hindsight times out",
          handoffTimeoutRes?.usedAI == true
          && handoffTimeoutRes?.hindsightUsed == false
          && handoffTimeoutRes?.hindsightErrorKind == "timeout")
}
