import Foundation

public enum IntentionCandidateSource: String, Codable, Equatable {
    case memoryHub = "memory_hub"
    case memoryHubDerived = "memory_hub_derived"
    case activeWorkspace = "active_workspace"
    case userConfirmedFocus = "user_confirmed_focus"
    case recentFocusLog = "recent_focus_log"
    case rhythmBill = "rhythm_bill"
    case custom = "custom"
}

public struct IntentionCandidate: Codable, Equatable, Identifiable {
    public let id: String
    public let taskID: String?
    public let title: String
    public let shortLabel: String
    public let reason: String
    public let nextStep: String?
    public let project: String?
    public let priority: String?
    public let aliases: [String]
    public let source: IntentionCandidateSource
    public let score: Double
    public let priorityTier: CandidatePriorityTier?
    public let urgencyScore: Double?
    public let importanceScore: Double?
    public let isFormalTodo: Bool
    /// Compact <=5-unit main title for two-part display (e.g. "支付网关").
    public let displayTitle: String?
    /// Compact 10-18 unit short description (e.g. "灰度发布方案与回滚演练").
    public let displaySummary: String?
    /// Original un-summarized full title when `title` holds a promoted compact line,
    /// preserved for lossless hover tooltip, QuickSwitcher search, and zero-rebound triage dedup.
    public let originalTitle: String?
    /// Recording/source anchor date (`YYYY-MM-DD`) used for display-time relative date annotation (`明天（12/29）`).
    public let sourceDateISO: String?

    public init(
        id: String,
        taskID: String? = nil,
        title: String,
        shortLabel: String? = nil,
        reason: String,
        nextStep: String? = nil,
        project: String? = nil,
        priority: String? = nil,
        aliases: [String] = [],
        source: IntentionCandidateSource = .memoryHub,
        score: Double = 0,
        priorityTier: CandidatePriorityTier? = nil,
        urgencyScore: Double? = nil,
        importanceScore: Double? = nil,
        isFormalTodo: Bool = false,
        displayTitle: String? = nil,
        displaySummary: String? = nil,
        originalTitle: String? = nil,
        sourceDateISO: String? = nil
    ) {
        let cleanTitle = MemoryHubContextLoader.sanitizeShortText(title, maxLength: 60)
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.taskID = taskID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.title = cleanTitle.isEmpty ? "当前焦点任务" : cleanTitle
        if let explicit = shortLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            self.shortLabel = CycleIntentionRecommender.naturalShortLabel(explicit, maxLength: 10)
        } else {
            self.shortLabel = CycleIntentionRecommender.naturalShortLabel(self.title, maxLength: 10)
        }
        self.reason = MemoryHubContextLoader.sanitizeShortText(reason, maxLength: 24)
        self.nextStep = nextStep.flatMap {
            let s = MemoryHubContextLoader.sanitizeShortText($0, maxLength: 64)
            return s.isEmpty ? nil : s
        }
        self.project = project.flatMap {
            let s = MemoryHubContextLoader.sanitizeShortText($0, maxLength: 24)
            return s.isEmpty ? nil : s
        }
        self.priority = priority?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().nilIfEmpty
        self.aliases = aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.source = source
        self.score = (score * 100.0).rounded() / 100.0
        self.priorityTier = priorityTier
        self.urgencyScore = urgencyScore.map { ($0 * 100.0).rounded() / 100.0 }
        self.importanceScore = importanceScore.map { ($0 * 100.0).rounded() / 100.0 }
        self.isFormalTodo = isFormalTodo
        self.displayTitle = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.displaySummary = displaySummary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.originalTitle = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.sourceDateISO = sourceDateISO?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id, taskID, title, shortLabel, reason, nextStep, project, priority, aliases, source, score
        case priorityTier, urgencyScore, importanceScore, isFormalTodo
        case displayTitle, displaySummary, originalTitle, sourceDateISO
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
        let title = try c.decode(String.self, forKey: .title)
        let shortLabel = try c.decodeIfPresent(String.self, forKey: .shortLabel)
        let reason = try c.decode(String.self, forKey: .reason)
        let nextStep = try c.decodeIfPresent(String.self, forKey: .nextStep)
        let project = try c.decodeIfPresent(String.self, forKey: .project)
        let priority = try c.decodeIfPresent(String.self, forKey: .priority)
        let aliases = (try? c.decodeIfPresent([String].self, forKey: .aliases)) ?? []
        let source = (try? c.decodeIfPresent(IntentionCandidateSource.self, forKey: .source)) ?? .memoryHub
        let score = (try? c.decodeIfPresent(Double.self, forKey: .score)) ?? 0
        let priorityTier = try c.decodeIfPresent(CandidatePriorityTier.self, forKey: .priorityTier)
        let urgencyScore = try c.decodeIfPresent(Double.self, forKey: .urgencyScore)
        let importanceScore = try c.decodeIfPresent(Double.self, forKey: .importanceScore)
        let isFormalTodo = (try? c.decodeIfPresent(Bool.self, forKey: .isFormalTodo)) ?? false
        let displayTitle = try? c.decodeIfPresent(String.self, forKey: .displayTitle)
        let displaySummary = try? c.decodeIfPresent(String.self, forKey: .displaySummary)
        let originalTitle = try? c.decodeIfPresent(String.self, forKey: .originalTitle)
        let sourceDateISO = try? c.decodeIfPresent(String.self, forKey: .sourceDateISO)
        self.init(
            id: id,
            taskID: taskID,
            title: title,
            shortLabel: shortLabel,
            reason: reason,
            nextStep: nextStep,
            project: project,
            priority: priority,
            aliases: aliases,
            source: source,
            score: score,
            priorityTier: priorityTier,
            urgencyScore: urgencyScore,
            importanceScore: importanceScore,
            isFormalTodo: isFormalTodo,
            displayTitle: displayTitle,
            displaySummary: displaySummary,
            originalTitle: originalTitle,
            sourceDateISO: sourceDateISO
        )
    }

    /// Underlying un-summarized full title for lossless tooltips, triage dedup, and search.
    public var canonicalOriginalTitle: String {
        originalTitle ?? title
    }

    /// Parsed recording anchor date for deterministic relative-date resolution.
    public func resolvedSourceAnchorDate(timeZone: TimeZone = .current) -> Date? {
        guard let raw = sourceDateISO, !raw.isEmpty else { return nil }
        return MemoryHubFreshness.parseFullDate(raw, timeZone: timeZone)
    }

    /// Resolved two-part compact presentation (`<=5` unit title + concise summary).
    public var compactSummary: CandidateCompactSummary {
        if let dt = displayTitle, !dt.isEmpty {
            return CandidateCompactSummary(title: dt, summary: displaySummary ?? "", source: .deterministic)
        }
        return CandidateSummaryEngine.summarizeDeterministic(
            rawTitle: title,
            nextStep: nextStep,
            project: project
        )
    }

    /// Canonical compact line (`短标题：短介绍`, or `短标题` when summary is empty).
    public var formattedCompactLine: String {
        compactSummary.formattedLine
    }

    /// Stable hash key for Layer-2 local summary cache lookup.
    public var summaryCacheKey: String {
        CandidateSummaryEngine.stableHash(title: canonicalOriginalTitle, nextStep: nextStep)
    }

    public func withCompactSummary(
        _ summary: CandidateCompactSummary,
        sourceDateISO: String? = nil
    ) -> IntentionCandidate {
        IntentionCandidate(
            id: id,
            taskID: taskID,
            title: title,
            shortLabel: shortLabel,
            reason: reason,
            nextStep: nextStep,
            project: project,
            priority: priority,
            aliases: aliases,
            source: source,
            score: score,
            priorityTier: priorityTier,
            urgencyScore: urgencyScore,
            importanceScore: importanceScore,
            isFormalTodo: isFormalTodo,
            displayTitle: summary.title,
            displaySummary: summary.summary.isEmpty ? nil : summary.summary,
            originalTitle: originalTitle,
            sourceDateISO: sourceDateISO ?? self.sourceDateISO
        )
    }

    public func withPriorityAssessment(
        _ assessment: CandidatePriorityAssessment,
        adjustedScore: Double? = nil,
        isFormalTodo: Bool? = nil
    ) -> IntentionCandidate {
        IntentionCandidate(
            id: id,
            taskID: taskID,
            title: title,
            shortLabel: shortLabel,
            reason: reason,
            nextStep: nextStep,
            project: project,
            priority: priority,
            aliases: aliases,
            source: source,
            score: adjustedScore ?? score,
            priorityTier: assessment.tier,
            urgencyScore: assessment.urgencyScore,
            importanceScore: assessment.importanceScore,
            isFormalTodo: isFormalTodo ?? self.isFormalTodo,
            displayTitle: displayTitle,
            displaySummary: displaySummary,
            originalTitle: originalTitle,
            sourceDateISO: sourceDateISO
        )
    }

    public func markedAsFormalTodo(_ flag: Bool = true) -> IntentionCandidate {
        IntentionCandidate(
            id: id,
            taskID: taskID,
            title: title,
            shortLabel: shortLabel,
            reason: reason,
            nextStep: nextStep,
            project: project,
            priority: priority,
            aliases: aliases,
            source: source,
            score: score,
            priorityTier: priorityTier,
            urgencyScore: urgencyScore,
            importanceScore: importanceScore,
            isFormalTodo: flag,
            displayTitle: displayTitle,
            displaySummary: displaySummary,
            originalTitle: originalTitle,
            sourceDateISO: sourceDateISO
        )
    }
}

public enum IntentionDecisionKind: String, Codable, Equatable {
    case selected = "selected"
    case rejected = "rejected"
    case skipped = "skipped"
}

public struct LockedCycleIntention: Codable, Equatable {
    public let decisionKind: IntentionDecisionKind
    public let selectedCandidates: [IntentionCandidate]
    public let customGoalText: String?
    public let lockedAt: TimeInterval

    public init(
        decisionKind: IntentionDecisionKind,
        selectedCandidates: [IntentionCandidate] = [],
        customGoalText: String? = nil,
        lockedAt: TimeInterval
    ) {
        self.decisionKind = decisionKind
        self.selectedCandidates = Array(selectedCandidates.prefix(2))
        self.customGoalText = customGoalText.flatMap {
            let cleaned = MemoryHubContextLoader.sanitizeShortText($0, maxLength: 36)
            return cleaned.isEmpty ? nil : cleaned
        }
        self.lockedAt = lockedAt
    }

    /// Concise display label shown immediately on PetHUD (`任务A` or `任务A +1`).
    public var petDisplayLabel: String? {
        switch decisionKind {
        case .selected:
            guard let first = selectedCandidates.first else { return nil }
            if selectedCandidates.count >= 2 {
                return "\(first.shortLabel) +\(selectedCandidates.count - 1)"
            }
            return first.shortLabel
        case .rejected:
            guard let customGoalText, !customGoalText.isEmpty else { return nil }
            return CycleIntentionRecommender.naturalShortLabel(customGoalText, maxLength: 10)
        case .skipped:
            return nil
        }
    }

    /// Primary sanitized task tag applied to PhaseStats and EventLogger when concrete focus exists.
    public var primaryTaskTag: String? {
        switch decisionKind {
        case .selected:
            return selectedCandidates.first?.shortLabel
        case .rejected:
            guard let customGoalText, !customGoalText.isEmpty else { return nil }
            return CycleIntentionRecommender.naturalShortLabel(customGoalText, maxLength: 12)
        case .skipped:
            return nil
        }
    }

    /// Whether the user committed to at least one concrete focus target for drift monitoring.
    public var hasConcreteFocus: Bool {
        switch decisionKind {
        case .selected:
            return !selectedCandidates.isEmpty
        case .rejected:
            return customGoalText != nil
        case .skipped:
            return false
        }
    }

    public var lockedLabels: [String] {
        switch decisionKind {
        case .selected:
            return selectedCandidates.map(\.shortLabel)
        case .rejected:
            if let custom = customGoalText {
                return [CycleIntentionRecommender.naturalShortLabel(custom, maxLength: 12)]
            }
            return []
        case .skipped:
            return []
        }
    }

    /// Untruncated titles of locked 1–2 focus items for PetHUD hover detail popover.
    public var fullLockedTitles: [String] {
        switch decisionKind {
        case .selected:
            return selectedCandidates.map(\.title)
        case .rejected:
            if let custom = customGoalText, !custom.isEmpty {
                return [custom]
            }
            return []
        case .skipped:
            return []
        }
    }
}

public struct RecentFocusTagStat: Codable, Equatable {
    public let tag: String
    public let minutes: Double
    public let sessions: Int

    public init(tag: String, minutes: Double, sessions: Int) {
        self.tag = tag
        self.minutes = max(0, minutes)
        self.sessions = max(0, sessions)
    }
}

public struct RecentConfirmedFocusItem: Codable, Equatable {
    public let taskID: String?
    public let label: String
    public let count: Int
    public let lastDay: String
    public let isCustomGoal: Bool

    public init(
        taskID: String? = nil,
        label: String,
        count: Int = 1,
        lastDay: String = "",
        isCustomGoal: Bool = false
    ) {
        self.taskID = taskID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.count = max(1, count)
        self.lastDay = lastDay.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isCustomGoal = isCustomGoal
    }
}

public struct RecentWorkspaceStat: Codable, Equatable {
    public let name: String
    public let hits: Int
    public let lastDay: String

    public init(name: String, hits: Int = 1, lastDay: String = "") {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hits = max(1, hits)
        self.lastDay = lastDay.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct RecentFocusHistorySnapshot: Codable, Equatable {
    public let lastCycleTaskID: String?
    public let lastCycleTag: String?
    public let recentMinutesByTaskID: [String: Double]
    public let recentMinutesByTag: [String: Double]
    public let recentTags: [RecentFocusTagStat]
    public let confirmedLastCycleTaskID: String?
    public let confirmedLastCycleTag: String?
    public let confirmedFocusItems: [RecentConfirmedFocusItem]
    public let recentWorkspaces: [RecentWorkspaceStat]
    /// When `true` (produced by `RecentFocusLogReader`), strong continuity (+22) only applies to
    /// user-confirmed selections/custom goals, never unconfirmed automatic tags.
    public let hasConfirmationTracking: Bool

    public init(
        lastCycleTaskID: String? = nil,
        lastCycleTag: String? = nil,
        recentMinutesByTaskID: [String: Double] = [:],
        recentMinutesByTag: [String: Double] = [:],
        recentTags: [RecentFocusTagStat] = [],
        confirmedLastCycleTaskID: String? = nil,
        confirmedLastCycleTag: String? = nil,
        confirmedFocusItems: [RecentConfirmedFocusItem] = [],
        recentWorkspaces: [RecentWorkspaceStat] = [],
        hasConfirmationTracking: Bool = false
    ) {
        self.lastCycleTaskID = lastCycleTaskID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.lastCycleTag = lastCycleTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.recentMinutesByTaskID = recentMinutesByTaskID
        self.recentMinutesByTag = recentMinutesByTag
        self.recentTags = recentTags
        self.confirmedLastCycleTaskID = confirmedLastCycleTaskID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.confirmedLastCycleTag = confirmedLastCycleTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.confirmedFocusItems = confirmedFocusItems
        self.recentWorkspaces = recentWorkspaces
        self.hasConfirmationTracking = hasConfirmationTracking
    }
}

/// Read-only parser for recent local JSONL logs to supply continuity & priority-debt signals.
public enum RecentFocusLogReader {
    private static let genericTags: Set<String> = [
        "", "常规专注", "深度专注工作", "专注", "工作", "任务", "进化复盘", "unknown"
    ]

    public static func load(
        logsDirectory: URL,
        referenceDate: Date = Date(),
        lookbackDays: Int = 5
    ) -> RecentFocusHistorySnapshot {
        let fm = FileManager.default
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"

        let decoder = JSONDecoder()
        let cal = Calendar(identifier: .gregorian)
        let days = max(1, min(14, lookbackDays))

        var minutesByTaskID: [String: Double] = [:]
        var minutesByTag: [String: Double] = [:]
        var sessionsByTag: [String: Int] = [:]
        var lastTaskID: String?
        var lastTag: String?
        var confirmedLastTaskID: String?
        var confirmedLastTag: String?

        struct ConfirmedAccum {
            var taskID: String?
            var label: String
            var count: Int
            var lastDay: String
            var isCustomGoal: Bool
        }
        var confirmedByKey: [String: ConfirmedAccum] = [:]
        var workspaceHits: [String: (name: String, hits: Int, lastDay: String)] = [:]

        func recordWorkspace(_ raw: String?, dayKey: String, offset: Int) {
            guard offset <= 2, let raw else { return } // strictly within recent 72h (today, -1d, -2d)
            for token in raw.split(separator: ",") {
                if let clean = WorkspaceContextExtractor.sanitizeWorkspaceToken(String(token)) {
                    let key = clean.lowercased()
                    var entry = workspaceHits[key] ?? (name: clean, hits: 0, lastDay: dayKey)
                    entry.hits += 1
                    entry.lastDay = max(entry.lastDay, dayKey)
                    workspaceHits[key] = entry
                }
            }
        }

        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -offset, to: referenceDate) else { continue }
            let dayKey = df.string(from: d)
            let fileURL = logsDirectory.appendingPathComponent("\(dayKey).jsonl")
            guard fm.isReadableFile(atPath: fileURL.path),
                  let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }

            for rawLine in content.split(whereSeparator: \.isNewline) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let data = trimmed.data(using: .utf8),
                      let rec = try? decoder.decode(LogRecord.self, from: data) else {
                    continue
                }

                // Capture real active workspaces logged within 72h
                recordWorkspace(rec.payload["workspace"], dayKey: dayKey, offset: offset)
                recordWorkspace(rec.payload["workspaces"], dayKey: dayKey, offset: offset)
                recordWorkspace(rec.payload["active_workspace"], dayKey: dayKey, offset: offset)

                switch rec.event {
                case "cycle_intention_selected":
                    let rawIDs = (rec.payload["selected_ids"] ?? "")
                        .split(separator: ",")
                        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    let rawLabels = (rec.payload["selected_labels"] ?? "")
                        .split(separator: ",")
                        .map { PhaseStats.sanitizeTaskTag(String($0)) }
                    if let firstID = rawIDs.first, !firstID.isEmpty,
                       !firstID.hasPrefix("tag:"), !firstID.hasPrefix("bill:"), !firstID.hasPrefix("ws:") {
                        lastTaskID = firstID
                        confirmedLastTaskID = firstID
                    }
                    if let firstLabel = rawLabels.first, !isGenericTag(firstLabel) {
                        lastTag = firstLabel
                        confirmedLastTag = firstLabel
                    }
                    if offset <= 2 { // recent 3 days user-confirmed focus
                        let pairCount = max(rawIDs.count, rawLabels.count)
                        for idx in 0..<pairCount {
                            let cid = idx < rawIDs.count ? rawIDs[idx] : ""
                            let label = idx < rawLabels.count ? rawLabels[idx] : ""
                            guard !isGenericTag(label) else { continue }
                            let validTaskID = (!cid.isEmpty && !cid.hasPrefix("tag:") && !cid.hasPrefix("bill:") && !cid.hasPrefix("ws:")) ? cid : nil
                            let key = validTaskID ?? "label:\(MemoryHubTaskMatcher.normalize(label))"
                            guard !key.isEmpty else { continue }
                            var acc = confirmedByKey[key] ?? ConfirmedAccum(
                                taskID: validTaskID,
                                label: label,
                                count: 0,
                                lastDay: dayKey,
                                isCustomGoal: false
                            )
                            acc.label = label
                            acc.count += 1
                            acc.lastDay = max(acc.lastDay, dayKey)
                            confirmedByKey[key] = acc
                        }
                    }
                case "cycle_intention_rejected":
                    if rec.payload["has_custom_goal"] == "true" {
                        let customLabel = PhaseStats.sanitizeTaskTag(rec.payload["custom_label"] ?? "")
                        if !isGenericTag(customLabel) && customLabel.count >= 2 {
                            lastTag = customLabel
                            confirmedLastTag = customLabel
                            confirmedLastTaskID = nil
                            if offset <= 2 {
                                let norm = MemoryHubTaskMatcher.normalize(customLabel)
                                if !norm.isEmpty {
                                    let key = "custom:\(norm)"
                                    var acc = confirmedByKey[key] ?? ConfirmedAccum(
                                        taskID: nil,
                                        label: customLabel,
                                        count: 0,
                                        lastDay: dayKey,
                                        isCustomGoal: true
                                    )
                                    acc.label = customLabel
                                    acc.count += 1
                                    acc.lastDay = max(acc.lastDay, dayKey)
                                    confirmedByKey[key] = acc
                                }
                            }
                        }
                    }
                case "auto_task_tagged":
                    // Unconfirmed auto-tag: record for analytics & mild reference ONLY (never into confirmedLast*).
                    let tag = PhaseStats.sanitizeTaskTag(rec.payload["tag"] ?? rec.taskTag)
                    let secs = Double(rec.payload["duration_s"] ?? rec.payload["work_elapsed_s"] ?? "") ?? 0
                    let mins = max(0, secs / 60.0)
                    let cid = rec.payload["canonical_task_id"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    if let cid {
                        minutesByTaskID[cid, default: 0] += mins
                        lastTaskID = cid
                    }
                    if !isGenericTag(tag) {
                        minutesByTag[tag, default: 0] += mins
                        sessionsByTag[tag, default: 0] += 1
                        lastTag = tag
                    }
                case "break_started", "auto_reset_natural_break":
                    let tag = PhaseStats.sanitizeTaskTag(rec.taskTag)
                    let secs = Double(rec.payload["work_elapsed_s"] ?? "") ?? 0
                    let mins = max(0, secs / 60.0)
                    if mins > 0 && !isGenericTag(tag) {
                        minutesByTag[tag, default: 0] += mins
                        sessionsByTag[tag, default: 0] += 1
                        lastTag = tag
                    }
                    if let cid = rec.payload["canonical_task_id"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                        minutesByTaskID[cid, default: 0] += mins
                        lastTaskID = cid
                    }
                default:
                    break
                }
            }
        }

        let recentTags = minutesByTag
            .map { tag, mins in
                RecentFocusTagStat(
                    tag: tag,
                    minutes: (mins * 10.0).rounded() / 10.0,
                    sessions: max(1, sessionsByTag[tag] ?? 1)
                )
            }
            .sorted { lhs, rhs in
                if lhs.minutes != rhs.minutes { return lhs.minutes > rhs.minutes }
                if lhs.sessions != rhs.sessions { return lhs.sessions > rhs.sessions }
                return lhs.tag < rhs.tag
            }

        let confirmedItems = confirmedByKey.values
            .map {
                RecentConfirmedFocusItem(
                    taskID: $0.taskID,
                    label: $0.label,
                    count: $0.count,
                    lastDay: $0.lastDay,
                    isCustomGoal: $0.isCustomGoal
                )
            }
            .sorted { lhs, rhs in
                if lhs.lastDay != rhs.lastDay { return lhs.lastDay > rhs.lastDay }
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.label < rhs.label
            }

        let recentWorkspaces = workspaceHits.values
            .map { RecentWorkspaceStat(name: $0.name, hits: $0.hits, lastDay: $0.lastDay) }
            .sorted { lhs, rhs in
                if lhs.lastDay != rhs.lastDay { return lhs.lastDay > rhs.lastDay }
                if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
                return lhs.name < rhs.name
            }

        return RecentFocusHistorySnapshot(
            lastCycleTaskID: lastTaskID,
            lastCycleTag: lastTag,
            recentMinutesByTaskID: minutesByTaskID,
            recentMinutesByTag: minutesByTag,
            recentTags: Array(recentTags.prefix(12)),
            confirmedLastCycleTaskID: confirmedLastTaskID,
            confirmedLastCycleTag: confirmedLastTag,
            confirmedFocusItems: Array(confirmedItems.prefix(8)),
            recentWorkspaces: Array(recentWorkspaces.prefix(6)),
            hasConfirmationTracking: true
        )
    }

    private static func isGenericTag(_ tag: String) -> Bool {
        genericTags.contains(tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

// MARK: - Intention Feedback Profile & Persistent Store (~/.freewindow/intention-feedback.json)

public struct IntentionFeedbackItem: Codable, Equatable {
    public var id: String
    public var label: String
    public var shownCount: Int
    public var selectedCount: Int
    public var rejectedCount: Int
    public var skippedCount: Int
    public var hourlySelected: [String: Int]
    public var hourlyRejected: [String: Int]
    public var calibratedWeight: Double?
    public var lastSelectedAt: String?
    public var lastRejectedAt: String?

    public init(
        id: String,
        label: String,
        shownCount: Int = 0,
        selectedCount: Int = 0,
        rejectedCount: Int = 0,
        skippedCount: Int = 0,
        hourlySelected: [String: Int] = [:],
        hourlyRejected: [String: Int] = [:],
        calibratedWeight: Double? = nil,
        lastSelectedAt: String? = nil,
        lastRejectedAt: String? = nil
    ) {
        self.id = id
        self.label = MemoryHubContextLoader.sanitizeShortText(label, maxLength: 24)
        self.shownCount = max(0, shownCount)
        self.selectedCount = max(0, selectedCount)
        self.rejectedCount = max(0, rejectedCount)
        self.skippedCount = max(0, skippedCount)
        self.hourlySelected = hourlySelected
        self.hourlyRejected = hourlyRejected
        self.calibratedWeight = calibratedWeight
        self.lastSelectedAt = lastSelectedAt
        self.lastRejectedAt = lastRejectedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case shownCount = "shown_count"
        case selectedCount = "selected_count"
        case rejectedCount = "rejected_count"
        case skippedCount = "skipped_count"
        case hourlySelected = "hourly_selected"
        case hourlyRejected = "hourly_rejected"
        case calibratedWeight = "calibrated_weight"
        case lastSelectedAt = "last_selected_at"
        case lastRejectedAt = "last_rejected_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? ""
        self.label = MemoryHubContextLoader.sanitizeShortText((try? c.decode(String.self, forKey: .label)) ?? "", maxLength: 24)
        self.shownCount = max(0, (try? c.decode(Int.self, forKey: .shownCount)) ?? 0)
        self.selectedCount = max(0, (try? c.decode(Int.self, forKey: .selectedCount)) ?? 0)
        self.rejectedCount = max(0, (try? c.decode(Int.self, forKey: .rejectedCount)) ?? 0)
        self.skippedCount = max(0, (try? c.decode(Int.self, forKey: .skippedCount)) ?? 0)
        self.hourlySelected = (try? c.decode([String: Int].self, forKey: .hourlySelected)) ?? [:]
        self.hourlyRejected = (try? c.decode([String: Int].self, forKey: .hourlyRejected)) ?? [:]
        self.calibratedWeight = try? c.decodeIfPresent(Double.self, forKey: .calibratedWeight)
        self.lastSelectedAt = try? c.decodeIfPresent(String.self, forKey: .lastSelectedAt)
        self.lastRejectedAt = try? c.decodeIfPresent(String.self, forKey: .lastRejectedAt)
    }
}

public struct IntentionFeedbackProfile: Codable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var totalShown: Int
    public var totalSelected: Int
    public var totalRejected: Int
    public var totalSkipped: Int
    public var items: [String: IntentionFeedbackItem]

    public init(
        schemaVersion: Int = 1,
        updatedAt: String = "",
        totalShown: Int = 0,
        totalSelected: Int = 0,
        totalRejected: Int = 0,
        totalSkipped: Int = 0,
        items: [String: IntentionFeedbackItem] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.totalShown = max(0, totalShown)
        self.totalSelected = max(0, totalSelected)
        self.totalRejected = max(0, totalRejected)
        self.totalSkipped = max(0, totalSkipped)
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case totalShown = "total_shown"
        case totalSelected = "total_selected"
        case totalRejected = "total_rejected"
        case totalSkipped = "total_skipped"
        case items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        self.updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        self.totalShown = max(0, (try? c.decode(Int.self, forKey: .totalShown)) ?? 0)
        self.totalSelected = max(0, (try? c.decode(Int.self, forKey: .totalSelected)) ?? 0)
        self.totalRejected = max(0, (try? c.decode(Int.self, forKey: .totalRejected)) ?? 0)
        self.totalSkipped = max(0, (try? c.decode(Int.self, forKey: .totalSkipped)) ?? 0)
        self.items = (try? c.decode([String: IntentionFeedbackItem].self, forKey: .items)) ?? [:]
    }

    /// Computes a smoothed recommendation score adjustment from historical adoptions, rejections,
    /// hour-slot affinity, and optional offline calibrated weight.
    public func scoreAdjustment(forKey key: String, hour: Int) -> Double {
        guard let item = items[key] else { return 0.0 }

        let sel = Double(item.selectedCount)
        let rej = Double(item.rejectedCount)
        let skip = Double(item.skippedCount)

        // Bayesian smoothed global preference: high rejections strongly demote; adoptions moderately boost.
        let globalDelta: Double
        if sel + rej > 0 {
            let posBoost = min(16.0, sel * 3.5)
            let negPenalty = min(30.0, rej * 6.5)
            let rateTerm = ((sel + 1.0) / (sel + rej + 2.0) - 0.5) * 16.0
            globalDelta = posBoost - negPenalty + rateTerm - min(4.0, skip * 0.5)
        } else {
            globalDelta = -min(4.0, skip * 0.5)
        }

        // Hour-slot affinity (exact hour + +/-1h neighbors weighted 0.5)
        let clampedHour = ((hour % 24) + 24) % 24
        var hourSel = 0.0
        var hourRej = 0.0
        for delta in [-1, 0, 1] {
            let h = (clampedHour + delta + 24) % 24
            let w = (delta == 0) ? 1.0 : 0.5
            let hKey = String(h)
            hourSel += Double(item.hourlySelected[hKey] ?? 0) * w
            hourRej += Double(item.hourlyRejected[hKey] ?? 0) * w
        }
        let hourDelta = min(8.0, hourSel * 2.5) - min(10.0, hourRej * 3.5)

        // Optional offline calibrated bias written by 48h evolution review
        let calibratedDelta = max(-20.0, min(20.0, item.calibratedWeight ?? 0.0))

        return max(-36.0, min(26.0, globalDelta + hourDelta + calibratedDelta))
    }
}

/// Thread-safe incremental store for `~/.freewindow/intention-feedback.json` (0600 permissions).
/// Stores ONLY aggregate counts, task IDs, and sanitized short labels—never raw private text.
public final class IntentionFeedbackStore {
    public static var defaultFileURL: URL {
        AppConfigStore.defaultDirectory.appendingPathComponent("intention-feedback.json")
    }

    public let fileURL: URL
    private let lock = NSLock()
    private let timeZone: TimeZone

    public init(fileURL: URL = defaultFileURL, timeZone: TimeZone = .current) {
        self.fileURL = fileURL
        self.timeZone = timeZone
    }

    public func load() -> IntentionFeedbackProfile {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    public func save(_ profile: IntentionFeedbackProfile) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked(profile)
    }

    @discardableResult
    public func recordShown(
        candidates: [IntentionCandidate],
        now: Date = Date()
    ) -> IntentionFeedbackProfile {
        lock.lock()
        defer { lock.unlock() }
        var profile = loadLocked()
        profile.totalShown += 1
        profile.updatedAt = isoString(for: now)
        for cand in candidates {
            let key = CycleIntentionRecommender.feedbackKey(for: cand)
            var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: cand.shortLabel)
            item.label = cand.shortLabel
            item.shownCount += 1
            profile.items[key] = item
        }
        try? saveLocked(profile)
        return profile
    }

    @discardableResult
    public func recordSelection(
        selected: [IntentionCandidate],
        shown: [IntentionCandidate],
        hour: Int,
        now: Date = Date()
    ) -> IntentionFeedbackProfile {
        lock.lock()
        defer { lock.unlock() }
        var profile = loadLocked()
        let ts = isoString(for: now)
        let hKey = String(((hour % 24) + 24) % 24)
        profile.totalSelected += 1
        profile.updatedAt = ts

        let selectedKeys = Set(selected.map { CycleIntentionRecommender.feedbackKey(for: $0) })
        for cand in shown {
            let key = CycleIntentionRecommender.feedbackKey(for: cand)
            var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: cand.shortLabel)
            item.label = cand.shortLabel
            if selectedKeys.contains(key) {
                item.selectedCount += 1
                item.hourlySelected[hKey, default: 0] += 1
                item.lastSelectedAt = ts
            }
            profile.items[key] = item
        }
        for cand in selected where !shown.contains(where: { CycleIntentionRecommender.feedbackKey(for: $0) == CycleIntentionRecommender.feedbackKey(for: cand) }) {
            let key = CycleIntentionRecommender.feedbackKey(for: cand)
            var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: cand.shortLabel)
            item.label = cand.shortLabel
            item.selectedCount += 1
            item.hourlySelected[hKey, default: 0] += 1
            item.lastSelectedAt = ts
            profile.items[key] = item
        }

        try? saveLocked(profile)
        return profile
    }

    @discardableResult
    public func recordRejection(
        shown: [IntentionCandidate],
        customGoal: String?,
        hour: Int,
        now: Date = Date()
    ) -> IntentionFeedbackProfile {
        lock.lock()
        defer { lock.unlock() }
        var profile = loadLocked()
        let ts = isoString(for: now)
        let hKey = String(((hour % 24) + 24) % 24)
        profile.totalRejected += 1
        profile.updatedAt = ts

        for cand in shown {
            let key = CycleIntentionRecommender.feedbackKey(for: cand)
            var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: cand.shortLabel)
            item.label = cand.shortLabel
            item.rejectedCount += 1
            item.hourlyRejected[hKey, default: 0] += 1
            item.lastRejectedAt = ts
            profile.items[key] = item
        }

        // If user entered a brief custom goal, record only its sanitized short label as a positive signal.
        if let rawGoal = customGoal?.trimmingCharacters(in: .whitespacesAndNewlines), !rawGoal.isEmpty {
            let short = CycleIntentionRecommender.naturalShortLabel(
                MemoryHubContextLoader.sanitizeShortText(rawGoal, maxLength: 24),
                maxLength: 10
            )
            if short.count >= 2 && short != "常规专注" {
                let key = CycleIntentionRecommender.feedbackKey(taskID: nil, label: short)
                var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: short)
                item.label = short
                item.selectedCount += 1
                item.hourlySelected[hKey, default: 0] += 1
                item.lastSelectedAt = ts
                profile.items[key] = item
            }
        }

        try? saveLocked(profile)
        return profile
    }

    @discardableResult
    public func recordSkip(
        shown: [IntentionCandidate],
        now: Date = Date()
    ) -> IntentionFeedbackProfile {
        lock.lock()
        defer { lock.unlock() }
        var profile = loadLocked()
        profile.totalSkipped += 1
        profile.updatedAt = isoString(for: now)
        for cand in shown {
            let key = CycleIntentionRecommender.feedbackKey(for: cand)
            var item = profile.items[key] ?? IntentionFeedbackItem(id: key, label: cand.shortLabel)
            item.label = cand.shortLabel
            item.skippedCount += 1
            profile.items[key] = item
        }
        try? saveLocked(profile)
        return profile
    }

    private func loadLocked() -> IntentionFeedbackProfile {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(IntentionFeedbackProfile.self, from: data) else {
            return IntentionFeedbackProfile()
        }
        return decoded
    }

    private func saveLocked(_ profile: IntentionFeedbackProfile) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func isoString(for date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime]
        return iso.string(from: date)
    }
}

// MARK: - Pure Recommender

public struct CycleIntentionRecommendationContext: Equatable {
    public let memoryHubTasks: [MemoryHubTaskCandidate]
    public let recentHistory: RecentFocusHistorySnapshot
    public let rhythmMemory: RhythmMemorySnapshot?
    public let feedbackProfile: IntentionFeedbackProfile
    public let currentHour: Int
    public let activeWorkspaceName: String?
    public let recentWorkspaceNames: [String]
    public let currentTaskTag: String?
    public let referenceDate: Date
    public let minCandidates: Int
    public let maxCandidates: Int
    public let maxTaskAgeDays: Double
    public let activeRuleSignal: WorkspaceRuleSignal?
    public let deterministicRules: [DeterministicTaskRule]
    public let dailyOrderedTaskIDs: [String]
    public let triageState: TaskTriageState?
    public let timeZone: TimeZone

    public init(
        memoryHubTasks: [MemoryHubTaskCandidate] = [],
        recentHistory: RecentFocusHistorySnapshot = RecentFocusHistorySnapshot(),
        rhythmMemory: RhythmMemorySnapshot? = nil,
        feedbackProfile: IntentionFeedbackProfile = IntentionFeedbackProfile(),
        currentHour: Int = 10,
        activeWorkspaceName: String? = nil,
        recentWorkspaceNames: [String] = [],
        currentTaskTag: String? = nil,
        referenceDate: Date = Date(),
        minCandidates: Int = 3,
        maxCandidates: Int = 4,
        maxTaskAgeDays: Double = MemoryHubFreshness.defaultMaxAgeDays,
        activeRuleSignal: WorkspaceRuleSignal? = nil,
        deterministicRules: [DeterministicTaskRule] = [],
        dailyOrderedTaskIDs: [String] = [],
        triageState: TaskTriageState? = nil,
        timeZone: TimeZone = .current
    ) {
        self.memoryHubTasks = memoryHubTasks
        self.recentHistory = recentHistory
        self.rhythmMemory = rhythmMemory
        self.feedbackProfile = feedbackProfile
        self.currentHour = ((currentHour % 24) + 24) % 24
        self.activeWorkspaceName = activeWorkspaceName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.recentWorkspaceNames = recentWorkspaceNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.currentTaskTag = currentTaskTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.referenceDate = referenceDate
        self.minCandidates = max(0, minCandidates)
        self.maxCandidates = max(1, min(8, maxCandidates))
        self.maxTaskAgeDays = max(1.0, maxTaskAgeDays)
        self.activeRuleSignal = activeRuleSignal
        self.deterministicRules = deterministicRules
        self.dailyOrderedTaskIDs = dailyOrderedTaskIDs
        self.triageState = triageState
        self.timeZone = timeZone
    }
}

public enum CycleIntentionRecommender {
    private static let trailingStopCharacters: Set<Character> = [
        "的", "与", "和", "及", "在", "对", "并", "等", "以", "为", "之",
        " ", "-", "_", "—", "–", ":", "：", "/", "｜", "|", "·", "、", "，", ",", "（", "("
    ]

    private static let genericFallbackTags: Set<String> = [
        "", "常规专注", "深度专注工作", "专注", "工作", "任务", "unknown"
    ]

    public static func feedbackKey(for candidate: IntentionCandidate) -> String {
        feedbackKey(taskID: candidate.taskID, label: candidate.shortLabel)
    }

    public static func feedbackKey(taskID: String?, label: String) -> String {
        if let tid = taskID?.trimmingCharacters(in: .whitespacesAndNewlines), !tid.isEmpty {
            return tid
        }
        let norm = MemoryHubTaskMatcher.normalize(label)
        return "tag:\(norm.isEmpty ? label.lowercased() : norm)"
    }

    /// Produces a natural, readable short label without awkward mid-word truncation.
    public static func naturalShortLabel(_ raw: String, maxLength: Int = 10) -> String {
        let limit = max(4, maxLength)
        let cleaned = MemoryHubContextLoader.sanitizeShortText(raw, maxLength: 60)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "焦点任务" }
        if cleaned.count <= limit {
            return cleaned
        }

        // 1. Prefer natural clause before colon / dash / bracket / comma separators if concise and meaningful
        let clauseSeparators = ["：", ":", " — ", " - ", " – ", "（", "(", "｜", "|", " / ", "，", ","]
        for sep in clauseSeparators {
            if let range = cleaned.range(of: sep) {
                let prefix = String(cleaned[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.count >= 3 && prefix.count <= limit {
                    return trimTrailingWeakChars(prefix)
                }
            }
        }

        // 2. If there are whitespace-separated words (e.g. English or mixed title), stop on a word boundary
        if cleaned.contains(" ") {
            let words = cleaned.split(separator: " ").map(String.init)
            var built = ""
            for w in words {
                let candidate = built.isEmpty ? w : "\(built) \(w)"
                if candidate.count <= limit {
                    built = candidate
                } else {
                    break
                }
            }
            if built.count >= 3 {
                return trimTrailingWeakChars(built)
            }
        }

        // 3. Natural trim inside limit without leaving dangling weak particles/punctuation
        let prefixStr = String(cleaned.prefix(limit))
        let trimmed = trimTrailingWeakChars(prefixStr)
        return trimmed.count >= 2 ? trimmed : prefixStr
    }

    /// Pure deterministic recommendation ranker producing 0–4 genuinely fresh candidates.
    /// Enforces a hard 14-day TTL on Memory Hub tasks and never pads with stale zombie items.
    public static func recommend(context: CycleIntentionRecommendationContext) -> [IntentionCandidate] {
        let isGoldenHour = context.rhythmMemory?.bestFocusHours.contains(context.currentHour) ?? false
        let isLowEnergyOrInterruptHour =
            (context.rhythmMemory?.targetHighInterruptHours.contains(context.currentHour) ?? false)
            || (context.rhythmMemory?.postureRiskHours.contains(context.currentHour) ?? false)
        let normActiveWS = context.activeWorkspaceName.map { MemoryHubTaskMatcher.normalize($0) }
        let todayKey = MemoryHubFreshness.dayKey(for: context.referenceDate, timeZone: context.timeZone)

        func isHiddenByTriage(id: String, taskID: String?, title: String, shortLabel: String?) -> Bool {
            guard let triage = context.triageState else { return false }
            return triage.isCandidateHidden(
                id: id,
                taskID: taskID,
                title: title,
                shortLabel: shortLabel,
                onDayKey: todayKey
            )
        }

        var scoredCandidates: [IntentionCandidate] = []
        var seenIDs: Set<String> = []
        var seenNormLabels: Set<String> = []
        var coveredWorkspaces: Set<String> = []

        // Determine continuity anchors:
        // When `hasConfirmationTracking` is true (real JSONL logs), strong +22 continuity ONLY honors
        // user-confirmed selections / custom goals; unconfirmed auto-tags only receive a tiny <=2.0 hint.
        let strongLastTaskID: String? = context.recentHistory.hasConfirmationTracking
            ? context.recentHistory.confirmedLastCycleTaskID
            : context.recentHistory.lastCycleTaskID
        let strongLastTag: String? = context.recentHistory.hasConfirmationTracking
            ? context.recentHistory.confirmedLastCycleTag
            : context.recentHistory.lastCycleTag

        // 1. Score fresh active Memory Hub & recent state/derived tasks (hard 14-day TTL)
        for task in context.memoryHubTasks {
            guard !task.id.isEmpty, !task.title.isEmpty else { continue }
            guard !isHiddenByTriage(id: task.id, taskID: task.id, title: task.title, shortLabel: nil) else {
                continue
            }
            guard MemoryHubFreshness.isFresh(
                candidate: task,
                referenceDate: context.referenceDate,
                maxAgeDays: context.maxTaskAgeDays
            ) else {
                continue
            }
            guard seenIDs.insert(task.id).inserted else { continue }

            let shortLabel = naturalShortLabel(task.title, maxLength: 10)
            let normTitle = MemoryHubTaskMatcher.normalize(task.title)
            let normShort = MemoryHubTaskMatcher.normalize(shortLabel)
            let fbKey = feedbackKey(taskID: task.id, label: shortLabel)

            var score: Double = 20.0
            var reasons: [(priority: Double, text: String)] = []

            // 1a. Priority tier (P0 / P1 / P2 / personal_focus)
            let tier = priorityTier(for: task)
            switch tier {
            case .p0:
                score += 30.0
                reasons.append((20.0, "高优待推进"))
            case .p1:
                score += 20.0
                reasons.append((14.0, "高优待推进"))
            case .p2:
                score += 10.0
            case .normal:
                score += 4.0
            }

            // 1a-ii. Derived synthesis signal bonus & concise source-date reason
            if let dKind = task.derivedKind {
                let mmdd = MemoryHubFreshness.shortMonthDay(for: task.derivedDay)
                switch dKind {
                case "priority":
                    score += 8.0
                    let lbl = mmdd.map { "近期优先(\($0))" } ?? "近期优先"
                    reasons.append((25.5, lbl))
                case "candidate":
                    score += 10.0
                    let lbl = mmdd.map { "新冒头(\($0))" } ?? "新冒头待办"
                    reasons.append((25.0, lbl))
                case "blocker":
                    score += 11.0
                    let lbl = mmdd.map { "近期卡点(\($0))" } ?? "近期卡点"
                    reasons.append((24.8, lbl))
                case "observation":
                    score += 6.0
                    let lbl = mmdd.map { "近期动态(\($0))" } ?? "近期动态"
                    reasons.append((18.0, lbl))
                default:
                    break
                }
            }

            if task.status == "BLOCKED" && task.derivedKind != "blocker" {
                score -= (task.nextStep != nil ? 2.0 : 6.0)
            }
            if task.nextStep != nil {
                score += 4.0
            }

            // 1b. Continuity with previous cycle (strictly gated on user-confirmed focus when tracking is active)
            let matchesStrongID = (strongLastTaskID?.caseInsensitiveCompare(task.id) == .orderedSame)
            let matchesStrongTag: Bool = {
                guard let lastTag = strongLastTag else { return false }
                let normLast = MemoryHubTaskMatcher.normalize(lastTag)
                guard normLast.count >= 2 else { return false }
                return normLast == normShort || normTitle.contains(normLast) || normLast.contains(normShort)
            }()
            if matchesStrongID || matchesStrongTag {
                score += 22.0
                reasons.append((30.0, "延续上轮"))
            } else if context.recentHistory.hasConfirmationTracking {
                // Mild reference weight only for unconfirmed auto-tags on already-fresh tasks (never triggers "延续上轮")
                let matchesAutoID = (context.recentHistory.lastCycleTaskID?.caseInsensitiveCompare(task.id) == .orderedSame)
                if matchesAutoID {
                    score += 2.0
                }
            }

            // 1c. Priority debt: high-priority task with little or zero recent focus time
            let recentMins = recentMinutes(for: task, shortLabel: shortLabel, history: context.recentHistory)
            if tier == .p0 || tier == .p1 {
                if recentMins < 1.0 {
                    score += 14.0
                    reasons.append((24.0, "高优欠账"))
                } else if recentMins < 30.0 {
                    score += 8.0
                    reasons.append((18.0, "高优待推进"))
                }
            } else if recentMins >= 30.0 {
                // Cap mild recency continuity tightly when only unconfirmed auto-tags exist
                let cap = context.recentHistory.hasConfirmationTracking ? 2.0 : 6.0
                score += min(cap, recentMins / 30.0)
            }

            // 1d. Task effective-date recency (using MemoryHubFreshness)
            let recencyBonus = updatedRecencyScore(task: task, referenceDate: context.referenceDate)
            score += recencyBonus
            if recencyBonus >= 9.0 {
                reasons.append((12.0, "今日更新"))
            } else if recencyBonus >= 6.0 {
                reasons.append((10.0, "近期更新"))
            }

            // 1e. Current hour rhythm curve
            if isGoldenHour {
                if tier == .p0 || tier == .p1 || task.nextStep != nil {
                    score += 10.0
                    reasons.append((22.0, "黄金专注时段"))
                } else {
                    score += 3.0
                }
            } else if isLowEnergyOrInterruptHour {
                if tier == .p2 || tier == .normal {
                    score += 7.0
                    reasons.append((16.0, "适配当前时段"))
                } else if tier == .p0 {
                    score -= 3.0
                }
            }

            // 1f. Active workspace / repo alignment hint
            let normProj = MemoryHubTaskMatcher.normalize(task.projectKey)
            let normAliases = task.aliases.map { MemoryHubTaskMatcher.normalize($0) }
            if !normProj.isEmpty { coveredWorkspaces.insert(normProj) }
            for na in normAliases where !na.isEmpty { coveredWorkspaces.insert(na) }
            if let ws = normActiveWS, ws.count >= 3 {
                if (!normProj.isEmpty && (ws == normProj || ws.contains(normProj) || normProj.contains(ws)))
                    || normAliases.contains(where: { !$0.isEmpty && ($0 == ws || $0.contains(ws) || ws.contains($0)) })
                    || normTitle.contains(ws) {
                    score += 8.0
                    reasons.append((23.0, "当前工作区"))
                    coveredWorkspaces.insert(ws)
                }
            }

            // 1g. Historical feedback preference weight (adoptions boost, rejections strongly demote)
            let fbDelta = context.feedbackProfile.scoreAdjustment(forKey: fbKey, hour: context.currentHour)
            score += fbDelta
            if fbDelta >= 6.0 {
                reasons.append((17.0, "高频采纳"))
            }

            let topReason = reasons.max(by: { $0.priority < $1.priority })?.text ?? "近期活跃"
            scoredCandidates.append(
                IntentionCandidate(
                    id: task.id,
                    taskID: task.id,
                    title: task.title,
                    shortLabel: shortLabel,
                    reason: topReason,
                    nextStep: task.nextStep,
                    project: task.project.nilIfEmpty,
                    priority: effectivePriorityLabel(for: task),
                    aliases: task.aliases,
                    source: task.isFromDerived ? .memoryHubDerived : .memoryHub,
                    score: score
                )
            )
            if !normShort.isEmpty { seenNormLabels.insert(normShort) }
            if !normTitle.isEmpty { seenNormLabels.insert(normTitle) }
        }

        // 2. Include recent (<=3d) user-confirmed selections & custom goals directly in the fresh pool
        for confirmed in context.recentHistory.confirmedFocusItems {
            let cleanLabel = PhaseStats.sanitizeTaskTag(confirmed.label)
            guard !isGenericFallbackTag(cleanLabel), cleanLabel.count >= 2 else { continue }
            let shortLabel = naturalShortLabel(cleanLabel, maxLength: 10)
            let norm = MemoryHubTaskMatcher.normalize(shortLabel)
            guard !norm.isEmpty, !seenNormLabels.contains(norm) else { continue }
            if let tid = confirmed.taskID, seenIDs.contains(tid) { continue }

            let id = confirmed.taskID ?? "tag:\(norm)"
            guard !isHiddenByTriage(id: id, taskID: confirmed.taskID, title: cleanLabel, shortLabel: shortLabel) else {
                continue
            }
            guard seenIDs.insert(id).inserted else { continue }
            seenNormLabels.insert(norm)

            var score = 46.0 + min(10.0, Double(confirmed.count) * 3.0)
            var reason = confirmed.isCustomGoal ? "近期自填焦点" : "近期自选焦点"
            if let lastConfirmed = context.recentHistory.confirmedLastCycleTag,
               MemoryHubTaskMatcher.normalize(lastConfirmed) == norm {
                score += 20.0
                reason = "延续上轮"
            }
            score += context.feedbackProfile.scoreAdjustment(forKey: id, hour: context.currentHour)

            scoredCandidates.append(
                IntentionCandidate(
                    id: id,
                    taskID: confirmed.taskID,
                    title: cleanLabel,
                    shortLabel: shortLabel,
                    reason: reason,
                    nextStep: nil,
                    project: nil,
                    priority: nil,
                    aliases: [cleanLabel],
                    source: .userConfirmedFocus,
                    score: score
                )
            )
        }

        // 3. Include genuinely active local workspaces (current foreground + recent 72h) when not already covered
        var orderedWorkspaces: [(name: String, isCurrent: Bool, hits: Int)] = []
        var seenWSLower: Set<String> = []
        if let activeWS = context.activeWorkspaceName,
           let safe = WorkspaceContextExtractor.sanitizeWorkspaceToken(activeWS) {
            seenWSLower.insert(safe.lowercased())
            orderedWorkspaces.append((safe, true, 3))
        }
        for rawWS in context.recentWorkspaceNames {
            if let safe = WorkspaceContextExtractor.sanitizeWorkspaceToken(rawWS),
               seenWSLower.insert(safe.lowercased()).inserted {
                orderedWorkspaces.append((safe, false, 2))
            }
        }
        for stat in context.recentHistory.recentWorkspaces {
            if let safe = WorkspaceContextExtractor.sanitizeWorkspaceToken(stat.name),
               seenWSLower.insert(safe.lowercased()).inserted {
                orderedWorkspaces.append((safe, false, stat.hits))
            }
        }

        var addedWorkspaceCards = 0
        for ws in orderedWorkspaces {
            if addedWorkspaceCards >= 2 { break }
            let normWS = MemoryHubTaskMatcher.normalize(ws.name)
            guard normWS.count >= 3 else { continue }
            let alreadyCovered = coveredWorkspaces.contains(where: { $0 == normWS || $0.contains(normWS) || normWS.contains($0) })
                || seenNormLabels.contains(where: { $0 == normWS || $0.contains(normWS) })
            if alreadyCovered { continue }

            let id = "ws:\(normWS)"
            let title = "\(ws.name) 开发推进"
            let shortLabel = naturalShortLabel(ws.name, maxLength: 10)
            guard !isHiddenByTriage(id: id, taskID: nil, title: title, shortLabel: shortLabel) else {
                continue
            }
            guard seenIDs.insert(id).inserted else { continue }
            let normShort = MemoryHubTaskMatcher.normalize(shortLabel)
            if !normShort.isEmpty { seenNormLabels.insert(normShort) }

            var score = ws.isCurrent ? 74.0 : (50.0 + min(8.0, Double(ws.hits) * 2.0))
            score += context.feedbackProfile.scoreAdjustment(forKey: id, hour: context.currentHour)
            scoredCandidates.append(
                IntentionCandidate(
                    id: id,
                    taskID: nil,
                    title: title,
                    shortLabel: shortLabel,
                    reason: ws.isCurrent ? "当前活跃工作区" : "近期活跃工作区",
                    nextStep: nil,
                    project: ws.name,
                    priority: nil,
                    aliases: [ws.name],
                    source: .activeWorkspace,
                    score: score
                )
            )
            addedWorkspaceCards += 1
        }

        // 4. If fresh candidates < minCandidates, cautiously supplement with recent real focus log tags
        //    (when confirmation tracking is active, require non-trivial focus time and never override fresh tasks)
        if scoredCandidates.count < context.minCandidates {
            for stat in context.recentHistory.recentTags {
                if scoredCandidates.count >= context.maxCandidates { break }
                let cleanTag = PhaseStats.sanitizeTaskTag(stat.tag)
                guard !isGenericFallbackTag(cleanTag) else { continue }
                if context.recentHistory.hasConfirmationTracking && stat.minutes < 20.0 && stat.sessions < 2 {
                    continue
                }
                let shortLabel = naturalShortLabel(cleanTag, maxLength: 10)
                let norm = MemoryHubTaskMatcher.normalize(shortLabel)
                guard !norm.isEmpty, !seenNormLabels.contains(norm) else { continue }

                let id = "tag:\(norm)"
                guard !isHiddenByTriage(id: id, taskID: nil, title: cleanTag, shortLabel: shortLabel) else {
                    continue
                }
                guard seenIDs.insert(id).inserted else { continue }
                seenNormLabels.insert(norm)

                var score = 14.0 + min(14.0, stat.minutes / 15.0) + min(6.0, Double(stat.sessions) * 1.5)
                var reason = "近期高频专注"
                if let lastTag = strongLastTag,
                   MemoryHubTaskMatcher.normalize(lastTag) == norm {
                    score += 18.0
                    reason = "延续上轮"
                }
                let fbDelta = context.feedbackProfile.scoreAdjustment(forKey: id, hour: context.currentHour)
                score += fbDelta

                scoredCandidates.append(
                    IntentionCandidate(
                        id: id,
                        taskID: nil,
                        title: cleanTag,
                        shortLabel: shortLabel,
                        reason: reason,
                        nextStep: nil,
                        project: nil,
                        priority: nil,
                        aliases: [cleanTag],
                        source: .recentFocusLog,
                        score: score
                    )
                )
            }
        }

        // 5. Still < minCandidates? Supplement with fresh rhythm-memory project time bill tags (ignoring stale rhythm files)
        if scoredCandidates.count < context.minCandidates,
           let rhythm = context.rhythmMemory,
           isRhythmMemoryFresh(rhythm, referenceDate: context.referenceDate, maxAgeDays: context.maxTaskAgeDays) {
            for item in rhythm.projectTimeBill {
                if scoredCandidates.count >= context.maxCandidates { break }
                let cleanTag = PhaseStats.sanitizeTaskTag(item.tag)
                guard !isGenericFallbackTag(cleanTag) else { continue }
                let shortLabel = naturalShortLabel(cleanTag, maxLength: 10)
                let norm = MemoryHubTaskMatcher.normalize(shortLabel)
                guard !norm.isEmpty, !seenNormLabels.contains(norm) else { continue }

                let id = "tag:\(norm)"
                guard !isHiddenByTriage(id: id, taskID: nil, title: cleanTag, shortLabel: shortLabel) else {
                    continue
                }
                guard seenIDs.insert(id).inserted else { continue }
                seenNormLabels.insert(norm)

                var score = 12.0 + min(12.0, item.minutes / 20.0)
                let fbDelta = context.feedbackProfile.scoreAdjustment(forKey: id, hour: context.currentHour)
                score += fbDelta

                scoredCandidates.append(
                    IntentionCandidate(
                        id: id,
                        taskID: nil,
                        title: cleanTag,
                        shortLabel: shortLabel,
                        reason: isGoldenHour ? "黄金专注时段" : "近期主线",
                        nextStep: nil,
                        project: nil,
                        priority: nil,
                        aliases: [cleanTag],
                        source: .rhythmBill,
                        score: score
                    )
                )
            }
        }

        // 6. Apply deterministic local rule boost (outranks heuristic scoring when foreground workspace matches a saved rule)
        if let signal = context.activeRuleSignal,
           !context.deterministicRules.isEmpty,
           let ruleMatch = DeterministicTaskRuleMatcher.match(rules: context.deterministicRules, signal: signal) {
            let targetIDNorm = ruleMatch.rule.targetTaskID.map { TaskTriageState.normalizeKey($0) }
            let targetTitleLower = ruleMatch.rule.targetTaskTitle.lowercased()
            if let idx = scoredCandidates.firstIndex(where: { cand in
                let candIDNorm = TaskTriageState.normalizeKey(cand.taskID ?? cand.id)
                return (targetIDNorm != nil && candIDNorm == targetIDNorm)
                    || cand.title.lowercased() == targetTitleLower
            }) {
                let existing = scoredCandidates[idx]
                scoredCandidates[idx] = IntentionCandidate(
                    id: existing.id,
                    taskID: existing.taskID,
                    title: existing.title,
                    shortLabel: existing.shortLabel,
                    reason: "命中规则 · \(ruleMatch.rule.kind.displayLabel)",
                    nextStep: existing.nextStep,
                    project: existing.project ?? ruleMatch.rule.targetProject,
                    priority: existing.priority,
                    aliases: existing.aliases,
                    source: existing.source,
                    score: max(existing.score + 42.0, 125.0)
                )
            } else {
                let ruleCandID = ruleMatch.rule.targetTaskID ?? "rule:\(ruleMatch.rule.id)"
                if !isHiddenByTriage(
                    id: ruleCandID,
                    taskID: ruleMatch.rule.targetTaskID,
                    title: ruleMatch.rule.targetTaskTitle,
                    shortLabel: ruleMatch.rule.targetTaskTag
                ) {
                    scoredCandidates.insert(
                        IntentionCandidate(
                            id: ruleCandID,
                            taskID: ruleMatch.rule.targetTaskID,
                            title: ruleMatch.rule.targetTaskTitle,
                            shortLabel: ruleMatch.rule.targetTaskTag,
                            reason: "命中规则 · \(ruleMatch.rule.kind.displayLabel)",
                            nextStep: nil,
                            project: ruleMatch.rule.targetProject,
                            priority: nil,
                            aliases: [ruleMatch.rule.pattern],
                            source: .activeWorkspace,
                            score: 128.0
                        ),
                        at: 0
                    )
                }
            }
        }

        // Enrich every candidate with deterministic Importance × Urgency assessment
        // so high-impact/urgent items rise cleanly and chatter/vague fragments sink to the bottom.
        let taskLookup: [String: MemoryHubTaskCandidate] = Dictionary(
            uniqueKeysWithValues: context.memoryHubTasks.map { (TaskTriageState.normalizeKey($0.id), $0) }
        )
        let matchedRuleKey: String? = {
            guard let signal = context.activeRuleSignal,
                  !context.deterministicRules.isEmpty,
                  let ruleMatch = DeterministicTaskRuleMatcher.match(rules: context.deterministicRules, signal: signal) else {
                return nil
            }
            return TaskTriageState.normalizeKey(ruleMatch.rule.targetTaskID ?? "rule:\(ruleMatch.rule.id)")
        }()

        scoredCandidates = scoredCandidates.map { cand in
            let candKey = TaskTriageState.normalizeKey(cand.taskID ?? cand.id)
            let rawTask = taskLookup[candKey]
            let matchesWS: Bool = {
                if cand.source == .activeWorkspace { return true }
                guard let ws = normActiveWS, ws.count >= 3 else { return false }
                let normProj = MemoryHubTaskMatcher.normalize(cand.project ?? "")
                let normT = MemoryHubTaskMatcher.normalize(cand.title)
                return (!normProj.isEmpty && (ws == normProj || ws.contains(normProj) || normProj.contains(ws)))
                    || normT.contains(ws)
            }()
            let fbDelta = context.feedbackProfile.scoreAdjustment(forKey: cand.taskID ?? cand.id, hour: context.currentHour)
            let assessment = CandidatePriorityRanker.assess(
                CandidatePriorityInput(
                    title: cand.title,
                    nextStep: cand.nextStep ?? rawTask?.nextStep,
                    project: cand.project ?? rawTask?.project,
                    explicitPriority: rawTask?.priority ?? cand.priority,
                    personalFocus: rawTask?.personalFocus,
                    dueDate: rawTask?.dueDate,
                    derivedKind: rawTask?.derivedKind,
                    effectiveDateISO: rawTask?.effectiveDateISO ?? rawTask?.updatedAt,
                    isActiveWorkspace: matchesWS,
                    matchesDeterministicRule: matchedRuleKey != nil && candKey == matchedRuleKey,
                    feedbackScoreDelta: fbDelta,
                    referenceDate: context.referenceDate,
                    timeZone: context.timeZone
                )
            )
            // Blend Importance × Urgency into recommender score while preserving rhythm & feedback monotonicity
            let priorityDelta = (assessment.urgencyScore * 0.18 + assessment.importanceScore * 0.14) - assessment.noisePenalty
            return cand.withPriorityAssessment(assessment, adjustedScore: cand.score + priorityDelta)
        }

        // Note: Intentionally NO fallback padding with stale tasks or unverified config.currentTaskTag.
        // Quality over quantity: 0 fresh candidates -> [] (triggers clean single-line custom goal input).

        let dailyRankMap: [String: Int] = Dictionary(
            uniqueKeysWithValues: context.dailyOrderedTaskIDs.enumerated().map {
                (TaskTriageState.normalizeKey($0.element), $0.offset)
            }
        )

        scoredCandidates.sort { lhs, rhs in
            if !dailyRankMap.isEmpty {
                let lRank = dailyRankMap[TaskTriageState.normalizeKey(lhs.taskID ?? lhs.id)]
                let rRank = dailyRankMap[TaskTriageState.normalizeKey(rhs.taskID ?? rhs.id)]
                if let lRank, let rRank, lRank != rRank {
                    return lRank < rRank
                }
            }
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            let lTier = lhs.priorityTier?.rank ?? 1
            let rTier = rhs.priorityTier?.rank ?? 1
            if lTier != rTier {
                return lTier > rTier
            }
            if lhs.source != rhs.source {
                return sourceSortRank(lhs.source) < sourceSortRank(rhs.source)
            }
            return lhs.id < rhs.id
        }

        return Array(scoredCandidates.prefix(context.maxCandidates))
    }

    // MARK: - Private helpers

    private static func sourceSortRank(_ source: IntentionCandidateSource) -> Int {
        switch source {
        case .userConfirmedFocus: return 0
        case .activeWorkspace: return 1
        case .memoryHubDerived: return 2
        case .memoryHub: return 3
        case .recentFocusLog: return 4
        case .rhythmBill: return 5
        case .custom: return 6
        }
    }

    private static func isRhythmMemoryFresh(
        _ rhythm: RhythmMemorySnapshot,
        referenceDate: Date,
        maxAgeDays: Double
    ) -> Bool {
        let raw = rhythm.generatedAt.trimmingCharacters(in: .whitespacesAndNewlines)
        // Allow empty generatedAt for unit-test fixtures that omit timestamps
        guard !raw.isEmpty else { return true }
        guard let date = MemoryHubFreshness.parseFullDate(raw) else { return false }
        let ageDays = max(0, referenceDate.timeIntervalSince(date) / 86400.0)
        return ageDays <= maxAgeDays
    }

    private enum PriorityTier {
        case p0
        case p1
        case p2
        case normal
    }

    private static func priorityTier(for task: MemoryHubTaskCandidate) -> PriorityTier {
        if let raw = task.priority?.uppercased() {
            if raw == "P0" || raw == "URGENT" || raw == "CRITICAL" { return .p0 }
            if raw == "P1" || raw == "HIGH" { return .p1 }
            if raw == "P2" || raw == "MEDIUM" { return .p2 }
        }
        if task.personalFocus == "priority" {
            return .p0
        }
        return .normal
    }

    private static func effectivePriorityLabel(for task: MemoryHubTaskCandidate) -> String? {
        if let raw = task.priority?.uppercased(), ["P0", "P1", "P2"].contains(raw) {
            return raw
        }
        if task.personalFocus == "priority" {
            return "P0"
        }
        return nil
    }

    private static func recentMinutes(
        for task: MemoryHubTaskCandidate,
        shortLabel: String,
        history: RecentFocusHistorySnapshot
    ) -> Double {
        var total = history.recentMinutesByTaskID[task.id] ?? 0
        let normShort = MemoryHubTaskMatcher.normalize(shortLabel)
        let normTitle = MemoryHubTaskMatcher.normalize(task.title)
        for (tag, mins) in history.recentMinutesByTag {
            let normTag = MemoryHubTaskMatcher.normalize(tag)
            if normTag.count >= 2 && (normTag == normShort || normTag == normTitle || normTitle.contains(normTag)) {
                total = max(total, mins)
            }
        }
        return total
    }

    private static func updatedRecencyScore(task: MemoryHubTaskCandidate, referenceDate: Date) -> Double {
        guard let date = MemoryHubFreshness.resolveEffectiveDate(
            updatedAt: task.effectiveDateISO ?? task.updatedAt,
            sourceDay: task.sourceDay,
            firstSeen: nil,
            derivedDay: task.derivedDay,
            referenceDate: referenceDate
        ) else {
            return -6.0
        }
        let ageDays = max(0, referenceDate.timeIntervalSince(date) / 86400.0)
        if ageDays <= 1.0 { return 10.0 }
        if ageDays <= 3.0 { return 7.0 }
        if ageDays <= 7.0 { return 3.0 }
        if ageDays <= 14.0 { return -4.0 }
        return -20.0
    }

    private static func trimTrailingWeakChars(_ text: String) -> String {
        var result = text
        while result.count > 2, let last = result.last, trailingStopCharacters.contains(last) {
            result.removeLast()
        }
        return result
    }

    private static func isGenericFallbackTag(_ tag: String) -> Bool {
        genericFallbackTags.contains(tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
