import Foundation

/// Local triage action type performed inline on a candidate card or planner row.
public enum TaskTriageActionKind: String, Codable, Sendable {
    case promote = "promote"
    case complete = "complete"
    case snoozeToday = "snooze_today"
    case archive = "archive"
    case restore = "restore"
    case pin = "pin"
    case unpin = "unpin"
}

/// Record stored for locally completed or archived tasks in `~/.freewindow/task-triage.json`.
public struct TaskTriageRecord: Codable, Equatable, Sendable {
    public var taskID: String
    public var title: String
    public var reason: String
    public var updatedAtISO: String
    /// Optional restoration metadata persisted so completed tasks can be restored accurately across restarts
    /// while remaining 100% backward compatible with legacy `~/.freewindow/task-triage.json` files.
    public var originalTitle: String?
    public var wasFormalTodo: Bool?
    public var previousFormalIndex: Int?
    public var previousFormalSource: String?
    public var previousFormalProject: String?
    public var previousFormalPriority: String?
    public var previousFormalNextStep: String?
    public var previousFormalDayKey: String?
    public var previousFormalSourceDateISO: String?
    public var previousFormalAddedAtISO: String?

    public init(
        taskID: String,
        title: String,
        reason: String = "manual",
        updatedAtISO: String? = nil,
        originalTitle: String? = nil,
        wasFormalTodo: Bool? = nil,
        previousFormalIndex: Int? = nil,
        previousFormalSource: String? = nil,
        previousFormalProject: String? = nil,
        previousFormalPriority: String? = nil,
        previousFormalNextStep: String? = nil,
        previousFormalDayKey: String? = nil,
        previousFormalSourceDateISO: String? = nil,
        previousFormalAddedAtISO: String? = nil
    ) {
        self.taskID = taskID
        self.title = title
        self.reason = reason
        self.updatedAtISO = updatedAtISO ?? ISO8601DateFormatter().string(from: Date())
        self.originalTitle = originalTitle
        self.wasFormalTodo = wasFormalTodo
        self.previousFormalIndex = previousFormalIndex
        self.previousFormalSource = previousFormalSource
        self.previousFormalProject = previousFormalProject
        self.previousFormalPriority = previousFormalPriority
        self.previousFormalNextStep = previousFormalNextStep
        self.previousFormalDayKey = previousFormalDayKey
        self.previousFormalSourceDateISO = previousFormalSourceDateISO
        self.previousFormalAddedAtISO = previousFormalAddedAtISO
    }
}

/// Display model for recently completed tasks shown inside the collapsible "已完成 N" section.
public struct CompletedTaskDisplayItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let originalTitle: String?
    public let completedAtISO: String
    public let wasFormalTodo: Bool

    public init(
        id: String,
        title: String,
        originalTitle: String? = nil,
        completedAtISO: String,
        wasFormalTodo: Bool
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.completedAtISO = completedAtISO
        self.wasFormalTodo = wasFormalTodo
    }

    public var canonicalOriginalTitle: String {
        if let orig = originalTitle, !orig.isEmpty { return orig }
        return title
    }
}

/// Record stored when a user snoozes a task for today (`H`). Automatically reappears tomorrow.
public struct TaskSnoozeRecord: Codable, Equatable, Sendable {
    public var taskID: String
    public var title: String
    /// Local `YYYY-MM-DD` day key through which the task is hidden.
    public var untilDayKey: String
    public var updatedAtISO: String

    public init(taskID: String, title: String, untilDayKey: String, updatedAtISO: String? = nil) {
        self.taskID = taskID
        self.title = title
        self.untilDayKey = untilDayKey
        self.updatedAtISO = updatedAtISO ?? ISO8601DateFormatter().string(from: Date())
    }
}

/// User-created local task stored exclusively in `~/.freewindow/task-triage.json` (never written to MemoryHub).
public struct LocalCustomTask: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var project: String
    public var priority: String
    public var nextStep: String
    public var pinned: Bool
    public var createdAtISO: String
    public var updatedAtISO: String

    public init(
        id: String = "local:\(UUID().uuidString.prefix(8).lowercased())",
        title: String,
        project: String = "",
        priority: String = "P1",
        nextStep: String = "",
        pinned: Bool = false,
        createdAtISO: String? = nil,
        updatedAtISO: String? = nil
    ) {
        let nowISO = ISO8601DateFormatter().string(from: Date())
        self.id = id
        self.title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.project = String(project.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.priority = priority.isEmpty ? "P1" : priority
        self.nextStep = String(nextStep.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.pinned = pinned
        self.createdAtISO = createdAtISO ?? nowISO
        self.updatedAtISO = updatedAtISO ?? nowISO
    }

    public func toMemoryHubCandidate(referenceDate: Date = Date(), timeZone: TimeZone = .current) -> MemoryHubTaskCandidate {
        let anchorDate = MemoryHubFreshness.parseFullDate(createdAtISO, timeZone: timeZone)
            ?? MemoryHubFreshness.parseFullDate(updatedAtISO, timeZone: timeZone)
            ?? referenceDate
        let dayKey = MemoryHubFreshness.dayKey(for: anchorDate, timeZone: timeZone)
        let normPriority = priority.lowercased()
        let focus = (pinned || normPriority == "p0") ? "priority" : "active"
        return MemoryHubTaskCandidate(
            id: id,
            title: title,
            project: project.isEmpty ? "自建任务" : project,
            projectKey: project.isEmpty ? "local" : project.lowercased(),
            status: "IN_PROGRESS",
            nextStep: nextStep.isEmpty ? nil : nextStep,
            aliases: [title],
            updatedAt: updatedAtISO,
            personalFocus: focus,
            priority: priority,
            sourceDay: dayKey,
            dueDate: nil,
            derivedKind: nil,
            derivedDay: nil,
            effectiveDateISO: createdAtISO.isEmpty ? updatedAtISO : createdAtISO
        )
    }
}

/// Local non-destructive edit overlay for read-only MemoryHub candidates.
public struct TaskLocalOverride: Codable, Equatable, Sendable {
    public var title: String?
    public var nextStep: String?
    public var priority: String?
    public var updatedAtISO: String

    public init(title: String? = nil, nextStep: String? = nil, priority: String? = nil, updatedAtISO: String? = nil) {
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nextStep = nextStep?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.priority = priority?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.updatedAtISO = updatedAtISO ?? ISO8601DateFormatter().string(from: Date())
    }
}

/// Daily prioritized queue confirmed during the Morning Priority & Order Planner.
public struct DailyTaskPlan: Codable, Equatable, Sendable {
    public var dayKey: String
    public var orderedTaskIDs: [String]
    public var confirmedAtISO: String?
    public var morningPlannerShownDayKey: String?
    public var activeTaskID: String?
    public var activeTaskLabel: String?
    /// High-priority / newly discovered task IDs already surfaced or acknowledged today.
    public var seenHighPriorityIDs: [String]
    /// Set to `true` when the previously active focus task was completed/archived/snoozed so the next cycle prompts.
    public var activeTaskWasCleared: Bool

    public init(
        dayKey: String,
        orderedTaskIDs: [String] = [],
        confirmedAtISO: String? = nil,
        morningPlannerShownDayKey: String? = nil,
        activeTaskID: String? = nil,
        activeTaskLabel: String? = nil,
        seenHighPriorityIDs: [String] = [],
        activeTaskWasCleared: Bool = false
    ) {
        self.dayKey = dayKey
        self.orderedTaskIDs = orderedTaskIDs
        self.confirmedAtISO = confirmedAtISO
        self.morningPlannerShownDayKey = morningPlannerShownDayKey
        self.activeTaskID = activeTaskID
        self.activeTaskLabel = activeTaskLabel
        self.seenHighPriorityIDs = seenHighPriorityIDs
        self.activeTaskWasCleared = activeTaskWasCleared
    }

    enum CodingKeys: String, CodingKey {
        case dayKey, orderedTaskIDs, confirmedAtISO, morningPlannerShownDayKey
        case activeTaskID, activeTaskLabel, seenHighPriorityIDs, activeTaskWasCleared
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dayKey = try c.decode(String.self, forKey: .dayKey)
        self.orderedTaskIDs = (try? c.decodeIfPresent([String].self, forKey: .orderedTaskIDs)) ?? []
        self.confirmedAtISO = try? c.decodeIfPresent(String.self, forKey: .confirmedAtISO)
        self.morningPlannerShownDayKey = try? c.decodeIfPresent(String.self, forKey: .morningPlannerShownDayKey)
        self.activeTaskID = try? c.decodeIfPresent(String.self, forKey: .activeTaskID)
        self.activeTaskLabel = try? c.decodeIfPresent(String.self, forKey: .activeTaskLabel)
        self.seenHighPriorityIDs = (try? c.decodeIfPresent([String].self, forKey: .seenHighPriorityIDs)) ?? []
        self.activeTaskWasCleared = (try? c.decodeIfPresent(Bool.self, forKey: .activeTaskWasCleared)) ?? false
    }

    public var isConfirmedForDay: Bool {
        confirmedAtISO != nil
    }
}

/// User-owned formal Todo item in Today's Checklist ("今日清单").
/// Strictly separated from automatic recommendations: only items manually created,
/// explicitly promoted from recommendations, or confirmed into today's plan enter this list.
public struct FormalTodoItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    /// Original un-summarized title preserved when promoted from a long candidate recommendation.
    public var originalTitle: String?
    public var project: String
    public var priority: String
    public var nextStep: String
    /// `"custom"` | `"promoted_candidate"` | `"confirmed_plan"`
    public var source: String
    public var originTaskID: String?
    /// Local `YYYY-MM-DD` day key when this formal item was originally created or added (anchor date, preserved across days).
    public var dayKey: String
    /// Optional original source anchor date (`YYYY-MM-DD`) when promoted from a candidate recorded on an earlier day.
    public var sourceDateISO: String?
    public var addedAtISO: String
    public var updatedAtISO: String

    public init(
        id: String,
        title: String,
        originalTitle: String? = nil,
        project: String = "",
        priority: String = "P1",
        nextStep: String = "",
        source: String = "promoted_candidate",
        originTaskID: String? = nil,
        dayKey: String,
        sourceDateISO: String? = nil,
        addedAtISO: String? = nil,
        updatedAtISO: String? = nil
    ) {
        let nowISO = ISO8601DateFormatter().string(from: Date())
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let cleanedOrig = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.originalTitle = (cleanedOrig?.isEmpty == false) ? String(cleanedOrig!.prefix(120)) : nil
        self.project = String(project.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.priority = priority.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nextStep = String(nextStep.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.source = source
        self.originTaskID = originTaskID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.dayKey = dayKey
        let cleanedSourceDate = sourceDateISO?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceDateISO = (cleanedSourceDate?.isEmpty == false) ? cleanedSourceDate : nil
        self.addedAtISO = addedAtISO ?? nowISO
        self.updatedAtISO = updatedAtISO ?? nowISO
    }

    /// Original recording anchor date used for deterministic relative-date recalculation across midnight.
    public func resolvedAnchorDate(timeZone: TimeZone = .current) -> Date? {
        for raw in [sourceDateISO, dayKey, addedAtISO] {
            guard let text = raw, !text.isEmpty else { continue }
            if let parsed = MemoryHubFreshness.parseFullDate(text, timeZone: timeZone) {
                return parsed
            }
        }
        return nil
    }

    public func resolvedAnchorDayKey(timeZone: TimeZone = .current) -> String? {
        guard let date = resolvedAnchorDate(timeZone: timeZone) else {
            return dayKey.isEmpty ? nil : dayKey
        }
        return MemoryHubFreshness.dayKey(for: date, timeZone: timeZone)
    }

    public func toIntentionCandidate(score: Double = 100.0) -> IntentionCandidate {
        let candSource: IntentionCandidateSource = source == "custom" ? .custom : .memoryHub
        var aliasList = [title]
        if let orig = originalTitle, !orig.isEmpty, orig != title {
            aliasList.append(orig)
        }
        return IntentionCandidate(
            id: id,
            taskID: originTaskID ?? id,
            title: title,
            shortLabel: nil,
            reason: source == "custom" ? "自建事项" : "今日清单",
            nextStep: nextStep.isEmpty ? nil : nextStep,
            project: project.isEmpty ? nil : project,
            priority: priority.isEmpty ? nil : priority,
            aliases: aliasList,
            source: candSource,
            score: score,
            isFormalTodo: true,
            originalTitle: originalTitle,
            sourceDateISO: sourceDateISO ?? (dayKey.isEmpty ? nil : dayKey)
        )
    }
}

/// Complete persisted state for `~/.freewindow/task-triage.json` (`0600`).
/// Never writes to MemoryHub; merges with read-only MemoryHub candidates at runtime.
public struct TaskTriageState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var updatedAtISO: String
    public var completed: [String: TaskTriageRecord]
    public var snoozed: [String: TaskSnoozeRecord]
    public var archived: [String: TaskTriageRecord]
    public var pinnedIDs: [String]
    public var customTasks: [LocalCustomTask]
    public var overrides: [String: TaskLocalOverride]
    public var dailyPlan: DailyTaskPlan?
    public var lastAdoptedAtByKey: [String: String]
    /// Explicit user-owned formal Today's Checklist ("今日清单"), strictly separated from candidate recommendations.
    public var formalTodos: [FormalTodoItem]

    public init(
        schemaVersion: Int = 2,
        updatedAtISO: String = ISO8601DateFormatter().string(from: Date()),
        completed: [String: TaskTriageRecord] = [:],
        snoozed: [String: TaskSnoozeRecord] = [:],
        archived: [String: TaskTriageRecord] = [:],
        pinnedIDs: [String] = [],
        customTasks: [LocalCustomTask] = [],
        overrides: [String: TaskLocalOverride] = [:],
        dailyPlan: DailyTaskPlan? = nil,
        lastAdoptedAtByKey: [String: String] = [:],
        formalTodos: [FormalTodoItem] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAtISO = updatedAtISO
        self.completed = completed
        self.snoozed = snoozed
        self.archived = archived
        self.pinnedIDs = pinnedIDs
        self.customTasks = customTasks
        self.overrides = overrides
        self.dailyPlan = dailyPlan
        self.lastAdoptedAtByKey = lastAdoptedAtByKey
        self.formalTodos = formalTodos
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, updatedAtISO, completed, snoozed, archived
        case pinnedIDs, customTasks, overrides, dailyPlan, lastAdoptedAtByKey, formalTodos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        self.updatedAtISO = (try? c.decodeIfPresent(String.self, forKey: .updatedAtISO)) ?? ISO8601DateFormatter().string(from: Date())
        self.completed = (try? c.decodeIfPresent([String: TaskTriageRecord].self, forKey: .completed)) ?? [:]
        self.snoozed = (try? c.decodeIfPresent([String: TaskSnoozeRecord].self, forKey: .snoozed)) ?? [:]
        self.archived = (try? c.decodeIfPresent([String: TaskTriageRecord].self, forKey: .archived)) ?? [:]
        self.pinnedIDs = (try? c.decodeIfPresent([String].self, forKey: .pinnedIDs)) ?? []
        self.customTasks = (try? c.decodeIfPresent([LocalCustomTask].self, forKey: .customTasks)) ?? []
        self.overrides = (try? c.decodeIfPresent([String: TaskLocalOverride].self, forKey: .overrides)) ?? [:]
        self.dailyPlan = try? c.decodeIfPresent(DailyTaskPlan.self, forKey: .dailyPlan)
        self.lastAdoptedAtByKey = (try? c.decodeIfPresent([String: String].self, forKey: .lastAdoptedAtByKey)) ?? [:]
        self.formalTodos = (try? c.decodeIfPresent([FormalTodoItem].self, forKey: .formalTodos)) ?? []
    }

    /// Active, non-hidden formal Todo items across days (strictly preserving user order, zero auto-backfill).
    /// Unfinished & unarchived items automatically carry over across midnight until explicitly completed or archived.
    public func activeFormalTodos(onDayKey todayKey: String) -> [FormalTodoItem] {
        var result: [FormalTodoItem] = []
        var seenIDs: Set<String> = []
        var seenNormTitles: Set<String> = []
        for item in formalTodos {
            guard !isCandidateHidden(
                id: item.id,
                taskID: item.originTaskID,
                title: item.title,
                additionalTitles: item.originalTitle.map { [$0] } ?? [],
                onDayKey: todayKey
            ) else {
                continue
            }
            let key = Self.normalizeKey(item.id)
            let normTitle = Self.normalizeTitleKey(item.title)
            if seenIDs.insert(key).inserted && (normTitle.count < 2 || seenNormTitles.insert(normTitle).inserted) {
                result.append(item)
            }
        }
        return result
    }

    /// Whether a candidate already resides in today's formal checklist (by ID, originTaskID, or normalized title).
    public func isInFormalTodos(
        id: String,
        taskID: String? = nil,
        title: String? = nil,
        shortLabel: String? = nil,
        additionalTitles: [String] = [],
        onDayKey todayKey: String
    ) -> Bool {
        let activeFormal = activeFormalTodos(onDayKey: todayKey)
        guard !activeFormal.isEmpty else { return false }

        let normID = Self.normalizeKey(id)
        let normTaskID = taskID.map { Self.normalizeKey($0) }
        var candNormTitles: Set<String> = []
        for raw in ([title, shortLabel].compactMap({ $0 }) + additionalTitles) {
            let n = Self.normalizeTitleKey(raw)
            if n.count >= 2 { candNormTitles.insert(n) }
        }

        for item in activeFormal {
            let itemKey = Self.normalizeKey(item.id)
            let originKey = item.originTaskID.map { Self.normalizeKey($0) }
            if itemKey == normID || originKey == normID {
                return true
            }
            if let normTaskID, !normTaskID.isEmpty, (itemKey == normTaskID || originKey == normTaskID) {
                return true
            }
            let itemNormTitle = Self.normalizeTitleKey(item.title)
            if itemNormTitle.count >= 2 && candNormTitles.contains(itemNormTitle) {
                return true
            }
            if let orig = item.originalTitle {
                let itemOrigNorm = Self.normalizeTitleKey(orig)
                if itemOrigNorm.count >= 2 && candNormTitles.contains(itemOrigNorm) {
                    return true
                }
            }
        }
        return false
    }

    public func isPinned(_ taskID: String) -> Bool {
        let key = Self.normalizeKey(taskID)
        if pinnedIDs.contains(where: { Self.normalizeKey($0) == key }) {
            return true
        }
        if let custom = customTasks.first(where: { Self.normalizeKey($0.id) == key }), custom.pinned {
            return true
        }
        return false
    }

    public func isCompleted(_ taskID: String) -> Bool {
        completed[Self.normalizeKey(taskID)] != nil
    }

    public func isArchived(_ taskID: String) -> Bool {
        archived[Self.normalizeKey(taskID)] != nil
    }

    public func isSnoozed(_ taskID: String, onDayKey todayKey: String) -> Bool {
        guard let record = snoozed[Self.normalizeKey(taskID)] else { return false }
        return record.untilDayKey >= todayKey
    }

    public func isHiddenFromActivePool(_ taskID: String, onDayKey todayKey: String) -> Bool {
        isCompleted(taskID) || isArchived(taskID) || isSnoozed(taskID, onDayKey: todayKey)
    }

    /// Unified triage visibility check across BOTH IDs (`id` / `taskID`) and normalized titles/labels.
    /// Ensures archiving/completing/snoozing a candidate from ANY source (`memoryHub`, `memoryHubDerived`,
    /// `userConfirmedFocus`, `activeWorkspace`, `recentFocusLog`, `rhythmBill`, `custom`, or deterministic rules)
    /// prevents it from resurfacing under a different dynamic ID (e.g. `tag:...`, `ws:...`, `custom:...`).
    public func isCandidateHidden(
        id: String,
        taskID: String? = nil,
        title: String? = nil,
        shortLabel: String? = nil,
        additionalTitles: [String] = [],
        onDayKey todayKey: String
    ) -> Bool {
        if isHiddenFromActivePool(id, onDayKey: todayKey) {
            return true
        }
        if let taskID, !taskID.isEmpty, isHiddenFromActivePool(taskID, onDayKey: todayKey) {
            return true
        }

        // Check synthetic tag/custom keys derived from title / shortLabel / compact variants
        var candidateNormTitles: Set<String> = []
        for raw in ([title, shortLabel].compactMap({ $0 }) + additionalTitles) {
            let normTitle = Self.normalizeTitleKey(raw)
            if normTitle.count >= 2 {
                candidateNormTitles.insert(normTitle)
                if isHiddenFromActivePool("tag:\(normTitle)", onDayKey: todayKey)
                    || isHiddenFromActivePool("custom:\(normTitle)", onDayKey: todayKey) {
                    return true
                }
            }
            let lowerTrimmed = Self.normalizeKey(raw)
            if lowerTrimmed.count >= 2 {
                if isHiddenFromActivePool("tag:\(lowerTrimmed)", onDayKey: todayKey)
                    || isHiddenFromActivePool("custom:\(lowerTrimmed)", onDayKey: todayKey) {
                    return true
                }
            }
        }

        guard !candidateNormTitles.isEmpty else { return false }

        // Check exact normalized title match against any completed, archived, or active-today snoozed record
        for record in completed.values {
            let recNorm = Self.normalizeTitleKey(record.title)
            if recNorm.count >= 2 && candidateNormTitles.contains(recNorm) {
                return true
            }
        }
        for record in archived.values {
            let recNorm = Self.normalizeTitleKey(record.title)
            if recNorm.count >= 2 && candidateNormTitles.contains(recNorm) {
                return true
            }
        }
        for record in snoozed.values where record.untilDayKey >= todayKey {
            let recNorm = Self.normalizeTitleKey(record.title)
            if recNorm.count >= 2 && candidateNormTitles.contains(recNorm) {
                return true
            }
        }
        return false
    }

    public static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalizeTitleKey(_ raw: String) -> String {
        let matched = MemoryHubTaskMatcher.normalize(raw)
        if !matched.isEmpty { return matched }
        return normalizeKey(raw)
    }
}

/// Evaluation result of the 5-workday / 7-calendar-day TTL auto-decay filter.
public struct TaskTTLDecayResult: Sendable {
    public let activeCandidates: [MemoryHubTaskCandidate]
    public let autoArchivedCandidates: [MemoryHubTaskCandidate]

    public init(activeCandidates: [MemoryHubTaskCandidate], autoArchivedCandidates: [MemoryHubTaskCandidate]) {
        self.activeCandidates = activeCandidates
        self.autoArchivedCandidates = autoArchivedCandidates
    }
}

/// Auto-decays unpinned candidates that have neither user adoption nor active workspace signal
/// for >= 5 workdays (or >= 7 calendar days), moving them out of proactive recommendations
/// while keeping them searchable via QuickSwitcher.
public enum TaskTTLDecayEvaluator {
    public static let defaultMaxWorkdays: Int = 5
    public static let defaultMaxCalendarDays: Double = 7.0

    /// Counts whole workdays (Monday..Friday) elapsed between `from` and `to` (excluding `from`'s day, including `to`'s day if workday).
    public static func elapsedWorkdays(from startDate: Date, to endDate: Date, timeZone: TimeZone = .current) -> Int {
        guard endDate > startDate else { return 0 }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let startDay = cal.startOfDay(for: startDate)
        let endDay = cal.startOfDay(for: endDate)
        guard endDay > startDay else { return 0 }

        var count = 0
        var cursor = startDay
        while let next = cal.date(byAdding: .day, value: 1, to: cursor), next <= endDay {
            let weekday = cal.component(.weekday, from: next) // 1 = Sun, 7 = Sat
            if weekday != 1 && weekday != 7 {
                count += 1
            }
            cursor = next
            if count > 365 { break }
        }
        return count
    }

    public static func evaluate(
        candidates: [MemoryHubTaskCandidate],
        triageState: TaskTriageState,
        activeWorkspaceNames: [String] = [],
        matchedRuleTaskIDs: Set<String> = [],
        recentlyAdoptedLabels: [String] = [],
        referenceDate: Date = Date(),
        maxWorkdays: Int = defaultMaxWorkdays,
        maxCalendarDays: Double = defaultMaxCalendarDays,
        timeZone: TimeZone = .current
    ) -> TaskTTLDecayResult {
        var active: [MemoryHubTaskCandidate] = []
        var autoArchived: [MemoryHubTaskCandidate] = []

        let normRuleIDs = Set(matchedRuleTaskIDs.map { TaskTriageState.normalizeKey($0) })
        let normAdoptedLabels = recentlyAdoptedLabels.map { $0.lowercased() }.filter { !$0.isEmpty }
        let wsTokens = activeWorkspaceNames.map { $0.lowercased() }.filter { $0.count >= 2 }
        let todayKey = MemoryHubFreshness.dayKey(for: referenceDate, timeZone: timeZone)

        for candidate in candidates {
            let key = TaskTriageState.normalizeKey(candidate.id)

            // 0. User-owned formal checklist items NEVER auto-decay across days until explicitly completed or archived.
            if triageState.isInFormalTodos(
                id: candidate.id,
                taskID: candidate.id,
                title: candidate.title,
                onDayKey: todayKey
            ) {
                active.append(candidate)
                continue
            }

            // 1. Pinned tasks are exempt from TTL auto-decay.
            if triageState.isPinned(candidate.id) {
                active.append(candidate)
                continue
            }

            // 2. Active workspace or deterministic rule signal keeps the task alive.
            if normRuleIDs.contains(key) {
                active.append(candidate)
                continue
            }
            if !wsTokens.isEmpty && hasWorkspaceOverlap(candidate: candidate, workspaceTokens: wsTokens) {
                active.append(candidate)
                continue
            }

            // 3. Recent adoption within the last 5 workdays / 7 calendar days keeps the task alive.
            if let adoptedISO = triageState.lastAdoptedAtByKey[key],
               let adoptedDate = MemoryHubFreshness.parseFullDate(adoptedISO, timeZone: timeZone),
               !isExpired(lastTouch: adoptedDate, referenceDate: referenceDate, maxWorkdays: maxWorkdays, maxCalendarDays: maxCalendarDays, timeZone: timeZone) {
                active.append(candidate)
                continue
            }
            if !normAdoptedLabels.isEmpty {
                let lowerTitle = candidate.title.lowercased()
                if normAdoptedLabels.contains(where: { $0 == lowerTitle || lowerTitle.contains($0) || $0.contains(lowerTitle) }) {
                    active.append(candidate)
                    continue
                }
            }

            // 4. Evaluate candidate's own effective date against 5 workdays / 7 calendar days TTL.
            let effectiveDate = MemoryHubFreshness.resolveEffectiveDate(
                updatedAt: candidate.effectiveDateISO ?? candidate.updatedAt,
                sourceDay: candidate.sourceDay,
                firstSeen: nil,
                derivedDay: candidate.derivedDay,
                referenceDate: referenceDate,
                timeZone: timeZone
            )

            guard let lastTouch = effectiveDate else {
                // No date metadata and no active signal -> decay out of proactive pool.
                autoArchived.append(candidate)
                continue
            }

            if isExpired(
                lastTouch: lastTouch,
                referenceDate: referenceDate,
                maxWorkdays: maxWorkdays,
                maxCalendarDays: maxCalendarDays,
                timeZone: timeZone
            ) {
                autoArchived.append(candidate)
            } else {
                active.append(candidate)
            }
        }

        return TaskTTLDecayResult(activeCandidates: active, autoArchivedCandidates: autoArchived)
    }

    public static func isExpired(
        lastTouch: Date,
        referenceDate: Date,
        maxWorkdays: Int = defaultMaxWorkdays,
        maxCalendarDays: Double = defaultMaxCalendarDays,
        timeZone: TimeZone = .current
    ) -> Bool {
        let calDays = max(0, referenceDate.timeIntervalSince(lastTouch) / 86400.0)
        if calDays >= maxCalendarDays {
            return true
        }
        let workdays = elapsedWorkdays(from: lastTouch, to: referenceDate, timeZone: timeZone)
        return workdays >= maxWorkdays
    }

    private static func hasWorkspaceOverlap(candidate: MemoryHubTaskCandidate, workspaceTokens: [String]) -> Bool {
        let haystacks = ([candidate.title, candidate.project, candidate.projectKey] + candidate.aliases)
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        for ws in workspaceTokens {
            for h in haystacks {
                if h == ws || h.contains(ws) || (h.count >= 3 && ws.contains(h)) {
                    return true
                }
            }
        }
        return false
    }
}

/// Unified task item shown in QuickSwitcher search results (including TTL-decayed / archived tasks for on-demand recall).
public struct SearchableTaskItem: Equatable, Identifiable, Sendable {
    public enum AvailabilityStatus: String, Equatable, Sendable {
        case active = "active"
        case snoozedToday = "snoozed_today"
        case archivedManual = "archived_manual"
        case archivedTTL = "archived_ttl"
        case completed = "completed"

        public var badgeText: String {
            switch self {
            case .active: return "进行中"
            case .snoozedToday: return "今日延后"
            case .archivedManual: return "已归档 · 回车唤回"
            case .archivedTTL: return "沉底归档 · 回车唤回"
            case .completed: return "已完成 · 回车重开"
            }
        }
    }

    public let id: String
    public let title: String
    public let compactTitle: String
    public let compactSummary: String
    public let project: String
    public let priority: String
    public let nextStep: String
    public let pinned: Bool
    public let isCustom: Bool
    public let status: AvailabilityStatus

    public init(
        id: String,
        title: String,
        compactTitle: String = "",
        compactSummary: String = "",
        project: String,
        priority: String,
        nextStep: String,
        pinned: Bool,
        isCustom: Bool,
        status: AvailabilityStatus
    ) {
        self.id = id
        self.title = title
        self.compactTitle = compactTitle
        self.compactSummary = compactSummary
        self.project = project
        self.priority = priority
        self.nextStep = nextStep
        self.pinned = pinned
        self.isCustom = isCustom
        self.status = status
    }
}

/// Snapshot captured for 5-second Undo after destructive/triage inline actions.
public struct TaskTriageUndoEntry: Equatable, Sendable {
    public let id: String
    public let action: TaskTriageActionKind
    public let taskID: String
    public let taskTitle: String
    public let message: String
    public let previousState: TaskTriageState
    public let createdAt: Date
    public let expiresAt: Date

    /// Undo is unlimited in time — users can revert triage actions whenever they notice a misclick.
    public func isValid(at now: Date) -> Bool {
        true
    }

    public func remainingSeconds(at now: Date) -> TimeInterval {
        max(0, expiresAt.timeIntervalSince(now))
    }
}

/// Thread-safe local triage & daily-plan store (`~/.freewindow/task-triage.json`, `0600`).
/// Read-only MemoryHub files are NEVER modified; all state mutations are merged locally.
public final class TaskTriageStore {
    public static let defaultUndoWindowSeconds: TimeInterval = 5.0
    public static let maxUndoDepth: Int = 30

    public let fileURL: URL
    public let timeZone: TimeZone
    private let lock = NSLock()
    private let fileManager: FileManager
    private var undoStack: [TaskTriageUndoEntry] = []

    private func pushUndoLocked(_ entry: TaskTriageUndoEntry) {
        undoStack.append(entry)
        if undoStack.count > Self.maxUndoDepth {
            undoStack.removeFirst(undoStack.count - Self.maxUndoDepth)
        }
    }

    public init(
        fileURL: URL? = nil,
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) {
        self.timeZone = timeZone
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let dir = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".freewindow", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("task-triage.json")
        }
    }

    public func loadState() -> TaskTriageState {
        lock.lock()
        defer { lock.unlock() }
        return loadStateLocked()
    }

    public func saveState(_ state: TaskTriageState, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var updated = state
        updated.updatedAtISO = ISO8601DateFormatter().string(from: now)
        saveStateLocked(updated)
    }

    // MARK: - Inline Triage Actions (with 5-second Undo)

    @discardableResult
    public func markCompleted(
        taskID: String,
        title: String,
        originalTitle: String? = nil,
        now: Date = Date(),
        undoWindowSeconds: TimeInterval = defaultUndoWindowSeconds
    ) -> TaskTriageUndoEntry {
        lock.lock()
        defer { lock.unlock() }
        let before = loadStateLocked()
        var after = before
        let key = TaskTriageState.normalizeKey(taskID)
        let normTitle = TaskTriageState.normalizeTitleKey(title)
        let normOrigTitle = originalTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)

        // Capture Formal Todo origin metadata across all active carried-over items before removing so cross-restart restoration preserves exact placement, titles, and original anchor date.
        let activeFormals = before.activeFormalTodos(onDayKey: todayKey)
        let formalMatchIndex = activeFormals.firstIndex(where: { item in
            let iKey = TaskTriageState.normalizeKey(item.id)
            let oKey = item.originTaskID.map { TaskTriageState.normalizeKey($0) }
            let iTitle = TaskTriageState.normalizeTitleKey(item.title)
            let iOrig = item.originalTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""
            return iKey == key
                || oKey == key
                || (normTitle.count >= 2 && (iTitle == normTitle || iOrig == normTitle))
                || (normOrigTitle.count >= 2 && (iTitle == normOrigTitle || iOrig == normOrigTitle))
        })
        let matchedFormal = formalMatchIndex.map { activeFormals[$0] }
        let matchedCustom = before.customTasks.first(where: { TaskTriageState.normalizeKey($0.id) == key })
        let wasFormal = (matchedFormal != nil) || (matchedCustom != nil)
        let storedTitle = matchedFormal?.title ?? title
        let storedOriginalTitle = matchedFormal?.originalTitle ?? originalTitle ?? (storedTitle != title ? title : nil)
        let customAnchorDayKey: String? = matchedCustom.flatMap {
            MemoryHubFreshness.parseFullDate($0.createdAtISO, timeZone: timeZone)
        }.map { MemoryHubFreshness.dayKey(for: $0, timeZone: timeZone) }

        after.completed[key] = TaskTriageRecord(
            taskID: taskID,
            title: storedTitle,
            reason: "manual",
            updatedAtISO: nowISO,
            originalTitle: storedOriginalTitle,
            wasFormalTodo: wasFormal,
            previousFormalIndex: formalMatchIndex,
            previousFormalSource: matchedFormal?.source ?? (matchedCustom != nil ? "custom" : nil),
            previousFormalProject: matchedFormal?.project ?? matchedCustom?.project,
            previousFormalPriority: matchedFormal?.priority ?? matchedCustom?.priority,
            previousFormalNextStep: matchedFormal?.nextStep ?? matchedCustom?.nextStep,
            previousFormalDayKey: matchedFormal?.dayKey ?? customAnchorDayKey ?? (wasFormal ? todayKey : nil),
            previousFormalSourceDateISO: matchedFormal?.sourceDateISO,
            previousFormalAddedAtISO: matchedFormal?.addedAtISO ?? matchedCustom?.createdAtISO
        )
        after.snoozed.removeValue(forKey: key)
        after.archived.removeValue(forKey: key)
        removeFromActivePlanLocked(taskID: taskID, title: storedOriginalTitle ?? storedTitle, state: &after)
        after.updatedAtISO = nowISO
        saveStateLocked(after)

        let entry = TaskTriageUndoEntry(
            id: UUID().uuidString,
            action: .complete,
            taskID: taskID,
            taskTitle: storedTitle,
            message: "已标为完成：\(shortLabel(storedTitle))",
            previousState: before,
            createdAt: now,
            expiresAt: .distantFuture
        )
        pushUndoLocked(entry)
        return entry
    }

    @discardableResult
    public func snoozeForToday(
        taskID: String,
        title: String,
        now: Date = Date(),
        undoWindowSeconds: TimeInterval = defaultUndoWindowSeconds
    ) -> TaskTriageUndoEntry {
        lock.lock()
        defer { lock.unlock() }
        let before = loadStateLocked()
        var after = before
        let key = TaskTriageState.normalizeKey(taskID)
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        after.snoozed[key] = TaskSnoozeRecord(taskID: taskID, title: title, untilDayKey: todayKey, updatedAtISO: nowISO)
        removeFromActivePlanLocked(taskID: taskID, title: title, state: &after)
        after.updatedAtISO = nowISO
        saveStateLocked(after)

        let entry = TaskTriageUndoEntry(
            id: UUID().uuidString,
            action: .snoozeToday,
            taskID: taskID,
            taskTitle: title,
            message: "今日先不做：\(shortLabel(title))",
            previousState: before,
            createdAt: now,
            expiresAt: .distantFuture
        )
        pushUndoLocked(entry)
        return entry
    }

    @discardableResult
    public func archiveTask(
        taskID: String,
        title: String,
        reason: String = "manual",
        now: Date = Date(),
        recordUndo: Bool = true,
        undoWindowSeconds: TimeInterval = defaultUndoWindowSeconds
    ) -> TaskTriageUndoEntry? {
        lock.lock()
        defer { lock.unlock() }
        let before = loadStateLocked()
        var after = before
        let key = TaskTriageState.normalizeKey(taskID)
        let nowISO = ISO8601DateFormatter().string(from: now)
        after.archived[key] = TaskTriageRecord(taskID: taskID, title: title, reason: reason, updatedAtISO: nowISO)
        after.snoozed.removeValue(forKey: key)
        after.pinnedIDs.removeAll { TaskTriageState.normalizeKey($0) == key }
        if let customIdx = after.customTasks.firstIndex(where: { TaskTriageState.normalizeKey($0.id) == key }) {
            after.customTasks[customIdx].pinned = false
        }
        removeFromActivePlanLocked(taskID: taskID, title: title, state: &after)
        after.updatedAtISO = nowISO
        saveStateLocked(after)

        guard recordUndo else { return nil }
        let entry = TaskTriageUndoEntry(
            id: UUID().uuidString,
            action: .archive,
            taskID: taskID,
            taskTitle: title,
            message: "已归档不再推荐：\(shortLabel(title))",
            previousState: before,
            createdAt: now,
            expiresAt: .distantFuture
        )
        pushUndoLocked(entry)
        return entry
    }

    /// Promotes a recommended candidate into today's formal checklist ("今日清单") with 5-second Undo.
    /// Never writes to MemoryHub; persisted strictly in `~/.freewindow/task-triage.json` (`0600`).
    @discardableResult
    public func promoteCandidateToFormalTodo(
        candidate: IntentionCandidate,
        insertAtTop: Bool = false,
        now: Date = Date(),
        undoWindowSeconds: TimeInterval = defaultUndoWindowSeconds
    ) -> TaskTriageUndoEntry {
        lock.lock()
        defer { lock.unlock() }
        let before = loadStateLocked()
        var after = before
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        let canonicalID = candidate.taskID ?? candidate.id
        let key = TaskTriageState.normalizeKey(canonicalID)
        let originalTitle = candidate.canonicalOriginalTitle
        let promotedCompactTitle = candidate.formattedCompactLine
        let normOrigTitle = TaskTriageState.normalizeTitleKey(originalTitle)
        let normCompactTitle = TaskTriageState.normalizeTitleKey(promotedCompactTitle)

        // Ensure not hidden if user explicitly promotes it
        after.snoozed.removeValue(forKey: key)
        after.archived.removeValue(forKey: key)
        after.completed.removeValue(forKey: key)

        // Deduplicate any existing formal entry across days by ID, original title, or compact title
        after.formalTodos.removeAll { existing in
            let eKey = TaskTriageState.normalizeKey(existing.id)
            let eOrig = existing.originTaskID.map { TaskTriageState.normalizeKey($0) }
            let eTitle = TaskTriageState.normalizeTitleKey(existing.title)
            let eOrigTitle = existing.originalTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""
            return eKey == key
                || eOrig == key
                || (normOrigTitle.count >= 2 && (eTitle == normOrigTitle || eOrigTitle == normOrigTitle))
                || (normCompactTitle.count >= 2 && (eTitle == normCompactTitle || eOrigTitle == normCompactTitle))
        }

        let formalItem = FormalTodoItem(
            id: canonicalID,
            title: promotedCompactTitle,
            originalTitle: originalTitle == promotedCompactTitle ? nil : originalTitle,
            project: candidate.project ?? "",
            priority: candidate.priority ?? "P1",
            nextStep: candidate.nextStep ?? "",
            source: "promoted_candidate",
            originTaskID: candidate.taskID ?? candidate.id,
            dayKey: todayKey,
            sourceDateISO: candidate.sourceDateISO ?? todayKey,
            addedAtISO: nowISO,
            updatedAtISO: nowISO
        )
        if insertAtTop {
            after.formalTodos.insert(formalItem, at: 0)
        } else {
            after.formalTodos.append(formalItem)
        }

        var plan = after.dailyPlan?.dayKey == todayKey ? after.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        plan.orderedTaskIDs.removeAll { TaskTriageState.normalizeKey($0) == key }
        if insertAtTop {
            plan.orderedTaskIDs.insert(canonicalID, at: 0)
        } else {
            plan.orderedTaskIDs.append(canonicalID)
        }
        after.dailyPlan = plan
        after.lastAdoptedAtByKey[key] = nowISO
        after.schemaVersion = max(after.schemaVersion, 2)
        after.updatedAtISO = nowISO
        saveStateLocked(after)

        let entry = TaskTriageUndoEntry(
            id: UUID().uuidString,
            action: .promote,
            taskID: canonicalID,
            taskTitle: candidate.title,
            message: "已加入今日：\(shortLabel(candidate.title))",
            previousState: before,
            createdAt: now,
            expiresAt: .distantFuture
        )
        pushUndoLocked(entry)
        return entry
    }

    /// Reorders formal checklist ("今日清单") in place (drag-and-drop / ⌥↑↓), including items carried over across days.
    public func reorderFormalTodos(_ orderedIDs: [String], now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        let rankMap = Dictionary(uniqueKeysWithValues: orderedIDs.enumerated().map {
            (TaskTriageState.normalizeKey($0.element), $0.offset)
        })

        state.formalTodos = state.formalTodos.enumerated().sorted { lhs, rhs in
            let lKey = TaskTriageState.normalizeKey(lhs.element.id)
            let rKey = TaskTriageState.normalizeKey(rhs.element.id)
            let lRank = rankMap[lKey] ?? (lhs.element.originTaskID.flatMap { rankMap[TaskTriageState.normalizeKey($0)] }) ?? Int.max
            let rRank = rankMap[rKey] ?? (rhs.element.originTaskID.flatMap { rankMap[TaskTriageState.normalizeKey($0)] }) ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.offset < rhs.offset
        }.map(\.element)

        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        plan.orderedTaskIDs = orderedIDs
        state.dailyPlan = plan
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    /// Restores a previously archived / snoozed / completed / TTL-decayed task back into active pool
    /// and records a fresh adoption timestamp so TTL resets cleanly.
    public func restoreTask(taskID: String, title: String? = nil, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let key = TaskTriageState.normalizeKey(taskID)
        let nowISO = ISO8601DateFormatter().string(from: now)

        let resolvedTitle = title
            ?? state.archived[key]?.title
            ?? state.snoozed[key]?.title
            ?? state.completed[key]?.title
        let normTitle = resolvedTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""

        state.archived.removeValue(forKey: key)
        state.snoozed.removeValue(forKey: key)
        state.completed.removeValue(forKey: key)

        if normTitle.count >= 2 {
            state.archived = state.archived.filter { k, rec in
                k != "tag:\(normTitle)"
                    && k != "custom:\(normTitle)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != normTitle
            }
            state.snoozed = state.snoozed.filter { k, rec in
                k != "tag:\(normTitle)"
                    && k != "custom:\(normTitle)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != normTitle
            }
            state.completed = state.completed.filter { k, rec in
                k != "tag:\(normTitle)"
                    && k != "custom:\(normTitle)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != normTitle
            }
        }

        state.lastAdoptedAtByKey[key] = nowISO
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    /// Returns the most recent completed tasks (newest first) for the collapsible "已完成 N" section.
    public func recentCompletedTasks(
        limit: Int = 20,
        maxAgeDays: Int = 7,
        now: Date = Date()
    ) -> [CompletedTaskDisplayItem] {
        lock.lock()
        defer { lock.unlock() }
        let state = loadStateLocked()
        return Self.extractRecentCompletedTasks(from: state, limit: limit, maxAgeDays: maxAgeDays, now: now, timeZone: timeZone)
    }

    /// Pure helper to derive the collapsible "已完成 N" list from an already-loaded `TaskTriageState`.
    public static func extractRecentCompletedTasks(
        from state: TaskTriageState,
        limit: Int = 20,
        maxAgeDays: Int = 7,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [CompletedTaskDisplayItem] {
        guard !state.completed.isEmpty else { return [] }
        let customKeys = Set(state.customTasks.map { TaskTriageState.normalizeKey($0.id) })
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, maxAgeDays)) * 86_400)
        var parsed: [(date: Date, item: CompletedTaskDisplayItem)] = []
        for (key, rec) in state.completed {
            let parsedDate = MemoryHubFreshness.parseFullDate(rec.updatedAtISO, timeZone: timeZone) ?? .distantPast
            if parsedDate != .distantPast && parsedDate < cutoff {
                continue
            }
            let inferredFormal = rec.wasFormalTodo ?? customKeys.contains(key)
            let item = CompletedTaskDisplayItem(
                id: rec.taskID.isEmpty ? key : rec.taskID,
                title: rec.title,
                originalTitle: rec.originalTitle,
                completedAtISO: rec.updatedAtISO,
                wasFormalTodo: inferredFormal
            )
            parsed.append((parsedDate, item))
        }
        parsed.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.item.completedAtISO > rhs.item.completedAtISO
        }
        return Array(parsed.prefix(max(1, limit)).map(\.item))
    }

    /// Restores a previously completed task anytime (even after closing the board or restarting the app).
    /// - If the task originally belonged to Formal Today's Checklist (or is a local custom task), puts it back into
    ///   `formalTodos` at its original index (clamped) or top, preserving `title` and `originalTitle`.
    /// - If it originated from Candidate Recommendations, removes its completion record so it reappears cleanly.
    @discardableResult
    public func restoreCompletedTask(
        taskID: String,
        now: Date = Date()
    ) -> TaskTriageUndoEntry? {
        lock.lock()
        defer { lock.unlock() }
        let before = loadStateLocked()
        var after = before
        let key = TaskTriageState.normalizeKey(taskID)
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)

        let matchedEntry: (key: String, record: TaskTriageRecord)? = {
            if let exact = after.completed[key] {
                return (key, exact)
            }
            if let found = after.completed.first(where: { TaskTriageState.normalizeKey($0.value.taskID) == key }) {
                return (found.key, found.value)
            }
            return nil
        }()
        guard let (matchedKey, record) = matchedEntry else {
            return nil
        }

        let canonicalID = record.taskID.isEmpty ? taskID : record.taskID
        let normTitle = TaskTriageState.normalizeTitleKey(record.title)
        let normOrig = record.originalTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""

        after.completed.removeValue(forKey: matchedKey)
        after.completed.removeValue(forKey: key)
        after.archived.removeValue(forKey: matchedKey)
        after.archived.removeValue(forKey: key)
        after.snoozed.removeValue(forKey: matchedKey)
        after.snoozed.removeValue(forKey: key)

        for titleKey in [normTitle, normOrig] where titleKey.count >= 2 {
            after.completed = after.completed.filter { k, rec in
                k != "tag:\(titleKey)"
                    && k != "custom:\(titleKey)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != titleKey
            }
            after.archived = after.archived.filter { k, rec in
                k != "tag:\(titleKey)"
                    && k != "custom:\(titleKey)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != titleKey
            }
            after.snoozed = after.snoozed.filter { k, rec in
                k != "tag:\(titleKey)"
                    && k != "custom:\(titleKey)"
                    && TaskTriageState.normalizeTitleKey(rec.title) != titleKey
            }
        }

        let matchedCustom = after.customTasks.first(where: { TaskTriageState.normalizeKey($0.id) == key || TaskTriageState.normalizeKey($0.id) == matchedKey })
        let shouldRestoreToFormal = record.wasFormalTodo ?? (matchedCustom != nil)

        if shouldRestoreToFormal {
            // Avoid duplicates across the entire formal checklist (including carried-over items)
            after.formalTodos.removeAll { existing in
                let eKey = TaskTriageState.normalizeKey(existing.id)
                let eOrig = existing.originTaskID.map { TaskTriageState.normalizeKey($0) }
                return eKey == key || eOrig == key || eKey == matchedKey || eOrig == matchedKey
            }
            let preservedDayKey: String = {
                if let prevDay = record.previousFormalDayKey, !prevDay.isEmpty {
                    return prevDay
                }
                if let custom = matchedCustom,
                   let created = MemoryHubFreshness.parseFullDate(custom.createdAtISO, timeZone: timeZone) {
                    return MemoryHubFreshness.dayKey(for: created, timeZone: timeZone)
                }
                return todayKey
            }()
            let restoredItem = FormalTodoItem(
                id: canonicalID,
                title: record.title,
                originalTitle: record.originalTitle,
                project: record.previousFormalProject ?? matchedCustom?.project ?? "",
                priority: record.previousFormalPriority ?? matchedCustom?.priority ?? "P1",
                nextStep: record.previousFormalNextStep ?? matchedCustom?.nextStep ?? "",
                source: record.previousFormalSource ?? (matchedCustom != nil ? "custom" : "promoted"),
                originTaskID: canonicalID,
                dayKey: preservedDayKey,
                sourceDateISO: record.previousFormalSourceDateISO,
                addedAtISO: record.previousFormalAddedAtISO ?? matchedCustom?.createdAtISO ?? nowISO,
                updatedAtISO: nowISO
            )

            let targetIndex = max(0, min(after.formalTodos.count, record.previousFormalIndex ?? 0))
            after.formalTodos.insert(restoredItem, at: targetIndex)

            var plan = after.dailyPlan?.dayKey == todayKey ? after.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
            plan.orderedTaskIDs.removeAll {
                let norm = TaskTriageState.normalizeKey($0)
                return norm == key || norm == matchedKey
            }
            let orderIdx = max(0, min(plan.orderedTaskIDs.count, record.previousFormalIndex ?? 0))
            plan.orderedTaskIDs.insert(canonicalID, at: orderIdx)
            after.dailyPlan = plan
        }

        after.lastAdoptedAtByKey[key] = nowISO
        after.updatedAtISO = nowISO
        saveStateLocked(after)

        let entry = TaskTriageUndoEntry(
            id: UUID().uuidString,
            action: .restore,
            taskID: canonicalID,
            taskTitle: record.title,
            message: "已撤销完成：\(shortLabel(record.title))",
            previousState: before,
            createdAt: now,
            expiresAt: .distantFuture
        )
        pushUndoLocked(entry)
        return entry
    }

    /// Returns the latest available Undo entry (unlimited time; persists across board close/reopen).
    public func activeUndoEntry(at now: Date = Date()) -> TaskTriageUndoEntry? {
        lock.lock()
        defer { lock.unlock() }
        return undoStack.last
    }

    /// Current number of undoable triage operations stacked in memory (up to `maxUndoDepth`).
    public var undoCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return undoStack.count
    }

    /// Reverts the latest triage action from the multi-step Undo stack without any time expiration.
    @discardableResult
    public func undoLastAction(at now: Date = Date()) -> TaskTriageUndoEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = undoStack.popLast() else {
            return nil
        }
        saveStateLocked(entry.previousState)
        return entry
    }

    public func clearUndo() {
        lock.lock()
        defer { lock.unlock() }
        undoStack.removeAll()
    }

    // MARK: - Create / Edit / Pin / Reorder / Daily Plan

    @discardableResult
    public func addCustomTask(
        title: String,
        project: String = "",
        priority: String = "P1",
        nextStep: String = "",
        pinned: Bool = false,
        insertAtTop: Bool = true,
        now: Date = Date()
    ) -> LocalCustomTask? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let nowISO = ISO8601DateFormatter().string(from: now)
        let task = LocalCustomTask(
            title: trimmed,
            project: project,
            priority: priority,
            nextStep: nextStep,
            pinned: pinned,
            createdAtISO: nowISO,
            updatedAtISO: nowISO
        )
        state.customTasks.insert(task, at: 0)
        if pinned {
            state.pinnedIDs.append(task.id)
        }
        state.lastAdoptedAtByKey[TaskTriageState.normalizeKey(task.id)] = nowISO

        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let formalItem = FormalTodoItem(
            id: task.id,
            title: task.title,
            project: task.project,
            priority: task.priority,
            nextStep: task.nextStep,
            source: "custom",
            originTaskID: task.id,
            dayKey: todayKey,
            addedAtISO: nowISO,
            updatedAtISO: nowISO
        )
        if insertAtTop {
            state.formalTodos.insert(formalItem, at: 0)
        } else {
            state.formalTodos.append(formalItem)
        }

        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        if insertAtTop {
            plan.orderedTaskIDs.insert(task.id, at: 0)
        } else {
            plan.orderedTaskIDs.append(task.id)
        }
        state.dailyPlan = plan
        state.schemaVersion = max(state.schemaVersion, 2)
        state.updatedAtISO = nowISO
        saveStateLocked(state)
        return task
    }

    /// Edits either a local custom task or creates a non-destructive local override for a read-only MemoryHub task.
    public func editTask(
        taskID: String,
        newTitle: String,
        newNextStep: String? = nil,
        newPriority: String? = nil,
        now: Date = Date()
    ) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let key = TaskTriageState.normalizeKey(taskID)
        let nowISO = ISO8601DateFormatter().string(from: now)

        if let idx = state.customTasks.firstIndex(where: { TaskTriageState.normalizeKey($0.id) == key }) {
            state.customTasks[idx].title = String(trimmed.prefix(80))
            if let ns = newNextStep {
                state.customTasks[idx].nextStep = String(ns.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            }
            if let pri = newPriority, !pri.isEmpty {
                state.customTasks[idx].priority = pri
            }
            state.customTasks[idx].updatedAtISO = nowISO
        } else {
            var override = state.overrides[key] ?? TaskLocalOverride(updatedAtISO: nowISO)
            override.title = String(trimmed.prefix(80))
            if let ns = newNextStep {
                override.nextStep = String(ns.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            }
            if let pri = newPriority, !pri.isEmpty {
                override.priority = pri
            }
            override.updatedAtISO = nowISO
            state.overrides[key] = override
        }

        if let activeID = state.dailyPlan?.activeTaskID, TaskTriageState.normalizeKey(activeID) == key {
            state.dailyPlan?.activeTaskLabel = String(trimmed.prefix(80))
        }
        for idx in state.formalTodos.indices {
            let fKey = TaskTriageState.normalizeKey(state.formalTodos[idx].id)
            let fOrig = state.formalTodos[idx].originTaskID.map { TaskTriageState.normalizeKey($0) }
            if fKey == key || fOrig == key {
                state.formalTodos[idx].title = String(trimmed.prefix(80))
                if let ns = newNextStep {
                    state.formalTodos[idx].nextStep = String(ns.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                }
                if let pri = newPriority, !pri.isEmpty {
                    state.formalTodos[idx].priority = pri
                }
                state.formalTodos[idx].updatedAtISO = nowISO
            }
        }
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    @discardableResult
    public func togglePin(taskID: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let key = TaskTriageState.normalizeKey(taskID)
        let nowISO = ISO8601DateFormatter().string(from: now)
        let currentlyPinned = state.isPinned(taskID)
        if currentlyPinned {
            state.pinnedIDs.removeAll { TaskTriageState.normalizeKey($0) == key }
            if let idx = state.customTasks.firstIndex(where: { TaskTriageState.normalizeKey($0.id) == key }) {
                state.customTasks[idx].pinned = false
                state.customTasks[idx].updatedAtISO = nowISO
            }
        } else {
            if !state.pinnedIDs.contains(where: { TaskTriageState.normalizeKey($0) == key }) {
                state.pinnedIDs.append(taskID)
            }
            if let idx = state.customTasks.firstIndex(where: { TaskTriageState.normalizeKey($0.id) == key }) {
                state.customTasks[idx].pinned = true
                state.customTasks[idx].updatedAtISO = nowISO
            }
        }
        state.updatedAtISO = nowISO
        saveStateLocked(state)
        return !currentlyPinned
    }

    public func confirmMorningPlan(
        orderedTaskIDs: [String],
        activeTaskID: String?,
        activeTaskLabel: String?,
        seenHighPriorityIDs: [String],
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)

        var mergedSeen = Set(state.dailyPlan?.dayKey == todayKey ? (state.dailyPlan?.seenHighPriorityIDs ?? []) : [])
        for id in seenHighPriorityIDs { mergedSeen.insert(id) }

        state.dailyPlan = DailyTaskPlan(
            dayKey: todayKey,
            orderedTaskIDs: orderedTaskIDs,
            confirmedAtISO: nowISO,
            morningPlannerShownDayKey: todayKey,
            activeTaskID: activeTaskID ?? orderedTaskIDs.first,
            activeTaskLabel: activeTaskLabel,
            seenHighPriorityIDs: Array(mergedSeen).sorted()
        )
        if let activeID = state.dailyPlan?.activeTaskID {
            state.lastAdoptedAtByKey[TaskTriageState.normalizeKey(activeID)] = nowISO
        }
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    public func markMorningPlannerShown(
        seenHighPriorityIDs: [String] = [],
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)

        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        plan.morningPlannerShownDayKey = todayKey
        var mergedSeen = Set(plan.seenHighPriorityIDs)
        for id in seenHighPriorityIDs { mergedSeen.insert(id) }
        plan.seenHighPriorityIDs = Array(mergedSeen).sorted()
        state.dailyPlan = plan
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    public func updateOrderedQueue(_ orderedTaskIDs: [String], now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        plan.orderedTaskIDs = orderedTaskIDs
        state.dailyPlan = plan
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    public func setActiveTask(
        taskID: String?,
        label: String,
        acknowledgeHighPriorityIDs: [String] = [],
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        plan.activeTaskID = taskID
        plan.activeTaskLabel = label
        plan.activeTaskWasCleared = false
        var mergedSeen = Set(plan.seenHighPriorityIDs)
        for id in acknowledgeHighPriorityIDs { mergedSeen.insert(id) }
        plan.seenHighPriorityIDs = Array(mergedSeen).sorted()
        state.dailyPlan = plan
        if let taskID, !taskID.isEmpty {
            state.lastAdoptedAtByKey[TaskTriageState.normalizeKey(taskID)] = nowISO
        }
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    public func acknowledgeHighPriorityTasks(_ ids: [String], now: Date = Date()) {
        guard !ids.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        var plan = state.dailyPlan?.dayKey == todayKey ? state.dailyPlan! : DailyTaskPlan(dayKey: todayKey)
        var mergedSeen = Set(plan.seenHighPriorityIDs)
        for id in ids { mergedSeen.insert(id) }
        plan.seenHighPriorityIDs = Array(mergedSeen).sorted()
        state.dailyPlan = plan
        state.updatedAtISO = nowISO
        saveStateLocked(state)
    }

    /// Persists TTL auto-archived candidates into local `archived` with `reason = "ttl_auto"`
    /// (idempotent, never overwrites manual archive reasons, never touches MemoryHub).
    public func persistTTLAutoArchived(_ candidates: [MemoryHubTaskCandidate], now: Date = Date()) {
        guard !candidates.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var state = loadStateLocked()
        let todayKey = MemoryHubFreshness.dayKey(for: now, timeZone: timeZone)
        let nowISO = ISO8601DateFormatter().string(from: now)
        var changed = false
        for candidate in candidates {
            let key = TaskTriageState.normalizeKey(candidate.id)
            // Never auto-archive any unfinished user-owned Formal Todo item
            if state.isInFormalTodos(id: candidate.id, taskID: candidate.id, title: candidate.title, onDayKey: todayKey) {
                continue
            }
            if state.archived[key] == nil && state.completed[key] == nil {
                state.archived[key] = TaskTriageRecord(
                    taskID: candidate.id,
                    title: candidate.title,
                    reason: "ttl_auto",
                    updatedAtISO: nowISO
                )
                changed = true
            }
        }
        if changed {
            state.updatedAtISO = nowISO
            saveStateLocked(state)
        }
    }

    // MARK: - Merging with Read-Only MemoryHub & Searchable Index

    /// Merges read-only MemoryHub candidates with local custom tasks, overrides, triage filters,
    /// and 5-workday / 7-calendar-day TTL auto-decay.
    public static func mergeActiveCandidates(
        memoryHubTasks: [MemoryHubTaskCandidate],
        triageState: TaskTriageState,
        activeWorkspaceNames: [String] = [],
        matchedRuleTaskIDs: Set<String> = [],
        recentlyAdoptedLabels: [String] = [],
        applyTTLDecay: Bool = true,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> TaskTTLDecayResult {
        let todayKey = MemoryHubFreshness.dayKey(for: referenceDate, timeZone: timeZone)

        // 1. Combine custom tasks + MemoryHub tasks with local overrides applied.
        var combined: [MemoryHubTaskCandidate] = []
        var seenKeys: Set<String> = []

        for custom in triageState.customTasks {
            let key = TaskTriageState.normalizeKey(custom.id)
            guard !triageState.isCandidateHidden(id: custom.id, taskID: custom.id, title: custom.title, onDayKey: todayKey) else { continue }
            if seenKeys.insert(key).inserted {
                combined.append(custom.toMemoryHubCandidate(referenceDate: referenceDate, timeZone: timeZone))
            }
        }

        for rawTask in memoryHubTasks {
            let key = TaskTriageState.normalizeKey(rawTask.id)
            let effectiveTask = applyOverride(to: rawTask, overrides: triageState.overrides)
            guard !triageState.isCandidateHidden(id: rawTask.id, taskID: rawTask.id, title: effectiveTask.title, onDayKey: todayKey) else { continue }
            guard seenKeys.insert(key).inserted else { continue }
            combined.append(effectiveTask)
        }

        // 2. Apply 5-workday / 7-calendar-day TTL decay for non-pinned candidates.
        let decayResult: TaskTTLDecayResult
        if applyTTLDecay {
            decayResult = TaskTTLDecayEvaluator.evaluate(
                candidates: combined,
                triageState: triageState,
                activeWorkspaceNames: activeWorkspaceNames,
                matchedRuleTaskIDs: matchedRuleTaskIDs,
                recentlyAdoptedLabels: recentlyAdoptedLabels,
                referenceDate: referenceDate,
                timeZone: timeZone
            )
        } else {
            decayResult = TaskTTLDecayResult(activeCandidates: combined, autoArchivedCandidates: [])
        }

        // 3. Respect today's confirmed ordered queue when present.
        let orderedActive: [MemoryHubTaskCandidate]
        if let plan = triageState.dailyPlan, plan.dayKey == todayKey, !plan.orderedTaskIDs.isEmpty {
            let rankMap = Dictionary(uniqueKeysWithValues: plan.orderedTaskIDs.enumerated().map {
                (TaskTriageState.normalizeKey($0.element), $0.offset)
            })
            orderedActive = decayResult.activeCandidates.enumerated().sorted { lhs, rhs in
                let lRank = rankMap[TaskTriageState.normalizeKey(lhs.element.id)] ?? Int.max
                let rRank = rankMap[TaskTriageState.normalizeKey(rhs.element.id)] ?? Int.max
                if lRank != rRank { return lRank < rRank }
                let lPinned = triageState.isPinned(lhs.element.id)
                let rPinned = triageState.isPinned(rhs.element.id)
                if lPinned != rPinned { return lPinned }
                return lhs.offset < rhs.offset
            }.map(\.element)
        } else {
            orderedActive = decayResult.activeCandidates.enumerated().sorted { lhs, rhs in
                let lPinned = triageState.isPinned(lhs.element.id)
                let rPinned = triageState.isPinned(rhs.element.id)
                if lPinned != rPinned { return lPinned }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        return TaskTTLDecayResult(
            activeCandidates: orderedActive,
            autoArchivedCandidates: decayResult.autoArchivedCandidates
        )
    }

    /// Builds a complete searchable task index for QuickSwitcher, including active tasks AND
    /// locally archived / TTL-decayed / snoozed / completed tasks so users can always search & recall them on demand.
    public static func buildSearchableTasks(
        memoryHubTasks: [MemoryHubTaskCandidate],
        triageState: TaskTriageState,
        activeWorkspaceNames: [String] = [],
        matchedRuleTaskIDs: Set<String> = [],
        summaryCache: CandidateSummaryCacheStore? = nil,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [SearchableTaskItem] {
        let todayKey = MemoryHubFreshness.dayKey(for: referenceDate, timeZone: timeZone)
        let decay = mergeActiveCandidates(
            memoryHubTasks: memoryHubTasks,
            triageState: triageState,
            activeWorkspaceNames: activeWorkspaceNames,
            matchedRuleTaskIDs: matchedRuleTaskIDs,
            applyTTLDecay: true,
            referenceDate: referenceDate,
            timeZone: timeZone
        )
        let ttlArchivedIDs = Set(decay.autoArchivedCandidates.map { TaskTriageState.normalizeKey($0.id) })

        var items: [SearchableTaskItem] = []
        var seen: Set<String> = []

        func appendItem(
            id: String,
            title: String,
            project: String,
            priority: String,
            nextStep: String,
            isCustom: Bool,
            status: SearchableTaskItem.AvailabilityStatus,
            anchorDate: Date? = nil
        ) {
            let key = TaskTriageState.normalizeKey(id)
            guard seen.insert(key).inserted else { return }
            let hash = CandidateSummaryEngine.stableHash(title: title, nextStep: nextStep.isEmpty ? nil : nextStep)
            let baseCompact = summaryCache?.lookupInMemoryOnly(hash: hash, now: referenceDate)
                ?? CandidateSummaryEngine.summarizeDeterministic(
                    rawTitle: title,
                    nextStep: nextStep.isEmpty ? nil : nextStep,
                    project: project.isEmpty ? nil : project
                )
            let compact = CandidateSummaryEngine.annotateRelativeDates(
                in: baseCompact,
                anchorDate: anchorDate,
                now: referenceDate,
                timeZone: timeZone
            )
            items.append(SearchableTaskItem(
                id: id,
                title: title,
                compactTitle: compact.title,
                compactSummary: compact.summary,
                project: project,
                priority: priority,
                nextStep: nextStep,
                pinned: triageState.isPinned(id),
                isCustom: isCustom,
                status: status
            ))
        }

        // 1. Active candidates in planned order
        for c in decay.activeCandidates {
            appendItem(
                id: c.id,
                title: c.title,
                project: c.project,
                priority: c.priority ?? "P1",
                nextStep: c.nextStep ?? "",
                isCustom: c.id.hasPrefix("local:"),
                status: .active,
                anchorDate: c.resolvedAnchorDate(timeZone: timeZone)
            )
        }

        // 2. Snoozed for today
        for c in memoryHubTasks {
            let overridden = applyOverride(to: c, overrides: triageState.overrides)
            if triageState.isSnoozed(overridden.id, onDayKey: todayKey) {
                appendItem(
                    id: overridden.id,
                    title: overridden.title,
                    project: overridden.project,
                    priority: overridden.priority ?? "P1",
                    nextStep: overridden.nextStep ?? "",
                    isCustom: false,
                    status: .snoozedToday
                )
            }
        }
        for custom in triageState.customTasks where triageState.isSnoozed(custom.id, onDayKey: todayKey) {
            appendItem(
                id: custom.id,
                title: custom.title,
                project: custom.project.isEmpty ? "自建任务" : custom.project,
                priority: custom.priority,
                nextStep: custom.nextStep,
                isCustom: true,
                status: .snoozedToday
            )
        }

        // 3. TTL auto-archived & manually archived tasks (searchable & recallable in QuickSwitcher)
        for c in decay.autoArchivedCandidates {
            appendItem(
                id: c.id,
                title: c.title,
                project: c.project,
                priority: c.priority ?? "P2",
                nextStep: c.nextStep ?? "",
                isCustom: c.id.hasPrefix("local:"),
                status: .archivedTTL
            )
        }
        for c in memoryHubTasks {
            let key = TaskTriageState.normalizeKey(c.id)
            if let rec = triageState.archived[key] {
                let overridden = applyOverride(to: c, overrides: triageState.overrides)
                appendItem(
                    id: overridden.id,
                    title: overridden.title,
                    project: overridden.project,
                    priority: overridden.priority ?? "P2",
                    nextStep: overridden.nextStep ?? "",
                    isCustom: false,
                    status: rec.reason == "ttl_auto" ? .archivedTTL : .archivedManual
                )
            } else if ttlArchivedIDs.contains(key) {
                let overridden = applyOverride(to: c, overrides: triageState.overrides)
                appendItem(
                    id: overridden.id,
                    title: overridden.title,
                    project: overridden.project,
                    priority: overridden.priority ?? "P2",
                    nextStep: overridden.nextStep ?? "",
                    isCustom: false,
                    status: .archivedTTL
                )
            }
        }
        for custom in triageState.customTasks {
            let key = TaskTriageState.normalizeKey(custom.id)
            if let rec = triageState.archived[key] {
                appendItem(
                    id: custom.id,
                    title: custom.title,
                    project: custom.project.isEmpty ? "自建任务" : custom.project,
                    priority: custom.priority,
                    nextStep: custom.nextStep,
                    isCustom: true,
                    status: rec.reason == "ttl_auto" ? .archivedTTL : .archivedManual
                )
            }
        }
        for (_, rec) in triageState.archived {
            appendItem(
                id: rec.taskID,
                title: rec.title,
                project: "归档任务",
                priority: "P2",
                nextStep: "",
                isCustom: rec.taskID.hasPrefix("local:"),
                status: rec.reason == "ttl_auto" ? .archivedTTL : .archivedManual
            )
        }

        // 4. Locally completed tasks (still searchable in case user wants to reopen)
        for (_, rec) in triageState.completed {
            appendItem(
                id: rec.taskID,
                title: rec.title,
                project: "已完成",
                priority: "P2",
                nextStep: "",
                isCustom: rec.taskID.hasPrefix("local:"),
                status: .completed
            )
        }

        return items
    }

    public static func applyOverride(
        to task: MemoryHubTaskCandidate,
        overrides: [String: TaskLocalOverride]
    ) -> MemoryHubTaskCandidate {
        let key = TaskTriageState.normalizeKey(task.id)
        guard let ov = overrides[key] else { return task }
        let title = (ov.title?.isEmpty == false) ? ov.title! : task.title
        let nextStep = (ov.nextStep != nil) ? ov.nextStep! : task.nextStep
        let priority = (ov.priority?.isEmpty == false) ? ov.priority! : task.priority
        return MemoryHubTaskCandidate(
            id: task.id,
            title: title,
            project: task.project,
            projectKey: task.projectKey,
            status: task.status,
            nextStep: nextStep,
            aliases: task.aliases,
            updatedAt: task.updatedAt,
            personalFocus: task.personalFocus,
            priority: priority,
            sourceDay: task.sourceDay,
            dueDate: task.dueDate,
            derivedKind: task.derivedKind,
            derivedDay: task.derivedDay,
            effectiveDateISO: task.effectiveDateISO
        )
    }

    // MARK: - Private Helpers

    private func removeFromActivePlanLocked(taskID: String, title: String? = nil, state: inout TaskTriageState) {
        let key = TaskTriageState.normalizeKey(taskID)
        let normTitle = title.map { TaskTriageState.normalizeTitleKey($0) } ?? ""
        state.dailyPlan?.orderedTaskIDs.removeAll { TaskTriageState.normalizeKey($0) == key }
        if let activeID = state.dailyPlan?.activeTaskID, TaskTriageState.normalizeKey(activeID) == key {
            state.dailyPlan?.activeTaskID = nil
            state.dailyPlan?.activeTaskLabel = nil
            state.dailyPlan?.activeTaskWasCleared = true
        }
        state.formalTodos.removeAll { item in
            let itemKey = TaskTriageState.normalizeKey(item.id)
            let origKey = item.originTaskID.map { TaskTriageState.normalizeKey($0) }
            let itemTitle = TaskTriageState.normalizeTitleKey(item.title)
            let itemOrigTitle = item.originalTitle.map { TaskTriageState.normalizeTitleKey($0) } ?? ""
            return itemKey == key
                || origKey == key
                || (normTitle.count >= 2 && (itemTitle == normTitle || itemOrigTitle == normTitle))
        }
    }

    private func shortLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 20 { return trimmed }
        return String(trimmed.prefix(20)) + "…"
    }

    private func loadStateLocked() -> TaskTriageState {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(TaskTriageState.self, from: data) else {
            return TaskTriageState()
        }
        return state
    }

    private func saveStateLocked(_ state: TaskTriageState) {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
