import Foundation

public enum IntentionCandidateSource: String, Codable, Equatable {
    case memoryHub = "memory_hub"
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
        score: Double = 0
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

public struct RecentFocusHistorySnapshot: Codable, Equatable {
    public let lastCycleTaskID: String?
    public let lastCycleTag: String?
    public let recentMinutesByTaskID: [String: Double]
    public let recentMinutesByTag: [String: Double]
    public let recentTags: [RecentFocusTagStat]

    public init(
        lastCycleTaskID: String? = nil,
        lastCycleTag: String? = nil,
        recentMinutesByTaskID: [String: Double] = [:],
        recentMinutesByTag: [String: Double] = [:],
        recentTags: [RecentFocusTagStat] = []
    ) {
        self.lastCycleTaskID = lastCycleTaskID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.lastCycleTag = lastCycleTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.recentMinutesByTaskID = recentMinutesByTaskID
        self.recentMinutesByTag = recentMinutesByTag
        self.recentTags = recentTags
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

        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -offset, to: referenceDate) else { continue }
            let fileURL = logsDirectory.appendingPathComponent("\(df.string(from: d)).jsonl")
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

                switch rec.event {
                case "cycle_intention_selected":
                    if let rawIDs = rec.payload["selected_ids"]?.split(separator: ",").first {
                        let firstID = String(rawIDs).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !firstID.isEmpty && !firstID.hasPrefix("tag:") && !firstID.hasPrefix("bill:") {
                            lastTaskID = firstID
                        }
                    }
                    if let rawLabels = rec.payload["selected_labels"]?.split(separator: ",").first {
                        let label = PhaseStats.sanitizeTaskTag(String(rawLabels))
                        if !isGenericTag(label) {
                            lastTag = label
                        }
                    }
                case "auto_task_tagged":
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

        return RecentFocusHistorySnapshot(
            lastCycleTaskID: lastTaskID,
            lastCycleTag: lastTag,
            recentMinutesByTaskID: minutesByTaskID,
            recentMinutesByTag: minutesByTag,
            recentTags: Array(recentTags.prefix(12))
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
    public let currentTaskTag: String?
    public let referenceDate: Date
    public let minCandidates: Int
    public let maxCandidates: Int

    public init(
        memoryHubTasks: [MemoryHubTaskCandidate] = [],
        recentHistory: RecentFocusHistorySnapshot = RecentFocusHistorySnapshot(),
        rhythmMemory: RhythmMemorySnapshot? = nil,
        feedbackProfile: IntentionFeedbackProfile = IntentionFeedbackProfile(),
        currentHour: Int = 10,
        activeWorkspaceName: String? = nil,
        currentTaskTag: String? = nil,
        referenceDate: Date = Date(),
        minCandidates: Int = 3,
        maxCandidates: Int = 4
    ) {
        self.memoryHubTasks = memoryHubTasks
        self.recentHistory = recentHistory
        self.rhythmMemory = rhythmMemory
        self.feedbackProfile = feedbackProfile
        self.currentHour = ((currentHour % 24) + 24) % 24
        self.activeWorkspaceName = activeWorkspaceName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.currentTaskTag = currentTaskTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.referenceDate = referenceDate
        self.minCandidates = max(1, minCandidates)
        self.maxCandidates = max(self.minCandidates, min(4, maxCandidates))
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

    /// Pure deterministic recommendation ranker producing 3–4 candidates (or fewer only on completely cold start).
    public static func recommend(context: CycleIntentionRecommendationContext) -> [IntentionCandidate] {
        let isGoldenHour = context.rhythmMemory?.bestFocusHours.contains(context.currentHour) ?? false
        let isLowEnergyOrInterruptHour =
            (context.rhythmMemory?.targetHighInterruptHours.contains(context.currentHour) ?? false)
            || (context.rhythmMemory?.postureRiskHours.contains(context.currentHour) ?? false)
        let normActiveWS = context.activeWorkspaceName.map { MemoryHubTaskMatcher.normalize($0) }

        var scoredCandidates: [IntentionCandidate] = []
        var seenIDs: Set<String> = []
        var seenNormLabels: Set<String> = []

        // 1. Score all active Memory Hub tasks
        for task in context.memoryHubTasks {
            guard !task.id.isEmpty, !task.title.isEmpty else { continue }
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

            if task.status == "BLOCKED" {
                score -= (task.nextStep != nil ? 2.0 : 6.0)
            }
            if task.nextStep != nil {
                score += 4.0
            }

            // 1b. Continuity with previous cycle
            let matchesLastID = (context.recentHistory.lastCycleTaskID?.caseInsensitiveCompare(task.id) == .orderedSame)
            let matchesLastTag: Bool = {
                guard let lastTag = context.recentHistory.lastCycleTag else { return false }
                let normLast = MemoryHubTaskMatcher.normalize(lastTag)
                guard normLast.count >= 2 else { return false }
                return normLast == normShort || normTitle.contains(normLast) || normLast.contains(normShort)
            }()
            if matchesLastID || matchesLastTag {
                score += 22.0
                reasons.append((30.0, "延续上轮"))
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
                // Active ongoing thread gets mild recency continuity
                score += min(6.0, recentMins / 30.0)
            }

            // 1d. Task updatedAt recency
            let recencyBonus = updatedRecencyScore(task.updatedAt, referenceDate: context.referenceDate)
            score += recencyBonus
            if recencyBonus >= 7.0 {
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
            if let ws = normActiveWS, ws.count >= 3 {
                let normProj = MemoryHubTaskMatcher.normalize(task.projectKey)
                let normAliases = task.aliases.map { MemoryHubTaskMatcher.normalize($0) }
                if (!normProj.isEmpty && (ws == normProj || ws.contains(normProj) || normProj.contains(ws)))
                    || normAliases.contains(where: { !$0.isEmpty && ($0 == ws || $0.contains(ws) || ws.contains($0)) })
                    || normTitle.contains(ws) {
                    score += 6.0
                    reasons.append((19.0, "当前工作区"))
                }
            }

            // 1g. Historical feedback preference weight (adoptions boost, rejections strongly demote)
            let fbDelta = context.feedbackProfile.scoreAdjustment(forKey: fbKey, hour: context.currentHour)
            score += fbDelta
            if fbDelta >= 6.0 {
                reasons.append((17.0, "高频采纳"))
            }

            let topReason = reasons.max(by: { $0.priority < $1.priority })?.text ?? "活跃任务"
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
                    source: .memoryHub,
                    score: score
                )
            )
            if !normShort.isEmpty { seenNormLabels.insert(normShort) }
            if !normTitle.isEmpty { seenNormLabels.insert(normTitle) }
        }

        // 2. If Memory Hub candidates < minCandidates (3), supplement with recent real focus log tags
        if scoredCandidates.count < context.minCandidates {
            for stat in context.recentHistory.recentTags {
                if scoredCandidates.count >= context.maxCandidates { break }
                let cleanTag = PhaseStats.sanitizeTaskTag(stat.tag)
                guard !isGenericFallbackTag(cleanTag) else { continue }
                let shortLabel = naturalShortLabel(cleanTag, maxLength: 10)
                let norm = MemoryHubTaskMatcher.normalize(shortLabel)
                guard !norm.isEmpty, !seenNormLabels.contains(norm) else { continue }

                let id = "tag:\(norm)"
                guard seenIDs.insert(id).inserted else { continue }
                seenNormLabels.insert(norm)

                var score = 14.0 + min(14.0, stat.minutes / 15.0) + min(6.0, Double(stat.sessions) * 1.5)
                var reason = "近期高频专注"
                if let lastTag = context.recentHistory.lastCycleTag,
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

        // 3. Still < minCandidates? Supplement with rhythm-memory project time bill tags
        if scoredCandidates.count < context.minCandidates, let bill = context.rhythmMemory?.projectTimeBill {
            for item in bill {
                if scoredCandidates.count >= context.maxCandidates { break }
                let cleanTag = PhaseStats.sanitizeTaskTag(item.tag)
                guard !isGenericFallbackTag(cleanTag) else { continue }
                let shortLabel = naturalShortLabel(cleanTag, maxLength: 10)
                let norm = MemoryHubTaskMatcher.normalize(shortLabel)
                guard !norm.isEmpty, !seenNormLabels.contains(norm) else { continue }

                let id = "tag:\(norm)"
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

        // 4. Final fallback if still < minCandidates: include current non-generic taskTag if present
        if scoredCandidates.count < context.minCandidates,
           let curTag = context.currentTaskTag.map({ PhaseStats.sanitizeTaskTag($0) }),
           !isGenericFallbackTag(curTag) {
            let shortLabel = naturalShortLabel(curTag, maxLength: 10)
            let norm = MemoryHubTaskMatcher.normalize(shortLabel)
            let id = "tag:\(norm)"
            if !norm.isEmpty && !seenNormLabels.contains(norm) && seenIDs.insert(id).inserted {
                scoredCandidates.append(
                    IntentionCandidate(
                        id: id,
                        taskID: nil,
                        title: curTag,
                        shortLabel: shortLabel,
                        reason: "当前任务",
                        source: .recentFocusLog,
                        score: 10.0 + context.feedbackProfile.scoreAdjustment(forKey: id, hour: context.currentHour)
                    )
                )
            }
        }

        scoredCandidates.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            if lhs.source != rhs.source {
                return lhs.source == .memoryHub
            }
            return lhs.id < rhs.id
        }

        return Array(scoredCandidates.prefix(context.maxCandidates))
    }

    // MARK: - Private helpers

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

    private static func updatedRecencyScore(_ rawUpdatedAt: String, referenceDate: Date) -> Double {
        guard let date = parseDateFlexible(rawUpdatedAt) else { return 0.0 }
        let ageDays = max(0, referenceDate.timeIntervalSince(date) / 86400.0)
        if ageDays <= 1.0 { return 8.0 }
        if ageDays <= 3.0 { return 5.0 }
        if ageDays <= 7.0 { return 2.0 }
        if ageDays > 14.0 { return -2.0 }
        return 0.0
    }

    private static func parseDateFlexible(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: trimmed) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: String(trimmed.prefix(10)))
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
