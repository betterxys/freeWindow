import Foundation

public struct PhaseStats: Codable, Equatable {
    public var taskTag: String
    public var focusMinutes: Int
    public var appSeconds: [String: Int]
    public var crossScreenSwitches: Int
    public var windowActions: Int
    public var meetingPauses: Int
    public var awayPauses: Int
    public var snoozeCount: Int
    public var postureAlerts: Int
    public var commsSeconds: Int

    public init(
        taskTag: String = "常规专注",
        focusMinutes: Int = 45,
        appSeconds: [String: Int] = [:],
        crossScreenSwitches: Int = 0,
        windowActions: Int = 0,
        meetingPauses: Int = 0,
        awayPauses: Int = 0,
        snoozeCount: Int = 0,
        postureAlerts: Int = 0,
        commsSeconds: Int = 0
    ) {
        self.taskTag = taskTag
        self.focusMinutes = focusMinutes
        self.appSeconds = appSeconds
        self.crossScreenSwitches = crossScreenSwitches
        self.windowActions = windowActions
        self.meetingPauses = meetingPauses
        self.awayPauses = awayPauses
        self.snoozeCount = snoozeCount
        self.postureAlerts = postureAlerts
        self.commsSeconds = max(0, commsSeconds)
    }

    enum CodingKeys: String, CodingKey {
        case taskTag, focusMinutes, appSeconds, crossScreenSwitches, windowActions
        case meetingPauses, awayPauses, snoozeCount, postureAlerts, commsSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.taskTag = try c.decodeIfPresent(String.self, forKey: .taskTag) ?? "常规专注"
        self.focusMinutes = try c.decodeIfPresent(Int.self, forKey: .focusMinutes) ?? 45
        self.appSeconds = try c.decodeIfPresent([String: Int].self, forKey: .appSeconds) ?? [:]
        self.crossScreenSwitches = try c.decodeIfPresent(Int.self, forKey: .crossScreenSwitches) ?? 0
        self.windowActions = try c.decodeIfPresent(Int.self, forKey: .windowActions) ?? 0
        self.meetingPauses = try c.decodeIfPresent(Int.self, forKey: .meetingPauses) ?? 0
        self.awayPauses = try c.decodeIfPresent(Int.self, forKey: .awayPauses) ?? 0
        self.snoozeCount = try c.decodeIfPresent(Int.self, forKey: .snoozeCount) ?? 0
        self.postureAlerts = try c.decodeIfPresent(Int.self, forKey: .postureAlerts) ?? 0
        self.commsSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .commsSeconds) ?? 0)
    }

    /// Removes comms-mode app durations from `appSeconds` so main deep-focus tagging stays unpolluted.
    public mutating func excludeCommsAppSeconds(_ commsApps: [String: Int]) {
        for (rawApp, secs) in commsApps where secs > 0 {
            let safeApp = Self.sanitizeAppName(rawApp)
            if let existing = appSeconds[safeApp] {
                let remaining = existing - secs
                if remaining > 0 {
                    appSeconds[safeApp] = remaining
                } else {
                    appSeconds.removeValue(forKey: safeApp)
                }
            }
        }
    }

    /// Top apps sorted by duration descending. Only app names (NEVER window titles or content).
    public func topApps(limit: Int = 5) -> [(name: String, minutes: Int)] {
        appSeconds
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { (Self.sanitizeAppName($0.key), max(1, Int(round(Double($0.value) / 60.0)))) }
    }

    /// Strip any accidental paths/URLs/tokens from app name or task tag before sending to external LLM.
    public static func sanitizeAppName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "UnknownApp" }
        let cleaned = trimmed
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
        return String(cleaned.prefix(40))
    }

    public static func sanitizeTaskTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "常规专注" }
        // Redact obvious secret-like tokens, URLs, emails
        let cleaned = trimmed
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9_\-\.]+"#, with: "[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
            .replacingOccurrences(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, with: "[EMAIL]", options: .regularExpression)
        return String(cleaned.prefix(40))
    }

    /// Compact JSON object string of sanitized top app durations (seconds) for JSONL observability.
    public func compactAppSecondsJSON(limit: Int = 8) -> String {
        let top = appSeconds
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(limit)
        var dict: [String: Int] = [:]
        for (k, v) in top {
            let safe = Self.sanitizeAppName(k)
            dict[safe, default: 0] += v
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// Strictly sanitized summary string safe to send to OpenAI (B5).
    public func sanitizedPromptPayload() -> String {
        let appsLine = topApps(limit: 5)
            .map { "\($0.name): \($0.minutes)min" }
            .joined(separator: ", ")
        let safeTag = Self.sanitizeTaskTag(taskTag)
        return """
        任务标签: \(safeTag)
        本轮专注时长: \(focusMinutes) 分钟
        主要应用分布(仅应用名): \(appsLine.isEmpty ? "无记录" : appsLine)
        跨屏切窗次数: \(crossScreenSwitches)
        窗口排布次数: \(windowActions)
        开会暂停次数: \(meetingPauses) | 离席暂停次数: \(awayPauses) | 推迟次数: \(snoozeCount) | 坐姿提醒: \(postureAlerts)
        """
    }

    /// Pure local fallback summary when OpenAI is offline/unconfigured/timed out (<=8s).
    public func localFallbackAdvice() -> String {
        let top = topApps(limit: 3).map { "\($0.name)(\($0.minutes)m)" }.joined(separator: "、")
        var tips: [String] = []
        if crossScreenSwitches >= 25 {
            tips.append("本轮跨屏切窗较频繁（\(crossScreenSwitches) 次），下轮可固定主副屏分工减少上下文切换。")
        } else {
            tips.append("本轮窗口切换节奏平稳（跨屏 \(crossScreenSwitches) 次），继续保持。")
        }
        if postureAlerts > 0 {
            tips.append("触发过 \(postureAlerts) 次坐姿/距离提醒，趁休息站起来活动肩颈、远眺 20 秒。")
        } else {
            tips.append("离开屏幕喝口水、远眺放松眼睛，5 分钟后继续「\(Self.sanitizeTaskTag(taskTag))」。")
        }
        let appNote = top.isEmpty ? "" : "主要使用：\(top)。"
        return "\(appNote)\(tips.joined(separator: " "))"
    }
}
