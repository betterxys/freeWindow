import Foundation

/// Recent foreground app stay within the last ~5 minutes prior to a break.
public struct AppTrailEntry: Codable, Equatable {
    public let appName: String
    public let bundleID: String
    public let durationSeconds: Int

    public init(appName: String, bundleID: String = "", durationSeconds: Int) {
        self.appName = BreakContextSanitizer.sanitizeAppName(appName)
        self.bundleID = BreakContextSanitizer.sanitizeBundleID(bundleID)
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// Strict sanitizer for pre-break window titles, optional notes, and app metadata
/// before persistence or external LLM refinement.
public enum BreakContextSanitizer {
    public static func sanitizeAppName(_ raw: String) -> String {
        PhaseStats.sanitizeAppName(raw)
    }

    public static func sanitizeBundleID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.prefix(120))
    }

    public static func sanitizeWindowTitle(_ raw: String?, maxLength: Int = 80) -> String {
        guard let raw else { return "" }
        let collapsed = collapseWhitespace(raw)
        guard !collapsed.isEmpty else { return "" }
        let redacted = redactSensitivePatterns(collapsed)
        return truncate(redacted, maxLength: maxLength)
    }

    public static func sanitizeOptionalNote(_ raw: String?, maxLength: Int = 60) -> String? {
        guard let raw else { return nil }
        let collapsed = collapseWhitespace(raw)
        guard !collapsed.isEmpty else { return nil }
        let redacted = redactSensitivePatterns(collapsed)
        let clipped = truncate(redacted, maxLength: maxLength).trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped.isEmpty ? nil : clipped
    }

    /// Strips redundant trailing " - AppName" / " — AppName" suffix from window titles for cleaner headlines.
    public static func stripAppSuffix(title: String, appName: String) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanApp.isEmpty else { return cleanTitle }
        if cleanTitle.caseInsensitiveCompare(cleanApp) == .orderedSame {
            return ""
        }
        let separators = [" — ", " - ", " – ", " | ", " · "]
        for sep in separators {
            let suffix = sep + cleanApp
            if cleanTitle.lowercased().hasSuffix(suffix.lowercased()) {
                let candidate = String(cleanTitle.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }
        return cleanTitle
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func redactSensitivePatterns(_ text: String) -> String {
        var result = text
        let patterns: [(String, String)] = [
            // API keys & provider tokens
            (#"sk-[A-Za-z0-9_\-]{8,}"#, "[REDACTED]"),
            (#"gh[pousr]_[A-Za-z0-9]{16,}"#, "[REDACTED]"),
            (#"xox[baprs]-[A-Za-z0-9\-]{10,}"#, "[REDACTED]"),
            (#"AIza[A-Za-z0-9_\-]{16,}"#, "[REDACTED]"),
            (#"AKIA[0-9A-Z]{16}"#, "[REDACTED]"),
            (#"(?i)Bearer\s+[A-Za-z0-9_\-\.=]+"#, "[REDACTED]"),
            (#"(?i)(api[_\-]?key|token|secret|password|passwd|pwd|auth)\s*[:=]\s*[^\s&;,\"']+"#, "$1=[REDACTED]"),
            // URLs (http/https/file) and emails
            (#"(?:https?|file)://\S+"#, "[URL]"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[EMAIL]"),
            // Local macOS user home path (hide username)
            (#"/Users/[^/\s]+"#, "~"),
            // IPv4 addresses
            (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "[IP]"),
            // Long hex/random secrets (>= 32 hex chars)
            (#"\b[A-Fa-f0-9]{32,}\b"#, "[REDACTED]")
        ]
        for (pattern, replacement) in patterns {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return result
    }

    static func truncate(_ text: String, maxLength: Int) -> String {
        guard maxLength > 1, text.count > maxLength else { return text }
        let idx = text.index(text.startIndex, offsetBy: maxLength - 1)
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// Automatically captured 1 second before forced break starts; `optionalUserNote` is always optional (zero-friction).
public struct PreBreakContextSnapshot: Codable, Equatable {
    public let primaryAppName: String
    public let primaryBundleID: String
    public let sanitizedWindowTitle: String
    public let recentAppTrail: [AppTrailEntry]
    public let taskTag: String
    public var optionalUserNote: String?
    public let workspaceName: String?
    public let matchedTask: MemoryHubTaskCandidate?
    public var hindsightSnippets: [String]
    public let capturedAt: Date

    public init(
        primaryAppName: String,
        primaryBundleID: String,
        windowTitle: String? = nil,
        recentAppTrail: [AppTrailEntry] = [],
        taskTag: String = "常规专注",
        optionalUserNote: String? = nil,
        workspaceName: String? = nil,
        matchedTask: MemoryHubTaskCandidate? = nil,
        hindsightSnippets: [String] = [],
        capturedAt: Date = Date()
    ) {
        let trimmedApp = primaryAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.primaryAppName = trimmedApp.isEmpty ? "" : BreakContextSanitizer.sanitizeAppName(trimmedApp)
        self.primaryBundleID = BreakContextSanitizer.sanitizeBundleID(primaryBundleID)
        self.sanitizedWindowTitle = BreakContextSanitizer.sanitizeWindowTitle(windowTitle)
        self.recentAppTrail = Array(
            recentAppTrail
                .filter { !$0.appName.isEmpty && $0.appName != "UnknownApp" }
                .prefix(6)
        )
        self.taskTag = PhaseStats.sanitizeTaskTag(taskTag)
        self.optionalUserNote = BreakContextSanitizer.sanitizeOptionalNote(optionalUserNote)
        self.workspaceName = workspaceName.flatMap { WorkspaceContextExtractor.sanitizeWorkspaceToken($0) }
        self.matchedTask = matchedTask
        self.hindsightSnippets = hindsightSnippets
            .map { BreakContextSanitizer.sanitizeWindowTitle($0, maxLength: 120) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { $0 }
        self.capturedAt = capturedAt
    }

    public func withOptionalUserNote(_ rawNote: String?) -> PreBreakContextSnapshot {
        var copy = self
        copy.optionalUserNote = BreakContextSanitizer.sanitizeOptionalNote(rawNote)
        return copy
    }

    public func withHindsightSnippets(_ rawSnippets: [String]) -> PreBreakContextSnapshot {
        var copy = self
        copy.hindsightSnippets = rawSnippets
            .map { BreakContextSanitizer.sanitizeWindowTitle($0, maxLength: 120) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { $0 }
        return copy
    }

    /// Builds a concise, sanitized semantic query for read-only Hindsight recall.
    public func buildHindsightRecallQuery() -> String {
        var parts: [String] = []
        if let task = matchedTask {
            if !task.title.isEmpty { parts.append(task.title) }
            if !task.project.isEmpty { parts.append(task.project) }
        }
        if let ws = workspaceName, !ws.isEmpty {
            parts.append(ws)
        }
        if !taskTag.isEmpty && taskTag != "常规专注" {
            parts.append(taskTag)
        }
        let appDisplay = effectiveTargetAppName
        let cleanTitle = BreakContextSanitizer.stripAppSuffix(title: sanitizedWindowTitle, appName: appDisplay)
        if !cleanTitle.isEmpty {
            parts.append(BreakContextSanitizer.truncate(cleanTitle, maxLength: 48))
        }
        if parts.isEmpty && !appDisplay.isEmpty {
            parts.append(appDisplay)
        }
        var seen: Set<String> = []
        let deduped = parts.filter { seen.insert($0.lowercased()).inserted }
        return BreakContextSanitizer.truncate(deduped.joined(separator: " "), maxLength: 120)
    }

    public var effectiveTargetAppName: String {
        if !primaryAppName.isEmpty && primaryAppName != "UnknownApp" {
            return primaryAppName
        }
        return recentAppTrail.first?.appName ?? ""
    }

    public var effectiveTargetBundleID: String {
        if !primaryBundleID.isEmpty {
            return primaryBundleID
        }
        return recentAppTrail.first(where: { !$0.bundleID.isEmpty })?.bundleID ?? ""
    }

    /// Strictly sanitized prompt text safe for external LLM refinement (never includes raw secrets/URLs/emails).
    public func sanitizedPromptPayload() -> String {
        let appDisplay = effectiveTargetAppName.isEmpty ? "未知应用" : effectiveTargetAppName
        let cleanTitle = BreakContextSanitizer.stripAppSuffix(title: sanitizedWindowTitle, appName: appDisplay)
        let trailLine = recentAppTrail
            .prefix(5)
            .map { entry -> String in
                let mins = max(1, Int(round(Double(entry.durationSeconds) / 60.0)))
                return "\(entry.appName)(\(mins)m)"
            }
            .joined(separator: " -> ")

        var lines: [String] = [
            "主工作应用: \(appDisplay)",
            "脱敏窗口标题: \(cleanTitle.isEmpty ? "无" : cleanTitle)",
            "当前任务标签: \(taskTag)",
            "近5分钟主要应用轨迹: \(trailLine.isEmpty ? "无" : trailLine)"
        ]
        if let ws = workspaceName, !ws.isEmpty {
            lines.append("工作区/仓库名: \(ws)")
        }
        if let task = matchedTask {
            var taskDesc = task.title
            if !task.project.isEmpty {
                taskDesc = "[\(task.project)] \(taskDesc)"
            }
            lines.append("权威活跃任务: \(taskDesc)")
            if let next = task.nextStep, !next.isEmpty {
                lines.append("任务下一步(来自MemoryHub): \(next)")
            }
        }
        if !hindsightSnippets.isEmpty {
            let joined = hindsightSnippets.prefix(3).joined(separator: "；")
            lines.append("近期相关记忆背景(脱敏摘要): \(BreakContextSanitizer.truncate(joined, maxLength: 280))")
        }
        if let note = optionalUserNote, !note.isEmpty {
            lines.append("用户手动备忘(最高优先级，回来直接接这件事): \(note)")
        } else {
            lines.append("用户手动备忘: 无")
        }
        return lines.joined(separator: "\n")
    }
}

/// Clickable post-break handoff card displayed on PetHUD for up to 45 seconds.
public struct ResumeHandoffCard: Codable, Equatable {
    public let headline: String
    public let targetAppName: String
    public let targetBundleID: String
    public let createdAt: Date
    public let usedAI: Bool
    public let usedUserNote: Bool
    public let sourceTaskTag: String

    public init(
        headline: String,
        targetAppName: String,
        targetBundleID: String,
        createdAt: Date = Date(),
        usedAI: Bool = false,
        usedUserNote: Bool = false,
        sourceTaskTag: String = ""
    ) {
        self.headline = headline
        self.targetAppName = targetAppName
        self.targetBundleID = targetBundleID
        self.createdAt = createdAt
        self.usedAI = usedAI
        self.usedUserNote = usedUserNote
        self.sourceTaskTag = sourceTaskTag
    }
}

public struct HandoffRefinementResult: Equatable {
    public let card: ResumeHandoffCard
    public let usedAI: Bool
    public let latencyMs: Int
    public let httpStatus: Int?
    public let errorKind: String?
    public let urlErrorCode: String?
    public let model: String
    public let hindsightUsed: Bool
    public let hindsightLatencyMs: Int
    public let hindsightHits: Int
    public let hindsightErrorKind: String?
    public let hindsightURLErrorCode: String?

    public init(
        card: ResumeHandoffCard,
        usedAI: Bool,
        latencyMs: Int,
        httpStatus: Int? = nil,
        errorKind: String? = nil,
        urlErrorCode: String? = nil,
        model: String,
        hindsightUsed: Bool = false,
        hindsightLatencyMs: Int = 0,
        hindsightHits: Int = 0,
        hindsightErrorKind: String? = nil,
        hindsightURLErrorCode: String? = nil
    ) {
        self.card = card
        self.usedAI = usedAI
        self.latencyMs = latencyMs
        self.httpStatus = httpStatus
        self.errorKind = errorKind
        self.urlErrorCode = urlErrorCode
        self.model = model
        self.hindsightUsed = hindsightUsed
        self.hindsightLatencyMs = hindsightLatencyMs
        self.hindsightHits = hindsightHits
        self.hindsightErrorKind = hindsightErrorKind
        self.hindsightURLErrorCode = hindsightURLErrorCode
    }

    /// Sanitized telemetry payload safe for JSONL logs (never includes recall text or secrets).
    public func sanitizedLogPayload() -> [String: String] {
        var dict: [String: String] = [
            "used_ai": usedAI ? "true" : "false",
            "latency_ms": String(latencyMs),
            "model": model,
            "hindsight_used": hindsightUsed ? "true" : "false",
            "hindsight_latency_ms": String(hindsightLatencyMs),
            "hindsight_hits": String(hindsightHits),
        ]
        if let httpStatus {
            dict["http_status"] = String(httpStatus)
        }
        if let errorKind, !errorKind.isEmpty {
            dict["error_kind"] = errorKind
        }
        if let urlErrorCode, !urlErrorCode.isEmpty {
            dict["url_error_code"] = urlErrorCode
        }
        if let hindsightErrorKind, !hindsightErrorKind.isEmpty {
            dict["hindsight_error_kind"] = hindsightErrorKind
        }
        if let hindsightURLErrorCode, !hindsightURLErrorCode.isEmpty {
            dict["hindsight_url_error_code"] = hindsightURLErrorCode
        }
        return dict
    }
}

/// A resume handoff card suspended while the user is away from the desk at `break_completed`.
public struct PendingResumeHandoff: Equatable {
    public let card: ResumeHandoffCard
    public let breakCompletedAt: TimeInterval
    public let expiresAt: TimeInterval

    public init(card: ResumeHandoffCard, breakCompletedAt: TimeInterval, expiresAt: TimeInterval) {
        self.card = card
        self.breakCompletedAt = breakCompletedAt
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: TimeInterval) -> Bool {
        now > expiresAt
    }
}

/// Delivery decision when a break finishes or when a previously away user returns to their desk.
public enum BreakResumeDeliveryDecision: Equatable {
    case presentNow(card: ResumeHandoffCard, trigger: String)
    case deferredUntilReturn(pending: PendingResumeHandoff)
    case expiredAndDiscarded
    case none
}

/// Shared behavioral telemetry event matching AI-Native v2 JSONL schema.
public struct HandoffTelemetryEvent: Equatable {
    public let event: String
    public let payload: [String: String]

    public init(event: String, payload: [String: String]) {
        self.event = event
        self.payload = payload
    }

    public func write(to logger: EventLogger, taskTag: String, now: Date = Date()) {
        logger.log(event: event, taskTag: taskTag, payload: payload, now: now)
    }
}

/// Tracks whether the user clicks the resume card or naturally returns to `targetBundleID`
/// within 20s after break ends, emitting exactly one `feature_acted` or `feature_ignored` outcome.
public final class HandoffOutcomeTracker {
    public static let featureID = "break_context_handoff"

    public let returnWindowSeconds: TimeInterval
    public let selfBundleID: String
    public var onTelemetry: ((HandoffTelemetryEvent) -> Void)?

    private let lock = NSLock()
    private var activeCard: ResumeHandoffCard?
    private var exposedAt: TimeInterval?
    private var finalized: Bool = false

    public init(
        returnWindowSeconds: TimeInterval = 20.0,
        selfBundleID: String = "com.freewindow.next",
        onTelemetry: ((HandoffTelemetryEvent) -> Void)? = nil
    ) {
        self.returnWindowSeconds = max(1.0, returnWindowSeconds)
        self.selfBundleID = selfBundleID
        self.onTelemetry = onTelemetry
    }

    public var isTracking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeCard != nil && !finalized
    }

    @discardableResult
    public func beginTracking(
        card: ResumeHandoffCard,
        trigger: String = "break_completed",
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> HandoffTelemetryEvent {
        let contextParts = [
            "used_ai=\(card.usedAI)",
            "has_note=\(card.usedUserNote)",
            "app=\(card.targetAppName.isEmpty ? "none" : card.targetAppName)"
        ]
        let ev = HandoffTelemetryEvent(
            event: "feature_exposed",
            payload: [
                "feature": Self.featureID,
                "trigger": trigger,
                "context": contextParts.joined(separator: ",")
            ]
        )
        lock.lock()
        activeCard = card
        exposedAt = now
        finalized = false
        lock.unlock()
        onTelemetry?(ev)
        return ev
    }

    /// User clicked the PetHUD resume card or its "回到原窗口" button.
    @discardableResult
    public func recordCardClicked(now: TimeInterval = Date().timeIntervalSince1970) -> HandoffTelemetryEvent? {
        lock.lock()
        guard let card = activeCard, let start = exposedAt, !finalized else {
            lock.unlock()
            return nil
        }
        let latency = max(0.0, now - start)
        finalized = true
        let ev: HandoffTelemetryEvent
        if latency <= returnWindowSeconds {
            ev = HandoffTelemetryEvent(
                event: "feature_acted",
                payload: [
                    "feature": Self.featureID,
                    "action": "card_clicked",
                    "latency_s": Self.formatLatency(latency),
                    "target_app": card.targetAppName
                ]
            )
        } else {
            ev = HandoffTelemetryEvent(
                event: "feature_ignored",
                payload: [
                    "feature": Self.featureID,
                    "reason": "timeout",
                    "elapsed_s": Self.formatLatency(latency)
                ]
            )
        }
        lock.unlock()
        onTelemetry?(ev)
        return ev
    }

    /// Called on 1s tick or workspace app activation to detect natural return to `targetBundleID` within 20s.
    @discardableResult
    public func observeFrontmostApp(
        bundleID: String?,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> HandoffTelemetryEvent? {
        lock.lock()
        guard let card = activeCard, let start = exposedAt, !finalized else {
            lock.unlock()
            return nil
        }
        let elapsed = max(0.0, now - start)
        if elapsed > returnWindowSeconds {
            finalized = true
            let ev = HandoffTelemetryEvent(
                event: "feature_ignored",
                payload: [
                    "feature": Self.featureID,
                    "reason": "timeout",
                    "elapsed_s": Self.formatLatency(elapsed)
                ]
            )
            lock.unlock()
            onTelemetry?(ev)
            return ev
        }

        let normalizedFront = (bundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedFront.isEmpty,
              normalizedFront.caseInsensitiveCompare(selfBundleID) != .orderedSame,
              !card.targetBundleID.isEmpty,
              normalizedFront.caseInsensitiveCompare(card.targetBundleID) == .orderedSame else {
            lock.unlock()
            return nil
        }

        finalized = true
        let ev = HandoffTelemetryEvent(
            event: "feature_acted",
            payload: [
                "feature": Self.featureID,
                "action": "natural_return_to_target_app",
                "latency_s": Self.formatLatency(elapsed),
                "target_app": card.targetAppName
            ]
        )
        lock.unlock()
        onTelemetry?(ev)
        return ev
    }

    /// Evaluates 20s timeout even if no app switch occurred.
    @discardableResult
    public func evaluateTimeout(now: TimeInterval = Date().timeIntervalSince1970) -> HandoffTelemetryEvent? {
        observeFrontmostApp(bundleID: nil, now: now)
    }

    /// User explicitly dismissed the card (`reason = "dismissed"`) or 45s auto-fade elapsed (`reason = "auto_faded"`).
    @discardableResult
    public func recordIgnored(
        reason: String = "dismissed",
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> HandoffTelemetryEvent? {
        lock.lock()
        guard activeCard != nil, let start = exposedAt, !finalized else {
            lock.unlock()
            return nil
        }
        let elapsed = max(0.0, now - start)
        finalized = true
        let safeReason = (reason == "dismissed" || reason == "auto_faded" || reason == "timeout") ? reason : "dismissed"
        let ev = HandoffTelemetryEvent(
            event: "feature_ignored",
            payload: [
                "feature": Self.featureID,
                "reason": safeReason,
                "elapsed_s": Self.formatLatency(elapsed)
            ]
        )
        lock.unlock()
        onTelemetry?(ev)
        return ev
    }

    public func reset() {
        lock.lock()
        activeCard = nil
        exposedAt = nil
        finalized = false
        lock.unlock()
    }

    private static func formatLatency(_ seconds: TimeInterval) -> String {
        String(format: "%.1f", max(0.0, seconds))
    }
}

/// Refines pre-break context asynchronously during the break using `OpenAIChatRequestBuilder`
/// (`hy4*` auto `no_think`, hard timeout <= 8s) with instant local template fallback and built-in outcome tracking.
public final class BreakContextHandoffService {
    public typealias HTTPTransport = (
        _ request: URLRequest,
        _ timeout: TimeInterval,
        _ completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> Void

    public static let maxTimeoutSeconds: TimeInterval = 8.0
    public static let defaultAutoFadeSeconds: TimeInterval = 45.0
    public static let defaultAwayIdleThresholdSeconds: TimeInterval = 30.0
    public static let defaultPendingExpirySeconds: TimeInterval = 45.0 * 60.0

    public static let systemPrompt: String =
        "你是极简高效的专注上下文接续助手。根据用户休息前的脱敏工作上下文，只输出1句自然简洁的中文接续提示（不超过36字，格式参考「休息前你在处理X，回来直接接Y」）。如果提供了「用户手动备忘」，必须以该备忘作为回来直接接续的核心动作。只输出JSON {\"headline\":\"...\"}，不要解释、不要多余标点。"

    public let outcomeTracker: HandoffOutcomeTracker
    private let transport: HTTPTransport
    private let envKeyProvider: () -> String?
    private let hindsightClient: HindsightRecallClient?
    private let stateLock = NSLock()

    private var currentSnapshot: PreBreakContextSnapshot?
    private var refinedCard: ResumeHandoffCard?
    private var refinedForNote: String?
    private var generationToken: UInt64 = 0
    private var pendingHandoff: PendingResumeHandoff?

    public init(
        outcomeTracker: HandoffOutcomeTracker = HandoffOutcomeTracker(),
        envKeyProvider: (() -> String?)? = nil,
        hindsightClient: HindsightRecallClient? = nil,
        transport: HTTPTransport? = nil
    ) {
        self.outcomeTracker = outcomeTracker
        self.envKeyProvider = envKeyProvider ?? { ProcessInfo.processInfo.environment["OPENAI_API_KEY"] }
        self.hindsightClient = hindsightClient
        self.transport = transport ?? Self.defaultHTTPTransport
    }

    public static func defaultHTTPTransport(
        request: URLRequest,
        timeout: TimeInterval,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) {
        let clamped = max(0.5, min(maxTimeoutSeconds, timeout))
        DirectHTTPTransport.perform(
            request: request,
            timeout: clamped,
            bypassProxy: DirectHTTPPolicy.shouldBypassProxy(for: request.url),
            completion: completion
        )
    }

    public static func buildRequestBody(
        snapshot: PreBreakContextSnapshot,
        model: String
    ) -> [String: Any] {
        OpenAIChatRequestBuilder.buildAdvicePayload(
            model: model,
            systemPrompt: systemPrompt,
            userContent: snapshot.sanitizedPromptPayload(),
            temperature: 0.2,
            maxTokens: 96
        )
    }

    /// Captures pre-break snapshot (typically 1 second before forced break overlay covers the desktop)
    /// and starts asynchronous refinement during the break with zero blocking on the user.
    public func beginBreakSession(
        snapshot: PreBreakContextSnapshot,
        config: AppConfig,
        apiKey: String? = nil,
        timeoutSeconds: TimeInterval = maxTimeoutSeconds,
        completion: ((HandoffRefinementResult) -> Void)? = nil
    ) {
        let token: UInt64
        stateLock.lock()
        generationToken &+= 1
        token = generationToken
        currentSnapshot = snapshot
        refinedCard = nil
        refinedForNote = nil
        stateLock.unlock()

        let capturedNote = snapshot.optionalUserNote
        refineCard(
            snapshot: snapshot,
            config: config,
            apiKey: apiKey,
            timeoutSeconds: timeoutSeconds
        ) { [weak self] result in
            guard let self else { return }
            self.stateLock.lock()
            if self.generationToken == token {
                if self.currentSnapshot?.optionalUserNote == capturedNote {
                    self.refinedCard = result.card
                    self.refinedForNote = capturedNote
                } else if let latestSnap = self.currentSnapshot {
                    // User entered or updated optional note while AI request was in-flight: prioritize latest user note.
                    self.refinedCard = Self.mergeUserNotePriority(
                        baseCard: result.card,
                        snapshot: latestSnap,
                        now: result.card.createdAt
                    )
                    self.refinedForNote = latestSnap.optionalUserNote
                }
            }
            self.stateLock.unlock()
            completion?(result)
        }
    }

    /// Updates the optional user note typed during break; immediately supersedes stale note-less headlines.
    public func updateOptionalUserNote(_ rawNote: String?) {
        stateLock.lock()
        guard let snap = currentSnapshot else {
            stateLock.unlock()
            return
        }
        let updated = snap.withOptionalUserNote(rawNote)
        currentSnapshot = updated
        if let existing = refinedCard, refinedForNote != updated.optionalUserNote {
            if updated.optionalUserNote != nil {
                refinedCard = Self.mergeUserNotePriority(baseCard: existing, snapshot: updated, now: Date())
                refinedForNote = updated.optionalUserNote
            } else {
                // Note cleared -> rebuild cleanly from snapshot
                refinedCard = nil
                refinedForNote = nil
            }
        }
        stateLock.unlock()
    }

    /// Returns the ready-to-show card when break ends (never blocks; falls back to local template if AI hasn't finished).
    public func finalizeCardForResume(now: Date = Date()) -> ResumeHandoffCard? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let snap = currentSnapshot else { return nil }
        if let ready = refinedCard, refinedForNote == snap.optionalUserNote {
            return ResumeHandoffCard(
                headline: ready.headline,
                targetAppName: snap.effectiveTargetAppName,
                targetBundleID: snap.effectiveTargetBundleID,
                createdAt: now,
                usedAI: ready.usedAI,
                usedUserNote: snap.optionalUserNote != nil,
                sourceTaskTag: snap.taskTag
            )
        }
        return Self.buildLocalFallbackCard(from: snap, now: now)
    }

    public func clearBreakSession() {
        stateLock.lock()
        generationToken &+= 1
        currentSnapshot = nil
        refinedCard = nil
        refinedForNote = nil
        stateLock.unlock()
    }

    public var pendingResumeHandoff: PendingResumeHandoff? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pendingHandoff
    }

    /// Evaluates whether the user is currently away at `break_completed`.
    /// When away (`isAwayPhase || idleSeconds >= awayIdleThresholdSeconds`), suspends the handoff card
    /// without exposing it or starting the 20s natural-return timer until the user returns to the desk.
    public func completeBreakAndDecideDelivery(
        idleSeconds: TimeInterval,
        isAwayPhase: Bool = false,
        now: Date = Date(),
        awayIdleThresholdSeconds: TimeInterval = defaultAwayIdleThresholdSeconds,
        expirySeconds: TimeInterval = defaultPendingExpirySeconds
    ) -> BreakResumeDeliveryDecision {
        guard let card = finalizeCardForResume(now: now) else {
            clearBreakSession()
            return .none
        }
        clearBreakSession()

        let shouldDefer = isAwayPhase || idleSeconds >= awayIdleThresholdSeconds
        stateLock.lock()
        defer { stateLock.unlock() }
        if shouldDefer {
            let nowWall = now.timeIntervalSince1970
            let pending = PendingResumeHandoff(
                card: card,
                breakCompletedAt: nowWall,
                expiresAt: nowWall + max(1.0, expirySeconds)
            )
            pendingHandoff = pending
            return .deferredUntilReturn(pending: pending)
        }
        pendingHandoff = nil
        return .presentNow(card: card, trigger: "break_completed")
    }

    /// Consumes a suspended handoff card when the user returns to their desk (`resumed_working`).
    /// Silently discards expired cards (> `expirySeconds`, default 45 min) without emitting `feature_exposed`/`feature_ignored`.
    public func consumePendingHandoffOnUserReturn(now: Date = Date()) -> BreakResumeDeliveryDecision {
        stateLock.lock()
        guard let pending = pendingHandoff else {
            stateLock.unlock()
            return .none
        }
        pendingHandoff = nil
        stateLock.unlock()

        let nowWall = now.timeIntervalSince1970
        if pending.isExpired(at: nowWall) {
            return .expiredAndDiscarded
        }
        let refreshedCard = ResumeHandoffCard(
            headline: pending.card.headline,
            targetAppName: pending.card.targetAppName,
            targetBundleID: pending.card.targetBundleID,
            createdAt: now,
            usedAI: pending.card.usedAI,
            usedUserNote: pending.card.usedUserNote,
            sourceTaskTag: pending.card.sourceTaskTag
        )
        return .presentNow(card: refreshedCard, trigger: "resumed_working")
    }

    @discardableResult
    public func discardExpiredPendingHandoffIfNeeded(now: Date = Date()) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let pending = pendingHandoff else { return false }
        if pending.isExpired(at: now.timeIntervalSince1970) {
            pendingHandoff = nil
            return true
        }
        return false
    }

    public func clearPendingHandoff() {
        stateLock.lock()
        pendingHandoff = nil
        stateLock.unlock()
    }

    /// One-shot asynchronous refinement with optional read-only Hindsight recall (<=2.5s),
    /// <= 8s hard timeout on LLM refinement, and automatic local fallback.
    public func refineCard(
        snapshot: PreBreakContextSnapshot,
        config: AppConfig,
        apiKey: String? = nil,
        timeoutSeconds: TimeInterval = maxTimeoutSeconds,
        now: Date = Date(),
        completion: @escaping (HandoffRefinementResult) -> Void
    ) {
        if let hsClient = hindsightClient, snapshot.hindsightSnippets.isEmpty {
            let recallQuery = snapshot.buildHindsightRecallQuery()
            if !recallQuery.isEmpty {
                hsClient.recall(query: recallQuery) { [weak self] outcome in
                    guard let self else { return }
                    let enriched = outcome.used && !outcome.snippets.isEmpty
                        ? snapshot.withHindsightSnippets(outcome.snippets)
                        : snapshot
                    self.performLLMRefinement(
                        snapshot: enriched,
                        config: config,
                        apiKey: apiKey,
                        timeoutSeconds: timeoutSeconds,
                        now: now,
                        hindsightOutcome: outcome,
                        completion: completion
                    )
                }
                return
            }
        }
        performLLMRefinement(
            snapshot: snapshot,
            config: config,
            apiKey: apiKey,
            timeoutSeconds: timeoutSeconds,
            now: now,
            hindsightOutcome: nil,
            completion: completion
        )
    }

    private func performLLMRefinement(
        snapshot: PreBreakContextSnapshot,
        config: AppConfig,
        apiKey: String?,
        timeoutSeconds: TimeInterval,
        now: Date,
        hindsightOutcome: HindsightRecallOutcome?,
        completion: @escaping (HandoffRefinementResult) -> Void
    ) {
        let model = config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-4o-mini"
            : config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let startedAt = Date()
        let clampedTimeout = max(0.5, min(Self.maxTimeoutSeconds, timeoutSeconds))
        let hsUsed = hindsightOutcome?.used ?? !snapshot.hindsightSnippets.isEmpty
        let hsLatency = hindsightOutcome?.latencyMs ?? 0
        let hsHits = hindsightOutcome?.hits ?? snapshot.hindsightSnippets.count
        let hsError = hindsightOutcome?.errorKind
        let hsURLErrorCode = hindsightOutcome?.urlErrorCode

        func finishFallback(httpStatus: Int? = nil, errorKind: String, urlErrorCode: String? = nil) {
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let fallback = Self.buildLocalFallbackCard(from: snapshot, now: now)
            completion(
                HandoffRefinementResult(
                    card: fallback,
                    usedAI: false,
                    latencyMs: ms,
                    httpStatus: httpStatus,
                    errorKind: errorKind,
                    urlErrorCode: urlErrorCode,
                    model: model,
                    hindsightUsed: hsUsed,
                    hindsightLatencyMs: hsLatency,
                    hindsightHits: hsHits,
                    hindsightErrorKind: hsError,
                    hindsightURLErrorCode: hsURLErrorCode
                )
            )
        }

        let resolvedKey = resolveAPIKey(explicitKey: apiKey, config: config)
        guard let key = resolvedKey, !key.isEmpty else {
            finishFallback(errorKind: "no_api_key")
            return
        }

        let base = config.openAIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/chat/completions"),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            finishFallback(errorKind: "invalid_url")
            return
        }

        let body = Self.buildRequestBody(snapshot: snapshot, model: model)
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            finishFallback(errorKind: "encode_error")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = clampedTimeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = httpBody

        transport(req, clampedTimeout) { data, http, error in
            if let error {
                let classified = DirectHTTPErrorClassifier.classify(error)
                finishFallback(errorKind: classified.errorKind, urlErrorCode: classified.telemetryCode)
                return
            }
            guard let http else {
                finishFallback(errorKind: "invalid_response")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let kind: String
                switch http.statusCode {
                case 401, 403: kind = "http_auth"
                case 429: kind = "http_rate_limit"
                case 500..<600: kind = "http_5xx"
                default: kind = "http_\(http.statusCode)"
                }
                finishFallback(httpStatus: http.statusCode, errorKind: kind)
                return
            }
            guard let data,
                  let parsedHeadline = Self.parseAIHeadline(from: data, snapshot: snapshot) else {
                finishFallback(httpStatus: http.statusCode, errorKind: "parse_error")
                return
            }
            let ms = max(0, Int(round(Date().timeIntervalSince(startedAt) * 1000)))
            let card = ResumeHandoffCard(
                headline: parsedHeadline,
                targetAppName: snapshot.effectiveTargetAppName,
                targetBundleID: snapshot.effectiveTargetBundleID,
                createdAt: now,
                usedAI: true,
                usedUserNote: snapshot.optionalUserNote != nil,
                sourceTaskTag: snapshot.taskTag
            )
            completion(
                HandoffRefinementResult(
                    card: card,
                    usedAI: true,
                    latencyMs: ms,
                    httpStatus: http.statusCode,
                    errorKind: nil,
                    urlErrorCode: nil,
                    model: model,
                    hindsightUsed: hsUsed,
                    hindsightLatencyMs: hsLatency,
                    hindsightHits: hsHits,
                    hindsightErrorKind: hsError,
                    hindsightURLErrorCode: hsURLErrorCode
                )
            )
        }
    }

    public static func parseAIHeadline(
        from responseData: Data,
        snapshot: PreBreakContextSnapshot
    ) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let msg = first["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            return nil
        }
        return parseAIHeadline(fromRawContent: content, snapshot: snapshot)
    }

    public static func parseAIHeadline(
        fromRawContent raw: String,
        snapshot: PreBreakContextSnapshot
    ) -> String? {
        let strippedFence = stripMarkdownCodeFence(raw)
        var candidate: String?

        if let data = strippedFence.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let h = obj["headline"] as? String {
            candidate = h
        } else if let start = strippedFence.firstIndex(of: "{"),
                  let end = strippedFence.lastIndex(of: "}"),
                  start < end {
            let sub = String(strippedFence[start...end])
            if let data = sub.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let h = obj["headline"] as? String {
                candidate = h
            }
        }

        if candidate == nil {
            // Plain text single-line fallback if the model answered directly without JSON wrapper.
            let firstLine = strippedFence
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty && !$0.hasPrefix("{") && !$0.hasPrefix("}") })
            candidate = firstLine
        }

        guard var text = candidate else { return nil }
        text = cleanHeadlineText(text)
        guard text.count >= 4 else { return nil }

        // Enforce optional user note priority even if the LLM omitted the user's explicit memo.
        if let note = snapshot.optionalUserNote, !note.isEmpty {
            if !headlineReflectsUserNote(headline: text, note: note) {
                return buildUserNoteHeadline(snapshot: snapshot, note: note)
            }
        }
        return BreakContextSanitizer.truncate(text, maxLength: 56)
    }

    /// High-quality local template when offline / unconfigured / timed out (zero latency).
    public static func buildLocalFallbackCard(
        from snapshot: PreBreakContextSnapshot,
        now: Date = Date()
    ) -> ResumeHandoffCard {
        let app = snapshot.effectiveTargetAppName
        let bundle = snapshot.effectiveTargetBundleID
        let headline: String

        if let note = snapshot.optionalUserNote, !note.isEmpty {
            headline = buildUserNoteHeadline(snapshot: snapshot, note: note)
        } else if let task = snapshot.matchedTask, let next = task.nextStep, !next.isEmpty {
            let shortTask = BreakContextSanitizer.truncate(task.compactDisplayTag(maxLength: 14), maxLength: 14)
            let shortNext = BreakContextSanitizer.truncate(next, maxLength: 28)
            headline = "休息前推进「\(shortTask)」，回来直接：\(shortNext)"
        } else {
            let cleanTitle = BreakContextSanitizer.stripAppSuffix(
                title: snapshot.sanitizedWindowTitle,
                appName: app
            )
            let shortTitle = BreakContextSanitizer.truncate(cleanTitle, maxLength: 26)
            let hasSpecificTag = !snapshot.taskTag.isEmpty && snapshot.taskTag != "常规专注"

            if !app.isEmpty && !shortTitle.isEmpty {
                headline = "休息前你在 \(app) 处理「\(shortTitle)」，回来直接接着做"
            } else if !app.isEmpty && hasSpecificTag {
                headline = "休息前你在 \(app) 推进「\(snapshot.taskTag)」，回来直接继续"
            } else if !app.isEmpty {
                let secondary = snapshot.recentAppTrail.first(where: {
                    $0.appName.caseInsensitiveCompare(app) != .orderedSame
                })?.appName
                if let secondary, !secondary.isEmpty {
                    headline = "休息前你主要在 \(app)（搭配 \(secondary)），回来直接接上"
                } else {
                    headline = "休息前你在 \(app) 专注，回来一键回到原窗口"
                }
            } else if hasSpecificTag {
                headline = "休息前你在推进「\(snapshot.taskTag)」，回来直接继续"
            } else {
                headline = "休息完成，点击回到刚工作的应用继续专注"
            }
        }

        return ResumeHandoffCard(
            headline: BreakContextSanitizer.truncate(headline, maxLength: 56),
            targetAppName: app,
            targetBundleID: bundle,
            createdAt: now,
            usedAI: false,
            usedUserNote: snapshot.optionalUserNote != nil,
            sourceTaskTag: snapshot.taskTag
        )
    }

    private static func buildUserNoteHeadline(snapshot: PreBreakContextSnapshot, note: String) -> String {
        let app = snapshot.effectiveTargetAppName
        let shortNote = BreakContextSanitizer.truncate(note, maxLength: 32)
        let cleanTitle = BreakContextSanitizer.stripAppSuffix(
            title: snapshot.sanitizedWindowTitle,
            appName: app
        )
        if !app.isEmpty && !cleanTitle.isEmpty {
            let shortTitle = BreakContextSanitizer.truncate(cleanTitle, maxLength: 14)
            let full = "休息前在 \(app)「\(shortTitle)」，回来直接：\(shortNote)"
            if full.count <= 56 {
                return full
            }
        }
        if !app.isEmpty {
            return BreakContextSanitizer.truncate("休息前在 \(app)，回来直接接：\(shortNote)", maxLength: 56)
        }
        return BreakContextSanitizer.truncate("回来直接接：\(shortNote)", maxLength: 56)
    }

    private static func mergeUserNotePriority(
        baseCard: ResumeHandoffCard,
        snapshot: PreBreakContextSnapshot,
        now: Date
    ) -> ResumeHandoffCard {
        guard let note = snapshot.optionalUserNote, !note.isEmpty else {
            return baseCard
        }
        let headline = headlineReflectsUserNote(headline: baseCard.headline, note: note)
            ? baseCard.headline
            : buildUserNoteHeadline(snapshot: snapshot, note: note)
        return ResumeHandoffCard(
            headline: BreakContextSanitizer.truncate(headline, maxLength: 56),
            targetAppName: snapshot.effectiveTargetAppName,
            targetBundleID: snapshot.effectiveTargetBundleID,
            createdAt: now,
            usedAI: baseCard.usedAI && headline == baseCard.headline,
            usedUserNote: true,
            sourceTaskTag: snapshot.taskTag
        )
    }

    private static func headlineReflectsUserNote(headline: String, note: String) -> Bool {
        let normHeadline = headline.lowercased()
        let normNote = note.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normNote.isEmpty else { return true }
        if normHeadline.contains(normNote) {
            return true
        }
        // For longer notes, check if a meaningful prefix (>= 4 chars) is preserved verbatim.
        if normNote.count >= 4 {
            let prefix = String(normNote.prefix(min(6, normNote.count)))
            if normHeadline.contains(prefix) {
                return true
            }
        }
        return false
    }

    private static func stripMarkdownCodeFence(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let newlineIdx = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: newlineIdx)...])
            }
            if s.hasSuffix("```") {
                s = String(s.dropLast(3))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanHeadlineText(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["接续提示：", "接续提示:", "提示：", "提示:", "headline:", "Headline:"]
        for p in prefixes where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”`"))
        s = BreakContextSanitizer.redactSensitivePatterns(s)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolveAPIKey(explicitKey: String?, config: AppConfig) -> String? {
        if let explicit = explicitKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let cfgKey = config.openAIApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !cfgKey.isEmpty {
            return cfgKey
        }
        if let envKey = envKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !envKey.isEmpty {
            return envKey
        }
        return nil
    }
}
