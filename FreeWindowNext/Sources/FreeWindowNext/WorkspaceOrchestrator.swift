import AppKit
import Foundation
import FreeWindowNextCore

struct WorkspaceExecutionResult {
    let succeeded: Bool
    let movedCount: Int
    let usedAI: Bool
    let summary: String
    let plan: WorkspaceLayoutPlan?
    let errorMessage: String?
    let latencyMs: Int
}

/// Coordinates dual-screen scene learning, proactive alignment nudges,
/// natural-language layout execution (local fast-path + hy4 no_think), and 30s manual override telemetry.
final class WorkspaceOrchestrator {
    let learner: WorkspaceSceneLearner
    private let ax: AccessibilityService
    private let screens: ScreenService
    private let overrideTracker = WorkspaceOverrideTracker(windowDurationSeconds: 30.0, tolerancePx: 48)

    private var overridePollTimer: Timer?
    private var settleWorkItem: DispatchWorkItem?
    private var lastSnapshotSampleAt: TimeInterval = 0
    private var lastNudgeCheckAt: TimeInterval = 0
    private var pendingNudge: (presetId: String, exposedAt: TimeInterval)?

    var onSceneNudgeSuggested: ((WorkspaceSceneNudge) -> Void)?
    var onStatusFeedback: ((String) -> Void)?
    /// Emits standard AI-Native v2 telemetry events (`feature_exposed`, `feature_acted`, `feature_ignored`, `feature_overridden`).
    var onTelemetryEvent: ((String, [String: String]) -> Void)?

    init(
        learner: WorkspaceSceneLearner = WorkspaceSceneLearner(),
        ax: AccessibilityService = .shared,
        screens: ScreenService = .shared
    ) {
        self.learner = learner
        self.ax = ax
        self.screens = screens
    }

    deinit {
        stopOverrideTracking()
    }

    func learnedPresets() -> [WorkspaceScenePreset] {
        learner.learnedPresets()
    }

    /// Periodic hook suitable for `AppDelegate.handleTick()`: learns clean dual-screen layouts and surfaces restrained nudges.
    @discardableResult
    func sampleAndEvaluateSceneIfNeeded(
        now: Date = Date(),
        snapshotIntervalSeconds: TimeInterval = 90,
        nudgeCheckIntervalSeconds: TimeInterval = 45
    ) -> WorkspaceSceneNudge? {
        guard ax.isTrusted else { return nil }
        let displays = screens.displays()
        guard displays.count >= 2 else { return nil }

        let nowWall = now.timeIntervalSince1970
        let shouldSample = (nowWall - lastSnapshotSampleAt) >= snapshotIntervalSeconds
        let shouldCheckNudge = (nowWall - lastNudgeCheckAt) >= nudgeCheckIntervalSeconds
        guard shouldSample || shouldCheckNudge else { return nil }

        let handles = ax.visibleStandardWindows()
        let liveWindows = Self.makeLiveWindows(from: handles, displays: displays)

        if shouldSample {
            lastSnapshotSampleAt = nowWall
            _ = learner.recordSnapshot(windows: liveWindows, displays: displays, now: now)
        }

        guard shouldCheckNudge else { return nil }
        lastNudgeCheckAt = nowWall

        guard let nudge = learner.evaluateNudge(windows: liveWindows, displays: displays, now: now) else {
            return nil
        }
        pendingNudge = (presetId: nudge.preset.id, exposedAt: nowWall)
        onTelemetryEvent?("feature_exposed", [
            "feature": "workspace_scene_nudge",
            "trigger": nudge.reason,
            "context": nudge.preset.name
        ])
        onSceneNudgeSuggested?(nudge)
        return nudge
    }

    /// Executes a learned scene preset by ID.
    @discardableResult
    func applyScenePreset(id: String, sourceFeature: String = "workspace_scene_nudge") -> WorkspaceExecutionResult {
        guard let preset = learner.preset(id: id) else {
            return WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: "未找到对应的双屏场景模板",
                latencyMs: 0
            )
        }
        return applyScenePreset(preset, sourceFeature: sourceFeature)
    }

    /// Executes a learned scene preset against live AX windows and starts 30-second override tracking.
    @discardableResult
    func applyScenePreset(
        _ preset: WorkspaceScenePreset,
        sourceFeature: String = "workspace_scene_nudge"
    ) -> WorkspaceExecutionResult {
        let startedAt = Date()
        guard ax.isTrusted else {
            let msg = "需要「辅助功能」权限才能自动排布窗口"
            onStatusFeedback?(msg)
            return WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: msg,
                latencyMs: 0
            )
        }

        let displays = screens.displays()
        let handles = ax.visibleStandardWindows()
        let liveWindows = Self.makeLiveWindows(from: handles, displays: displays)
        let actions = preset.placements.map {
            WorkspaceLayoutAction(
                appName: $0.appName,
                windowTitleHint: $0.windowTitleHint,
                screen: $0.screen,
                region: $0.region
            )
        }
        let (validActions, rejected) = learner.validateActions(actions, liveWindows: liveWindows, displays: displays)
        guard !validActions.isEmpty else {
            let msg = "场景「\(preset.name)」对应窗口当前未打开或处于全屏"
            onStatusFeedback?(msg)
            return WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: msg,
                latencyMs: elapsedMs(since: startedAt)
            )
        }

        let plan = WorkspaceLayoutPlan(
            source: .localPreset,
            summary: "已归位「\(preset.name)」",
            actions: validActions,
            rejectedActionCount: rejected,
            matchedPresetId: preset.id
        )
        let moved = executeValidatedPlan(plan, handles: handles, displays: displays, feature: sourceFeature)
        learner.recordNudgeAccepted(presetId: preset.id, now: Date())

        let latencySeconds: Double
        if let pending = pendingNudge, pending.presetId == preset.id {
            latencySeconds = max(0, Date().timeIntervalSince1970 - pending.exposedAt)
            pendingNudge = nil
        } else {
            latencySeconds = Date().timeIntervalSince(startedAt)
        }
        onTelemetryEvent?("feature_acted", [
            "feature": sourceFeature,
            "action": "apply_preset",
            "preset": preset.name,
            "moved": "\(moved)",
            "latency_s": String(format: "%.2f", latencySeconds)
        ])

        let summary = "已归位「\(preset.name)」（\(moved) 个窗口）"
        onStatusFeedback?(summary)
        return WorkspaceExecutionResult(
            succeeded: moved > 0,
            movedCount: moved,
            usedAI: false,
            summary: summary,
            plan: plan,
            errorMessage: moved > 0 ? nil : "未能移动目标窗口",
            latencyMs: elapsedMs(since: startedAt)
        )
    }

    /// Records a dismissed/timed-out proactive nudge (auto-mutes after 3 consecutive ignores).
    func dismissSceneNudge(presetId: String, reason: String = "dismissed") {
        learner.recordNudgeIgnored(presetId: presetId, now: Date())
        if pendingNudge?.presetId == presetId {
            pendingNudge = nil
        }
        let muted = learner.preset(id: presetId)?.isAutoNudgeMuted(maxIgnoreBeforeMute: learner.maxIgnoreBeforeMute) ?? false
        onTelemetryEvent?("feature_ignored", [
            "feature": "workspace_scene_nudge",
            "reason": reason,
            "preset_id": presetId,
            "auto_muted": "\(muted)"
        ])
    }

    /// Executes a natural-language layout instruction from QuickSwitcher (local fast-path or async `hy4` with strict JSON validation).
    func executeNaturalLanguageLayout(
        query rawQuery: String,
        config: AppConfig,
        preferLocalFastPath: Bool = true,
        timeoutSeconds: TimeInterval = 8.0,
        completion: @escaping (WorkspaceExecutionResult) -> Void
    ) {
        let startedAt = Date()
        let query = WorkspaceQuickSwitcherIntent.normalizedNaturalLanguageQuery(rawQuery)

        func finish(_ result: WorkspaceExecutionResult) {
            DispatchQueue.main.async {
                if result.succeeded {
                    self.onStatusFeedback?(result.summary)
                } else if let err = result.errorMessage {
                    self.onStatusFeedback?(err)
                }
                completion(result)
            }
        }

        guard !query.isEmpty else {
            finish(WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: "请输入自然语言双屏排布指令",
                latencyMs: 0
            ))
            return
        }

        onTelemetryEvent?("feature_exposed", [
            "feature": "workspace_nl_layout",
            "trigger": "quick_switcher",
            "context": WorkspaceSanitizer.sanitizeWindowTitle(query, maxLength: 36)
        ])

        guard ax.isTrusted else {
            finish(WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: "需要「辅助功能」权限才能执行双屏编排",
                latencyMs: elapsedMs(since: startedAt)
            ))
            return
        }

        let displays = screens.displays()
        guard !displays.isEmpty else {
            finish(WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: "未检测到可用显示器",
                latencyMs: elapsedMs(since: startedAt)
            ))
            return
        }

        let handles = ax.visibleStandardWindows()
        let liveWindows = Self.makeLiveWindows(from: handles, displays: displays)
        guard liveWindows.contains(where: { !$0.isFullScreen }) else {
            finish(WorkspaceExecutionResult(
                succeeded: false,
                movedCount: 0,
                usedAI: false,
                summary: "",
                plan: nil,
                errorMessage: "当前没有可编排的标准窗口",
                latencyMs: elapsedMs(since: startedAt)
            ))
            return
        }

        if preferLocalFastPath,
           let localPlan = learner.parseLocalNaturalLanguagePlan(query: query, windows: liveWindows, displays: displays) {
            let moved = executeValidatedPlan(localPlan, handles: handles, displays: displays, feature: "workspace_nl_layout")
            if let presetId = localPlan.matchedPresetId {
                learner.recordNudgeAccepted(presetId: presetId, now: Date())
            }
            let latencyMs = elapsedMs(since: startedAt)
            if moved > 0 {
                onTelemetryEvent?("feature_acted", [
                    "feature": "workspace_nl_layout",
                    "action": localPlan.source.rawValue,
                    "used_ai": "false",
                    "moved": "\(moved)",
                    "latency_s": String(format: "%.2f", Double(latencyMs) / 1000.0)
                ])
            }
            finish(WorkspaceExecutionResult(
                succeeded: moved > 0,
                movedCount: moved,
                usedAI: false,
                summary: moved > 0 ? "已编排：\(localPlan.summary)" : "",
                plan: localPlan,
                errorMessage: moved > 0 ? nil : "未能移动匹配窗口",
                latencyMs: latencyMs
            ))
            return
        }

        // Async hy4 (no_think) structured JSON layout planning
        requestAILayoutPlan(
            query: query,
            liveWindows: liveWindows,
            displays: displays,
            config: config,
            timeoutSeconds: timeoutSeconds
        ) { [weak self] aiPlan, errorKind in
            guard let self else { return }
            DispatchQueue.main.async {
                // Re-fetch live handles on main thread right before applying
                let freshDisplays = self.screens.displays()
                let freshHandles = self.ax.visibleStandardWindows()
                let freshLive = Self.makeLiveWindows(from: freshHandles, displays: freshDisplays)

                let finalPlan: WorkspaceLayoutPlan?
                let usedAI: Bool
                if let aiPlan {
                    let (revalidated, extraRejected) = self.learner.validateActions(
                        aiPlan.actions,
                        liveWindows: freshLive,
                        displays: freshDisplays
                    )
                    if !revalidated.isEmpty {
                        finalPlan = WorkspaceLayoutPlan(
                            source: .aiValidated,
                            summary: aiPlan.summary,
                            actions: revalidated,
                            rejectedActionCount: aiPlan.rejectedActionCount + extraRejected,
                            matchedPresetId: nil
                        )
                        usedAI = true
                    } else {
                        finalPlan = nil
                        usedAI = false
                    }
                } else if !preferLocalFastPath,
                          let fallbackPlan = self.learner.parseLocalNaturalLanguagePlan(query: query, windows: freshLive, displays: freshDisplays) {
                    finalPlan = fallbackPlan
                    usedAI = false
                } else {
                    finalPlan = nil
                    usedAI = false
                }

                let latencyMs = self.elapsedMs(since: startedAt)
                guard let plan = finalPlan else {
                    let reasonMsg: String
                    if errorKind == "no_api_key" {
                        reasonMsg = "未匹配到对应打开窗口（配置 AI Key 后支持更复杂指令）"
                    } else if errorKind == "timeout" {
                        reasonMsg = "AI 编排请求超时，请尝试更具体的指令（如「左屏代码右屏文档」）"
                    } else {
                        reasonMsg = "未匹配到可执行的在线窗口，请确认目标应用已打开且非全屏"
                    }
                    finish(WorkspaceExecutionResult(
                        succeeded: false,
                        movedCount: 0,
                        usedAI: false,
                        summary: "",
                        plan: nil,
                        errorMessage: reasonMsg,
                        latencyMs: latencyMs
                    ))
                    return
                }

                let moved = self.executeValidatedPlan(plan, handles: freshHandles, displays: freshDisplays, feature: "workspace_nl_layout")
                if moved > 0 {
                    self.onTelemetryEvent?("feature_acted", [
                        "feature": "workspace_nl_layout",
                        "action": plan.source.rawValue,
                        "used_ai": "\(usedAI)",
                        "moved": "\(moved)",
                        "rejected": "\(plan.rejectedActionCount)",
                        "latency_s": String(format: "%.2f", Double(latencyMs) / 1000.0)
                    ])
                }
                finish(WorkspaceExecutionResult(
                    succeeded: moved > 0,
                    movedCount: moved,
                    usedAI: usedAI,
                    summary: moved > 0 ? "已编排：\(plan.summary)" : "",
                    plan: plan,
                    errorMessage: moved > 0 ? nil : "未能移动匹配窗口",
                    latencyMs: latencyMs
                ))
            }
        }
    }

    func stopOverrideTracking() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        overridePollTimer?.invalidate()
        overridePollTimer = nil
        overrideTracker.cancel()
    }

    // MARK: - Private Execution & 30s Override Tracking

    private func executeValidatedPlan(
        _ plan: WorkspaceLayoutPlan,
        handles: [AXWindowHandle],
        displays: [DisplayInfo],
        feature: String
    ) -> Int {
        var remaining = handles.filter { !$0.isFullScreen }
        var movedRecords: [(stableKey: String, appName: String, targetRect: WMRect)] = []
        var ordinalCounts: [String: Int] = [:]

        for action in plan.actions {
            guard let targetDisplay = action.screen.resolveDisplay(in: displays) else { continue }
            guard let idx = matchHandleIndex(action: action, in: remaining) else { continue }
            let handle = remaining.remove(at: idx)
            let targetRect = action.region.targetRect(
                in: targetDisplay.visibleFrame,
                windowFrame: handle.frame,
                isResizable: handle.isResizable
            )
            handle.setFrame(targetRect, constrainTo: targetDisplay.visibleFrame)

            let baseKey = Self.baseStableKey(for: handle)
            let ord = ordinalCounts[baseKey, default: 0]
            ordinalCounts[baseKey] = ord + 1
            movedRecords.append((stableKey: "\(baseKey)#\(ord)", appName: handle.appName, targetRect: targetRect))
        }

        if !movedRecords.isEmpty {
            scheduleOverrideTracking(feature: feature, movedRecords: movedRecords)
        }
        return movedRecords.count
    }

    private func scheduleOverrideTracking(
        feature: String,
        movedRecords: [(stableKey: String, appName: String, targetRect: WMRect)]
    ) {
        stopOverrideTracking()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let settledFrames = Self.snapshotStableFrames(from: self.ax.visibleStandardWindows())
            var expected: [String: WMRect] = [:]
            var appNames: [String: String] = [:]
            for rec in movedRecords {
                expected[rec.stableKey] = settledFrames[rec.stableKey] ?? rec.targetRect
                appNames[rec.stableKey] = rec.appName
            }
            let now = Date().timeIntervalSince1970
            self.overrideTracker.beginTracking(
                feature: feature,
                appliedAt: now,
                expectedFrames: expected,
                appNamesByWindowId: appNames
            )
            let timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                self?.pollOverrideState()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.overridePollTimer = timer
        }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func pollOverrideState() {
        let currentFrames = Self.snapshotStableFrames(from: ax.visibleStandardWindows())
        let now = Date().timeIntervalSince1970
        guard let outcome = overrideTracker.evaluate(currentFrames: currentFrames, now: now) else {
            return
        }
        stopOverrideTracking()
        switch outcome {
        case .overridden(let feature, let movedAppName, let withinSeconds):
            onTelemetryEvent?("feature_overridden", [
                "feature": feature,
                "override": "manual_window_drag",
                "app": PhaseStats.sanitizeAppName(movedAppName),
                "within_s": String(format: "%.1f", withinSeconds)
            ])
        case .retained:
            break
        }
    }

    private func requestAILayoutPlan(
        query: String,
        liveWindows: [WorkspaceLiveWindow],
        displays: [DisplayInfo],
        config: AppConfig,
        timeoutSeconds: TimeInterval,
        completion: @escaping (WorkspaceLayoutPlan?, String?) -> Void
    ) {
        guard let apiKey = OpenAIAdvisorClient.resolveAPIKey(config: config), !apiKey.isEmpty else {
            completion(nil, "no_api_key")
            return
        }

        let base = config.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions") else {
            completion(nil, "invalid_url")
            return
        }

        let model = config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "hy4"
            : config.openAIModel
        let prompt = learner.buildNaturalLanguagePrompt(query: query, windows: liveWindows, displays: displays)
        let body = OpenAIChatRequestBuilder.buildAdvicePayload(
            model: model,
            systemPrompt: prompt.systemPrompt,
            userContent: prompt.userContent,
            temperature: 0.1,
            maxTokens: 320
        )

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            completion(nil, "encode_error")
            return
        }

        let clampedTimeout = min(8.0, max(2.0, timeoutSeconds))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = clampedTimeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = httpBody

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = clampedTimeout
        sessionCfg.timeoutIntervalForResource = clampedTimeout
        let session = URLSession(configuration: sessionCfg)

        session.dataTask(with: req) { [weak self] data, response, error in
            defer { session.finishTasksAndInvalidate() }
            if let err = error as NSError? {
                completion(nil, err.code == NSURLErrorTimedOut ? "timeout" : "network_error")
                return
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                completion(nil, "http_error")
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let msg = first["message"] as? [String: Any],
                  let content = msg["content"] as? String,
                  let self else {
                completion(nil, "parse_error")
                return
            }
            let plan = self.learner.parseAndValidateAIResponse(
                content,
                liveWindows: liveWindows,
                displays: displays
            )
            completion(plan, plan == nil ? "validation_rejected" : nil)
        }.resume()
    }

    private func matchHandleIndex(action: WorkspaceLayoutAction, in pool: [AXWindowHandle]) -> Int? {
        let targetKey = WorkspaceSanitizer.normalizeAppKey(action.appName)
        let sameApp = pool.indices.filter {
            WorkspaceSanitizer.normalizeAppKey(pool[$0].appName) == targetKey
        }
        guard !sameApp.isEmpty else { return nil }
        if let hint = action.windowTitleHint, !hint.isEmpty {
            return sameApp.first { pool[$0].title.localizedCaseInsensitiveContains(hint) }
        }
        return sameApp.first
    }

    private func elapsedMs(since start: Date) -> Int {
        max(0, Int(round(Date().timeIntervalSince(start) * 1000)))
    }

    private static func makeLiveWindows(from handles: [AXWindowHandle], displays: [DisplayInfo]) -> [WorkspaceLiveWindow] {
        handles.map { h in
            let idx = WindowGeometry.displayIndex(for: h.frame, in: displays) ?? 0
            let dId = displays.indices.contains(idx) ? displays[idx].id : "0"
            return WorkspaceLiveWindow(
                id: h.identityKey,
                appName: h.appName,
                bundleId: h.bundleId,
                title: h.title,
                frame: h.frame,
                displayId: dId,
                isFullScreen: h.isFullScreen,
                isResizable: h.isResizable
            )
        }
    }

    private static func baseStableKey(for handle: AXWindowHandle) -> String {
        "\(handle.pid)|\(handle.bundleId)|\(handle.title)"
    }

    private static func snapshotStableFrames(from handles: [AXWindowHandle]) -> [String: WMRect] {
        var counts: [String: Int] = [:]
        var out: [String: WMRect] = [:]
        for h in handles {
            let base = baseStableKey(for: h)
            let ord = counts[base, default: 0]
            counts[base] = ord + 1
            out["\(base)#\(ord)"] = h.frame
        }
        return out
    }
}
