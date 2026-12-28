import Foundation

/// Active task candidate read-only loaded from Memory Hub (`state/tasks.json` and `state/derived/YYYY-MM-DD.json`).
public struct MemoryHubTaskCandidate: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let project: String
    public let projectKey: String
    public let status: String
    public let nextStep: String?
    public let aliases: [String]
    public let updatedAt: String
    public let personalFocus: String?
    public let priority: String?
    public let sourceDay: String?
    public let dueDate: String?
    public let derivedKind: String?
    public let derivedDay: String?
    public let effectiveDateISO: String?

    public init(
        id: String,
        title: String,
        project: String = "",
        projectKey: String = "",
        status: String = "OPEN",
        nextStep: String? = nil,
        aliases: [String] = [],
        updatedAt: String = "",
        personalFocus: String? = nil,
        priority: String? = nil,
        sourceDay: String? = nil,
        dueDate: String? = nil,
        derivedKind: String? = nil,
        derivedDay: String? = nil,
        effectiveDateISO: String? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = MemoryHubContextLoader.sanitizeShortText(title, maxLength: 60)
        let cleanProject = MemoryHubContextLoader.sanitizeShortText(project, maxLength: 32)
        let cleanProjectKey = MemoryHubContextLoader.sanitizeShortText(projectKey, maxLength: 32)
        self.project = cleanProject.isEmpty ? cleanProjectKey : cleanProject
        self.projectKey = cleanProjectKey.isEmpty ? cleanProject : cleanProjectKey
        self.status = status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let ns = nextStep {
            let cleaned = MemoryHubContextLoader.sanitizeShortText(ns, maxLength: 80)
            self.nextStep = cleaned.isEmpty ? nil : cleaned
        } else {
            self.nextStep = nil
        }
        self.aliases = aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.updatedAt = updatedAt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFocus = personalFocus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.personalFocus = (cleanFocus?.isEmpty == false) ? cleanFocus : nil
        let cleanPriority = priority?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.priority = (cleanPriority?.isEmpty == false) ? cleanPriority : nil
        let cleanSourceDay = sourceDay?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceDay = (cleanSourceDay?.isEmpty == false) ? cleanSourceDay : nil
        let cleanDue = dueDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.dueDate = (cleanDue?.isEmpty == false) ? cleanDue : nil
        let cleanDerivedKind = derivedKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.derivedKind = (cleanDerivedKind?.isEmpty == false) ? cleanDerivedKind : nil
        let cleanDerivedDay = derivedDay?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.derivedDay = (cleanDerivedDay?.isEmpty == false) ? cleanDerivedDay : nil
        let cleanEffectiveISO = effectiveDateISO?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.effectiveDateISO = (cleanEffectiveISO?.isEmpty == false) ? cleanEffectiveISO : nil
    }

    public var isFromDerived: Bool {
        derivedKind != nil
    }

    /// Resolves the task's best recorded anchor date (`derivedDay -> sourceDay -> effectiveDateISO -> updatedAt`)
    /// so relative date expressions ("明天", "周三") resolve relative to when the task was recorded.
    public func resolvedAnchorDate(timeZone: TimeZone = .current) -> Date? {
        for raw in [derivedDay, sourceDay, effectiveDateISO, updatedAt] {
            guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            if let parsed = MemoryHubFreshness.parseFullDate(text, timeZone: timeZone) {
                return parsed
            }
        }
        return nil
    }

    /// Canonical `YYYY-MM-DD` day key for the task's resolved anchor date, if available.
    public func resolvedAnchorDayKey(timeZone: TimeZone = .current) -> String? {
        guard let anchor = resolvedAnchorDate(timeZone: timeZone) else { return nil }
        return MemoryHubFreshness.dayKey(for: anchor, timeZone: timeZone)
    }

    /// Compact <=12-char display tag suitable for FreeWindowNext UI & PetHUD.
    /// Truncates strictly at semantic word boundaries (Chinese/English via `CFStringTokenizer`)
    /// so titles like `"Agent 高打断用户个性化实验"` become `"Agent 高打断用户"` instead of `"Agent 高打断用户个"`.
    public func compactDisplayTag(maxLength: Int = 12) -> String {
        let candidateTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidateTitle.isEmpty {
            let abbreviated = Self.abbreviateAtSemanticBoundary(candidateTitle, maxLength: maxLength)
            if abbreviated.count >= 2 {
                return abbreviated
            }
        }
        let proj = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !proj.isEmpty {
            return Self.abbreviateAtSemanticBoundary(proj, maxLength: maxLength)
        }
        return String(id.prefix(maxLength))
    }

    private static let trailingConnectorTokens: Set<String> = [
        "与", "和", "的", "及", "或", "在", "对", "为", "中", "以", "把", "被", "让", "由", "向",
        "and", "or", "of", "for", "to", "in", "on", "with", "the", "a", "an",
    ]

    /// Abbreviates `raw` to at most `maxLength` characters along semantic word boundaries
    /// (preserving natural spacing between English/Chinese tokens and stripping dangling connectors).
    public static func abbreviateAtSemanticBoundary(_ raw: String, maxLength: Int = 12) -> String {
        let collapsed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        guard maxLength > 0 else { return "" }
        if collapsed.count <= maxLength {
            return collapsed
        }

        let nsText = collapsed as NSString
        let cfText = collapsed as CFString
        let fullRange = CFRange(location: 0, length: nsText.length)
        let locale = Locale(identifier: "zh_CN") as CFLocale

        var tokens: [(text: String, range: NSRange)] = []
        if let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            cfText,
            fullRange,
            kCFStringTokenizerUnitWord,
            locale
        ) {
            var tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            while tokenType != [] {
                let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if r.location != kCFNotFound, r.length > 0 {
                    let nsRange = NSRange(location: r.location, length: r.length)
                    let tokenText = nsText.substring(with: nsRange)
                    tokens.append((tokenText, nsRange))
                }
                tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            }
        }

        var selected: [(text: String, range: NSRange)] = []
        if !tokens.isEmpty {
            for token in tokens {
                let candidateEnd = token.range.location + token.range.length
                let candidateSlice = nsText.substring(to: candidateEnd)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if candidateSlice.count <= maxLength {
                    selected.append(token)
                } else {
                    break
                }
            }

            // Drop trailing dangling 1-word connectors (e.g. "与", "和", "的", "and") if we still have >=2 chars.
            while selected.count > 1,
                  let last = selected.last,
                  trailingConnectorTokens.contains(last.text.lowercased()) {
                selected.removeLast()
            }

            if let last = selected.last {
                let endLoc = last.range.location + last.range.length
                let assembled = nsText.substring(to: endLoc)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if assembled.count >= 2 && assembled.count <= maxLength {
                    return assembled
                }
            }
        }

        // Fallback when the very first token itself exceeds `maxLength` (e.g. a long CamelCase identifier).
        let hardClipped = String(collapsed.prefix(maxLength))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return hardClipped.isEmpty ? String(collapsed.prefix(maxLength)) : hardClipped
    }

    public func promptLine() -> String {
        var parts = [id]
        if !project.isEmpty {
            parts.append("[\(project)]")
        }
        parts.append(title)
        return parts.joined(separator: " ")
    }
}

public struct MemoryHubTaskMatch: Equatable {
    public let candidate: MemoryHubTaskCandidate
    public let score: Double
    public let reason: String

    public init(candidate: MemoryHubTaskCandidate, score: Double, reason: String) {
        self.candidate = candidate
        self.score = score
        self.reason = reason
    }
}

/// Freshness date parser and hard 14-day TTL gate shared by Memory Hub loader, recommender, and auto-tagger.
public enum MemoryHubFreshness {
    public static let defaultMaxAgeDays: Double = 14.0
    public static let defaultOverdueGraceDays: Double = 7.0

    private static let monthDayRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\d{1,2})-(\d{1,2})(?:\s+(\d{1,2}):(\d{2}))?$"#
    )
    private static let isoFormatterLock = NSLock()
    private static let sharedISOFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let sharedISOStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func dayKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public static func shortMonthDay(for isoDay: String?) -> String? {
        guard let iso = isoDay?.trimmingCharacters(in: .whitespacesAndNewlines), iso.count >= 10 else {
            return nil
        }
        let start = iso.index(iso.startIndex, offsetBy: 5)
        let end = iso.index(iso.startIndex, offsetBy: 10)
        return String(iso[start..<end])
    }

    /// Fast zero-formatter ASCII parser for `YYYY-MM-DD` and standard ISO-8601 `YYYY-MM-DD[T ]HH:MM:SS(.sss)?(Z|±HH:MM)`.
    private static func parseFastASCIIFullDate(_ trimmed: String, timeZone: TimeZone) -> Date? {
        let bytes = Array(trimmed.utf8)
        let n = bytes.count
        guard n >= 10 else { return nil }
        guard bytes[4] == 45, bytes[7] == 45 else { return nil } // '-'

        @inline(__always)
        func parseDigits(_ start: Int, _ len: Int) -> Int? {
            guard start + len <= n else { return nil }
            var val = 0
            for i in start..<(start + len) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                val = val * 10 + Int(b - 48)
            }
            return val
        }

        guard let year = parseDigits(0, 4), year >= 2000 && year <= 2099,
              let month = parseDigits(5, 2), (1...12).contains(month),
              let day = parseDigits(8, 2), (1...31).contains(day) else {
            return nil
        }

        func makeCalendarDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, tz: TimeZone) -> Date? {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            var comps = DateComponents()
            comps.calendar = cal
            comps.timeZone = tz
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            comps.second = second
            guard let date = cal.date(from: comps) else { return nil }
            guard cal.component(.month, from: date) == month,
                  cal.component(.day, from: date) == day else {
                return nil
            }
            return date
        }

        // Pure YYYY-MM-DD
        if n == 10 {
            return makeCalendarDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0, tz: timeZone)
        }

        let sep = bytes[10]
        guard sep == 84 || sep == 116 || sep == 32 else { // 'T', 't', ' '
            return nil
        }

        // Full ISO datetime: YYYY-MM-DDTHH:MM:SS(.frac)?(Z|±HH:MM|±HHMM)
        if n >= 19, bytes[13] == 58, bytes[16] == 58,
           let hour = parseDigits(11, 2), (0...23).contains(hour),
           let minute = parseDigits(14, 2), (0...59).contains(minute),
           let second = parseDigits(17, 2), (0...60).contains(second) {
            var idx = 19
            var fracSeconds: Double = 0.0
            if idx < n, bytes[idx] == 46 { // '.'
                idx += 1
                var scale = 0.1
                while idx < n, bytes[idx] >= 48 && bytes[idx] <= 57 {
                    fracSeconds += Double(bytes[idx] - 48) * scale
                    scale *= 0.1
                    idx += 1
                }
            }
            if idx < n {
                let tzChar = bytes[idx]
                if tzChar == 90 || tzChar == 122 { // 'Z' or 'z'
                    if idx + 1 == n,
                       let base = makeCalendarDate(year: year, month: month, day: day, hour: hour, minute: minute, second: min(59, second), tz: TimeZone(secondsFromGMT: 0)!) {
                        return base.addingTimeInterval(fracSeconds)
                    }
                } else if tzChar == 43 || tzChar == 45 { // '+' or '-'
                    let sign = (tzChar == 43) ? 1 : -1
                    let rem = n - (idx + 1)
                    var tzH: Int?
                    var tzM: Int?
                    if rem == 5, bytes[idx + 3] == 58 { // ±HH:MM
                        tzH = parseDigits(idx + 1, 2)
                        tzM = parseDigits(idx + 4, 2)
                    } else if rem == 4 { // ±HHMM
                        tzH = parseDigits(idx + 1, 2)
                        tzM = parseDigits(idx + 3, 2)
                    }
                    if let h = tzH, let m = tzM, (0...23).contains(h), (0...59).contains(m),
                       let tz = TimeZone(secondsFromGMT: sign * (h * 3600 + m * 60)),
                       let base = makeCalendarDate(year: year, month: month, day: day, hour: hour, minute: minute, second: min(59, second), tz: tz) {
                        return base.addingTimeInterval(fracSeconds)
                    }
                }
            } else {
                // Local datetime without timezone suffix -> fall back to date prefix matching original behavior
                return makeCalendarDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0, tz: timeZone)
            }
        }

        // Fallback for `YYYY-MM-DD <anything>` matching original regex prefix behavior
        return makeCalendarDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0, tz: timeZone)
    }

    /// Parses full ISO-8601 datetime or `YYYY-MM-DD` only. Explicitly rejects `"未定"`, pure `"HH:MM"`, or `"下周"`.
    public static func parseFullDate(_ raw: String?, timeZone: TimeZone = .current) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let fast = parseFastASCIIFullDate(trimmed, timeZone: timeZone) {
            return fast
        }
        if trimmed.contains("T") {
            isoFormatterLock.lock()
            defer { isoFormatterLock.unlock() }
            if let d = sharedISOFractional.date(from: trimmed) { return d }
            if let d = sharedISOStandard.date(from: trimmed) { return d }
        }
        return nil
    }

    /// Parses `MM-DD` or `MM-DD HH:MM` (e.g. `"11-30"`, `"11-25 12:02"`) anchored to `anchorDate`'s year
    /// (falling back to `referenceDate`'s year, rolling back 1 year across Dec->Jan boundary if >30d in future).
    /// Explicitly rejects pure `"HH:MM"` (such as `"12:18"`) and non-date strings (such as `"未定"`).
    public static func parseMonthDay(
        _ raw: String?,
        anchorDate: Date?,
        referenceDate: Date,
        allowFutureRollForward: Bool = false,
        timeZone: TimeZone = .current
    ) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.contains("-") else {
            return nil
        }
        guard let regex = monthDayRegex,
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
              let mr = Range(match.range(at: 1), in: trimmed),
              let dr = Range(match.range(at: 2), in: trimmed),
              let month = Int(trimmed[mr]),
              let day = Int(trimmed[dr]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }

        var hour = 0
        var minute = 0
        if match.range(at: 3).location != NSNotFound,
           match.range(at: 4).location != NSNotFound,
           let hr = Range(match.range(at: 3), in: trimmed),
           let minr = Range(match.range(at: 4), in: trimmed),
           let h = Int(trimmed[hr]),
           let m = Int(trimmed[minr]),
           (0...23).contains(h),
           (0...59).contains(m) {
            hour = h
            minute = m
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let baseDate = anchorDate ?? referenceDate
        var year = cal.component(.year, from: baseDate)

        func buildDate(year y: Int) -> Date? {
            var comps = DateComponents()
            comps.calendar = cal
            comps.timeZone = timeZone
            comps.year = y
            comps.month = month
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            guard let candidate = cal.date(from: comps) else { return nil }
            // Verify strict month/day match (reject Feb 30 etc.)
            guard cal.component(.month, from: candidate) == month,
                  cal.component(.day, from: candidate) == day else {
                return nil
            }
            return candidate
        }

        guard var candidate = buildDate(year: year) else { return nil }
        if allowFutureRollForward {
            // For due dates like Dec task with due "01-07", roll forward to next year if >180d before anchor
            if let anchor = anchorDate, anchor.timeIntervalSince(candidate) > 180.0 * 86400.0 {
                if let nextYear = buildDate(year: year + 1) {
                    candidate = nextYear
                }
            }
        } else {
            // For updated_at, avoid accidentally interpreting last year's Dec date as next Dec
            if candidate.timeIntervalSince(referenceDate) > 30.0 * 86400.0 {
                year -= 1
                if let prevYear = buildDate(year: year) {
                    candidate = prevYear
                }
            }
        }
        return candidate
    }

    /// Resolves authoritative freshness date preferring standard `source_day`/`first_seen` (`YYYY-MM-DD`)
    /// and full ISO `updated_at`, plus `MM-DD` `updated_at` anchored to `source_day`/`first_seen`/`referenceDate`.
    public static func resolveEffectiveDate(
        updatedAt: String?,
        sourceDay: String?,
        firstSeen: String? = nil,
        derivedDay: String? = nil,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Date? {
        let derivedDate = parseFullDate(derivedDay, timeZone: timeZone)
        let sourceDate = parseFullDate(sourceDay, timeZone: timeZone)
        let firstDate = parseFullDate(firstSeen, timeZone: timeZone)
        let anchor = derivedDate ?? sourceDate ?? firstDate

        let fullUpdated = parseFullDate(updatedAt, timeZone: timeZone)
        let monthDayUpdated = (fullUpdated == nil)
            ? parseMonthDay(updatedAt, anchorDate: anchor, referenceDate: referenceDate, allowFutureRollForward: false, timeZone: timeZone)
            : nil
        var parsedUpdated = fullUpdated ?? monthDayUpdated

        // Reject absurd future timestamps (>2 days ahead of referenceDate) in favor of anchor date
        if let u = parsedUpdated, u.timeIntervalSince(referenceDate) > 2.0 * 86400.0 {
            parsedUpdated = nil
        }

        let candidates = [derivedDate, parsedUpdated, sourceDate, firstDate].compactMap { $0 }
        return candidates.max()
    }

    public static func resolveDueDate(
        rawDue: String?,
        anchorDate: Date?,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Date? {
        if let full = parseFullDate(rawDue, timeZone: timeZone) {
            return full
        }
        return parseMonthDay(
            rawDue,
            anchorDate: anchorDate,
            referenceDate: referenceDate,
            allowFutureRollForward: true,
            timeZone: timeZone
        )
    }

    /// Hard freshness gate:
    /// 1. Effective date must exist and be <= `maxAgeDays` (default 14 days) old.
    /// 2. If `dueDate` exists and is overdue by > `overdueGraceDays` (default 7 days) with no update after `dueDate`
    ///    (and not refreshed within 7 days), reject as stale zombie task.
    public static func isFresh(
        effectiveDate: Date?,
        dueDate: Date?,
        referenceDate: Date = Date(),
        maxAgeDays: Double = defaultMaxAgeDays,
        overdueGraceDays: Double = defaultOverdueGraceDays
    ) -> Bool {
        guard let effectiveDate else { return false }
        let ageDays = max(0, referenceDate.timeIntervalSince(effectiveDate) / 86400.0)
        if ageDays > maxAgeDays {
            return false
        }
        if let dueDate {
            let overdueDays = referenceDate.timeIntervalSince(dueDate) / 86400.0
            if overdueDays > overdueGraceDays && effectiveDate <= dueDate.addingTimeInterval(86400.0) {
                return false
            }
        }
        return true
    }

    public static func isFresh(
        candidate: MemoryHubTaskCandidate,
        referenceDate: Date = Date(),
        maxAgeDays: Double = defaultMaxAgeDays,
        overdueGraceDays: Double = defaultOverdueGraceDays,
        timeZone: TimeZone = .current
    ) -> Bool {
        let effective = resolveEffectiveDate(
            updatedAt: candidate.effectiveDateISO ?? candidate.updatedAt,
            sourceDay: candidate.sourceDay,
            firstSeen: nil,
            derivedDay: candidate.derivedDay,
            referenceDate: referenceDate,
            timeZone: timeZone
        )
        let due = resolveDueDate(
            rawDue: candidate.dueDate,
            anchorDate: effective,
            referenceDate: referenceDate,
            timeZone: timeZone
        )
        return isFresh(
            effectiveDate: effective,
            dueDate: due,
            referenceDate: referenceDate,
            maxAgeDays: maxAgeDays,
            overdueGraceDays: overdueGraceDays
        )
    }
}

/// Strictly read-only loader for Memory Hub's `state/derived/YYYY-MM-DD.json` daily synthesis files.
/// Scans recent days in reverse order, skipping weekend / insufficient_evidence empty shells,
/// and extracts `priorities`, `candidates`, `blockers`, and `task_observations`.
public final class MemoryHubDerivedLoader {
    public let derivedDirectoryURL: URL
    public let timeZone: TimeZone

    public init(derivedDirectoryURL: URL, timeZone: TimeZone = .current) {
        self.derivedDirectoryURL = derivedDirectoryURL
        self.timeZone = timeZone
    }

    public struct TaskMetadataEntry {
        public let id: String
        public let title: String
        public let project: String
        public let projectKey: String
        public let status: String
        public let aliases: [String]
        public let personalFocus: String?
        public let isFreshInTasksFile: Bool
        public let isClosedOrExcluded: Bool
    }

    public func loadRecentCandidates(
        referenceDate: Date = Date(),
        lookbackDays: Int = 7,
        maxWorkdays: Int = 2,
        taskMetadataIndex: [String: TaskMetadataEntry] = [:],
        excludedResolver: ((String, String) -> Bool)? = nil
    ) -> [MemoryHubTaskCandidate] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: derivedDirectoryURL.path) else {
            return []
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let days = max(1, min(14, lookbackDays))

        var results: [MemoryHubTaskCandidate] = []
        var seenIDs: Set<String> = []
        var seenNormTitles: Set<String> = []
        var validDaysLoaded = 0

        for offset in 0..<days {
            guard let dayDate = cal.date(byAdding: .day, value: -offset, to: referenceDate) else { continue }
            let dayKey = MemoryHubFreshness.dayKey(for: dayDate, timeZone: timeZone)
            let fileURL = derivedDirectoryURL.appendingPathComponent("\(dayKey).json")
            guard fm.isReadableFile(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let reasoning = ((root["reasoning_effort"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if reasoning == "insufficient_evidence" {
                continue
            }
            guard let resultObj = root["result"] as? [String: Any] else {
                continue
            }

            let priorities = (resultObj["priorities"] as? [[String: Any]]) ?? []
            let candidatesArr = (resultObj["candidates"] as? [[String: Any]]) ?? []
            let blockers = (resultObj["blockers"] as? [[String: Any]]) ?? []
            let observations = (resultObj["task_observations"] as? [[String: Any]]) ?? []

            if priorities.isEmpty && candidatesArr.isEmpty && blockers.isEmpty && observations.isEmpty {
                continue
            }

            // Build observation lookup by task_id for enriching priorities without duplicating
            var obsByTaskID: [String: String] = [:]
            for obs in observations {
                let tid = ((obs["task_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let text = ((obs["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !tid.isEmpty && !text.isEmpty && obsByTaskID[tid] == nil {
                    obsByTaskID[tid] = text
                }
            }

            var addedThisDay = 0

            // 1. Priorities (0-3 personal focus tasks selected by daily model)
            for item in priorities {
                let tid = ((item["task_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tid.isEmpty, !seenIDs.contains(tid) else { continue }
                let meta = taskMetadataIndex[tid]
                if meta?.isClosedOrExcluded == true { continue }

                let nextStepRaw = ((item["next_step"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let whyRaw = ((item["why"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let obsRaw = obsByTaskID[tid] ?? ""

                let displayTitle = Self.resolveDerivedTaskTitle(
                    taskID: tid,
                    meta: meta,
                    nextStep: nextStepRaw,
                    observation: obsRaw,
                    why: whyRaw
                )
                guard !displayTitle.isEmpty else { continue }
                if excludedResolver?(tid, displayTitle) == true { continue }

                let normTitle = MemoryHubTaskMatcher.normalize(displayTitle)
                guard seenIDs.insert(tid).inserted else { continue }
                if !normTitle.isEmpty { seenNormTitles.insert(normTitle) }

                let combinedNextStep = !nextStepRaw.isEmpty ? nextStepRaw : (!obsRaw.isEmpty ? obsRaw : (whyRaw.isEmpty ? nil : whyRaw))
                results.append(
                    MemoryHubTaskCandidate(
                        id: tid,
                        title: displayTitle,
                        project: meta?.project ?? "",
                        projectKey: meta?.projectKey ?? "",
                        status: "OPEN",
                        nextStep: combinedNextStep,
                        aliases: meta?.aliases ?? [],
                        updatedAt: dayKey,
                        personalFocus: "priority",
                        priority: "P0",
                        sourceDay: dayKey,
                        dueDate: nil,
                        derivedKind: "priority",
                        derivedDay: dayKey,
                        effectiveDateISO: dayKey
                    )
                )
                addedThisDay += 1
            }

            // 2. Candidates (fresh emerging action items)
            for item in candidatesArr {
                let rawTitle = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTitle.isEmpty else { continue }
                let normTitle = MemoryHubTaskMatcher.normalize(rawTitle)
                guard !normTitle.isEmpty, !seenNormTitles.contains(normTitle) else { continue }
                let cid = "derived-cand:\(String(normTitle.prefix(24)))"
                guard !seenIDs.contains(cid) else { continue }
                if excludedResolver?(cid, rawTitle) == true { continue }

                seenIDs.insert(cid)
                seenNormTitles.insert(normTitle)
                let nextStepRaw = ((item["next_step"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(
                    MemoryHubTaskCandidate(
                        id: cid,
                        title: rawTitle,
                        project: "",
                        projectKey: "",
                        status: "OPEN",
                        nextStep: nextStepRaw.isEmpty ? nil : nextStepRaw,
                        aliases: [rawTitle],
                        updatedAt: dayKey,
                        personalFocus: nil,
                        priority: "P1",
                        sourceDay: dayKey,
                        dueDate: nil,
                        derivedKind: "candidate",
                        derivedDay: dayKey,
                        effectiveDateISO: dayKey
                    )
                )
                addedThisDay += 1
            }

            // 3. Blockers (active bottlenecks needing follow-up)
            for item in blockers {
                let rawText = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawText.isEmpty else { continue }
                let shortTitle = Self.extractLeadClause(from: rawText, maxLength: 28)
                let normTitle = MemoryHubTaskMatcher.normalize(shortTitle)
                guard normTitle.count >= 3, !seenNormTitles.contains(normTitle) else { continue }
                let bid = "derived-blocker:\(String(normTitle.prefix(24)))"
                guard !seenIDs.contains(bid) else { continue }
                if excludedResolver?(bid, shortTitle) == true { continue }

                seenIDs.insert(bid)
                seenNormTitles.insert(normTitle)
                let nextHint = (rawText != shortTitle) ? rawText : nil
                results.append(
                    MemoryHubTaskCandidate(
                        id: bid,
                        title: shortTitle,
                        project: "",
                        projectKey: "",
                        status: "BLOCKED",
                        nextStep: nextHint,
                        aliases: [shortTitle],
                        updatedAt: dayKey,
                        personalFocus: nil,
                        priority: "P1",
                        sourceDay: dayKey,
                        dueDate: nil,
                        derivedKind: "blocker",
                        derivedDay: dayKey,
                        effectiveDateISO: dayKey
                    )
                )
                addedThisDay += 1
            }

            // 4. Task observations not already surfaced in priorities
            for obs in observations {
                let tid = ((obs["task_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let text = ((obs["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tid.isEmpty, !text.isEmpty, !seenIDs.contains(tid) else { continue }
                let meta = taskMetadataIndex[tid]
                if meta?.isClosedOrExcluded == true { continue }

                let displayTitle = Self.resolveDerivedTaskTitle(
                    taskID: tid,
                    meta: meta,
                    nextStep: "",
                    observation: text,
                    why: ""
                )
                guard !displayTitle.isEmpty else { continue }
                if excludedResolver?(tid, displayTitle) == true { continue }

                let normTitle = MemoryHubTaskMatcher.normalize(displayTitle)
                guard seenIDs.insert(tid).inserted else { continue }
                if !normTitle.isEmpty { seenNormTitles.insert(normTitle) }

                results.append(
                    MemoryHubTaskCandidate(
                        id: tid,
                        title: displayTitle,
                        project: meta?.project ?? "",
                        projectKey: meta?.projectKey ?? "",
                        status: "OPEN",
                        nextStep: text,
                        aliases: meta?.aliases ?? [],
                        updatedAt: dayKey,
                        personalFocus: meta?.personalFocus,
                        priority: "P2",
                        sourceDay: dayKey,
                        dueDate: nil,
                        derivedKind: "observation",
                        derivedDay: dayKey,
                        effectiveDateISO: dayKey
                    )
                )
                addedThisDay += 1
            }

            if addedThisDay > 0 {
                validDaysLoaded += 1
                // Primary latest valid workday is enough once we have >= 4 fresh candidates;
                // otherwise allow pulling one earlier workday within the 7-day window.
                if results.count >= 4 || validDaysLoaded >= maxWorkdays {
                    break
                }
            }
        }

        return results
    }

    private static func resolveDerivedTaskTitle(
        taskID: String,
        meta: TaskMetadataEntry?,
        nextStep: String,
        observation: String,
        why: String
    ) -> String {
        // When tasks.json entry itself is fresh (<=14d) and doesn't carry a stale date marker, use its canonical title.
        if let meta, !meta.title.isEmpty, meta.isFreshInTasksFile {
            return meta.title
        }
        // When tasks.json title is stale (>14d frozen snapshot like "合版班车 1202 ..."), derive a fresh concise headline
        // from the latest derived next_step / observation so users see today's real action rather than an old date.
        if !nextStep.isEmpty {
            let lead = extractLeadClause(from: nextStep, maxLength: 30)
            if lead.count >= 4 {
                return lead
            }
        }
        if !observation.isEmpty {
            let lead = extractLeadClause(from: observation, maxLength: 30)
            if lead.count >= 4 {
                return lead
            }
        }
        if let meta, !meta.title.isEmpty {
            return meta.title
        }
        if !why.isEmpty {
            return extractLeadClause(from: why, maxLength: 30)
        }
        return taskID
    }

    static func extractLeadClause(from raw: String, maxLength: Int = 28) -> String {
        let cleaned = MemoryHubContextLoader.sanitizeShortText(raw, maxLength: 100)
        guard !cleaned.isEmpty else { return "" }
        let delimiters = ["；", ";", "。", "\n", "，", ","]
        for delim in delimiters {
            if let r = cleaned.range(of: delim) {
                let head = String(cleaned[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if head.count >= 4 && head.count <= maxLength {
                    return head
                }
            }
        }
        if cleaned.count <= maxLength {
            return cleaned
        }
        return MemoryHubTaskCandidate.abbreviateAtSemanticBoundary(cleaned, maxLength: maxLength)
    }
}

/// Strictly read-only loader for Memory Hub's local `state/tasks.json`, `state/derived/YYYY-MM-DD.json`, and optional `task_rules.json`.
/// Never writes to Memory Hub; silently returns an empty array on missing file, permission denial, or malformed JSON.
public final class MemoryHubContextLoader {
    public static let tasksPathEnvKey = "FREEWINDOW_MEMORY_HUB_TASKS_PATH"
    public static let defaultLimit = 30

    private static let terminalStatuses: Set<String> = [
        "CLOSED", "CANCELLED", "CANCELED", "COMPLETED", "ARCHIVED", "DONE"
    ]

    public static var defaultTasksFileURL: URL {
        if let envPath = ProcessInfo.processInfo.environment[tasksPathEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return URL(fileURLWithPath: (envPath as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MemoryHub/state/tasks.json")
    }

    public let tasksFileURL: URL
    private let derivedDirectoryURL: URL?
    private let rulesFileURLs: [URL]?
    private let timeZone: TimeZone

    private struct ActiveTasksCacheKey: Equatable {
        let dayKey: String
        let limit: Int
        let maxAgeDays: Double
        let includeDerived: Bool
        let tasksSignature: String
        let derivedSignature: String
        let rulesSignature: String
    }

    private let cacheLock = NSLock()
    private var cachedKey: ActiveTasksCacheKey?
    private var cachedTasks: [MemoryHubTaskCandidate] = []

    public init(
        tasksFileURL: URL = defaultTasksFileURL,
        derivedDirectoryURL: URL? = nil,
        rulesFileURLs: [URL]? = nil,
        timeZone: TimeZone = .current
    ) {
        self.tasksFileURL = tasksFileURL
        self.derivedDirectoryURL = derivedDirectoryURL
        self.rulesFileURLs = rulesFileURLs
        self.timeZone = timeZone
    }

    public func invalidateCache() {
        cacheLock.lock()
        cachedKey = nil
        cachedTasks = []
        cacheLock.unlock()
    }

    /// Returns the most recently loaded active tasks from memory without touching disk.
    public func cachedActiveTasksSnapshot() -> [MemoryHubTaskCandidate]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedKey != nil ? cachedTasks : nil
    }

    private static func fileSignature(for url: URL) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }

    private func buildCacheKey(
        dayKey: String,
        effectiveRefDate: Date,
        limit: Int,
        maxAgeDays: Double,
        includeDerived: Bool
    ) -> ActiveTasksCacheKey {
        let tasksSig = Self.fileSignature(for: tasksFileURL)
        let rulesSig = discoveredRulesURLs().map { Self.fileSignature(for: $0) }.joined(separator: "|")
        let derivedSig: String
        if includeDerived {
            let dir = resolvedDerivedDirectoryURL()
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            var parts: [String] = [Self.fileSignature(for: dir)]
            for offset in 0..<7 {
                guard let d = cal.date(byAdding: .day, value: -offset, to: effectiveRefDate) else { continue }
                let dk = MemoryHubFreshness.dayKey(for: d, timeZone: timeZone)
                let f = dir.appendingPathComponent("\(dk).json")
                let sig = Self.fileSignature(for: f)
                if sig != "missing" {
                    parts.append("\(dk)=\(sig)")
                }
            }
            derivedSig = parts.joined(separator: "|")
        } else {
            derivedSig = "off"
        }
        return ActiveTasksCacheKey(
            dayKey: dayKey,
            limit: limit,
            maxAgeDays: maxAgeDays,
            includeDerived: includeDerived,
            tasksSignature: tasksSig,
            derivedSignature: derivedSig,
            rulesSignature: rulesSig
        )
    }

    private func resolvedDerivedDirectoryURL() -> URL {
        if let explicit = derivedDirectoryURL {
            return explicit
        }
        return tasksFileURL.deletingLastPathComponent().appendingPathComponent("derived", isDirectory: true)
    }

    /// Loads fresh active Memory Hub tasks (hard 14-day TTL) merged with recent `state/derived/YYYY-MM-DD.json`
    /// synthesis items (`priorities`, `candidates`, `blockers`, `task_observations`).
    public func loadActiveTasks(
        limit: Int = defaultLimit,
        referenceDay: String? = nil,
        referenceDate: Date? = nil,
        maxAgeDays: Double = MemoryHubFreshness.defaultMaxAgeDays,
        includeDerived: Bool = true
    ) -> [MemoryHubTaskCandidate] {
        guard limit > 0 else { return [] }

        let effectiveRefDate: Date
        if let explicitDate = referenceDate {
            effectiveRefDate = explicitDate
        } else if let refDay = referenceDay,
                  let parsedDay = MemoryHubFreshness.parseFullDate(refDay, timeZone: timeZone) {
            effectiveRefDate = parsedDay.addingTimeInterval(23 * 3600 + 59 * 60)
        } else {
            effectiveRefDate = Date()
        }
        let dayKey = referenceDay ?? MemoryHubFreshness.dayKey(for: effectiveRefDate, timeZone: timeZone)
        let cacheKey = buildCacheKey(
            dayKey: dayKey,
            effectiveRefDate: effectiveRefDate,
            limit: limit,
            maxAgeDays: maxAgeDays,
            includeDerived: includeDerived
        )
        cacheLock.lock()
        if cachedKey == cacheKey {
            let hit = cachedTasks
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let focusRules = loadFocusRules(referenceDay: dayKey)

        var freshTasksByID: [String: MemoryHubTaskCandidate] = [:]
        var metadataIndex: [String: MemoryHubDerivedLoader.TaskMetadataEntry] = [:]

        if FileManager.default.isReadableFile(atPath: tasksFileURL.path),
           let data = try? Data(contentsOf: tasksFileURL),
           let rawRoot = try? JSONSerialization.jsonObject(with: data) {
            var rawItems: [(key: String, dict: [String: Any])] = []
            if let dict = rawRoot as? [String: Any] {
                for (k, v) in dict {
                    if let item = v as? [String: Any] {
                        rawItems.append((k, item))
                    }
                }
            } else if let arr = rawRoot as? [[String: Any]] {
                for item in arr {
                    let k = (item["id"] as? String) ?? ""
                    rawItems.append((k, item))
                }
            }

            for (mapKey, item) in rawItems {
                let taskID = ((item["id"] as? String) ?? mapKey).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !taskID.isEmpty, !rawTitle.isEmpty else { continue }

                let status = ((item["status"] as? String) ?? "OPEN").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let hasClosedOn = (item["closed_on"] as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
                let inlineFocus = (item["personal_focus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let ruleFocus = Self.resolveFocusStatus(taskID: taskID, title: rawTitle, rules: focusRules)
                let effectiveFocus = (inlineFocus?.isEmpty == false) ? inlineFocus : ruleFocus
                let isClosedOrExcluded = Self.terminalStatuses.contains(status) || hasClosedOn || effectiveFocus == "excluded"

                let projectKey = (item["project"] as? String) ?? ""
                let projectLabel = (item["project_label"] as? String) ?? ""
                let displayProject = projectLabel.isEmpty ? projectKey : projectLabel
                let nextStep = item["next_step"] as? String
                let aliases = (item["aliases"] as? [Any])?.compactMap { $0 as? String } ?? []
                let rawUpdatedAt = (item["updated_at"] as? String) ?? ""
                let rawSourceDay = (item["source_day"] as? String) ?? ""
                let rawFirstSeen = (item["first_seen"] as? String) ?? ""
                let rawDue = (item["due_date"] as? String) ?? (item["due"] as? String) ?? (item["due_on"] as? String) ?? ""
                let priority = (item["priority"] as? String)

                let effectiveDate = MemoryHubFreshness.resolveEffectiveDate(
                    updatedAt: rawUpdatedAt,
                    sourceDay: rawSourceDay,
                    firstSeen: rawFirstSeen,
                    derivedDay: nil,
                    referenceDate: effectiveRefDate,
                    timeZone: timeZone
                )
                let dueDate = MemoryHubFreshness.resolveDueDate(
                    rawDue: rawDue,
                    anchorDate: effectiveDate,
                    referenceDate: effectiveRefDate,
                    timeZone: timeZone
                )
                let isFresh = MemoryHubFreshness.isFresh(
                    effectiveDate: effectiveDate,
                    dueDate: dueDate,
                    referenceDate: effectiveRefDate,
                    maxAgeDays: maxAgeDays
                )

                metadataIndex[taskID] = MemoryHubDerivedLoader.TaskMetadataEntry(
                    id: taskID,
                    title: rawTitle,
                    project: displayProject,
                    projectKey: projectKey,
                    status: status,
                    aliases: aliases,
                    personalFocus: effectiveFocus,
                    isFreshInTasksFile: isFresh,
                    isClosedOrExcluded: isClosedOrExcluded
                )

                guard !isClosedOrExcluded, isFresh, let effectiveDate else {
                    continue
                }

                let isoDay = MemoryHubFreshness.dayKey(for: effectiveDate, timeZone: timeZone)
                let canonicalUpdatedAt: String
                if MemoryHubFreshness.parseFullDate(rawUpdatedAt, timeZone: timeZone) != nil {
                    canonicalUpdatedAt = rawUpdatedAt
                } else {
                    canonicalUpdatedAt = isoDay
                }

                freshTasksByID[taskID] = MemoryHubTaskCandidate(
                    id: taskID,
                    title: rawTitle,
                    project: displayProject,
                    projectKey: projectKey,
                    status: status,
                    nextStep: nextStep,
                    aliases: aliases,
                    updatedAt: canonicalUpdatedAt,
                    personalFocus: effectiveFocus,
                    priority: priority,
                    sourceDay: rawSourceDay.isEmpty ? isoDay : rawSourceDay,
                    dueDate: rawDue.isEmpty ? nil : rawDue,
                    derivedKind: nil,
                    derivedDay: nil,
                    effectiveDateISO: isoDay
                )
            }
        }

        var merged: [MemoryHubTaskCandidate] = []
        var mergedIDs: Set<String> = []

        // Prefer recent derived synthesis items (within 7d) and merge with fresh tasks.json entries
        if includeDerived {
            let derivedLoader = MemoryHubDerivedLoader(
                derivedDirectoryURL: resolvedDerivedDirectoryURL(),
                timeZone: timeZone
            )
            let derivedItems = derivedLoader.loadRecentCandidates(
                referenceDate: effectiveRefDate,
                lookbackDays: 7,
                maxWorkdays: 2,
                taskMetadataIndex: metadataIndex,
                excludedResolver: { tid, title in
                    Self.resolveFocusStatus(taskID: tid, title: title, rules: focusRules) == "excluded"
                }
            )
            for dItem in derivedItems {
                if let existing = freshTasksByID[dItem.id] {
                    // Combine fresh tasks.json metadata with latest derived next_step/kind
                    let newerISO = max(existing.effectiveDateISO ?? "", dItem.effectiveDateISO ?? "")
                    let combined = MemoryHubTaskCandidate(
                        id: existing.id,
                        title: existing.title,
                        project: existing.project,
                        projectKey: existing.projectKey,
                        status: existing.status,
                        nextStep: dItem.nextStep ?? existing.nextStep,
                        aliases: Array(Set(existing.aliases + dItem.aliases)).sorted(),
                        updatedAt: newerISO.isEmpty ? existing.updatedAt : newerISO,
                        personalFocus: existing.personalFocus ?? dItem.personalFocus,
                        priority: existing.priority ?? dItem.priority,
                        sourceDay: newerISO.isEmpty ? existing.sourceDay : newerISO,
                        dueDate: existing.dueDate,
                        derivedKind: dItem.derivedKind,
                        derivedDay: dItem.derivedDay,
                        effectiveDateISO: newerISO.isEmpty ? existing.effectiveDateISO : newerISO
                    )
                    merged.append(combined)
                    mergedIDs.insert(existing.id)
                } else {
                    merged.append(dItem)
                    mergedIDs.insert(dItem.id)
                }
            }
        }

        for (tid, freshTask) in freshTasksByID where !mergedIDs.contains(tid) {
            merged.append(freshTask)
            mergedIDs.insert(tid)
        }

        merged.sort { lhs, rhs in
            let lPriority = (lhs.personalFocus == "priority" || lhs.derivedKind == "priority") ? 1 : 0
            let rPriority = (rhs.personalFocus == "priority" || rhs.derivedKind == "priority") ? 1 : 0
            if lPriority != rPriority { return lPriority > rPriority }
            let lDate = lhs.effectiveDateISO ?? ""
            let rDate = rhs.effectiveDateISO ?? ""
            if lDate != rDate { return lDate > rDate }
            let lBlocked = (lhs.status == "BLOCKED") ? 1 : 0
            let rBlocked = (rhs.status == "BLOCKED") ? 1 : 0
            if lBlocked != rBlocked { return lBlocked > rBlocked }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }

        let result = Array(merged.prefix(limit))
        cacheLock.lock()
        cachedKey = cacheKey
        cachedTasks = result
        cacheLock.unlock()
        return result
    }

    public static func sanitizeShortText(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        let redacted = BreakContextSanitizer.redactSensitivePatterns(collapsed)
        if redacted.count <= maxLength {
            return redacted
        }
        return BreakContextSanitizer.truncate(redacted, maxLength: maxLength)
    }

    // MARK: - Focus rules (read-only mirror of MemoryHub task_rules.json)

    private struct FocusRule {
        let status: String
        let ids: Set<String>
        let matchTerms: [String]
        let effectiveOn: String
        let expiresOn: String
    }

    private func discoveredRulesURLs() -> [URL] {
        if let explicit = rulesFileURLs {
            return explicit
        }
        // Standard MemoryHub layout: <root>/state/tasks.json
        let stateDir = tasksFileURL.deletingLastPathComponent()
        let rootDir = stateDir.deletingLastPathComponent()
        return [
            rootDir.appendingPathComponent("app/memory_hub/task_rules.json"),
            rootDir.appendingPathComponent("config/task-rules.json"),
        ]
    }

    private func loadFocusRules(referenceDay: String) -> [FocusRule] {
        var rules: [FocusRule] = []
        for url in discoveredRulesURLs() {
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let focusArr = obj["focus"] as? [[String: Any]] else {
                continue
            }
            for row in focusArr {
                guard let rawStatus = row["status"] as? String else { continue }
                let status = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !status.isEmpty else { continue }
                let eff = (row["effective_on"] as? String) ?? ""
                let exp = (row["expires_on"] as? String) ?? "9999-12-31"
                if !eff.isEmpty && referenceDay < eff { continue }
                if !exp.isEmpty && referenceDay > exp { continue }
                let ids = Set((row["ids"] as? [Any])?.compactMap { $0 as? String } ?? [])
                let matchTerms = ((row["match"] as? [Any])?.compactMap { $0 as? String } ?? [])
                    .map { MemoryHubTaskMatcher.normalize($0) }
                    .filter { !$0.isEmpty }
                rules.append(FocusRule(status: status, ids: ids, matchTerms: matchTerms, effectiveOn: eff, expiresOn: exp))
            }
        }
        return rules
    }

    private static func resolveFocusStatus(taskID: String, title: String, rules: [FocusRule]) -> String? {
        guard !rules.isEmpty else { return nil }
        let normTitle = MemoryHubTaskMatcher.normalize(title)
        for rule in rules.reversed() {
            if rule.ids.contains(taskID) {
                return rule.status
            }
            if !normTitle.isEmpty && rule.matchTerms.contains(where: { normTitle.contains($0) }) {
                return rule.status
            }
        }
        return nil
    }
}

/// Deterministic local matcher mapping sanitized work-segment signals to Memory Hub canonical tasks.
public enum MemoryHubTaskMatcher {
    private static let genericSignalStopWords: Set<String> = [
        "cursor", "windsurf", "xcode", "code", "chrome", "safari", "terminal", "iterm",
        "chatgpt", "grokbuild", "grok", "claude", "codex", "perplexity",
        "work", "task", "issue", "project", "doc", "docs", "test", "tests",
        "main", "index", "readme", "config", "json", "swift", "python",
        "文档", "任务", "项目", "问题", "测试", "评审", "开发", "调试", "讨论", "常规专注",
    ]

    public static func normalize(_ raw: String) -> String {
        raw.precomposedStringWithCompatibilityMapping
            .lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || isCJK($0) }
            .map(String.init)
            .joined()
    }

    public static func match(
        candidates: [MemoryHubTaskCandidate],
        workspaceNames: [String],
        weightedKeywords: [String: Int],
        fallbackKeywords: [String] = [],
        minimumScore: Double = 4.0
    ) -> MemoryHubTaskMatch? {
        guard !candidates.isEmpty else { return nil }

        let normWorkspaces = workspaceNames
            .map { normalize($0) }
            .filter { $0.count >= 3 && !genericSignalStopWords.contains($0) }

        var kwList: [(norm: String, weight: Double)] = []
        var seenKW: Set<String> = []
        let sortedWeighted = weightedKeywords.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        for (raw, w) in sortedWeighted {
            let norm = normalize(raw)
            guard norm.count >= 2, !genericSignalStopWords.contains(norm) else { continue }
            if seenKW.insert(norm).inserted {
                let scaled = min(3.0, max(1.0, Double(w) / 10.0))
                kwList.append((norm, scaled))
            }
        }
        for raw in fallbackKeywords {
            let norm = normalize(raw)
            guard norm.count >= 2, !genericSignalStopWords.contains(norm) else { continue }
            if seenKW.insert(norm).inserted {
                kwList.append((norm, 1.0))
            }
        }

        guard !normWorkspaces.isEmpty || !kwList.isEmpty else { return nil }

        var bestMatch: MemoryHubTaskMatch?

        for candidate in candidates {
            let normID = normalize(candidate.id)
            let normTitle = normalize(candidate.title)
            let normProject = normalize(candidate.project)
            let normProjectKey = normalize(candidate.projectKey)
            let normAliases = candidate.aliases.map { normalize($0) }.filter { $0.count >= 3 }
            let idTokens = extractSignificantTokens(candidate.id)
            let titleTokens = extractSignificantTokens(candidate.title)

            var score: Double = 0
            var reasons: [String] = []

            // 1. Workspace / Git repo signals (highest precision)
            for ws in normWorkspaces {
                if !normID.isEmpty && (ws == normID || normID.contains(ws)) && ws.count >= 4 {
                    score += 8.0
                    reasons.append("workspace_id")
                } else if normAliases.contains(where: { $0 == ws || $0.contains(ws) || ws.contains($0) }) {
                    score += 7.5
                    reasons.append("workspace_alias")
                } else if (!normProjectKey.isEmpty && normProjectKey.count >= 3 && (ws == normProjectKey || ws.contains(normProjectKey) || normProjectKey.contains(ws)))
                       || (!normProject.isEmpty && normProject.count >= 3 && (ws == normProject || ws.contains(normProject) || normProject.contains(ws))) {
                    score += 6.0
                    reasons.append("workspace_project")
                } else if !normTitle.isEmpty && normTitle.contains(ws) && ws.count >= 4 {
                    score += 6.5
                    reasons.append("workspace_title")
                }
            }

            // 2. Weighted title keywords
            for (kw, weight) in kwList {
                if !normID.isEmpty && kw == normID {
                    score += 10.0 * weight
                    reasons.append("exact_id")
                    continue
                }
                if normAliases.contains(kw) {
                    score += 8.0 * weight
                    reasons.append("exact_alias")
                    continue
                }
                if !normTitle.isEmpty && kw.count >= 3 && (normTitle.contains(kw) || (kw.count >= 5 && kw.contains(normTitle) && normTitle.count >= 4)) {
                    score += (kw.count >= 4 ? 5.0 : 3.5) * weight
                    reasons.append("title_hit")
                    continue
                }
                if (!normProject.isEmpty && normProject.count >= 3 && (kw == normProject || kw.contains(normProject) || normProject.contains(kw)))
                    || (!normProjectKey.isEmpty && normProjectKey.count >= 3 && (kw == normProjectKey || kw.contains(normProjectKey) || normProjectKey.contains(kw))) {
                    score += 4.5 * weight
                    reasons.append("project_hit")
                    continue
                }
                if titleTokens.contains(kw) && kw.count >= 3 {
                    score += 3.0 * weight
                    reasons.append("title_token")
                } else if idTokens.contains(kw) && kw.count >= 4 {
                    score += 3.5 * weight
                    reasons.append("id_token")
                }
            }

            if score > 0 && candidate.personalFocus == "priority" {
                score += 0.75
            }

            guard score >= minimumScore else { continue }
            if bestMatch == nil || score > bestMatch!.score || (score == bestMatch!.score && candidate.updatedAt > bestMatch!.candidate.updatedAt) {
                bestMatch = MemoryHubTaskMatch(
                    candidate: candidate,
                    score: score,
                    reason: reasons.first ?? "keyword_match"
                )
            }
        }

        return bestMatch
    }

    public static func findByID(_ id: String, in candidates: [MemoryHubTaskCandidate]) -> MemoryHubTaskCandidate? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = candidates.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        let normTarget = normalize(trimmed)
        return candidates.first { cand in
            normalize(cand.id) == normTarget
                || cand.aliases.contains(where: { normalize($0) == normTarget })
        }
    }

    private static func extractSignificantTokens(_ text: String) -> Set<String> {
        let separated = text.replacingOccurrences(of: #"[^A-Za-z0-9\u4E00-\u9FFF]+"#, with: " ", options: .regularExpression)
        var out: Set<String> = []
        for part in separated.split(separator: " ") {
            let norm = normalize(String(part))
            if norm.count >= 3 && !genericSignalStopWords.contains(norm) {
                out.insert(norm)
            }
        }
        return out
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }
}

/// Extracts sanitized workspace or Git repository names from foreground IDE / Terminal context
/// without ever retaining raw home directories, absolute paths, or secrets.
public enum WorkspaceContextExtractor {
    private static let ignoredDirectoryNames: Set<String> = [
        "users", "home", "src", "opt", "code", "workspace", "workspaces", "projects", "repos",
        "desktop", "documents", "downloads", "library", "applications", "tmp", "var", "etc",
        "bin", "sbin", "usr", "private", "volumes", "sources", "scripts", "tests", "dist", "build",
        "zsh", "bash", "sh", "fish", "tmux", "vim", "nvim", "node", "python", "python3",
        "cursor", "windsurf", "xcode", "visual studio code", "vs code", "terminal", "iterm", "iterm2", "warp", "ghostty",
        "chatgpt", "grok build", "grok", "claude", "codex", "perplexity",
    ]

    /// Extracts a single sanitized workspace / repo name from an optional AXDocument path/URL and window title.
    public static func extractWorkspaceName(
        appName: String,
        windowTitle: String?,
        documentPath: String? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        if let docPath = documentPath, let repo = extractFromDocumentPath(docPath, fileManager: fileManager) {
            return repo
        }
        if let title = windowTitle, let ws = extractFromWindowTitle(title, appName: appName) {
            return ws
        }
        return nil
    }

    /// Resolves a local file URL or POSIX path to its Git root folder name or conventional repo folder name.
    /// Never returns usernames or full paths.
    public static func extractFromDocumentPath(
        _ rawPath: String,
        fileManager: FileManager = .default
    ) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fileURL: URL
        if trimmed.lowercased().hasPrefix("file://"), let parsed = URL(string: trimmed) {
            fileURL = parsed
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            fileURL = URL(fileURLWithPath: expanded)
        } else {
            return nil
        }

        let path = fileURL.standardizedFileURL.path
        guard !path.isEmpty else { return nil }

        // 1. Walk up to locate a local `.git` entry (read-only metadata check only).
        var isDir: ObjCBool = false
        var current = fileURL.standardizedFileURL
        if fileManager.fileExists(atPath: current.path, isDirectory: &isDir) && !isDir.boolValue {
            current = current.deletingLastPathComponent()
        } else if !current.pathExtension.isEmpty {
            current = current.deletingLastPathComponent()
        }

        for _ in 0..<8 {
            let curPath = current.path
            if curPath == "/" || curPath.isEmpty { break }
            let gitEntry = current.appendingPathComponent(".git").path
            if fileManager.fileExists(atPath: gitEntry) {
                if let safe = sanitizeWorkspaceToken(current.lastPathComponent) {
                    return safe
                }
                break
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == curPath { break }
            current = parent
        }

        // 2. Fallback to conventional `/src/<repo>`, `/opt/<repo>`, `/projects/<repo>`, `/repos/<repo>`.
        let components = fileURL.standardizedFileURL.pathComponents.filter { $0 != "/" }
        let containerAnchors: Set<String> = ["src", "opt", "projects", "repos", "workspace", "workspaces", "code"]
        for idx in 0..<(components.count - 1) {
            if containerAnchors.contains(components[idx].lowercased()) {
                if let safe = sanitizeWorkspaceToken(components[idx + 1]) {
                    return safe
                }
            }
        }
        return nil
    }

    /// Parses common IDE / Terminal window title patterns (e.g., `File.swift — freewindow-next — Cursor`,
    /// `freewindow-next — zsh`, `~/src/freewindow-next`).
    public static func extractFromWindowTitle(_ rawTitle: String, appName: String) -> String? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Check embedded path hint like `~/src/freewindow-next` or `/Users/x/src/freewindow-next` before redaction strips it
        if let pathMatch = extractRepoFromEmbeddedPath(trimmed) {
            return pathMatch
        }

        let appLower = appName.lowercased()
        let isDevTool = isDevOrTerminalApp(appLower)
        guard isDevTool else { return nil }

        let safeTitle = TaskSegmentSnapshot.sanitizeTitleSegment(trimmed)
        let stripped = BreakContextSanitizer.stripAppSuffix(title: safeTitle, appName: appName)
        guard !stripped.isEmpty else { return nil }

        let unified = stripped
            .replacingOccurrences(of: " — ", with: "\n")
            .replacingOccurrences(of: " - ", with: "\n")
            .replacingOccurrences(of: " – ", with: "\n")
            .replacingOccurrences(of: " | ", with: "\n")
            .replacingOccurrences(of: " · ", with: "\n")
        let segments = unified
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !segments.isEmpty else { return nil }

        // In Cursor / VS Code / Xcode, the workspace/project name is typically the trailing segment
        // (after stripping `- Cursor`), whereas the leading segment is often the active file (`Foo.swift`).
        for seg in segments.reversed() {
            if let ws = sanitizeWorkspaceToken(seg) {
                return ws
            }
        }
        return nil
    }

    private static func extractRepoFromEmbeddedPath(_ text: String) -> String? {
        let pattern = #"(?:~|/(?:Users|home)/[^/\s]+)/(?:src|opt|projects|repos|workspace|workspaces|code)/([A-Za-z0-9._\-\u4E00-\u9FFF]{2,40})"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return sanitizeWorkspaceToken(String(text[r]))
    }

    public static func sanitizeWorkspaceToken(_ raw: String) -> String? {
        let cleaned = TaskSegmentSnapshot.sanitizeTitleSegment(raw)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]()（）「」\"'•●*")))
        guard cleaned.count >= 2, cleaned.count <= 32 else { return nil }
        let lower = cleaned.lowercased()
        if ignoredDirectoryNames.contains(lower) { return nil }
        // Avoid file names with common source/doc extensions (e.g. AppDelegate.swift, nightly_review.py)
        let codeExtensions = [".swift", ".py", ".ts", ".tsx", ".js", ".jsx", ".json", ".md", ".yml", ".yaml", ".toml", ".sh", ".go", ".rs", ".java", ".kt", ".cpp", ".c", ".h", ".html", ".css", ".sql", ".txt", ".log", ".jsonl", ".plist", ".xcodeproj", ".xcworkspace"]
        if codeExtensions.contains(where: { lower.hasSuffix($0) }) {
            return nil
        }
        if cleaned.contains("/") || cleaned.contains(" ") || cleaned.contains(":") || cleaned.contains("@") {
            return nil
        }
        if cleaned.allSatisfy({ $0.isNumber || $0.isPunctuation }) {
            return nil
        }
        return cleaned
    }

    private static func isDevOrTerminalApp(_ lower: String) -> Bool {
        let keywords = [
            "cursor", "windsurf", "xcode", "visual studio code", "vs code", "code",
            "intellij", "pycharm", "goland", "webstorm", "clion", "zed",
            "terminal", "终端", "iterm", "warp", "alacritty", "kitty", "ghostty", "hyper",
            "chatgpt", "grok build", "grok", "claude", "codex", "perplexity",
        ]
        return keywords.contains { lower.contains($0) }
    }
}
