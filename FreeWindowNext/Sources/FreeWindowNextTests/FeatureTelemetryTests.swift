import Foundation
import FreeWindowNextCore

func runFeatureTelemetryTests() {
    // 1. All 11 standard AIFeatureID enum values match canonical telemetry schema
    let expectedRawIDs: [String] = [
        "flow_natural_break",
        "flow_drift_nudge",
        "break_context_handoff",
        "auto_task_tagger",
        "morning_rhythm_tip",
        "workspace_scene_nudge",
        "workspace_nl_layout",
        "busy_intent_classifier",
        "post_meeting_capture",
        "post_break_comms_buffer",
        "comms_mode_classifier",
    ]
    check("FeatureTelemetry AIFeatureID contains all 11 canonical values in raw format",
          AIFeatureID.allCases.count == 11
          && AIFeatureID.allCases.map(\.rawValue) == expectedRawIDs
          && AIFeatureID.allCases.allSatisfy { !$0.displayName.isEmpty })

    // 2. Event names & payload dictionary encoding + sensitive data redaction + negative/NaN clamping
    let exposedEv = FeatureTelemetryEvent.exposed(
        feature: .workspaceSceneNudge,
        trigger: "anchor_app_opened https://secret.internal/x",
        context: "Cursor + sk-secret1234567890abcd user@corp.com"
    )
    let exposedDict = exposedEv.payloadDictionary()
    check("FeatureTelemetry exposed event encodes standard schema and redacts secrets/URLs/emails",
          exposedEv.eventName == "feature_exposed"
          && exposedDict["feature"] == "workspace_scene_nudge"
          && !(exposedDict["trigger"] ?? "").contains("https://secret.internal")
          && (exposedDict["trigger"] ?? "").contains("[URL]")
          && !(exposedDict["context"] ?? "").contains("sk-secret1234567890abcd")
          && !(exposedDict["context"] ?? "").contains("user@corp.com")
          && (exposedDict["context"] ?? "").contains("[REDACTED]")
          && (exposedDict["context"] ?? "").contains("[EMAIL]"))

    let actedEv = FeatureTelemetryEvent.acted(feature: .breakContextHandoff, action: "click_resume_card", latencySeconds: 3.456)
    let actedDict = actedEv.payloadDictionary()
    let actedJSON = actedEv.jsonPayloadString() ?? ""
    check("FeatureTelemetry acted event formats latency_s accurately in both dict and structured JSON",
          actedEv.eventName == "feature_acted"
          && actedDict == ["feature": "break_context_handoff", "action": "click_resume_card", "latency_s": "3.46"]
          && actedJSON.contains("\"latency_s\":3.46")
          && actedJSON.contains("\"feature\":\"break_context_handoff\""))

    let ignoredEv = FeatureTelemetryEvent.ignored(feature: .flowDriftNudge, reason: .autoFaded)
    check("FeatureTelemetry ignored event encodes reason enum",
          ignoredEv.eventName == "feature_ignored"
          && ignoredEv.payloadDictionary() == ["feature": "flow_drift_nudge", "reason": "auto_faded"])

    let overrideEv = FeatureTelemetryEvent.overridden(feature: .workspaceNLLayout, override: "manual_window_drag", withinSeconds: -5.0)
    let overrideDict = overrideEv.payloadDictionary()
    check("FeatureTelemetry overridden event clamps negative within_s to 0.00",
          overrideEv.eventName == "feature_overridden"
          && overrideDict["feature"] == "workspace_nl_layout"
          && overrideDict["override"] == "manual_window_drag"
          && overrideDict["within_s"] == "0.00")

    let nanActed = FeatureTelemetryEvent.acted(feature: .autoTaskTagger, action: "auto_applied", latencySeconds: .nan)
    check("FeatureTelemetry clamps non-finite latency_s to 0.00",
          nanActed.payloadDictionary()["latency_s"] == "0.00")

    // 3. JSONL encoding & round-trip decoding (ignoring non-feature events & corrupt lines)
    let sampleEvents: [FeatureTelemetryEvent] = [
        .exposed(feature: .flowNaturalBreak, trigger: "deep_flow_45m", context: "Cursor"),
        .acted(feature: .flowNaturalBreak, action: "grace_accepted", latencySeconds: 1.25),
        .exposed(feature: .workspaceSceneNudge, trigger: "overlap_detected", context: "2 screens"),
        .ignored(feature: .workspaceSceneNudge, reason: .timeout),
        .exposed(feature: .workspaceNLLayout, trigger: "quick_switcher_nl", context: "coding"),
        .acted(feature: .workspaceNLLayout, action: "layout_applied", latencySeconds: 2.1),
        .overridden(feature: .workspaceNLLayout, override: "dragged_window", withinSeconds: 12.5),
    ]
    let ts = "2026-12-25T18:30:00.000+08:00"
    var lines = sampleEvents.compactMap { FeatureTelemetry.encodeJSONLLine(event: $0, ts: ts, taskTag: "编码") }
    lines.insert("{\"event\":\"window_snap\",\"memory_hub_ready\":true,\"payload\":{\"app\":\"Cursor\"},\"source\":\"freewindow-next\",\"task_tag\":\"编码\",\"ts\":\"\(ts)\"}", at: 0)
    lines.append("{not valid json")
    let parsed = FeatureTelemetry.parseEvents(inJSONLContent: lines.joined(separator: "\n"))
    check("FeatureTelemetry JSONL round-trip decodes all feature_* events and skips non-feature/corrupt lines",
          parsed == sampleEvents)

    // 4. Rate calculation (including acted + overridden on same exposure) & zero-activity baseline
    let rateEvents: [FeatureTelemetryEvent] = [
        .exposed(feature: .workspaceNLLayout, trigger: "nl", context: "1"),
        .acted(feature: .workspaceNLLayout, action: "apply", latencySeconds: 1.0),
        .exposed(feature: .workspaceNLLayout, trigger: "nl", context: "2"),
        .acted(feature: .workspaceNLLayout, action: "apply", latencySeconds: 3.0),
        .overridden(feature: .workspaceNLLayout, override: "drag", withinSeconds: 10.0),
        .exposed(feature: .workspaceNLLayout, trigger: "nl", context: "3"),
        .ignored(feature: .workspaceNLLayout, reason: .dismissed),
        .exposed(feature: .workspaceNLLayout, trigger: "nl", context: "4"),
        .acted(feature: .workspaceNLLayout, action: "apply", latencySeconds: 2.0),
    ]
    let nlSummary = FeatureTelemetry.summarize(feature: .workspaceNLLayout, events: rateEvents)
    check("FeatureTelemetry computes exact exposed/adoption/ignore/override rates & average latencies",
          nlSummary.exposedCount == 4
          && nlSummary.actedCount == 3
          && nlSummary.ignoredCount == 1
          && nlSummary.overriddenCount == 1
          && abs(nlSummary.adoptionRate - 0.75) < 0.0001
          && abs(nlSummary.ignoreRate - 0.25) < 0.0001
          && abs(nlSummary.overrideRate - 0.25) < 0.0001
          && nlSummary.averageActedLatencySeconds == 2.0
          && nlSummary.averageOverrideWithinSeconds == 10.0
          && !nlSummary.shouldAutoBackoff
          && nlSummary.cooldownMultiplier == 1.0)

    let allEmpty = FeatureTelemetry.summarizeAll(events: [])
    check("FeatureTelemetry summarizeAll initializes all 11 features cleanly with 0 rates when empty",
          allEmpty.count == 11
          && allEmpty.values.allSatisfy { !$0.hasActivity && $0.adoptionRate == 0 && !$0.shouldAutoBackoff })

    // 5. Auto-backoff: 3 consecutive ignores (interleaved with exposures) triggers silence; acted resets streak
    let agg = FeatureTelemetryAggregator()
    agg.record(.exposed(feature: .workspaceSceneNudge, trigger: "t1"))
    agg.record(.ignored(feature: .workspaceSceneNudge, reason: .timeout))
    agg.record(.exposed(feature: .workspaceSceneNudge, trigger: "t2"))
    agg.record(.ignored(feature: .workspaceSceneNudge, reason: .dismissed))
    let beforeThreshold = agg.summary(for: .workspaceSceneNudge)
    check("FeatureTelemetryAggregator does NOT trigger auto-backoff at 2 consecutive ignores",
          beforeThreshold.consecutiveIgnores == 2
          && !beforeThreshold.shouldAutoBackoff
          && beforeThreshold.backoffReason == nil
          && beforeThreshold.cooldownMultiplier == 1.0)

    agg.record(.exposed(feature: .workspaceSceneNudge, trigger: "t3"))
    agg.record(.ignored(feature: .workspaceSceneNudge, reason: .autoFaded))
    let atThreshold = agg.summary(for: .workspaceSceneNudge)
    check("FeatureTelemetryAggregator triggers auto-backoff on 3rd consecutive ignore and doubles cooldown",
          atThreshold.consecutiveIgnores == 3
          && atThreshold.maxConsecutiveIgnores == 3
          && atThreshold.shouldAutoBackoff
          && atThreshold.backoffReason == .consecutiveIgnores
          && atThreshold.cooldownMultiplier == 2.0
          && abs(atThreshold.effectiveCooldown(baseSeconds: 600) - 1200) < 0.001)

    agg.record(.exposed(feature: .workspaceSceneNudge, trigger: "t4"))
    agg.record(.ignored(feature: .workspaceSceneNudge, reason: .timeout))
    let fourthIgnore = agg.summary(for: .workspaceSceneNudge)
    check("FeatureTelemetryAggregator escalates cooldown multiplier on 4th consecutive ignore",
          fourthIgnore.consecutiveIgnores == 4
          && fourthIgnore.cooldownMultiplier == 4.0)

    agg.record(.exposed(feature: .workspaceSceneNudge, trigger: "t5"))
    agg.record(.acted(feature: .workspaceSceneNudge, action: "snap_scene", latencySeconds: 1.5))
    let afterActed = agg.summary(for: .workspaceSceneNudge)
    check("FeatureTelemetryAggregator resets consecutive ignore streak & backoff once user acts",
          afterActed.consecutiveIgnores == 0
          && afterActed.maxConsecutiveIgnores == 4
          && !afterActed.shouldAutoBackoff
          && afterActed.backoffReason == nil
          && afterActed.cooldownMultiplier == 1.0)

    // 6. Auto-backoff also triggers on consecutive overrides
    let overrideEvents: [FeatureTelemetryEvent] = [
        .exposed(feature: .autoTaskTagger, trigger: "cycle_end"),
        .overridden(feature: .autoTaskTagger, override: "edited_tag", withinSeconds: 5),
        .exposed(feature: .autoTaskTagger, trigger: "cycle_end"),
        .overridden(feature: .autoTaskTagger, override: "edited_tag", withinSeconds: 4),
        .exposed(feature: .autoTaskTagger, trigger: "cycle_end"),
        .overridden(feature: .autoTaskTagger, override: "edited_tag", withinSeconds: 6),
    ]
    let overrideSummary = FeatureTelemetry.summarize(feature: .autoTaskTagger, events: overrideEvents)
    check("FeatureTelemetry triggers auto-backoff on 3 consecutive overrides",
          overrideSummary.consecutiveOverrides == 3
          && overrideSummary.shouldAutoBackoff
          && overrideSummary.backoffReason == .consecutiveOverrides
          && overrideSummary.cooldownMultiplier == 2.0)

    // 7. EventLogger.logFeature end-to-end JSONL write + parse verification
    let telemetryTmp = FileManager.default.temporaryDirectory.appendingPathComponent("fw-telemetry-test-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: telemetryTmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: telemetryTmp) }

    let telemetryLogger = EventLogger(logsDirectory: telemetryTmp)
    let now = Date()
    telemetryLogger.logFeature(.exposed(feature: .morningRhythmTip, trigger: "first_work_start", context: "09:15"), taskTag: "晨间规划", now: now)
    telemetryLogger.logFeature(.acted(feature: .morningRhythmTip, action: "clicked_tip", latencySeconds: 2.3), taskTag: "晨间规划", now: now)
    let written = (try? String(contentsOf: telemetryLogger.logFileURL(for: now), encoding: .utf8)) ?? ""
    let summaries = FeatureTelemetry.summarizeAll(inJSONLContent: written)
    let morning = summaries[.morningRhythmTip]!
    check("EventLogger.logFeature writes valid JSONL parsed by FeatureTelemetry.summarizeAll",
          morning.exposedCount == 1
          && morning.actedCount == 1
          && abs(morning.adoptionRate - 1.0) < 0.0001
          && morning.averageActedLatencySeconds == 2.3)
}
