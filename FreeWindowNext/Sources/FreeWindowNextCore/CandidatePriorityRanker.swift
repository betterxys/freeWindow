import Foundation

/// Four-quadrant + low-priority tier for candidate recommendations.
/// Strictly rendered with quiet, monochrome secondary labels (never colored pill walls or emoji).
public enum CandidatePriorityTier: String, Codable, Equatable, Sendable, Comparable {
    case low = "low"
    case normal = "normal"
    case urgent = "urgent"
    case important = "important"
    case urgentImportant = "urgent_important"

    public var rank: Int {
        switch self {
        case .urgentImportant: return 4
        case .important: return 3
        case .urgent: return 2
        case .normal: return 1
        case .low: return 0
        }
    }

    public static func < (lhs: CandidatePriorityTier, rhs: CandidatePriorityTier) -> Bool {
        lhs.rank < rhs.rank
    }

    /// Quiet, monochrome trailing hint shown ONLY for top priority tiers in Direction B UI.
    public var calmBadgeText: String? {
        switch self {
        case .urgentImportant: return "重要紧急"
        case .important: return "重要"
        case .urgent: return "紧急"
        case .normal, .low: return nil
        }
    }

    /// Whether a newly discovered candidate of this tier should proactively surface in per-cycle prompt.
    public var isHighPriorityForCyclePrompt: Bool {
        switch self {
        case .urgentImportant, .important, .urgent:
            return true
        case .normal, .low:
            return false
        }
    }
}

/// Input features for deterministic Importance × Urgency ranking.
public struct CandidatePriorityInput: Equatable, Sendable {
    public let title: String
    public let nextStep: String?
    public let project: String?
    public let explicitPriority: String?
    public let personalFocus: String?
    public let dueDate: String?
    public let derivedKind: String?
    public let effectiveDateISO: String?
    public let isActiveWorkspace: Bool
    public let matchesDeterministicRule: Bool
    public let feedbackScoreDelta: Double
    public let referenceDate: Date
    public let timeZone: TimeZone

    public init(
        title: String,
        nextStep: String? = nil,
        project: String? = nil,
        explicitPriority: String? = nil,
        personalFocus: String? = nil,
        dueDate: String? = nil,
        derivedKind: String? = nil,
        effectiveDateISO: String? = nil,
        isActiveWorkspace: Bool = false,
        matchesDeterministicRule: Bool = false,
        feedbackScoreDelta: Double = 0,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) {
        self.title = title
        self.nextStep = nextStep
        self.project = project
        self.explicitPriority = explicitPriority
        self.personalFocus = personalFocus
        self.dueDate = dueDate
        self.derivedKind = derivedKind
        self.effectiveDateISO = effectiveDateISO
        self.isActiveWorkspace = isActiveWorkspace
        self.matchesDeterministicRule = matchesDeterministicRule
        self.feedbackScoreDelta = feedbackScoreDelta
        self.referenceDate = referenceDate
        self.timeZone = timeZone
    }
}

/// Deterministic assessment output produced by `CandidatePriorityRanker`.
public struct CandidatePriorityAssessment: Equatable, Sendable {
    public let urgencyScore: Double
    public let importanceScore: Double
    public let noisePenalty: Double
    public let compositeScore: Double
    public let tier: CandidatePriorityTier
    public let matchedDeadlineDayKey: String?
    public let daysUntilDeadline: Int?
    public let isNoiseFragment: Bool

    public init(
        urgencyScore: Double,
        importanceScore: Double,
        noisePenalty: Double,
        compositeScore: Double,
        tier: CandidatePriorityTier,
        matchedDeadlineDayKey: String?,
        daysUntilDeadline: Int?,
        isNoiseFragment: Bool
    ) {
        self.urgencyScore = urgencyScore
        self.importanceScore = importanceScore
        self.noisePenalty = noisePenalty
        self.compositeScore = compositeScore
        self.tier = tier
        self.matchedDeadlineDayKey = matchedDeadlineDayKey
        self.daysUntilDeadline = daysUntilDeadline
        self.isNoiseFragment = isNoiseFragment
    }
}

/// Deterministic, side-effect-free Importance × Urgency ranker for candidate recommendations.
/// Pushes truly urgent/important deliverables to the top while sinking chatter, vague observations,
/// and stale zero-momentum fragments to the bottom of the candidate pool.
public enum CandidatePriorityRanker {

    // MARK: - Lexicons

    private static let strongUrgencyKeywords: [String] = [
        "紧急", "加急", "尽快", "马上", "立刻", "立即", "火急", "催办", "催", "止血",
        "ddl", "deadline", "asap", "urgent", "today", "eod"
    ]

    private static let incidentBlockerKeywords: [String] = [
        "线上", "故障", "报错", "失败", "告警", "报警", "阻塞", "卡点", "崩溃", "超时",
        "回滚", "热修", "紧急修复", "异常", "宕机", "漏单", "真实case", "真实 case",
        "case排查", "case 排查", "问题排查", "线上排查", "blocker", "crash", "timeout",
        "rollback", "hotfix", "incident", "sev0", "sev1", "outage"
    ]

    private static let highImportanceKeywords: [String] = [
        "推全", "合版", "上线", "发布", "发版", "评审", "方案", "架构", "设计", "核心",
        "实验", "里程碑", "验收", "对齐", "重构", "性能", "安全", "适配", "迁移", "规划",
        "主线", "交付", "闭环", "策略", "指标", "看板", "大盘", "模型", "评测", "压测",
        "合规", "升级", "治理", "排期", "立项", "复盘", "答辩", "汇报", "release", "launch",
        "architecture", "milestone", "review", "experiment", "migration", "benchmark"
    ]

    private static let actionVerbs: [String] = [
        "核对", "核实", "跟进", "排查", "补齐", "推动", "落地", "解决", "完成", "推进",
        "实现", "开发", "联调", "验证", "输出", "整理", "撰写", "重构", "修复", "评估",
        "确认", "优化", "清理", "升级", "配置", "接入", "提交", "合并", "部署", "测试",
        "检查", "更新", "同步", "定位", "分析", "处理", "编写", "构建", "搭建", "对齐",
        "fix", "ship", "deploy", "verify", "investigate", "implement", "audit", "update", "merge"
    ]

    private static let chatterPrefixes: [String] = [
        "确实", "没问题", "好的", "好呀", "好滴", "收到", "了解", "辛苦", "可以", "行吧",
        "行啊", "嗯嗯", "哈哈", "谢谢", "感谢", "知道了", "明白", "先这样", "回头再看",
        "晚点看", "有道理", "同意", "赞同", "挺好的", "不错", "ok", "okay", "lgtm", "thanks", "thx", "+1"
    ]

    private static let vagueDeferralKeywords: [String] = [
        "未定", "待定", "再看看", "有空再", "也许", "可能要", "随便看看", "观望", "考虑一下",
        "先放着", "不着急", "暂缓", "以后再说", "回头看", "待观察", "不确定", "tbd", "maybe", "someday"
    ]

    // MARK: - Public API

    public static func assess(_ input: CandidatePriorityInput) -> CandidatePriorityAssessment {
        let titleTrimmed = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextTrimmed = (input.nextStep ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedRaw = nextTrimmed.isEmpty ? titleTrimmed : "\(titleTrimmed) \(nextTrimmed)"
        let combinedLower = combinedRaw.lowercased()
        let titleLower = titleTrimmed.lowercased()
        let pri = (input.explicitPriority ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let focus = (input.personalFocus ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let derived = (input.derivedKind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Parse deadline from explicit dueDate first, then text hints in title/nextStep
        let deadline = extractDeadline(
            explicitDueDate: input.dueDate,
            text: combinedRaw,
            referenceDate: input.referenceDate,
            timeZone: input.timeZone
        )

        // 2. Urgency Score (0...100)
        var urgency: Double = 0

        if let days = deadline?.daysUntil {
            if days >= -7 && days <= 0 {
                urgency += 48.0 // Due today or recently overdue (<= 7d)
            } else if days == 1 {
                urgency += 42.0 // Due tomorrow
            } else if days <= 3 {
                urgency += 34.0 // Due within 2-3 days
            } else if days <= 7 {
                urgency += 20.0 // Due within this week
            } else if days <= 14 {
                urgency += 10.0
            }
        }

        let matchedUrgentWord = strongUrgencyKeywords.contains { containsKeyword(combinedLower, keyword: $0) }
        if matchedUrgentWord {
            urgency += 24.0
        }

        let incidentHits = incidentBlockerKeywords.filter { containsKeyword(combinedLower, keyword: $0) }.count
        if incidentHits >= 2 {
            urgency += 34.0
        } else if incidentHits == 1 {
            urgency += 26.0
        }

        if derived == "blocker" {
            urgency += 30.0
        }

        if pri == "p0" || pri == "urgent" || pri == "critical" || pri.contains("紧急") {
            urgency += 26.0
        } else if pri == "p1" || pri == "high" || pri.contains("高优") {
            urgency += 12.0
        }

        if input.isActiveWorkspace {
            urgency += 10.0
        }
        if input.matchesDeterministicRule {
            urgency += 8.0
        }

        let ageDays = computeAgeDays(effectiveDateISO: input.effectiveDateISO, referenceDate: input.referenceDate, timeZone: input.timeZone)
        if let ageDays, ageDays <= 2 {
            urgency += 6.0
        }

        urgency = min(100.0, max(0.0, urgency))

        // 3. Importance Score (0...100)
        var importance: Double = 0

        let importanceHits = highImportanceKeywords.filter { containsKeyword(combinedLower, keyword: $0) }.count
        if importanceHits >= 2 {
            importance += 36.0
        } else if importanceHits == 1 {
            importance += 24.0
        }

        let hasActionVerb = actionVerbs.contains { containsKeyword(combinedLower, keyword: $0) }
        if hasActionVerb {
            importance += 14.0
        }

        let hasIssueOrTicketID = containsTicketOrIssueReference(combinedRaw)
        if hasIssueOrTicketID {
            importance += hasActionVerb ? 14.0 : 8.0
        }

        if pri == "p0" || pri == "urgent" || pri == "critical" {
            importance += 32.0
        } else if pri == "p1" || pri == "high" || pri.contains("高优") {
            importance += 20.0
        } else if pri == "p2" || pri == "medium" {
            importance += 8.0
        }

        if focus == "priority" {
            importance += 12.0
        } else if focus == "active" {
            importance += 4.0
        }

        if input.matchesDeterministicRule {
            importance += 16.0
        }

        if input.feedbackScoreDelta > 0 {
            importance += min(14.0, input.feedbackScoreDelta * 0.6)
        }

        importance = min(100.0, max(0.0, importance))

        // 4. Noise / Non-actionable / Vague / Stale Penalty (0...65)
        var noisePenalty: Double = 0
        var isNoiseFragment = false

        let strippedTitle = stripPunctuationAndWhitespace(titleLower)
        let hasStrongPrioritySignal = (pri == "p0" || pri == "urgent" || pri == "critical" || derived == "blocker")
        let hasNearDeadline = (deadline?.daysUntil).map { $0 >= -7 && $0 <= 7 } ?? false

        let startsWithChatter = chatterPrefixes.contains { prefix in
            strippedTitle == prefix || strippedTitle.hasPrefix(prefix)
        }
        let titleHasActionVerb = actionVerbs.contains { containsKeyword(titleLower, keyword: $0) }
        let titleImportanceHits = highImportanceKeywords.filter { containsKeyword(titleLower, keyword: $0) }.count
        let titleIncidentHits = incidentBlockerKeywords.filter { containsKeyword(titleLower, keyword: $0) }.count
        let isTinyFragment = strippedTitle.count <= 4 && !hasStrongPrioritySignal && !hasIssueOrTicketID && !input.isActiveWorkspace

        if (startsWithChatter && !titleHasActionVerb && titleImportanceHits == 0 && titleIncidentHits == 0)
            || (isTinyFragment && !titleHasActionVerb && titleImportanceHits == 0 && titleIncidentHits == 0) {
            isNoiseFragment = true
            noisePenalty += 48.0
        }

        let hasVagueDeferral = vagueDeferralKeywords.contains { containsKeyword(combinedLower, keyword: $0) }
        if hasVagueDeferral && !hasNearDeadline && !hasStrongPrioritySignal && titleIncidentHits == 0 {
            noisePenalty += 30.0
        }

        if !titleHasActionVerb && titleImportanceHits == 0 && titleIncidentHits == 0 && !hasIssueOrTicketID && !hasNearDeadline && !hasStrongPrioritySignal {
            noisePenalty += 18.0
        }

        if let ageDays, ageDays >= 4 && !hasNearDeadline && !input.isActiveWorkspace && !hasStrongPrioritySignal && !input.matchesDeterministicRule {
            noisePenalty += 16.0
        }

        if let days = deadline?.daysUntil, days < -7 && !hasStrongPrioritySignal {
            noisePenalty += 14.0
        }

        noisePenalty = min(65.0, noisePenalty)

        // 5. Composite score & Four-quadrant tier
        let contextBonus = (input.isActiveWorkspace ? 6.0 : 0.0) + (input.matchesDeterministicRule ? 8.0 : 0.0)
        let rawComposite = urgency * 0.52 + importance * 0.48 + contextBonus - noisePenalty
        let composite = ((rawComposite * 100.0).rounded()) / 100.0

        let tier: CandidatePriorityTier
        if isNoiseFragment || (noisePenalty >= 30.0 && !hasNearDeadline && !hasStrongPrioritySignal && incidentHits == 0) {
            tier = .low
        } else {
            let isUrgent = urgency >= 34.0
            let isImportant = importance >= 34.0
            if isUrgent && isImportant {
                tier = .urgentImportant
            } else if isImportant {
                tier = .important
            } else if isUrgent {
                tier = .urgent
            } else if noisePenalty >= 18.0 || (!hasActionVerb && composite < 12.0) {
                tier = .low
            } else {
                tier = .normal
            }
        }

        return CandidatePriorityAssessment(
            urgencyScore: (urgency * 100.0).rounded() / 100.0,
            importanceScore: (importance * 100.0).rounded() / 100.0,
            noisePenalty: (noisePenalty * 100.0).rounded() / 100.0,
            compositeScore: composite,
            tier: tier,
            matchedDeadlineDayKey: deadline?.dayKey,
            daysUntilDeadline: deadline?.daysUntil,
            isNoiseFragment: isNoiseFragment
        )
    }

    /// Sorts candidate items strictly by Priority Tier (`重要紧急 > 重要 > 紧急 > 常规 > 低优`),
    /// then by composite Importance × Urgency score, then by base recommender score.
    public static func sortCandidates(_ candidates: [IntentionCandidate]) -> [IntentionCandidate] {
        candidates.enumerated().sorted { lhs, rhs in
            let lTier = lhs.element.priorityTier ?? .normal
            let rTier = rhs.element.priorityTier ?? .normal
            if lTier.rank != rTier.rank {
                return lTier.rank > rTier.rank
            }
            if abs(lhs.element.score - rhs.element.score) > 0.01 {
                return lhs.element.score > rhs.element.score
            }
            let lUrg = lhs.element.urgencyScore ?? 0
            let rUrg = rhs.element.urgencyScore ?? 0
            if abs(lUrg - rUrg) > 0.01 {
                return lUrg > rUrg
            }
            let lImp = lhs.element.importanceScore ?? 0
            let rImp = rhs.element.importanceScore ?? 0
            if abs(lImp - rImp) > 0.01 {
                return lImp > rImp
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - Deadline Extraction

    private struct ParsedDeadline {
        let dayKey: String
        let daysUntil: Int
    }

    private static func extractDeadline(
        explicitDueDate: String?,
        text: String,
        referenceDate: Date,
        timeZone: TimeZone
    ) -> ParsedDeadline? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let refStart = cal.startOfDay(for: referenceDate)

        // 1. Explicit MemoryHub due_date / target_date (`YYYY-MM-DD` or ISO8601)
        if let rawDue = explicitDueDate?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDue.isEmpty {
            if let date = parseExplicitDay(rawDue, calendar: cal, timeZone: timeZone) {
                let delta = cal.dateComponents([.day], from: refStart, to: cal.startOfDay(for: date)).day ?? 0
                return ParsedDeadline(dayKey: formatDayKey(date, calendar: cal), daysUntil: delta)
            }
        }

        // 2. Full YYYY-MM-DD or YYYY/MM/DD in text
        if let match = firstRegexMatch(in: text, pattern: #"(?<!\d)(20\d{2})[-/.](0?[1-9]|1[0-2])[-/.](0?[1-9]|[12]\d|3[01])(?!\d)"#),
           match.count == 4,
           let y = Int(match[1]), let m = Int(match[2]), let d = Int(match[3]),
           let date = makeDay(year: y, month: m, day: d, calendar: cal, timeZone: timeZone) {
            let delta = cal.dateComponents([.day], from: refStart, to: date).day ?? 0
            return ParsedDeadline(dayKey: formatDayKey(date, calendar: cal), daysUntil: delta)
        }

        // 3. MM-DD or M/D or M月D日 / M月D号 in text (handles year rollover cleanly, e.g., 12-28 -> 01-07)
        let monthDayPatterns = [
            #"(?<!\d)(0?[1-9]|1[0-2])\s*月\s*(0?[1-9]|[12]\d|3[01])\s*[日号]?"#,
            #"(?<!\d)(0?[1-9]|1[0-2])-(0?[1-9]|[12]\d|3[01])(?!\d)"#,
            #"(?<!\d)(0?[1-9]|1[0-2])/(0?[1-9]|[12]\d|3[01])(?!\d)"#,
        ]
        let refYear = cal.component(.year, from: refStart)
        for pattern in monthDayPatterns {
            if let match = firstRegexMatch(in: text, pattern: pattern),
               match.count == 3,
               let m = Int(match[1]), let d = Int(match[2]) {
                // Evaluate refYear - 1, refYear, refYear + 1 and pick the nearest calendar day
                var bestDate: Date?
                var bestDelta: Int = Int.max
                for candidateYear in [refYear - 1, refYear, refYear + 1] {
                    guard let date = makeDay(year: candidateYear, month: m, day: d, calendar: cal, timeZone: timeZone) else { continue }
                    let delta = cal.dateComponents([.day], from: refStart, to: date).day ?? 0
                    if abs(delta) < abs(bestDelta) {
                        bestDelta = delta
                        bestDate = date
                    }
                }
                if let bestDate {
                    return ParsedDeadline(dayKey: formatDayKey(bestDate, calendar: cal), daysUntil: bestDelta)
                }
            }
        }

        // 4. Relative Chinese/English temporal anchors
        let lower = text.lowercased()
        if containsAny(lower, ["今天", "今日", "当日", "今晚", "下班前", "today", "eod"]) {
            return ParsedDeadline(dayKey: formatDayKey(refStart, calendar: cal), daysUntil: 0)
        }
        if containsAny(lower, ["明天", "明日", "明早", "tomorrow"]) {
            if let d = cal.date(byAdding: .day, value: 1, to: refStart) {
                return ParsedDeadline(dayKey: formatDayKey(d, calendar: cal), daysUntil: 1)
            }
        }
        if containsAny(lower, ["后天"]) {
            if let d = cal.date(byAdding: .day, value: 2, to: refStart) {
                return ParsedDeadline(dayKey: formatDayKey(d, calendar: cal), daysUntil: 2)
            }
        }
        if let weekdayDelta = parseChineseWeekdayDelta(text: lower, refStart: refStart, calendar: cal) {
            if let d = cal.date(byAdding: .day, value: weekdayDelta, to: refStart) {
                return ParsedDeadline(dayKey: formatDayKey(d, calendar: cal), daysUntil: weekdayDelta)
            }
        }
        if containsAny(lower, ["本周", "这周", "周内", "本周末", "this week"]) {
            if let d = cal.date(byAdding: .day, value: 3, to: refStart) {
                return ParsedDeadline(dayKey: formatDayKey(d, calendar: cal), daysUntil: 3)
            }
        }

        return nil
    }

    private static func parseChineseWeekdayDelta(text: String, refStart: Date, calendar: Calendar) -> Int? {
        // Map Chinese weekday token -> Gregorian weekday (Sunday = 1, Monday = 2, ..., Saturday = 7)
        let mappings: [(String, Int)] = [
            ("周一", 2), ("星期一", 2),
            ("周二", 3), ("星期二", 3),
            ("周三", 4), ("星期三", 4),
            ("周四", 5), ("星期四", 5),
            ("周五", 6), ("星期五", 6),
            ("周六", 7), ("星期六", 7),
            ("周日", 1), ("周天", 1), ("星期日", 1), ("星期天", 1),
        ]
        let refWeekday = calendar.component(.weekday, from: refStart)
        let isNextWeek = text.contains("下周") || text.contains("下星期")
        for (token, targetWeekday) in mappings where text.contains(token) {
            var delta = (targetWeekday - refWeekday + 7) % 7
            if isNextWeek {
                delta += 7
            }
            return delta
        }
        return nil
    }

    private static let regexCacheLock = NSLock()
    private static var compiledRegexCache: [String: NSRegularExpression] = [:]
    private static let ticketIssueRegexes: [NSRegularExpression] = [
        #"(?<![a-zA-Z0-9])#\d{2,}"#,
        #"\b[A-Z]{2,8}-\d{2,}\b"#,
        #"(?i)\b(?:pr|issue|bug|tapd|case)\s*#?\d{2,}\b"#,
        #"需求\s*\d{2,}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: []) }

    private static func parseExplicitDay(_ raw: String, calendar: Calendar, timeZone: TimeZone) -> Date? {
        let prefix10 = String(raw.prefix(10))
        let parts = prefix10.split(separator: "-")
        if parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) {
            return makeDay(year: y, month: m, day: d, calendar: calendar, timeZone: timeZone)
        }
        return MemoryHubFreshness.parseFullDate(raw, timeZone: timeZone)
    }

    private static func makeDay(year: Int, month: Int, day: Int, calendar: Calendar, timeZone: TimeZone) -> Date? {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        // Guard against impossible dates like Feb 31 rolling over silently
        if calendar.component(.month, from: date) != month || calendar.component(.day, from: date) != day {
            return nil
        }
        return date
    }

    private static func formatDayKey(_ date: Date, calendar: Calendar) -> String {
        let y = calendar.component(.year, from: date)
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func computeAgeDays(effectiveDateISO: String?, referenceDate: Date, timeZone: TimeZone) -> Int? {
        guard let raw = effectiveDateISO?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let parsed = parseExplicitDay(raw, calendar: cal, timeZone: timeZone) else { return nil }
        let delta = cal.dateComponents([.day], from: cal.startOfDay(for: parsed), to: cal.startOfDay(for: referenceDate)).day
        return delta.map { max(0, $0) }
    }

    // MARK: - Text Helpers

    @inline(__always)
    private static func isLowerASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
    }

    private static func containsKeyword(_ lowerText: String, keyword: String) -> Bool {
        guard !keyword.isEmpty else { return false }
        if keyword.utf8.allSatisfy({ $0 < 128 }) {
            // Fast zero-regex equivalent of `(?<![a-z0-9])<keyword>(?![a-z0-9])`
            let haystack = Array(lowerText.utf8)
            let needle = Array(keyword.utf8)
            let nLen = needle.count
            let hLen = haystack.count
            guard hLen >= nLen else { return false }
            let limit = hLen - nLen
            var i = 0
            while i <= limit {
                if haystack[i] == needle[0] {
                    var matched = true
                    var j = 1
                    while j < nLen {
                        if haystack[i + j] != needle[j] {
                            matched = false
                            break
                        }
                        j += 1
                    }
                    if matched {
                        let leftOK = (i == 0) || !isLowerASCIIAlphaNum(haystack[i - 1])
                        let rightOK = (i + nLen == hLen) || !isLowerASCIIAlphaNum(haystack[i + nLen])
                        if leftOK && rightOK {
                            return true
                        }
                    }
                }
                i += 1
            }
            return false
        }
        return lowerText.contains(keyword)
    }

    private static func containsAny(_ lowerText: String, _ keywords: [String]) -> Bool {
        keywords.contains { containsKeyword(lowerText, keyword: $0) }
    }

    private static func containsTicketOrIssueReference(_ text: String) -> Bool {
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return ticketIssueRegexes.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }

    private static func stripPunctuationAndWhitespace(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func cachedRegex(for pattern: String) -> NSRegularExpression? {
        regexCacheLock.lock()
        if let existing = compiledRegexCache[pattern] {
            regexCacheLock.unlock()
            return existing
        }
        regexCacheLock.unlock()

        guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        regexCacheLock.lock()
        compiledRegexCache[pattern] = compiled
        regexCacheLock.unlock()
        return compiled
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> [String]? {
        guard let regex = cachedRegex(for: pattern) else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        var groups: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound {
                groups.append(nsText.substring(with: r))
            } else {
                groups.append("")
            }
        }
        return groups
    }
}
