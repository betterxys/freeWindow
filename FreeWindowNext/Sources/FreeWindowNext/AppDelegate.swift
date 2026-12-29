import AppKit
import SwiftUI
import FreeWindowNextCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config: AppConfig = AppConfigStore.load()
    private let logger = EventLogger()
    private let windowCoord = WindowSwitchCoordinator()
    private let menuBar = MenuBarController()
    private let pet = PetHUDController()
    private let overlay = BreakOverlayManager()
    private let camera = CameraPostureService()
    private let powerMonitor = PowerSourceMonitor()
    private let thrashDetector = CrossScreenThrashDetector()
    private let flowDetector = FlowStateDetector()
    private let commsDetector = CommsModeDetector()
    private let memoryHubLoader = MemoryHubContextLoader()
    private lazy var hindsightClient = HindsightRecallClient(configProvider: { [weak self] in
        HindsightClientConfig.resolve(appConfig: self?.config)
    })
    private lazy var handoffService = BreakContextHandoffService(hindsightClient: hindsightClient)
    private let rhythmMemoryStore = RhythmMemoryStore()
    private let workspaceOrchestrator = WorkspaceOrchestrator()
    private lazy var cycleIntention = CycleIntentionCoordinator(
        enabled: config.cycleIntentionEnabled,
        memoryHubLoader: memoryHubLoader,
        rhythmMemoryStore: rhythmMemoryStore,
        logger: logger
    )
    private lazy var engine = AutoPomodoroEngine(settings: config.toPomodoroSettings())
    private lazy var postureEval = PostureEvaluator(baseline: config.postureBaseline)

    private var stats = PhaseStats()
    private var lastActiveWorkAppName: String?
    private var todayFullFocusCycles: Int = 0
    private var manualDND = false
    private var userHidPet = false
    private var isScreenLocked = false
    private var isScreenAsleep = false
    private var isSystemAsleep = false
    private var tickTimer: Timer?
    private var prefsWindow: NSWindow?
    private var lastKnownAXTrusted: Bool = false
    private var postureAlertUntil: TimeInterval = 0
    private var sleepStartedAt: TimeInterval?

    // AI-Native v2 lightweight runtime context (strictly sanitized, never raw secrets)
    private var recentTrailSamples: [(ts: TimeInterval, appName: String, bundleID: String)] = []
    private var phaseSanitizedTitles: [String] = []
    private var phaseTitleWeights: [String: Int] = [:]
    private var phaseWorkspaceWeights: [String: Int] = [:]
    private var phaseGitRepoWeights: [String: Int] = [:]
    private var phaseProjectDirWeights: [String: Int] = [:]
    private var phaseURLDomainWeights: [String: Int] = [:]
    private var lastObservedSanitizedTitle: String?
    private var lastObservedWorkspace: String?
    private var lastObservedRuleSignal: WorkspaceRuleSignal = WorkspaceRuleSignal()
    private var lastTitleSampleAt: TimeInterval = 0
    private var preBreakCachedSnapshot: PreBreakContextSnapshot?
    private var lastMatchedTask: MemoryHubTaskCandidate?
    private var lastMetadataSyncedTag: String?
    private var lastBreakStartedFromFlowGraceAt: TimeInterval?
    private var lastLoggedBusyIntent: BusyIntent = .idle
    private var lastAutoTagInfo: (tag: String, taggedAt: TimeInterval)?
    private let midFocusTagScheduler = MidFocusAutoTagScheduler()
    private var checkedMorningTipDayKey: String?
    private var postBreakBufferCommsSeconds: Int = 0
    private var lastLiveSignals = LiveSystemSignals(
        idleSeconds: 0,
        rawAudioInputInUse: false,
        effectiveMicMeeting: false,
        shouldReleaseCameraImmediately: false,
        isMeetingActive: false,
        micSustainedSeconds: 0,
        screenShareActive: false,
        frontmostMeetingApp: false,
        frontmostAppName: "Unknown",
        meetingReason: nil
    )

    private let dayKeyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenuBuilder.buildStandardMainMenu()
        logger.rotateOldLogs()
        let launchDate = Date()
        _ = engine.resetDailyCyclesIfNeeded(dayKey: dayKeyFormatter.string(from: launchDate))
        todayFullFocusCycles = logger.countFullFocusCycles(for: launchDate)
        stats.taskTag = config.currentTaskTag
        stats.focusMinutes = config.workMinutes
        if let restoredAutoTag = MidFocusAutoTagScheduler.restoredAutoAdoptedTag(from: config) {
            lastAutoTagInfo = (tag: restoredAutoTag, taggedAt: 0)
        }
        lastKnownAXTrusted = AccessibilityService.shared.isTrusted

        setupMenuBar()
        setupPet()
        setupCycleIntention()
        setupWindowCoordinator()
        setupWorkspaceOrchestrator()
        setupBusySignalIntegration()
        setupBreakOverlay()
        setupCamera()
        setupPowerMonitor()
        setupWorkspaceNotifications()

        // Start 1s wall-clock main loop
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
        RunLoop.main.add(tickTimer!, forMode: .common)

        logger.log(
            event: "app_started",
            taskTag: config.currentTaskTag,
            payload: [
                "ax_trusted": "\(lastKnownAXTrusted)",
                "camera_enabled": "\(config.cameraPostureEnabled)",
                "on_ac_power": "\(powerMonitor.isOnACPower)",
                "work_minutes": "\(config.workMinutes)",
                "hotkey_conflicts": "\(HotkeyService.shared.conflicts.count)",
                "snoopy_sprites_loaded": pet.spriteTelemetrySummary
            ]
        )

        if !lastKnownAXTrusted {
            pet.showBubble("未授辅助功能权限，点菜单栏「授权辅助功能」即可一键开启切窗", duration: 7.0)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        flushCommsSessionIfNeeded(reason: "app_terminated")
        workspaceOrchestrator.stopOverrideTracking()
        powerMonitor.stop()
        camera.stopImmediately(synchronous: true)
        cycleIntention.dismissOverlayImmediately()
        overlay.dismiss()
        let totalElapsed = Int(round(engine.workElapsed))
        let deepFocusElapsed = max(0, totalElapsed - stats.commsSeconds)
        logger.log(
            event: "app_terminated",
            taskTag: config.currentTaskTag,
            payload: [
                "segment_id": midFocusTagScheduler.currentSegmentID,
                "work_elapsed_s": "\(totalElapsed)",
                "comms_seconds": "\(stats.commsSeconds)",
                "deep_focus_seconds": "\(deepFocusElapsed)",
                "app_switches": "\(stats.appSwitches)",
                "app_switch_pairs": stats.compactAppSwitchPairsJSON(),
                "app_seconds": stats.compactAppSecondsJSON()
            ]
        )
    }

    private func requestAccessibilityTrust() {
        let trusted = AccessibilityService.shared.requestTrustWithPrompt()
        if !trusted {
            AccessibilityService.shared.openAccessibilitySettings()
        }
        updateAXTrustIfChanged(trusted)
    }

    private func updateAXTrustIfChanged(_ current: Bool) {
        guard current != lastKnownAXTrusted else { return }
        lastKnownAXTrusted = current
        menuBar.isAXTrusted = current
        logger.log(
            event: "ax_trust_changed",
            taskTag: config.currentTaskTag,
            payload: ["ax_trusted": "\(current)"]
        )
        if current {
            HotkeyService.shared.ensureEventTapIfTrusted()
            pet.showBubble("✅ 辅助功能权限已生效，跨屏切窗已就绪！")
        }
    }

    private func setupMenuBar() {
        menuBar.currentTag = config.currentTaskTag
        menuBar.isAXTrusted = lastKnownAXTrusted
        menuBar.isCycleIntentionEnabled = config.cycleIntentionEnabled
        menuBar.todayFullFocusCycles = todayFullFocusCycles
        menuBar.onSwitchOtherDisplay = { [weak self] in self?.windowCoord.focusOtherDisplayWindow() }
        menuBar.onOpenQuickSwitcher = { [weak self] in self?.windowCoord.toggleQuickSwitcher() }
        menuBar.onTogglePet = { [weak self] in
            guard let self else { return }
            self.userHidPet.toggle()
            self.menuBar.isPetHidden = self.userHidPet
            self.pet.setHidden(self.userHidPet)
        }
        menuBar.onToggleDND = { [weak self] in self?.toggleDND() }
        menuBar.onSetTaskTag = { [weak self] in self?.promptTaskTag() }
        menuBar.onToggleCycleIntention = { [weak self] in self?.toggleCycleIntentionEnabled() }
        menuBar.onOpenCycleIntention = { [weak self] in self?.openCycleIntentionOverlayManually() }
        menuBar.onTriggerTestBreak = { [weak self] in
            guard let self else { return }
            let events = self.engine.forceStartBreakNow()
            self.processEngineEvents(events, live: self.lastLiveSignals)
        }
        menuBar.onOpenPreferences = { [weak self] in self?.openPreferences() }
        menuBar.onOpenLogsFolder = {
            let url = AppConfigStore.defaultDirectory
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        }
        menuBar.onRequestAXTrust = { [weak self] in self?.requestAccessibilityTrust() }
        menuBar.onQuit = { NSApp.terminate(nil) }
        menuBar.start()
    }

    private func setupPet() {
        pet.model.taskTag = config.currentTaskTag
        pet.model.todayFullFocusCycles = todayFullFocusCycles
        syncPetTaskMetadata(for: config.currentTaskTag)
        pet.onSnooze15m = { [weak self] in
            guard let self else { return }
            let wasInGrace = self.engine.isInFlowGrace
            let graceElapsed = self.engine.flowGraceElapsed
            let events = self.engine.snooze15Minutes()
            guard !events.isEmpty else { return }
            self.stats.snoozeCount += 1
            if wasInGrace {
                self.logger.logFeature(
                    .overridden(feature: .flowNaturalBreak, override: "snooze_15m", withinSeconds: graceElapsed),
                    taskTag: self.config.currentTaskTag
                )
            }
            self.processEngineEvents(events, live: self.lastLiveSignals)
            self.pet.showBubble("已推迟 15 分钟，专心处理眼前事")
        }
        pet.onBreakNow = { [weak self] in
            guard let self else { return }
            let events = self.engine.forceStartBreakNow()
            self.processEngineEvents(events, live: self.lastLiveSignals)
        }
        pet.onResumeHandoffTapped = { [weak self] card in
            guard let self else { return }
            _ = self.handoffService.outcomeTracker.recordCardClicked(now: Date().timeIntervalSince1970)
            _ = self.windowCoord.focusWindow(bundleID: card.targetBundleID, appName: card.targetAppName)
        }
        pet.onResumeHandoffDismissed = { [weak self] _, reason in
            guard let self else { return }
            _ = self.handoffService.outcomeTracker.recordIgnored(reason: reason, now: Date().timeIntervalSince1970)
        }
        pet.onSceneNudgeAccepted = { [weak self] nudge in
            guard let self else { return }
            let result = self.workspaceOrchestrator.applyScenePreset(nudge.preset, sourceFeature: AIFeatureID.workspaceSceneNudge.rawValue)
            if result.succeeded {
                self.pet.showBubble(result.summary, duration: 4.0)
            } else if let err = result.errorMessage {
                self.pet.showBubble(err, duration: 4.5)
            }
        }
        pet.onSceneNudgeDismissed = { [weak self] nudge, reason in
            self?.workspaceOrchestrator.dismissSceneNudge(presetId: nudge.preset.id, reason: reason)
        }
        pet.onToggleDND = { [weak self] in self?.toggleDND() }
        pet.onOpenTagEditor = { [weak self] in self?.promptTaskTag() }
        pet.onOpenCycleIntention = { [weak self] in self?.openCycleIntentionOverlayManually() }
        pet.onDismissCycleIntention = { [weak self] in self?.cycleIntention.dismissOverlayByToggle() }
        pet.isCycleIntentionOverlayVisible = { [weak self] in self?.cycleIntention.isOverlayPresented ?? false }
        pet.lastOverlayExternalDismissAt = { [weak self] in self?.cycleIntention.lastExternalDismissUptime }
        pet.shouldSuppressHoverPopover = { [weak self] in self?.cycleIntention.isOverlayPresented ?? false }
        pet.onOpenPreferences = { [weak self] in self?.openPreferences() }
        pet.onPositionChanged = { [weak self] pt in
            guard let self else { return }
            if let updated = try? AppConfigStore.update({ cfg in
                cfg.petOriginX = Double(pt.x)
                cfg.petOriginY = Double(pt.y)
            }) {
                self.config = updated
            } else {
                self.config.petOriginX = Double(pt.x)
                self.config.petOriginY = Double(pt.y)
            }
        }
        let savedPt: CGPoint? = {
            if let x = config.petOriginX, let y = config.petOriginY {
                return CGPoint(x: x, y: y)
            }
            return nil
        }()
        pet.show(savedOrigin: savedPt)
    }

    private func setupWindowCoordinator() {
        windowCoord.onToast = { [weak self] msg in
            self?.pet.showBubble(msg, duration: 4.5)
        }
        windowCoord.onCrossScreenSwitch = { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            self.stats.crossScreenSwitches += 1
            self.flowDetector.recordCrossScreenSwitch(at: now)
            if self.config.thrashAlertEnabled && self.thrashDetector.recordCrossScreenSwitch(at: now) {
                self.pet.showBubble("刚刚跨屏切得有点密，深呼吸聚焦当前任务吧")
                self.logger.log(event: "cross_screen_thrash_alert", taskTag: self.config.currentTaskTag)
            }
        }
        windowCoord.onWindowAction = { [weak self] eventName, payload in
            guard let self else { return }
            if eventName != "display_topology_changed" && eventName != "ax_permission_missing" && eventName != "hotkey_conflict" {
                self.stats.windowActions += 1
            }
            self.logger.log(event: eventName, taskTag: self.config.currentTaskTag, payload: payload)
        }
        windowCoord.onDisplayTopologyChanged = { [weak self] in
            self?.pet.reconcileScreenBounds()
            self?.cycleIntention.reconcileOverlayScreenBounds()
        }
        windowCoord.onNaturalLanguageLayoutRequested = { [weak self] query in
            guard let self else { return }
            self.workspaceOrchestrator.executeNaturalLanguageLayout(
                query: query,
                config: self.config
            ) { [weak self] result in
                guard let self else { return }
                if result.succeeded {
                    self.windowCoord.updateQuickSwitcherNLStatus(result.summary, isError: false, autoDismissAfter: 1.0)
                    self.pet.showBubble(result.summary, duration: 4.0)
                } else {
                    self.windowCoord.updateQuickSwitcherNLStatus(
                        result.errorMessage ?? "未能完成双屏编排",
                        isError: true,
                        autoDismissAfter: nil
                    )
                }
            }
        }
        windowCoord.onOpenMorningPlannerRequested = { [weak self] in
            self?.openCycleIntentionOverlayManually()
        }
        windowCoord.searchableTasksProvider = { [weak self] in
            self?.cycleIntention.searchableTasksForQuickSwitcher() ?? []
        }
        windowCoord.suggestedRuleConditionProvider = { [weak self] in
            self?.cycleIntention.suggestedRuleDescriptionForCurrentWorkspace()
        }
        windowCoord.onTaskSelectedFromQuickSwitcher = { [weak self] task, rememberRule in
            self?.cycleIntention.activateTaskFromQuickSwitcher(task, rememberWorkspaceRule: rememberRule)
        }
        windowCoord.start()
    }

    private func setupWorkspaceOrchestrator() {
        workspaceOrchestrator.onTelemetryEvent = { [weak self] eventName, payload in
            guard let self else { return }
            self.logger.log(event: eventName, taskTag: self.config.currentTaskTag, payload: payload)
        }
        workspaceOrchestrator.onSceneNudgeSuggested = { [weak self] nudge in
            guard let self else { return }
            guard self.engine.phase == .working,
                  !self.commsDetector.isInCommsMode,
                  !self.lastLiveSignals.isMeetingActive,
                  !self.overlay.isPresented,
                  !self.cycleIntention.isOverlayPresented,
                  self.pet.model.resumeHandoffCard == nil else {
                return
            }
            self.pet.showSceneNudge(nudge, duration: 16.0)
        }
    }

    private func setupCycleIntention() {
        cycleIntention.configProvider = { [weak self] in
            self?.config ?? AppConfig()
        }
        cycleIntention.fallbackTaskTagProvider = { [weak self] in
            self?.config.currentTaskTag ?? "常规专注"
        }
        cycleIntention.activeWorkspaceProvider = { [weak self] in
            guard let self else { return nil }
            if let ws = self.lastObservedWorkspace ?? self.rankedPhaseWorkspaces(limit: 1).first {
                return ws
            }
            if AccessibilityService.shared.isTrusted,
               let front = NSWorkspace.shared.frontmostApplication,
               let frontName = front.localizedName {
                let rawTitle = AccessibilityService.shared.focusedWindowTitle(for: front.processIdentifier)
                let docPath = AccessibilityService.shared.focusedWindowDocumentPath(for: front.processIdentifier)
                if let liveWS = WorkspaceContextExtractor.extractWorkspaceName(
                    appName: frontName,
                    windowTitle: rawTitle,
                    documentPath: docPath
                ) {
                    self.lastObservedWorkspace = liveWS
                    return liveWS
                }
            }
            return nil
        }
        cycleIntention.recentWorkspacesProvider = { [weak self] in
            self?.rankedPhaseWorkspaces(limit: 4) ?? []
        }
        cycleIntention.cachedWorkspaceSignalProvider = { [weak self] in
            guard let self else { return WorkspaceRuleSignal() }
            if !self.lastObservedRuleSignal.isEmpty {
                return self.lastObservedRuleSignal
            }
            if let ws = self.lastObservedWorkspace ?? self.rankedPhaseWorkspaces(limit: 1).first {
                return WorkspaceRuleSignal(workspaceNames: [ws])
            }
            return WorkspaceRuleSignal()
        }
        cycleIntention.activeWorkspaceSignalProvider = { [weak self] in
            self?.captureLiveWorkspaceRuleSignal() ?? WorkspaceRuleSignal()
        }
        cycleIntention.asyncWorkspaceSignalProvider = { [weak self] completion in
            guard let self else {
                completion(WorkspaceRuleSignal())
                return
            }
            let fallback = self.lastObservedRuleSignal
            let isTrusted = AccessibilityService.shared.isTrusted
            let front = NSWorkspace.shared.frontmostApplication
            let frontPID = front?.processIdentifier
            let frontName = front?.localizedName
            let frontBundle = front?.bundleIdentifier
            let selfBundle = Bundle.main.bundleIdentifier ?? "com.freewindow.next"
            let isOwnApp = (frontBundle ?? "").caseInsensitiveCompare(selfBundle) == .orderedSame
            guard isTrusted, !isOwnApp, let pid = frontPID, let appName = frontName else {
                completion(fallback)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let rawTitle = AccessibilityService.shared.focusedWindowTitle(for: pid)
                let docPath = AccessibilityService.shared.focusedWindowDocumentPath(for: pid)
                let live = WorkspaceRuleSignalExtractor.extract(
                    appName: appName,
                    windowTitle: rawTitle,
                    documentPath: docPath
                )
                if !live.isEmpty {
                    DispatchQueue.main.async {
                        self?.lastObservedRuleSignal = live
                        if let ws = live.workspaceNames.first {
                            self?.lastObservedWorkspace = ws
                        }
                    }
                    completion(live)
                } else {
                    completion(fallback)
                }
            }
        }
        cycleIntention.onToast = { [weak self] msg in
            self?.pet.showBubble(msg, duration: 4.5)
        }
        cycleIntention.onActiveFocusChanged = { [weak self] newTag, canonicalTitle in
            guard let self else { return }
            self.stats.taskTag = newTag
            self.stats.canonicalTaskTitle = canonicalTitle
            self.pet.model.canonicalTaskTitle = canonicalTitle
            self.pet.update(taskTag: newTag)
            self.syncPetTaskMetadata(for: newTag)
            self.menuBar.currentTag = newTag
            self.lastAutoTagInfo = nil
            if let updated = try? AppConfigStore.update({
                $0.currentTaskTag = newTag
                $0.lastAutoTaskTag = nil
            }) {
                self.config = updated
            } else {
                self.config.currentTaskTag = newTag
                self.config.lastAutoTaskTag = nil
            }
        }
        cycleIntention.onIntentionLocked = { [weak self] locked in
            guard let self else { return }
            self.engine.holdWallClockAtCycleStart(nowWallTime: Date().timeIntervalSince1970)
            self.pet.updateCycleIntentionState(
                lockedLabel: locked.petDisplayLabel,
                fullLabels: locked.fullLockedTitles,
                isAwaiting: false
            )
            self.pet.updateCycleIntentionDrift(isDrifting: false, hint: nil)
            if locked.hasConcreteFocus {
                self.lastAutoTagInfo = nil
            }
            if let primaryTag = locked.primaryTaskTag, !primaryTag.isEmpty {
                let canonical = locked.fullLockedTitles.first
                self.stats.taskTag = primaryTag
                self.stats.canonicalTaskTitle = canonical
                self.pet.model.canonicalTaskTitle = canonical
                self.pet.update(taskTag: primaryTag)
                self.syncPetTaskMetadata(for: primaryTag)
                self.menuBar.currentTag = primaryTag
                if let updated = try? AppConfigStore.update({ $0.currentTaskTag = primaryTag }) {
                    self.config = updated
                } else {
                    self.config.currentTaskTag = primaryTag
                }
            }
            self.refreshUI(meetingActive: self.lastLiveSignals.isMeetingActive, nowWall: Date().timeIntervalSince1970)
        }
        cycleIntention.onDriftStateChanged = { [weak self] driftState in
            guard let self else { return }
            self.pet.updateCycleIntentionDrift(isDrifting: driftState.isDrifting, hint: driftState.driftSubtitle)
        }
        cycleIntention.onGateVisibilityChanged = { [weak self] in
            guard let self else { return }
            if self.cycleIntention.isOverlayPresented {
                self.pet.hideHoverPopover(animated: false)
            }
            self.refreshUI(meetingActive: self.lastLiveSignals.isMeetingActive, nowWall: Date().timeIntervalSince1970)
        }
        cycleIntention.beginNewCycle(trigger: "app_launch")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.cycleIntention.prewarmSnapshotInBackground()
        }
    }

    private func toggleCycleIntentionEnabled() {
        let next = !config.cycleIntentionEnabled
        if let updated = try? AppConfigStore.update({ $0.cycleIntentionEnabled = next }) {
            config = updated
        } else {
            config.cycleIntentionEnabled = next
        }
        menuBar.isCycleIntentionEnabled = next
        cycleIntention.setEnabled(next)
        pet.showBubble(next ? "已开启开局焦点推荐（每轮选 1–2 件焦点）" : "已关闭开局焦点推荐")
        logger.log(
            event: "config_saved",
            taskTag: config.currentTaskTag,
            payload: ["cycle_intention_enabled": "\(next)"]
        )
    }

    private func openCycleIntentionOverlayManually() {
        pet.hideHoverPopover(animated: false)
        let nowDate = Date()
        let onAC = powerMonitor.isOnACPower
        let cameraActiveForPresence = config.cameraPostureEnabled && onAC && !isScreenLocked && !isScreenAsleep && !isSystemAsleep
        let snap = PresenceSnapshot(
            idleSeconds: lastLiveSignals.idleSeconds,
            cameraEnabled: cameraActiveForPresence,
            cameraFacePresent: camera.isFaceRecentlyPresent,
            audioInputInUse: lastLiveSignals.effectiveMicMeeting,
            screenShareActive: lastLiveSignals.screenShareActive,
            frontmostMeetingApp: lastLiveSignals.frontmostMeetingApp,
            manualDND: manualDND
        )
        let userPresent = snap.isUserPresent(idlePauseThreshold: engine.settings.idlePauseThresholdSeconds)
        cycleIntention.requestManualOpen(
            nowDate: nowDate,
            pomodoroPhase: engine.phase,
            workElapsed: engine.workElapsed,
            isMeetingActive: lastLiveSignals.isMeetingActive,
            isManualDND: manualDND,
            isScreenAsleepOrLocked: isScreenLocked || isScreenAsleep || isSystemAsleep,
            isUserPresent: userPresent,
            idleSeconds: lastLiveSignals.idleSeconds,
            isBreakOverlayPresented: overlay.isPresented
        )
    }

    private func setupBusySignalIntegration() {
        BusySignalService.shared.configurePostMeetingArchiver(
            logger: logger,
            taskTagProvider: { [weak self] in self?.config.currentTaskTag ?? "常规专注" }
        )
        BusySignalService.shared.onPostMeetingSummary = { [weak self] summary in
            guard let self else { return }
            self.pet.showBubble(summary.toastMessage, duration: 6.5)
        }
    }

    private func setupBreakOverlay() {
        handoffService.outcomeTracker.onTelemetry = { [weak self] ev in
            guard let self else { return }
            ev.write(to: self.logger, taskTag: self.config.currentTaskTag)
        }
        overlay.onOptionalNoteChanged = { [weak self] note in
            self?.handoffService.updateOptionalUserNote(note)
        }
        overlay.onEscapeTriggered = { [weak self] in
            guard let self else { return }
            let events = self.engine.escapeBreak()
            self.processEngineEvents(events, live: self.lastLiveSignals)
            self.pet.showBubble("已紧急退出休息并记入日志")
        }
        overlay.onAdviceResult = { [weak self] result in
            guard let self else { return }
            var payload: [String: String] = [
                "used_ai": "\(result.usedAI)",
                "latency_ms": "\(result.latencyMs)",
                "model": result.model,
                "caller": "break_overlay"
            ]
            if let status = result.httpStatus {
                payload["http_status"] = "\(status)"
            }
            if let err = result.errorKind {
                payload["error_kind"] = err
            }
            if let urlErr = result.urlErrorCode {
                payload["url_error_code"] = urlErr
            }
            self.logger.log(event: "openai_advice_result", taskTag: self.config.currentTaskTag, payload: payload)
        }
    }

    private func setupCamera() {
        camera.onFaceSample = { [weak self] sample in
            guard let self, self.config.cameraPostureEnabled else { return }
            let now = Date().timeIntervalSince1970
            if let issue = self.postureEval.evaluate(sample: sample, at: now) {
                self.stats.postureAlerts += 1
                self.postureAlertUntil = now + SnoopyPetStateResolver.postureDemoDurationSeconds
                if self.pet.model.mood != .postureAlert {
                    self.pet.update(mood: .postureAlert)
                }
                let msg: String
                switch issue {
                case .tooClose: msg = "离屏幕有点近啦，稍微往后靠一点"
                case .slouching: msg = "有点低头含胸了，抬头挺胸放松肩颈"
                case .headTilted: msg = "头歪久了颈椎累，摆正一下坐姿"
                }
                self.pet.showBubble(msg, duration: 6.0)
                self.logger.log(event: "posture_alert", taskTag: self.config.currentTaskTag, payload: ["issue": issue.rawValue])
            }
        }
    }

    private func setupPowerMonitor() {
        powerMonitor.onPowerSourceChanged = { [weak self] isOnAC in
            guard let self else { return }
            if !isOnAC {
                self.camera.stopImmediately()
            } else {
                self.handleTick()
            }
        }
        powerMonitor.start()
    }

    private func setupWorkspaceNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isSystemAsleep = true
            self.pet.setScreenLockedOrAsleep(true)
            self.sleepStartedAt = Date().timeIntervalSince1970
            self.camera.stopImmediately()
            BusySignalService.shared.resetDebouncer()
            self.logger.log(
                event: "system_will_sleep",
                taskTag: self.config.currentTaskTag,
                payload: ["work_elapsed_s": "\(Int(round(self.engine.workElapsed)))"]
            )
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isSystemAsleep = false
            self.pet.setScreenLockedOrAsleep(self.isScreenLocked || self.isScreenAsleep)
            _ = self.powerMonitor.refresh()
            let now = Date().timeIntervalSince1970
            let gap = self.sleepStartedAt.map { max(0, Int(round(now - $0))) } ?? 0
            self.sleepStartedAt = nil
            self.logger.log(
                event: "system_did_wake",
                taskTag: self.config.currentTaskTag,
                payload: ["gap_s": "\(gap)"]
            )
            self.handleTick()
        }
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isScreenAsleep = true
            self.pet.setScreenLockedOrAsleep(true)
            self.camera.stopImmediately()
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isScreenAsleep = false
            self.pet.setScreenLockedOrAsleep(self.isScreenLocked || self.isSystemAsleep)
            self.handleTick()
        }

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isScreenLocked = true
            self.pet.setScreenLockedOrAsleep(true)
            self.camera.stopImmediately()
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isScreenLocked = false
            self.pet.setScreenLockedOrAsleep(self.isScreenAsleep || self.isSystemAsleep)
            self.handleTick()
        }
    }

    private func evaluateCameraGate(live: LiveSystemSignals, isOnACPower: Bool) -> CameraGateDecision {
        CameraGatePolicy.evaluate(
            CameraGateSignals(
                cameraPostureEnabled: config.cameraPostureEnabled,
                isOnACPower: isOnACPower,
                isScreenLocked: isScreenLocked,
                isScreenAsleep: isScreenAsleep,
                isSystemAsleep: isSystemAsleep,
                phase: engine.phase,
                shouldReleaseCameraImmediately: live.shouldReleaseCameraImmediately,
                manualDND: manualDND
            )
        )
    }

    private func handleTick() {
        let nowDate = Date()
        let nowWall = nowDate.timeIntervalSince1970
        let todayKey = dayKeyFormatter.string(from: nowDate)

        if engine.resetDailyCyclesIfNeeded(dayKey: todayKey) {
            todayFullFocusCycles = 0
            checkedMorningTipDayKey = nil
            if engine.phase != .breaking {
                resetPhaseStats()
            }
            logger.rotateOldLogs(referenceDate: nowDate)
        }

        updateAXTrustIfChanged(AccessibilityService.shared.isTrusted)

        let onAC = powerMonitor.refresh()
        let live = BusySignalService.shared.collect(
            highFrequencyHardwareCheck: camera.isSamplingActive,
            isSelfCameraSampling: camera.isSamplingActive,
            extraDictationWhitelist: config.audioDictationWhitelist ?? []
        )
        lastLiveSignals = live

        // B4/v2-F: Immediately stop camera hardware <= 1s whenever gate disallows sampling (mic/meeting/battery/lock/sleep/DND/away/break)
        let preGate = evaluateCameraGate(live: live, isOnACPower: onAC)
        if !preGate.allowed {
            camera.stopImmediately()
        }

        // Log intent-level busy classifier transitions without flooding per-second logs
        if live.busyIntent != lastLoggedBusyIntent {
            if live.busyIntent != .idle {
                var exposedPayload = FeatureTelemetryEvent.exposed(
                    feature: .busyIntentClassifier,
                    trigger: live.busyDecision.reason,
                    context: "\(live.busyIntent.rawValue):\(PhaseStats.sanitizeAppName(live.frontmostAppName))"
                ).payloadDictionary()
                exposedPayload["mic_owners"] = live.busyDecision.micOwnersSummary
                exposedPayload["audio_out_owners"] = live.busyDecision.audioOutOwnersSummary
                logger.log(
                    event: FeatureTelemetryEventKind.exposed.rawValue,
                    taskTag: config.currentTaskTag,
                    payload: exposedPayload
                )
            }
            lastLoggedBusyIntent = live.busyIntent
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundle = frontApp?.bundleIdentifier ?? ""
        let isPostBreakBufferPhase = (engine.phase == .postBreakBuffer)
        let cameraActiveForPresence = config.cameraPostureEnabled && onAC && !isScreenLocked && !isScreenAsleep && !isSystemAsleep
        let snap = PresenceSnapshot(
            idleSeconds: live.idleSeconds,
            cameraEnabled: cameraActiveForPresence,
            cameraFacePresent: camera.isFaceRecentlyPresent,
            audioInputInUse: live.effectiveMicMeeting,
            screenShareActive: live.screenShareActive,
            frontmostMeetingApp: live.frontmostMeetingApp,
            manualDND: manualDND,
            voiceDictationActive: live.busyIntent == .voiceDictation
        )
        let userPresent = snap.isUserPresent(idlePauseThreshold: engine.settings.idlePauseThresholdSeconds)
        let screenAsleepOrLocked = isScreenLocked || isScreenAsleep || isSystemAsleep

        // Evaluate opening cycle intention gate BEFORE ticking pomodoro work elapsed
        cycleIntention.evaluateTick(
            nowDate: nowDate,
            pomodoroPhase: engine.phase,
            workElapsed: engine.workElapsed,
            isMeetingActive: live.isMeetingActive,
            isManualDND: manualDND,
            isScreenAsleepOrLocked: screenAsleepOrLocked,
            isUserPresent: userPresent,
            idleSeconds: live.idleSeconds,
            isBreakOverlayPresented: overlay.isPresented,
            isCommsMode: commsDetector.isInCommsMode
        )
        let gatedForIntention = cycleIntention.shouldPausePomodoroTick(
            workElapsed: engine.workElapsed,
            pomodoroPhase: engine.phase
        )

        let isActiveWorkPhase = (engine.phase == .working || engine.phase == .preBreakWarning) && !gatedForIntention

        // Track post-break 20s natural return to primary work window
        if handoffService.outcomeTracker.isTracking {
            _ = handoffService.outcomeTracker.observeFrontmostApp(bundleID: frontBundle, now: nowWall)
        }

        // Full-day communication/inbox mode classifier (active work only; eye-care clock keeps ticking)
        let commsResult = commsDetector.observe(
            now: nowWall,
            frontmostAppName: live.frontmostAppName,
            frontmostBundleId: frontBundle,
            idleSeconds: live.idleSeconds,
            isActiveWorkPhase: isActiveWorkPhase && !live.isMeetingActive && !manualDND
        )
        if let transition = commsResult.transition {
            handleCommsModeTransition(transition)
        }
        engine.updatePostBreakWorkSignal(isNonCommsWorkApp: commsResult.isNonCommsWorkApp)

        if isPostBreakBufferPhase && !live.isMeetingActive && !manualDND && live.idleSeconds < 60 && commsResult.isCommsApp {
            postBreakBufferCommsSeconds += 1
        }

        // Accumulate frontmost app duration, single-screen app switches, and sanitized trail/title samples during active deep focus (exclude .comms ticks)
        if isActiveWorkPhase && !commsResult.shouldExcludeFromFocusTagging {
            let safeApp = PhaseStats.sanitizeAppName(live.frontmostAppName)
            stats.appSeconds[safeApp, default: 0] += 1
            let selfBundle = Bundle.main.bundleIdentifier ?? "com.freewindow.next"
            let isOwnApp = !frontBundle.isEmpty && frontBundle.caseInsensitiveCompare(selfBundle) == .orderedSame
            if !isOwnApp && safeApp != "UnknownApp" && safeApp != "FreeWindowNext" {
                if let prevApp = lastActiveWorkAppName, prevApp != safeApp {
                    stats.recordAppSwitch(from: prevApp, to: safeApp)
                }
                lastActiveWorkAppName = safeApp
            }
            recordActiveWorkContextSample(
                nowWall: nowWall,
                appName: safeApp,
                bundleID: frontBundle,
                frontPID: frontApp?.processIdentifier
            )
        }

        if isActiveWorkPhase {
            let safeAppForDrift = PhaseStats.sanitizeAppName(live.frontmostAppName)
            cycleIntention.observeForegroundForDrift(
                nowWall: nowWall,
                appName: safeAppForDrift,
                bundleID: frontBundle,
                sanitizedTitle: lastObservedSanitizedTitle,
                workspaceName: lastObservedWorkspace,
                isActiveWork: !live.isMeetingActive && !manualDND && !overlay.isPresented,
                isMeetingActive: live.isMeetingActive,
                isCommsMode: commsResult.shouldExemptDriftNudge,
                idleSeconds: live.idleSeconds
            )
        }

        // Observe flow state (Deep Flow / Steady / Drifting) and feed signals to AutoPomodoroEngine
        let isDriftExempt = isPostBreakBufferPhase || commsResult.shouldExemptDriftNudge
        let flowAssessment = flowDetector.observe(
            now: nowWall,
            frontmostAppName: live.frontmostAppName,
            frontmostBundleId: frontBundle,
            idleSeconds: live.idleSeconds,
            inFlowGrace: engine.isInFlowGrace,
            isActiveWork: isActiveWorkPhase && !live.isMeetingActive && !manualDND,
            isExemptFromDriftNudge: isDriftExempt
        )
        engine.updateFlowSignals(from: flowAssessment)
        handleFlowAssessmentSideEffects(flowAssessment)

        let tickSnap = PresenceSnapshot(
            idleSeconds: live.idleSeconds,
            cameraEnabled: cameraActiveForPresence,
            cameraFacePresent: camera.isFaceRecentlyPresent,
            audioInputInUse: live.effectiveMicMeeting,
            screenShareActive: live.screenShareActive,
            frontmostMeetingApp: live.frontmostMeetingApp,
            manualDND: manualDND,
            isDeepFlow: flowAssessment.isDeepFlow,
            hasNaturalBreakpoint: flowAssessment.hasNaturalBreakpoint,
            voiceDictationActive: live.busyIntent == .voiceDictation,
            isNonCommsWorkApp: commsResult.isNonCommsWorkApp
        )

        let holdFreshCycleStart = cycleIntention.shouldHoldWorkClockAtCycleStart(
            workElapsed: engine.workElapsed,
            pomodoroPhase: engine.phase
        )
        if gatedForIntention && !manualDND && !live.isMeetingActive && userPresent && !screenAsleepOrLocked {
            engine.holdWallClockAtCycleStart(nowWallTime: nowWall)
        } else {
            let events = engine.tick(
                nowWallTime: nowWall,
                signals: tickSnap,
                holdFreshCycleStart: holdFreshCycleStart
            )
            processEngineEvents(events, live: live)
            if !events.isEmpty {
                cycleIntention.evaluateTick(
                    nowDate: nowDate,
                    pomodoroPhase: engine.phase,
                    workElapsed: engine.workElapsed,
                    isMeetingActive: live.isMeetingActive,
                    isManualDND: manualDND,
                    isScreenAsleepOrLocked: screenAsleepOrLocked,
                    isUserPresent: userPresent,
                    idleSeconds: live.idleSeconds,
                    isBreakOverlayPresented: overlay.isPresented,
                    isCommsMode: commsDetector.isInCommsMode
                )
            }
        }
        let postTickGatedForIntention = cycleIntention.shouldPausePomodoroTick(
            workElapsed: engine.workElapsed,
            pomodoroPhase: engine.phase
        )

        // Mid-focus silent incremental auto-tagging (first at 10m / 600s, refresh every 15m / 900s)
        let activeForMidFocusTag = (engine.phase == .working && !postTickGatedForIntention && !live.isMeetingActive && !manualDND && !overlay.isPresented)
        if let midTicket = midFocusTagScheduler.tryBeginMidFocusTagging(
            workElapsed: engine.workElapsed,
            isActiveWorkPhase: activeForMidFocusTag
        ) {
            runAutoTaskTaggingAsync(
                appSeconds: stats.appSeconds,
                sanitizedTitles: phaseSanitizedTitles,
                titleWeights: phaseTitleWeights,
                workspaceNames: rankedPhaseWorkspaces(),
                durationSeconds: midTicket.elapsedSeconds,
                ticket: midTicket
            )
        }

        // Expire stale pending resume handoff (>45m) or present it when user becomes active again
        // (covers both paused_away -> resumed_working and brief 30..59s away returns without paused_away,
        // including returning during the post-break comms buffer).
        if handoffService.pendingResumeHandoff != nil {
            _ = handoffService.discardExpiredPendingHandoffIfNeeded(now: nowDate)
            if (engine.phase == .working || engine.phase == .postBreakBuffer) && !live.isMeetingActive && !overlay.isPresented && live.idleSeconds < 5.0 {
                if case .presentNow(let card, let trigger) = handoffService.consumePendingHandoffOnUserReturn(now: nowDate) {
                    presentResumeHandoffCard(card, trigger: trigger, nowWall: nowWall)
                }
            }
        }

        // Daily first-work-start morning rhythm strategy tip (integrated into Morning Planner when cycleIntentionEnabled)
        if !config.cycleIntentionEnabled && engine.phase == .working && !postTickGatedForIntention && !live.isMeetingActive && !overlay.isPresented && checkedMorningTipDayKey != todayKey {
            checkedMorningTipDayKey = todayKey
            deliverMorningRhythmTipIfAvailable(date: nowDate)
        }

        // Periodic dual-screen scene learning & restrained proactive alignment suggestion
        if engine.phase == .working && !postTickGatedForIntention && !live.isMeetingActive && !overlay.isPresented && !manualDND {
            _ = workspaceOrchestrator.sampleAndEvaluateSceneIfNeeded(now: nowDate)
        }

        let postGate = evaluateCameraGate(live: live, isOnACPower: onAC)
        if postGate.allowed {
            camera.scheduleIntermittentSampleIfDue(now: nowWall)
        } else {
            camera.stopImmediately()
        }

        refreshUI(meetingActive: live.isMeetingActive, nowWall: nowWall)
    }

    private func processEngineEvents(_ events: [AutoPomodoroEvent], live: LiveSystemSignals) {
        let nowWall = Date().timeIntervalSince1970
        for ev in events {
            switch ev {
            case .enteredPreBreakWarning(let rem):
                preBreakCachedSnapshot = capturePreBreakContextSnapshot(live: live)
                logger.log(
                    event: "pre_break_warning",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "remaining_s": "\(rem)",
                        "work_elapsed_s": "\(Int(round(engine.workElapsed)))"
                    ]
                )
            case .enteredFlowGrace(let extraCap):
                flowDetector.beginGraceAnchor(appName: live.frontmostAppName)
                preBreakCachedSnapshot = capturePreBreakContextSnapshot(live: live)
                logger.logFeature(
                    .exposed(
                        feature: .flowNaturalBreak,
                        trigger: "deep_flow_target_reached",
                        context: "extra_cap_s=\(extraCap);app=\(PhaseStats.sanitizeAppName(live.frontmostAppName))"
                    ),
                    taskTag: config.currentTaskTag
                )
            case .startedBreakFromFlowGrace(let reason, let graceUsed):
                lastBreakStartedFromFlowGraceAt = nowWall
                flowDetector.resetGraceAnchor()
                logger.logFeature(
                    .acted(
                        feature: .flowNaturalBreak,
                        action: reason.rawValue,
                        latencySeconds: Double(graceUsed)
                    ),
                    taskTag: config.currentTaskTag
                )
            case .startedBreak(let isLong, let dur):
                handoffService.clearPendingHandoff()
                flushCommsSessionIfNeeded(reason: "break_started")
                let actualElapsed = Int(round(engine.workElapsed))
                let deepFocusElapsed = max(0, actualElapsed - stats.commsSeconds)
                cycleIntention.finalizeCycleOutcome(
                    actualElapsedSeconds: actualElapsed,
                    actualTag: config.currentTaskTag,
                    actualCanonicalTaskID: lastMatchedTask?.id
                )
                if DailyFocusStats.isFullFocusCycle(workElapsedSeconds: actualElapsed) {
                    todayFullFocusCycles += 1
                }
                stats.focusMinutes = Int(round(Double(actualElapsed) / 60.0))
                stats.taskTag = config.currentTaskTag
                if let matched = lastMatchedTask,
                   matched.compactDisplayTag() == config.currentTaskTag || stats.canonicalTaskTitle == nil {
                    stats.canonicalTaskTitle = matched.title
                }
                let preBreakSnap = capturePreBreakContextSnapshot(live: live)
                let segmentAppSeconds = stats.appSeconds
                let segmentTitles = phaseSanitizedTitles
                let segmentTitleWeights = phaseTitleWeights
                let segmentWorkspaces = rankedPhaseWorkspaces()
                let finalTicket = midFocusTagScheduler.beginFinalSegmentTagging(
                    durationSeconds: actualElapsed,
                    trigger: "break_started"
                )
                camera.stopImmediately()
                pet.dismissSceneNudge(reason: "dismissed", notify: false)
                overlay.present(stats: stats, isLongBreak: isLong, remainingText: formatClock(dur), config: config)
                handoffService.beginBreakSession(
                    snapshot: preBreakSnap,
                    config: config,
                    apiKey: OpenAIAdvisorClient.resolveAPIKey(config: config)
                ) { [weak self] result in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.logger.log(
                            event: "break_handoff_refined",
                            taskTag: self.config.currentTaskTag,
                            payload: result.sanitizedLogPayload()
                        )
                    }
                }
                if deepFocusElapsed >= 300 {
                    runAutoTaskTaggingAsync(
                        appSeconds: segmentAppSeconds,
                        sanitizedTitles: segmentTitles,
                        titleWeights: segmentTitleWeights,
                        workspaceNames: segmentWorkspaces,
                        durationSeconds: deepFocusElapsed,
                        ticket: finalTicket
                    )
                }
                logger.log(
                    event: "break_started",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "segment_id": finalTicket.segmentID,
                        "is_long": "\(isLong)",
                        "duration_s": "\(dur)",
                        "focus_minutes": "\(stats.focusMinutes)",
                        "work_elapsed_s": "\(actualElapsed)",
                        "comms_seconds": "\(stats.commsSeconds)",
                        "deep_focus_seconds": "\(deepFocusElapsed)",
                        "app_switches": "\(stats.appSwitches)",
                        "app_switch_pairs": stats.compactAppSwitchPairsJSON(),
                        "cross_screen_switches": "\(stats.crossScreenSwitches)",
                        "window_actions": "\(stats.windowActions)",
                        "app_seconds": stats.compactAppSecondsJSON()
                    ]
                )
            case .breakCompleted(let cycles):
                overlay.dismiss()
                let delivery = handoffService.completeBreakAndDecideDelivery(
                    idleSeconds: live.idleSeconds,
                    isAwayPhase: engine.phase == .pausedAway,
                    now: Date()
                )
                let wasDeferred: Bool
                if case .deferredUntilReturn = delivery {
                    wasDeferred = true
                } else {
                    wasDeferred = false
                }
                preBreakCachedSnapshot = nil
                lastBreakStartedFromFlowGraceAt = nil
                flowDetector.resetFocusSession()
                resetPhaseStats()
                logger.log(
                    event: "break_completed",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "cycles": "\(cycles)",
                        "handoff_deferred": wasDeferred ? "true" : "false"
                    ]
                )
                let enteringBuffer = events.contains {
                    if case .enteredPostBreakBuffer = $0 { return true }
                    return false
                }
                if !enteringBuffer {
                    cycleIntention.beginNewCycle(trigger: "break_completed")
                }
                switch delivery {
                case .presentNow(let card, let trigger):
                    presentResumeHandoffCard(card, trigger: trigger, nowWall: nowWall)
                case .deferredUntilReturn:
                    // User is currently away from desk: suspend silently (no card, no feature_exposed, no 20s timer).
                    break
                case .expiredAndDiscarded, .none:
                    if enteringBuffer {
                        let bufMins = max(1, Int(round(engine.settings.postBreakBufferSeconds / 60.0)))
                        pet.showBubble("休息结束！进入 \(bufMins) 分钟清消息缓冲，回到主工作 2 分钟自动开工", duration: 6.0)
                    } else {
                        pet.showBubble("休息结束！开始新一轮 \(config.workMinutes) 分钟专注")
                    }
                }
            case .enteredPostBreakBuffer(let dur):
                postBreakBufferCommsSeconds = 0
                logger.log(
                    event: "post_break_buffer_started",
                    taskTag: config.currentTaskTag,
                    payload: ["duration_s": "\(dur)"]
                )
                logger.logFeature(
                    .exposed(
                        feature: .postBreakCommsBuffer,
                        trigger: "break_completed",
                        context: "duration_s=\(dur)"
                    ),
                    taskTag: config.currentTaskTag
                )
            case .endedPostBreakBuffer(let reason, let dur):
                let bufferComms = postBreakBufferCommsSeconds
                postBreakBufferCommsSeconds = 0
                logger.log(
                    event: "post_break_buffer_ended",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "duration_s": "\(dur)",
                        "reason": reason.rawValue,
                        "comms_seconds": "\(bufferComms)"
                    ]
                )
                switch reason {
                case .returnedToWork:
                    logger.logFeature(
                        .acted(
                            feature: .postBreakCommsBuffer,
                            action: "returned_to_work",
                            latencySeconds: Double(dur)
                        ),
                        taskTag: config.currentTaskTag
                    )
                    cycleIntention.beginNewCycle(trigger: "post_break_buffer_returned_to_work")
                    if !cycleIntention.isEnabled {
                        pet.showBubble("已自动切入新一轮 \(config.workMinutes) 分钟深度专注", duration: 4.5)
                    }
                case .timeout:
                    if bufferComms > 0 {
                        logger.logFeature(
                            .acted(
                                feature: .postBreakCommsBuffer,
                                action: "used_full_buffer",
                                latencySeconds: Double(dur)
                            ),
                            taskTag: config.currentTaskTag
                        )
                    } else {
                        logger.logFeature(
                            .ignored(feature: .postBreakCommsBuffer, reason: .timeout),
                            taskTag: config.currentTaskTag
                        )
                    }
                    cycleIntention.beginNewCycle(trigger: "post_break_buffer_timeout")
                    if !cycleIntention.isEnabled {
                        pet.showBubble("清消息缓冲已满，平滑切入护眼用屏计时", duration: 4.5)
                    }
                case .manualSkip:
                    logger.logFeature(
                        .overridden(
                            feature: .postBreakCommsBuffer,
                            override: "manual_skip",
                            withinSeconds: Double(dur)
                        ),
                        taskTag: config.currentTaskTag
                    )
                    cycleIntention.beginNewCycle(trigger: "post_break_buffer_manual_skip")
                case .interrupted:
                    cycleIntention.beginNewCycle(trigger: "post_break_buffer_interrupted")
                case .naturalBreakReset:
                    cycleIntention.beginNewCycle(trigger: "post_break_buffer_natural_reset")
                }
            case .pausedForMeeting:
                flushCommsSessionIfNeeded(reason: "paused_meeting")
                stats.meetingPauses += 1
                var payload: [String: String] = [
                    "segment_id": midFocusTagScheduler.currentSegmentID,
                    "reason": live.meetingReason ?? "unknown",
                    "front_app": PhaseStats.sanitizeAppName(live.frontmostAppName),
                    "work_elapsed_s": "\(Int(round(engine.workElapsed)))",
                    "app_switches": "\(stats.appSwitches)",
                    "app_switch_pairs": stats.compactAppSwitchPairsJSON(),
                    "app_seconds": stats.compactAppSecondsJSON(),
                    "mic_owners": live.busyDecision.micOwnersSummary,
                    "audio_out_owners": live.busyDecision.audioOutOwnersSummary
                ]
                if live.micSustainedSeconds > 0 {
                    payload["mic_sustained_s"] = "\(Int(round(live.micSustainedSeconds)))"
                }
                logger.log(
                    event: "paused_meeting",
                    taskTag: config.currentTaskTag,
                    payload: payload
                )
            case .pausedAway:
                flushCommsSessionIfNeeded(reason: "paused_away")
                stats.awayPauses += 1
                logger.log(
                    event: "paused_away",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "segment_id": midFocusTagScheduler.currentSegmentID,
                        "idle_s": "\(Int(round(live.idleSeconds)))",
                        "work_elapsed_s": "\(Int(round(engine.workElapsed)))",
                        "app_switches": "\(stats.appSwitches)",
                        "app_switch_pairs": stats.compactAppSwitchPairsJSON(),
                        "app_seconds": stats.compactAppSecondsJSON()
                    ]
                )
            case .pausedDND:
                flushCommsSessionIfNeeded(reason: "paused_dnd")
                logger.log(
                    event: "paused_dnd",
                    taskTag: config.currentTaskTag,
                    payload: ["work_elapsed_s": "\(Int(round(engine.workElapsed)))"]
                )
            case .resumedWorking:
                logger.log(
                    event: "resumed_working",
                    taskTag: config.currentTaskTag,
                    payload: ["work_elapsed_s": "\(Int(round(engine.workElapsed)))"]
                )
                if !live.isMeetingActive && !overlay.isPresented {
                    if case .presentNow(let card, let trigger) = handoffService.consumePendingHandoffOnUserReturn(now: Date()) {
                        presentResumeHandoffCard(card, trigger: trigger, nowWall: nowWall)
                    }
                }
            case .autoResetAfterNaturalBreak(let secs):
                flushCommsSessionIfNeeded(reason: "natural_break_reset")
                let prevElapsed = Int(round(engine.lastResetWorkElapsed))
                let prevComms = stats.commsSeconds
                let deepFocusElapsed = max(0, prevElapsed - prevComms)
                let appJson = stats.compactAppSecondsJSON()
                let segmentAppSwitches = stats.appSwitches
                let segmentSwitchPairsJson = stats.compactAppSwitchPairsJSON()
                let segmentAppSeconds = stats.appSeconds
                let segmentTitles = phaseSanitizedTitles
                let segmentTitleWeights = phaseTitleWeights
                let segmentWorkspaces = rankedPhaseWorkspaces()
                let finalTicket = midFocusTagScheduler.beginFinalSegmentTagging(
                    durationSeconds: prevElapsed,
                    trigger: "natural_break_reset"
                )
                if prevElapsed > 0 {
                    cycleIntention.finalizeCycleOutcome(
                        actualElapsedSeconds: prevElapsed,
                        actualTag: config.currentTaskTag,
                        actualCanonicalTaskID: lastMatchedTask?.id
                    )
                }
                flowDetector.resetFocusSession()
                resetPhaseStats()
                cycleIntention.beginNewCycle(trigger: "natural_break_reset")
                if deepFocusElapsed >= 300 {
                    runAutoTaskTaggingAsync(
                        appSeconds: segmentAppSeconds,
                        sanitizedTitles: segmentTitles,
                        titleWeights: segmentTitleWeights,
                        workspaceNames: segmentWorkspaces,
                        durationSeconds: deepFocusElapsed,
                        ticket: finalTicket
                    )
                }
                logger.log(
                    event: "auto_reset_natural_break",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "segment_id": finalTicket.segmentID,
                        "paused_s": "\(secs)",
                        "work_elapsed_s": "\(prevElapsed)",
                        "comms_seconds": "\(prevComms)",
                        "deep_focus_seconds": "\(deepFocusElapsed)",
                        "app_switches": "\(segmentAppSwitches)",
                        "app_switch_pairs": segmentSwitchPairsJson,
                        "app_seconds": appJson
                    ]
                )
            case .snoozedFromWarning(let added):
                logger.log(
                    event: "pre_break_snooze",
                    taskTag: config.currentTaskTag,
                    payload: [
                        "added_s": "\(added)",
                        "work_elapsed_s": "\(Int(round(engine.workElapsed)))"
                    ]
                )
            case .escapedBreak(let rem):
                if let graceAt = lastBreakStartedFromFlowGraceAt {
                    logger.logFeature(
                        .overridden(
                            feature: .flowNaturalBreak,
                            override: "break_escape",
                            withinSeconds: max(0, nowWall - graceAt)
                        ),
                        taskTag: config.currentTaskTag
                    )
                    lastBreakStartedFromFlowGraceAt = nil
                }
                handoffService.clearBreakSession()
                handoffService.clearPendingHandoff()
                handoffService.outcomeTracker.reset()
                preBreakCachedSnapshot = nil
                flowDetector.resetFocusSession()
                resetPhaseStats()
                cycleIntention.beginNewCycle(trigger: "break_escape")
                logger.log(event: "break_escape", taskTag: config.currentTaskTag, payload: ["remaining_s": "\(rem)"])
            }
        }
    }

    private func presentResumeHandoffCard(_ card: ResumeHandoffCard, trigger: String, nowWall: TimeInterval) {
        _ = handoffService.outcomeTracker.beginTracking(
            card: card,
            trigger: trigger,
            now: nowWall
        )
        pet.showResumeHandoff(card, duration: BreakContextHandoffService.defaultAutoFadeSeconds)
    }

    private func resetPhaseStats() {
        let canonical = (lastMatchedTask?.compactDisplayTag() == config.currentTaskTag) ? lastMatchedTask?.title : nil
        stats = PhaseStats(taskTag: config.currentTaskTag, canonicalTaskTitle: canonical, focusMinutes: config.workMinutes)
        lastActiveWorkAppName = nil
        phaseSanitizedTitles.removeAll()
        phaseTitleWeights.removeAll()
        phaseWorkspaceWeights.removeAll()
        phaseGitRepoWeights.removeAll()
        phaseProjectDirWeights.removeAll()
        phaseURLDomainWeights.removeAll()
        recentTrailSamples.removeAll()
        lastObservedSanitizedTitle = nil
        lastObservedWorkspace = nil
        lastObservedRuleSignal = WorkspaceRuleSignal()
        lastTitleSampleAt = 0
        _ = midFocusTagScheduler.resetForNewSegment()
        commsDetector.resetForNewCycle()
    }

    private func flushCommsSessionIfNeeded(reason: String) {
        if let transition = commsDetector.forceExitIfNeeded(reason: reason) {
            handleCommsModeTransition(transition)
        }
    }

    private func handleCommsModeTransition(_ transition: CommsModeTransition) {
        switch transition {
        case .entered(let appName, _, let dwellSeconds, let preTriggerAppSeconds):
            stats.excludeCommsAppSeconds(preTriggerAppSeconds)
            logger.log(
                event: "comms_mode_entered",
                taskTag: config.currentTaskTag,
                payload: [
                    "app": appName,
                    "dwell_s": "\(dwellSeconds)"
                ]
            )
            logger.logFeature(
                .exposed(
                    feature: .commsModeClassifier,
                    trigger: "sustained_comms_dwell",
                    context: "app=\(appName);dwell_s=\(dwellSeconds)"
                ),
                taskTag: config.currentTaskTag
            )
        case .exited(let primaryAppName, let durationSeconds, let commsAppSeconds, let reason):
            stats.commsSeconds += durationSeconds
            logger.log(
                event: "comms_mode_exited",
                taskTag: config.currentTaskTag,
                payload: [
                    "app": primaryAppName,
                    "duration_s": "\(durationSeconds)",
                    "reason": reason,
                    "app_seconds": CommsModeDetector.compactAppSecondsJSON(commsAppSeconds)
                ]
            )
            logger.logFeature(
                .acted(
                    feature: .commsModeClassifier,
                    action: "comms_session:\(reason)",
                    latencySeconds: Double(durationSeconds)
                ),
                taskTag: config.currentTaskTag
            )
        }
    }

    private func rankedPhaseWorkspaces(limit: Int = 5) -> [String] {
        phaseWorkspaceWeights
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    private func handleFlowAssessmentSideEffects(_ assessment: FlowAssessment) {
        if let nudge = assessment.driftNudge {
            pet.showBubble(nudge.message, duration: 6.5)
            logger.logFeature(
                .exposed(
                    feature: .flowDriftNudge,
                    trigger: "sustained_drifting",
                    context: "score=\(assessment.flowScore);switches=\(assessment.appSwitchesInWindow);cooldown_s=\(Int(round(nudge.cooldownSeconds)))"
                ),
                taskTag: config.currentTaskTag
            )
        }
        if let feedback = assessment.driftFeedback {
            switch feedback.outcome {
            case .acted:
                logger.logFeature(
                    .acted(
                        feature: .flowDriftNudge,
                        action: "returned_to_single_app",
                        latencySeconds: feedback.latencySeconds
                    ),
                    taskTag: config.currentTaskTag
                )
            case .ignored:
                logger.logFeature(
                    .ignored(feature: .flowDriftNudge, reason: .timeout),
                    taskTag: config.currentTaskTag
                )
            }
        }
    }

    private func recordActiveWorkContextSample(
        nowWall: TimeInterval,
        appName: String,
        bundleID: String,
        frontPID: pid_t?
    ) {
        let selfBundle = Bundle.main.bundleIdentifier ?? "com.freewindow.next"
        if bundleID.caseInsensitiveCompare(selfBundle) != .orderedSame && !appName.isEmpty {
            recentTrailSamples.append((ts: nowWall, appName: appName, bundleID: bundleID))
            let cutoff = nowWall - 300.0
            if recentTrailSamples.count > 320 {
                recentTrailSamples.removeAll { $0.ts < cutoff }
            }
        }

        if let pid = frontPID,
           bundleID.caseInsensitiveCompare(selfBundle) != .orderedSame,
           AccessibilityService.shared.isTrusted,
           (nowWall - lastTitleSampleAt) >= 10.0 {
            lastTitleSampleAt = nowWall
            let rawTitle = AccessibilityService.shared.focusedWindowTitle(for: pid)
            let docPath = AccessibilityService.shared.focusedWindowDocumentPath(for: pid)
            if let rawTitle {
                let sanitized = BreakContextSanitizer.sanitizeWindowTitle(rawTitle)
                lastObservedSanitizedTitle = sanitized.isEmpty ? nil : sanitized
                if !sanitized.isEmpty {
                    phaseTitleWeights[sanitized, default: 0] += 10
                    if phaseTitleWeights.count > 48 {
                        if let lowest = phaseTitleWeights.min(by: { $0.value < $1.value })?.key {
                            phaseTitleWeights.removeValue(forKey: lowest)
                        }
                    }
                    if phaseSanitizedTitles.last != sanitized {
                        phaseSanitizedTitles.append(sanitized)
                        if phaseSanitizedTitles.count > 24 {
                            phaseSanitizedTitles.removeFirst(phaseSanitizedTitles.count - 24)
                        }
                    }
                }
            }
            if let ws = WorkspaceContextExtractor.extractWorkspaceName(
                appName: appName,
                windowTitle: rawTitle,
                documentPath: docPath
            ) {
                lastObservedWorkspace = ws
                phaseWorkspaceWeights[ws, default: 0] += 10
            } else {
                lastObservedWorkspace = nil
            }
            let richSignal = WorkspaceRuleSignalExtractor.extract(
                appName: appName,
                windowTitle: rawTitle,
                documentPath: docPath
            )
            lastObservedRuleSignal = richSignal
            for repo in richSignal.gitRepoRoots {
                phaseGitRepoWeights[repo, default: 0] += 10
            }
            for dir in richSignal.projectDirectories {
                phaseProjectDirWeights[dir, default: 0] += 10
            }
            for domain in richSignal.urlDomains {
                phaseURLDomainWeights[domain, default: 0] += 10
            }
        }
    }

    private func captureLiveWorkspaceRuleSignal() -> WorkspaceRuleSignal {
        if AccessibilityService.shared.isTrusted,
           let front = NSWorkspace.shared.frontmostApplication,
           let frontName = front.localizedName {
            let selfBundle = Bundle.main.bundleIdentifier ?? "com.freewindow.next"
            let isOwnApp = (front.bundleIdentifier ?? "").caseInsensitiveCompare(selfBundle) == .orderedSame
            if !isOwnApp {
                let rawTitle = AccessibilityService.shared.focusedWindowTitle(for: front.processIdentifier)
                let docPath = AccessibilityService.shared.focusedWindowDocumentPath(for: front.processIdentifier)
                let live = WorkspaceRuleSignalExtractor.extract(
                    appName: frontName,
                    windowTitle: rawTitle,
                    documentPath: docPath
                )
                if !live.isEmpty {
                    lastObservedRuleSignal = live
                    if let ws = live.workspaceNames.first {
                        lastObservedWorkspace = ws
                    }
                    return live
                }
            }
        }
        return lastObservedRuleSignal
    }

    private func rankedKeys(_ weights: [String: Int], limit: Int = 4) -> [String] {
        weights
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    private func buildRecentAppTrail(nowWall: TimeInterval) -> [AppTrailEntry] {
        let cutoff = nowWall - 300.0
        var counts: [String: (appName: String, bundleID: String, seconds: Int)] = [:]
        for sample in recentTrailSamples where sample.ts >= cutoff {
            let key = sample.bundleID.isEmpty ? sample.appName : sample.bundleID
            if var cur = counts[key] {
                cur.seconds += 1
                counts[key] = cur
            } else {
                counts[key] = (sample.appName, sample.bundleID, 1)
            }
        }
        return counts.values
            .sorted { $0.seconds > $1.seconds }
            .prefix(5)
            .map { AppTrailEntry(appName: $0.appName, bundleID: $0.bundleID, durationSeconds: $0.seconds) }
    }

    private func capturePreBreakContextSnapshot(live: LiveSystemSignals) -> PreBreakContextSnapshot {
        let nowDate = Date()
        let nowWall = nowDate.timeIntervalSince1970
        let selfBundle = Bundle.main.bundleIdentifier ?? "com.freewindow.next"
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundle = frontApp?.bundleIdentifier ?? ""
        let frontName = frontApp?.localizedName ?? live.frontmostAppName

        if frontBundle.caseInsensitiveCompare(selfBundle) == .orderedSame, let cached = preBreakCachedSnapshot {
            return cached
        }

        let focusedTitle: String? = (frontApp != nil && AccessibilityService.shared.isTrusted)
            ? AccessibilityService.shared.focusedWindowTitle(for: frontApp!.processIdentifier)
            : phaseSanitizedTitles.last
        let docPath: String? = (frontApp != nil && AccessibilityService.shared.isTrusted)
            ? AccessibilityService.shared.focusedWindowDocumentPath(for: frontApp!.processIdentifier)
            : nil
        let currentWorkspace = WorkspaceContextExtractor.extractWorkspaceName(
            appName: frontName,
            windowTitle: focusedTitle,
            documentPath: docPath
        ) ?? rankedPhaseWorkspaces(limit: 1).first

        let activeCandidates = memoryHubLoader.loadActiveTasks()
        var mergedWorkspaces = rankedPhaseWorkspaces(limit: 4)
        if let currentWorkspace, !mergedWorkspaces.contains(currentWorkspace) {
            mergedWorkspaces.insert(currentWorkspace, at: 0)
        }
        var liveWeights = phaseTitleWeights
        if let focusedTitle {
            let safeFocused = BreakContextSanitizer.sanitizeWindowTitle(focusedTitle)
            if !safeFocused.isEmpty {
                liveWeights[safeFocused, default: 0] += 20
            }
        }
        let matchedCandidate: MemoryHubTaskCandidate? =
            MemoryHubTaskMatcher.match(
                candidates: activeCandidates,
                workspaceNames: mergedWorkspaces,
                weightedKeywords: liveWeights,
                fallbackKeywords: [config.currentTaskTag]
            )?.candidate
            ?? lastMatchedTask

        return PreBreakContextSnapshot(
            primaryAppName: frontName,
            primaryBundleID: frontBundle,
            windowTitle: focusedTitle,
            recentAppTrail: buildRecentAppTrail(nowWall: nowWall),
            taskTag: config.currentTaskTag,
            optionalUserNote: overlay.currentOptionalNote,
            workspaceName: currentWorkspace,
            matchedTask: matchedCandidate,
            capturedAt: nowDate
        )
    }

    private func runAutoTaskTaggingAsync(
        appSeconds: [String: Int],
        sanitizedTitles: [String],
        titleWeights: [String: Int],
        workspaceNames: [String],
        durationSeconds: Int,
        ticket: FocusSegmentTagTicket
    ) {
        let activeCandidates = cycleIntention.loadActiveTasksAfterTriageAndTTL()
        let deterministicRules = cycleIntention.taskRulesStore.loadRules()
        let gitRepoRoots = rankedKeys(phaseGitRepoWeights, limit: 4)
        let projectDirs = rankedKeys(phaseProjectDirWeights, limit: 4)
        let urlDomains = rankedKeys(phaseURLDomainWeights, limit: 4)

        let snapshot: TaskSegmentSnapshot
        if !titleWeights.isEmpty {
            snapshot = TaskSegmentSnapshot.fromWeightedSamples(
                appSeconds: appSeconds,
                titleWeights: titleWeights,
                workspaceNames: workspaceNames,
                durationSeconds: durationSeconds,
                fallbackTaskTag: config.currentTaskTag,
                memoryHubCandidates: activeCandidates,
                gitRepoRoots: gitRepoRoots,
                projectDirectories: projectDirs,
                urlDomains: urlDomains,
                deterministicRules: deterministicRules
            )
        } else {
            snapshot = TaskSegmentSnapshot(
                appSeconds: appSeconds,
                windowTitleKeywords: sanitizedTitles,
                workspaceNames: workspaceNames,
                memoryHubCandidates: activeCandidates,
                gitRepoRoots: gitRepoRoots,
                projectDirectories: projectDirs,
                urlDomains: urlDomains,
                deterministicRules: deterministicRules,
                durationSeconds: durationSeconds,
                fallbackTaskTag: config.currentTaskTag
            )
        }
        if let matchedRule = DeterministicTaskRuleMatcher.match(
            rules: deterministicRules,
            signal: snapshot.workspaceRuleSignal()
        ) {
            cycleIntention.taskRulesStore.recordHit(id: matchedRule.rule.id)
        }
        let apiKey = OpenAIAdvisorClient.resolveAPIKey(config: config)
        let cfgCopy = config
        AutoTaskTagger.tagSegment(
            snapshot: snapshot,
            config: cfgCopy,
            apiKey: apiKey
        ) { [weak self] result in
            guard let self else { return }
            defer { self.midFocusTagScheduler.finishTagging(ticket: ticket) }

            // Drop stale interim callbacks if the focus segment already rotated while the request was in flight.
            if ticket.isInterim && !self.midFocusTagScheduler.isCurrentGeneration(ticket.generation) {
                return
            }

            if let matchedID = result.canonicalTaskID,
               let cand = MemoryHubTaskMatcher.findByID(matchedID, in: activeCandidates) {
                self.lastMatchedTask = cand
            }
            self.logger.log(
                event: "auto_task_tagged",
                taskTag: result.tag,
                payload: result.logPayload(
                    for: snapshot,
                    segmentID: ticket.segmentID,
                    isInterim: ticket.isInterim,
                    trigger: ticket.trigger
                )
            )
            self.logger.logFeature(
                .exposed(
                    feature: .autoTaskTagger,
                    trigger: ticket.trigger,
                    context: result.telemetryPayload(trigger: ticket.trigger)["context"] ?? "source=\(result.source);tag=\(result.tag)"
                ),
                taskTag: result.tag
            )

            let currentTag = self.config.currentTaskTag
            let lastAutoTag = self.lastAutoTagInfo?.tag ?? MidFocusAutoTagScheduler.restoredAutoAdoptedTag(from: self.config)
            let hasLockedFocus = self.cycleIntention.hasActiveUserLockedFocus
            if MidFocusAutoTagScheduler.shouldAutoAdoptTag(
                currentTag: currentTag,
                lastAutoAdoptedTag: lastAutoTag,
                newTag: result.tag,
                hasLockedCycleIntention: hasLockedFocus
            ) {
                if let updated = try? AppConfigStore.update({ cfg in
                    cfg.currentTaskTag = result.tag
                    cfg.lastAutoTaskTag = result.tag
                }) {
                    self.config = updated
                } else {
                    self.config.currentTaskTag = result.tag
                    self.config.lastAutoTaskTag = result.tag
                }
                self.stats.taskTag = result.tag
                self.stats.canonicalTaskTitle = result.canonicalTaskTitle
                self.pet.model.canonicalTaskTitle = result.canonicalTaskTitle
                self.pet.update(taskTag: result.tag)
                self.syncPetTaskMetadata(for: result.tag, candidates: activeCandidates)
                self.menuBar.currentTag = result.tag
                self.lastAutoTagInfo = (tag: result.tag, taggedAt: Date().timeIntervalSince1970)
            } else if MidFocusAutoTagScheduler.canRefreshAutoTag(
                currentTag: currentTag,
                lastAutoAdoptedTag: lastAutoTag,
                hasLockedCycleIntention: hasLockedFocus
            ) && result.tag == currentTag {
                if result.tag != MidFocusAutoTagScheduler.defaultTaskTag && self.config.lastAutoTaskTag != result.tag {
                    if let updated = try? AppConfigStore.update({ $0.lastAutoTaskTag = result.tag }) {
                        self.config = updated
                    } else {
                        self.config.lastAutoTaskTag = result.tag
                    }
                }
                if let fullTitle = result.canonicalTaskTitle {
                    self.stats.canonicalTaskTitle = fullTitle
                    self.pet.model.canonicalTaskTitle = fullTitle
                }
                self.syncPetTaskMetadata(for: currentTag, candidates: activeCandidates)
                self.lastAutoTagInfo = (tag: result.tag, taggedAt: Date().timeIntervalSince1970)
            }
        }
    }

    private func syncPetTaskMetadata(
        for taskTag: String,
        candidates: [MemoryHubTaskCandidate]? = nil
    ) {
        let activeCandidates = candidates ?? memoryHubLoader.loadActiveTasks()
        let metadata = PetHUDTaskMetadataResolver.resolve(
            taskTag: taskTag,
            candidates: activeCandidates,
            preferredCandidate: lastMatchedTask
        )
        lastMetadataSyncedTag = taskTag
        pet.setTaskMetadata(metadata)
    }

    private func deliverMorningRhythmTipIfAvailable(date: Date) {
        guard let delivery = rhythmMemoryStore.morningTipForToday(date: date, markShown: true) else {
            return
        }
        pet.showBubble("今日节律：\(delivery.tip)", duration: 9.0)
        logger.log(
            event: delivery.telemetryEvent,
            taskTag: config.currentTaskTag,
            payload: delivery.telemetryPayload,
            now: date
        )
    }

    private func refreshUI(meetingActive: Bool, nowWall: TimeInterval) {
        let clock = formatClock(engine.displayRemainingSeconds)
        let totalSecs: Double = {
            if engine.phase == .breaking {
                return max(1.0, engine.isCurrentBreakLong ? engine.settings.longBreakSeconds : engine.settings.shortBreakSeconds)
            }
            if engine.phase == .postBreakBuffer {
                return max(1.0, engine.settings.postBreakBufferSeconds)
            }
            return max(1.0, engine.activeWorkTarget)
        }()
        let frac = max(0.0, min(1.0, Double(engine.displayRemainingSeconds) / totalSecs))
        let lockedLabel = cycleIntention.lockedIntention?.petDisplayLabel
        let lockedFullLabels = cycleIntention.lockedIntention?.fullLockedTitles ?? []
        let awaitingIntention = cycleIntention.shouldPausePomodoroTick(
            workElapsed: engine.workElapsed,
            pomodoroPhase: engine.phase
        )
        pet.updateCycleIntentionState(
            lockedLabel: lockedLabel,
            fullLabels: lockedFullLabels,
            isAwaiting: awaitingIntention
        )
        let showWarning = (engine.phase == .preBreakWarning)

        menuBar.isAXTrusted = lastKnownAXTrusted
        menuBar.isDND = manualDND
        menuBar.isCycleIntentionEnabled = config.cycleIntentionEnabled
        menuBar.currentTag = config.currentTaskTag
        menuBar.todayFullFocusCycles = todayFullFocusCycles

        let nextMood: PetMood
        let nextLabel: String
        let nextMenuTitle: String

        switch engine.phase {
        case .working:
            if awaitingIntention {
                nextMood = .focused
                nextLabel = "待选焦点"
                nextMenuTitle = "🎯 \(clock)"
            } else if nowWall < postureAlertUntil {
                nextMood = .postureAlert
                nextLabel = "注意坐姿"
                nextMenuTitle = engine.isInFlowGrace ? "✨ \(clock)" : (commsDetector.isInCommsMode ? "💬 \(clock)" : "🍅 \(clock)")
            } else if commsDetector.isInCommsMode {
                nextMood = .commsMode
                nextLabel = "沟通处理"
                nextMenuTitle = "💬 \(clock)"
            } else if engine.isInFlowGrace {
                nextMood = .focused
                nextLabel = "心流宽限"
                nextMenuTitle = "✨ \(clock)"
            } else {
                nextMood = .focused
                nextLabel = "专注中"
                nextMenuTitle = "🍅 \(clock)"
            }
        case .preBreakWarning:
            nextMood = .warning15s
            nextLabel = "即将休息"
            nextMenuTitle = "⏰ \(clock)"
        case .breaking:
            nextMood = .breaking
            nextLabel = "休息中"
            nextMenuTitle = "☕ \(clock)"
            overlay.updateRemaining(clock)
        case .postBreakBuffer:
            if nowWall < postureAlertUntil {
                nextMood = .postureAlert
                nextLabel = "注意坐姿"
            } else {
                nextMood = .postBreakBuffer
                nextLabel = "清消息缓冲"
            }
            nextMenuTitle = "📬 \(clock)"
        case .pausedMeeting:
            nextMood = .meetingPaused
            nextLabel = "开会暂停"
            nextMenuTitle = "🎙 \(clock)"
        case .pausedAway:
            nextMood = .awayPaused
            nextLabel = "离席暂停"
            nextMenuTitle = "💤 \(clock)"
        case .pausedDND:
            nextMood = .awayPaused
            nextLabel = "勿扰暂停"
            nextMenuTitle = "🔕 \(clock)"
        }

        if lastMetadataSyncedTag != config.currentTaskTag {
            syncPetTaskMetadata(for: config.currentTaskTag)
        }
        pet.update(
            mood: nextMood,
            isInFlowGrace: engine.isInFlowGrace,
            countdownText: clock,
            remainingFraction: frac,
            statusLabel: nextLabel,
            taskTag: config.currentTaskTag,
            todayFullFocusCycles: todayFullFocusCycles,
            manualDND: manualDND,
            showWarningSnooze: showWarning,
            isElapsedTime: false,
            isScreenLockedOrAsleep: isScreenLocked || isScreenAsleep || isSystemAsleep
        )
        menuBar.updateTitle(nextMenuTitle)

        // Auto-hide pet during meetings or user toggle to avoid covering shared screens (no-op when unchanged)
        pet.setHidden(userHidPet || meetingActive || overlay.isPresented)
    }

    private func toggleDND() {
        manualDND.toggle()
        menuBar.isDND = manualDND
        if manualDND {
            camera.stopImmediately()
        }
        pet.showBubble(manualDND ? "已开启勿扰，暂停自动计时" : "已关闭勿扰，恢复自动专注")
    }

    private func promptTaskTag() {
        pet.hideHoverPopover(animated: false)
        let liveSignal = captureLiveWorkspaceRuleSignal()
        let suggestedRule = DeterministicTaskRuleMatcher.suggestRule(
            from: liveSignal,
            targetTaskID: nil,
            targetTaskTitle: config.currentTaskTag
        )

        let alert = NSAlert()
        alert.messageText = "设置当前任务标签"
        alert.informativeText = "用于阶段复盘统计与本地确定性规则学习（不阻塞计时）："

        let containerHeight: CGFloat = suggestedRule != nil ? 54 : 26
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: containerHeight))
        let field = NSTextField(frame: NSRect(x: 0, y: containerHeight - 24, width: 320, height: 24))
        field.stringValue = config.currentTaskTag
        container.addSubview(field)

        var rememberCheckbox: NSButton?
        if let suggestedRule {
            let cb = NSButton(
                checkboxWithTitle: "记住此工作区映射（\(suggestedRule.ruleConditionDescription)）",
                target: nil,
                action: nil
            )
            cb.frame = NSRect(x: 0, y: 2, width: 320, height: 20)
            cb.state = .on
            container.addSubview(cb)
            rememberCheckbox = cb
        }

        alert.accessoryView = container
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let rawInput = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTag = PhaseStats.sanitizeTaskTag(rawInput)
            let nowWall = Date().timeIntervalSince1970
            if let autoInfo = lastAutoTagInfo,
               autoInfo.tag != newTag,
               (nowWall - autoInfo.taggedAt) <= 600.0 {
                logger.logFeature(
                    .overridden(
                        feature: .autoTaskTagger,
                        override: "manual_retag",
                        withinSeconds: max(0, nowWall - autoInfo.taggedAt)
                    ),
                    taskTag: newTag
                )
            }
            if rememberCheckbox?.state == .on, !rawInput.isEmpty {
                if let saved = cycleIntention.saveWorkspaceRuleIfPossible(
                    signal: liveSignal,
                    targetTaskID: nil,
                    targetTaskTitle: rawInput,
                    targetTaskTag: newTag,
                    source: "manual_task_tag_prompt"
                ) {
                    pet.showBubble("已记住规则：\(saved.ruleConditionDescription) → \(saved.targetTaskTag)", duration: 4.5)
                }
            }
            lastAutoTagInfo = nil
            if let updated = try? AppConfigStore.update({ cfg in
                cfg.currentTaskTag = newTag
                cfg.lastAutoTaskTag = nil
            }) {
                config = updated
            } else {
                config.currentTaskTag = newTag
                config.lastAutoTaskTag = nil
            }
            stats.taskTag = newTag
            pet.update(taskTag: newTag)
            syncPetTaskMetadata(for: newTag)
            menuBar.currentTag = newTag
            logger.log(event: "task_tag_changed", taskTag: newTag)
        }
    }

    private func openPreferences() {
        pet.hideHoverPopover(animated: false)
        config = AppConfigStore.load()
        postureEval.baseline = config.postureBaseline
        let currentTrusted = AccessibilityService.shared.isTrusted
        let onAC = powerMonitor.refresh()
        updateAXTrustIfChanged(currentTrusted)

        let view = PreferencesView(
            config: config,
            apiKeyInput: OpenAIAdvisorClient.resolveAPIKey(config: config) ?? "",
            taskRules: cycleIntention.taskRulesStore.loadRules(),
            hotkeyResults: HotkeyService.shared.results,
            isAXTrusted: currentTrusted,
            isOnACPower: onAC,
            onSave: { [weak self] newCfg, newKey in
                guard let self else { return }
                let previousTag = self.config.currentTaskTag
                let wasCameraEnabled = self.config.cameraPostureEnabled
                let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedKey.isEmpty {
                    KeychainSecretStore.deleteAPIKey()
                }
                let updated: AppConfig
                if let merged = try? AppConfigStore.savePreferences(from: newCfg, trimmedAPIKey: trimmedKey) {
                    updated = merged
                } else {
                    var fallback = self.config
                    fallback.workMinutes = newCfg.workMinutes
                    fallback.shortBreakMinutes = newCfg.shortBreakMinutes
                    fallback.longBreakMinutes = newCfg.longBreakMinutes
                    fallback.currentTaskTag = newCfg.currentTaskTag
                    if newCfg.currentTaskTag.trimmingCharacters(in: .whitespacesAndNewlines)
                        != previousTag.trimmingCharacters(in: .whitespacesAndNewlines) {
                        fallback.lastAutoTaskTag = nil
                    }
                    fallback.thrashAlertEnabled = newCfg.thrashAlertEnabled
                    fallback.cycleIntentionEnabled = newCfg.cycleIntentionEnabled
                    fallback.cameraPostureEnabled = newCfg.cameraPostureEnabled
                    fallback.openAIBaseURL = newCfg.openAIBaseURL
                    fallback.openAIModel = newCfg.openAIModel
                    fallback.openAIApiKey = trimmedKey.isEmpty ? nil : trimmedKey
                    updated = fallback
                }
                self.config = updated
                if updated.currentTaskTag.trimmingCharacters(in: .whitespacesAndNewlines)
                    != previousTag.trimmingCharacters(in: .whitespacesAndNewlines) {
                    self.lastAutoTagInfo = nil
                }
                self.stats.taskTag = updated.currentTaskTag
                self.pet.update(taskTag: updated.currentTaskTag)
                self.syncPetTaskMetadata(for: updated.currentTaskTag)
                self.menuBar.currentTag = updated.currentTaskTag
                self.postureEval.baseline = updated.postureBaseline
                self.engine.updateSettings(updated.toPomodoroSettings())
                self.cycleIntention.setEnabled(updated.cycleIntentionEnabled)
                self.menuBar.isCycleIntentionEnabled = updated.cycleIntentionEnabled
                if updated.cameraPostureEnabled {
                    if !wasCameraEnabled {
                        self.camera.resetScheduleForImmediateSample()
                    }
                    self.handleTick()
                } else {
                    self.camera.stopImmediately()
                }
                self.logger.log(
                    event: "config_saved",
                    taskTag: updated.currentTaskTag,
                    payload: [
                        "work_minutes": "\(updated.workMinutes)",
                        "camera_enabled": "\(updated.cameraPostureEnabled)",
                        "api_key_configured": "\(!trimmedKey.isEmpty)"
                    ]
                )
            },
            onCalibratePosture: { [weak self] completion in
                guard let self else {
                    completion(PostureCalibrationFeedback(baseline: nil, message: "内部错误", isError: true))
                    return
                }
                let live = BusySignalService.shared.collect(
                    highFrequencyHardwareCheck: true,
                    isSelfCameraSampling: self.camera.isSamplingActive,
                    extraDictationWhitelist: self.config.audioDictationWhitelist ?? []
                )
                self.lastLiveSignals = live
                if live.shouldReleaseCameraImmediately {
                    completion(PostureCalibrationFeedback(
                        baseline: self.config.postureBaseline,
                        message: "当前检测到开麦或会议，为保护隐私已暂停摄像头，结束后重试",
                        isError: true
                    ))
                    return
                }
                self.camera.captureSingleSampleForCalibration { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .sample(let sample):
                        let iso = PostureBaseline.makeLocalISOString()
                        let base = self.postureEval.calibrate(with: sample, nowISO: iso)
                        if let updated = try? AppConfigStore.update({ $0.postureBaseline = base }) {
                            self.config = updated
                        } else {
                            self.config.postureBaseline = base
                        }
                        self.logger.log(event: "posture_calibrated", taskTag: self.config.currentTaskTag)
                        let acNow = self.powerMonitor.refresh()
                        let hhmm = base.localHHmmString()
                        let msg = acNow
                            ? "✅ 已校准（\(hhmm)），将按约 20 秒间歇采样监测"
                            : "✅ 已校准（\(hhmm)）；当前电池供电已暂停采样，插电自动恢复"
                        completion(PostureCalibrationFeedback(baseline: base, message: msg, isError: false))
                    case .noFaceDetected:
                        completion(PostureCalibrationFeedback(
                            baseline: self.config.postureBaseline,
                            message: "未检测到人脸，请正视屏幕、确保光线充足后重试",
                            isError: true
                        ))
                    case .permissionDenied:
                        completion(PostureCalibrationFeedback(
                            baseline: self.config.postureBaseline,
                            message: "未获摄像头权限，请在「系统设置 → 隐私与安全性 → 摄像头」勾选 FreeWindowNext",
                            isError: true
                        ))
                    case .unavailable:
                        completion(PostureCalibrationFeedback(
                            baseline: self.config.postureBaseline,
                            message: "未检测到可用摄像头设备",
                            isError: true
                        ))
                    case .interrupted:
                        completion(PostureCalibrationFeedback(
                            baseline: self.config.postureBaseline,
                            message: "抓帧校准被开麦/会议或状态切换中断，请稍后重试",
                            isError: true
                        ))
                    }
                }
            },
            onRequestAXTrust: { [weak self] in self?.requestAccessibilityTrust() },
            onDeleteTaskRule: { [weak self] rule in
                guard let self else { return [] }
                if self.cycleIntention.taskRulesStore.delete(id: rule.id) {
                    self.logger.log(
                        event: "task_rule_deleted",
                        taskTag: rule.targetTaskTag,
                        payload: ["rule_id": rule.id, "kind": rule.kind.rawValue, "source": "preferences"]
                    )
                }
                return self.cycleIntention.taskRulesStore.loadRules()
            }
        )

        func activateAndFocus(_ window: NSWindow) {
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            window.makeKeyAndOrderFront(nil)
        }

        if let w = prefsWindow {
            w.setContentSize(NSSize(width: 600, height: 700))
            w.contentViewController = NSHostingController(rootView: view)
            activateAndFocus(w)
            return
        }

        let w = EditableKeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 700),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "FreeWindowNext 偏好设置"
        w.contentViewController = NSHostingController(rootView: view)
        w.center()
        w.isReleasedWhenClosed = false
        activateAndFocus(w)
        prefsWindow = w
    }

    private func formatClock(_ secs: Int) -> String {
        let m = max(0, secs) / 60
        let s = max(0, secs) % 60
        return String(format: "%02d:%02d", m, s)
    }
}
