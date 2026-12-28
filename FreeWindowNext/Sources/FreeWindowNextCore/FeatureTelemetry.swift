import Foundation

/// Standard AI-Native v2 feature identifiers shared across Swift telemetry and Python evolution review.
public enum AIFeatureID: String, Codable, CaseIterable, Hashable, Sendable {
    case flowNaturalBreak = "flow_natural_break"
    case flowDriftNudge = "flow_drift_nudge"
    case breakContextHandoff = "break_context_handoff"
    case autoTaskTagger = "auto_task_tagger"
    case morningRhythmTip = "morning_rhythm_tip"
    case workspaceSceneNudge = "workspace_scene_nudge"
    case workspaceNLLayout = "workspace_nl_layout"
    case busyIntentClassifier = "busy_intent_classifier"
    case postMeetingCapture = "post_meeting_capture"
    case postBreakCommsBuffer = "post_break_comms_buffer"
    case commsModeClassifier = "comms_mode_classifier"

    public var displayName: String {
        switch self {
        case .flowNaturalBreak: return "自然断点宽限"
        case .flowDriftNudge: return "漂移拉回轻提醒"
        case .breakContextHandoff: return "休息前后上下文接续"
        case .autoTaskTagger: return "自动任务打标"
        case .morningRhythmTip: return "早间节律策略"
        case .workspaceSceneNudge: return "主动双屏归位建议"
        case .workspaceNLLayout: return "QuickSwitcher 自然语言排布"
        case .busyIntentClassifier: return "意图级忙碌判断"
        case .postMeetingCapture: return "会后轻量记录"
        case .postBreakCommsBuffer: return "休后清消息缓冲窗"
        case .commsModeClassifier: return "全天沟通协作态识别"
        }
    }
}

/// Standard JSONL event names emitted by `FeatureTelemetryEvent`.
public enum FeatureTelemetryEventKind: String, Codable, CaseIterable, Equatable, Sendable {
    case exposed = "feature_exposed"
    case acted = "feature_acted"
    case ignored = "feature_ignored"
    case overridden = "feature_overridden"
}

/// Standard reasons for a `feature_ignored` event.
public enum FeatureIgnoreReason: String, Codable, CaseIterable, Equatable, Sendable {
    case timeout = "timeout"
    case dismissed = "dismissed"
    case autoFaded = "auto_faded"
}

/// Unified implicit behavior telemetry event written to `~/.freewindow/logs/YYYY-MM-DD.jsonl`.
public enum FeatureTelemetryEvent: Equatable, Sendable {
    case exposed(feature: AIFeatureID, trigger: String, context: String = "")
    case acted(feature: AIFeatureID, action: String, latencySeconds: Double)
    case ignored(feature: AIFeatureID, reason: FeatureIgnoreReason)
    case overridden(feature: AIFeatureID, override: String, withinSeconds: Double)

    public var feature: AIFeatureID {
        switch self {
        case .exposed(let feature, _, _),
             .acted(let feature, _, _),
             .ignored(let feature, _),
             .overridden(let feature, _, _):
            return feature
        }
    }

    public var kind: FeatureTelemetryEventKind {
        switch self {
        case .exposed: return .exposed
        case .acted: return .acted
        case .ignored: return .ignored
        case .overridden: return .overridden
        }
    }

    public var eventName: String {
        kind.rawValue
    }

    /// Flat `[String: String]` payload compatible with `EventLogger.log(event:taskTag:payload:)`.
    public func payloadDictionary() -> [String: String] {
        switch self {
        case .exposed(let feature, let trigger, let context):
            return [
                "feature": feature.rawValue,
                "trigger": FeatureTelemetry.sanitizeField(trigger, fallback: "auto", maxLength: 64),
                "context": FeatureTelemetry.sanitizeField(context, fallback: "", maxLength: 120),
            ]
        case .acted(let feature, let action, let latencySeconds):
            return [
                "feature": feature.rawValue,
                "action": FeatureTelemetry.sanitizeField(action, fallback: "accepted", maxLength: 64),
                "latency_s": FeatureTelemetry.formatSeconds(latencySeconds),
            ]
        case .ignored(let feature, let reason):
            return [
                "feature": feature.rawValue,
                "reason": reason.rawValue,
            ]
        case .overridden(let feature, let override, let withinSeconds):
            return [
                "feature": feature.rawValue,
                "override": FeatureTelemetry.sanitizeField(override, fallback: "manual_override", maxLength: 64),
                "within_s": FeatureTelemetry.formatSeconds(withinSeconds),
            ]
        }
    }

    /// Structured JSON payload object preserving numeric `latency_s` / `within_s` fields.
    public func jsonPayloadObject() -> [String: Any] {
        switch self {
        case .exposed(let feature, let trigger, let context):
            return [
                "feature": feature.rawValue,
                "trigger": FeatureTelemetry.sanitizeField(trigger, fallback: "auto", maxLength: 64),
                "context": FeatureTelemetry.sanitizeField(context, fallback: "", maxLength: 120),
            ]
        case .acted(let feature, let action, let latencySeconds):
            return [
                "feature": feature.rawValue,
                "action": FeatureTelemetry.sanitizeField(action, fallback: "accepted", maxLength: 64),
                "latency_s": FeatureTelemetry.clampedRoundedSeconds(latencySeconds),
            ]
        case .ignored(let feature, let reason):
            return [
                "feature": feature.rawValue,
                "reason": reason.rawValue,
            ]
        case .overridden(let feature, let override, let withinSeconds):
            return [
                "feature": feature.rawValue,
                "override": FeatureTelemetry.sanitizeField(override, fallback: "manual_override", maxLength: 64),
                "within_s": FeatureTelemetry.clampedRoundedSeconds(withinSeconds),
            ]
        }
    }

    /// Pure function returning deterministic sorted-key JSON payload string.
    public func jsonPayloadString() -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: jsonPayloadObject(), options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Converts this event into a `LogRecord` matching `EventLogger`'s JSONL schema.
    public func makeLogRecord(
        ts: String,
        taskTag: String = "常规专注",
        projectTag: String? = nil,
        source: String = "freewindow-next"
    ) -> LogRecord {
        LogRecord(
            ts: ts,
            source: source,
            event: eventName,
            taskTag: PhaseStats.sanitizeTaskTag(taskTag),
            memoryHubReady: true,
            projectTag: projectTag,
            payload: payloadDictionary()
        )
    }
}

/// Configurable thresholds for automatic anti-nag backoff.
public struct FeatureBackoffPolicy: Codable, Equatable, Sendable {
    public let consecutiveIgnoreThreshold: Int
    public let consecutiveOverrideThreshold: Int
    public let cooldownMultiplierPerStep: Double
    public let maxCooldownMultiplier: Double

    public init(
        consecutiveIgnoreThreshold: Int = 3,
        consecutiveOverrideThreshold: Int = 3,
        cooldownMultiplierPerStep: Double = 2.0,
        maxCooldownMultiplier: Double = 8.0
    ) {
        self.consecutiveIgnoreThreshold = max(1, consecutiveIgnoreThreshold)
        self.consecutiveOverrideThreshold = max(1, consecutiveOverrideThreshold)
        self.cooldownMultiplierPerStep = max(1.0, cooldownMultiplierPerStep)
        self.maxCooldownMultiplier = max(1.0, maxCooldownMultiplier)
    }

    public static let `default` = FeatureBackoffPolicy()
}

/// Reason why automatic silence/backoff was triggered for a feature.
public enum FeatureBackoffReason: String, Codable, Equatable, Sendable {
    case consecutiveIgnores = "consecutive_ignores"
    case consecutiveOverrides = "consecutive_overrides"
}

/// Aggregated implicit behavior metrics for one AI feature.
public struct FeatureTelemetrySummary: Codable, Equatable, Sendable {
    public let feature: AIFeatureID
    public let exposedCount: Int
    public let actedCount: Int
    public let ignoredCount: Int
    public let overriddenCount: Int
    public let consecutiveIgnores: Int
    public let maxConsecutiveIgnores: Int
    public let consecutiveOverrides: Int
    public let adoptionRate: Double
    public let ignoreRate: Double
    public let overrideRate: Double
    public let averageActedLatencySeconds: Double?
    public let averageOverrideWithinSeconds: Double?
    public let shouldAutoBackoff: Bool
    public let backoffReason: FeatureBackoffReason?
    public let cooldownMultiplier: Double

    public var totalOutcomes: Int {
        actedCount + ignoredCount + overriddenCount
    }

    public var hasActivity: Bool {
        exposedCount > 0 || totalOutcomes > 0
    }

    /// Computes suggested cooldown duration after applying any active backoff multiplier.
    public func effectiveCooldown(baseSeconds: TimeInterval) -> TimeInterval {
        max(0, baseSeconds) * cooldownMultiplier
    }
}

/// Pure functions for sanitizing, encoding, decoding, and summarizing AI feature telemetry.
public enum FeatureTelemetry {
    public static func clampedRoundedSeconds(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        let clamped = max(0.0, value)
        return (clamped * 100.0).rounded() / 100.0
    }

    public static func formatSeconds(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), clampedRoundedSeconds(value))
    }

    public static func sanitizeField(_ raw: String, fallback: String, maxLength: Int) -> String {
        let trimmed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return fallback
        }
        let scrubbed = trimmed
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9_\-\.]+"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
            .replacingOccurrences(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, with: "[EMAIL]", options: .regularExpression)
        return String(scrubbed.prefix(maxLength))
    }

    /// Pure function encoding a single telemetry event as one JSONL line (without trailing newline).
    public static func encodeJSONLLine(
        event: FeatureTelemetryEvent,
        ts: String,
        taskTag: String = "常规专注",
        projectTag: String? = nil
    ) -> String? {
        let record = event.makeLogRecord(ts: ts, taskTag: taskTag, projectTag: projectTag)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(record) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Pure function decoding a `LogRecord` back into a typed `FeatureTelemetryEvent`, or `nil` for non-telemetry records.
    public static func parseEvent(from record: LogRecord) -> FeatureTelemetryEvent? {
        guard let kind = FeatureTelemetryEventKind(rawValue: record.event),
              let rawFeature = record.payload["feature"],
              let feature = AIFeatureID(rawValue: rawFeature) else {
            return nil
        }
        switch kind {
        case .exposed:
            let trigger = record.payload["trigger"] ?? "auto"
            let context = record.payload["context"] ?? ""
            return .exposed(feature: feature, trigger: trigger, context: context)
        case .acted:
            let action = record.payload["action"] ?? "accepted"
            let latency = Double(record.payload["latency_s"] ?? "") ?? 0.0
            return .acted(feature: feature, action: action, latencySeconds: clampedRoundedSeconds(latency))
        case .ignored:
            let reason = FeatureIgnoreReason(rawValue: record.payload["reason"] ?? "") ?? .timeout
            return .ignored(feature: feature, reason: reason)
        case .overridden:
            let override = record.payload["override"] ?? "manual_override"
            let within = Double(record.payload["within_s"] ?? "") ?? 0.0
            return .overridden(feature: feature, override: override, withinSeconds: clampedRoundedSeconds(within))
        }
    }

    /// Pure function parsing all valid `FeatureTelemetryEvent` entries from JSONL text.
    public static func parseEvents(inJSONLContent content: String) -> [FeatureTelemetryEvent] {
        let decoder = JSONDecoder()
        var events: [FeatureTelemetryEvent] = []
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let record = try? decoder.decode(LogRecord.self, from: data),
                  let event = parseEvent(from: record) else {
                continue
            }
            events.append(event)
        }
        return events
    }

    /// Pure function summarizing a single feature from an ordered event stream.
    public static func summarize(
        feature: AIFeatureID,
        events: [FeatureTelemetryEvent],
        policy: FeatureBackoffPolicy = .default
    ) -> FeatureTelemetrySummary {
        var exposed = 0
        var acted = 0
        var ignored = 0
        var overridden = 0
        var consecutiveIgnores = 0
        var maxConsecutiveIgnores = 0
        var consecutiveOverrides = 0
        var actedLatencySum = 0.0
        var overrideWithinSum = 0.0

        for ev in events where ev.feature == feature {
            switch ev {
            case .exposed:
                exposed += 1
            case .acted(_, _, let latencySeconds):
                acted += 1
                actedLatencySum += clampedRoundedSeconds(latencySeconds)
                consecutiveIgnores = 0
                consecutiveOverrides = 0
            case .ignored:
                ignored += 1
                consecutiveIgnores += 1
                maxConsecutiveIgnores = max(maxConsecutiveIgnores, consecutiveIgnores)
            case .overridden(_, _, let withinSeconds):
                overridden += 1
                overrideWithinSum += clampedRoundedSeconds(withinSeconds)
                consecutiveOverrides += 1
                consecutiveIgnores = 0
            }
        }

        let outcomeTotal = acted + ignored + overridden
        let denom = exposed > 0 ? exposed : outcomeTotal
        let adoptionRate = denom > 0 ? min(1.0, Double(acted) / Double(denom)) : 0.0
        let ignoreRate = denom > 0 ? min(1.0, Double(ignored) / Double(denom)) : 0.0
        let overrideRate = denom > 0 ? min(1.0, Double(overridden) / Double(denom)) : 0.0

        let avgActedLatency = acted > 0 ? clampedRoundedSeconds(actedLatencySum / Double(acted)) : nil
        let avgOverrideWithin = overridden > 0 ? clampedRoundedSeconds(overrideWithinSum / Double(overridden)) : nil

        let ignoreTriggered = consecutiveIgnores >= policy.consecutiveIgnoreThreshold
        let overrideTriggered = consecutiveOverrides >= policy.consecutiveOverrideThreshold
        let shouldBackoff = ignoreTriggered || overrideTriggered
        let reason: FeatureBackoffReason?
        let excessSteps: Int
        if ignoreTriggered {
            reason = .consecutiveIgnores
            excessSteps = consecutiveIgnores - policy.consecutiveIgnoreThreshold + 1
        } else if overrideTriggered {
            reason = .consecutiveOverrides
            excessSteps = consecutiveOverrides - policy.consecutiveOverrideThreshold + 1
        } else {
            reason = nil
            excessSteps = 0
        }

        let multiplier: Double
        if shouldBackoff {
            multiplier = min(
                policy.maxCooldownMultiplier,
                pow(policy.cooldownMultiplierPerStep, Double(excessSteps))
            )
        } else {
            multiplier = 1.0
        }

        return FeatureTelemetrySummary(
            feature: feature,
            exposedCount: exposed,
            actedCount: acted,
            ignoredCount: ignored,
            overriddenCount: overridden,
            consecutiveIgnores: consecutiveIgnores,
            maxConsecutiveIgnores: maxConsecutiveIgnores,
            consecutiveOverrides: consecutiveOverrides,
            adoptionRate: adoptionRate,
            ignoreRate: ignoreRate,
            overrideRate: overrideRate,
            averageActedLatencySeconds: avgActedLatency,
            averageOverrideWithinSeconds: avgOverrideWithin,
            shouldAutoBackoff: shouldBackoff,
            backoffReason: reason,
            cooldownMultiplier: multiplier
        )
    }

    /// Pure function summarizing all 9 standard AI features in one pass.
    public static func summarizeAll(
        events: [FeatureTelemetryEvent],
        policy: FeatureBackoffPolicy = .default
    ) -> [AIFeatureID: FeatureTelemetrySummary] {
        var result: [AIFeatureID: FeatureTelemetrySummary] = [:]
        for feature in AIFeatureID.allCases {
            result[feature] = summarize(feature: feature, events: events, policy: policy)
        }
        return result
    }

    /// Convenience summary directly from JSONL file content.
    public static func summarizeAll(
        inJSONLContent content: String,
        policy: FeatureBackoffPolicy = .default
    ) -> [AIFeatureID: FeatureTelemetrySummary] {
        summarizeAll(events: parseEvents(inJSONLContent: content), policy: policy)
    }
}

/// Stateful helper for in-memory real-time tracking & auto-backoff queries during an app session.
public final class FeatureTelemetryAggregator {
    public let policy: FeatureBackoffPolicy
    private var eventsByFeature: [AIFeatureID: [FeatureTelemetryEvent]] = [:]

    public init(policy: FeatureBackoffPolicy = .default, initialEvents: [FeatureTelemetryEvent] = []) {
        self.policy = policy
        for ev in initialEvents {
            record(ev)
        }
    }

    public func record(_ event: FeatureTelemetryEvent) {
        eventsByFeature[event.feature, default: []].append(event)
    }

    public func summary(for feature: AIFeatureID) -> FeatureTelemetrySummary {
        FeatureTelemetry.summarize(
            feature: feature,
            events: eventsByFeature[feature] ?? [],
            policy: policy
        )
    }

    public func allSummaries() -> [AIFeatureID: FeatureTelemetrySummary] {
        var result: [AIFeatureID: FeatureTelemetrySummary] = [:]
        for feature in AIFeatureID.allCases {
            result[feature] = summary(for: feature)
        }
        return result
    }

    public func shouldAutoBackoff(for feature: AIFeatureID) -> Bool {
        summary(for: feature).shouldAutoBackoff
    }

    public func reset(feature: AIFeatureID? = nil) {
        if let feature = feature {
            eventsByFeature.removeValue(forKey: feature)
        } else {
            eventsByFeature.removeAll()
        }
    }
}

public extension EventLogger {
    /// Writes a standard `FeatureTelemetryEvent` into `~/.freewindow/logs/YYYY-MM-DD.jsonl`.
    func logFeature(
        _ event: FeatureTelemetryEvent,
        taskTag: String,
        projectTag: String? = nil,
        now: Date = Date()
    ) {
        log(
            event: event.eventName,
            taskTag: taskTag,
            projectTag: projectTag,
            payload: event.payloadDictionary(),
            now: now
        )
    }
}
