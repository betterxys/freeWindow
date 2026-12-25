import Foundation

public struct LogRecord: Codable, Equatable {
    public let ts: String
    public let source: String
    public let event: String
    public let taskTag: String
    public let memoryHubReady: Bool
    public let projectTag: String?
    public let payload: [String: String]

    public init(
        ts: String,
        source: String = "freewindow-next",
        event: String,
        taskTag: String,
        memoryHubReady: Bool = true,
        projectTag: String? = nil,
        payload: [String: String] = [:]
    ) {
        self.ts = ts
        self.source = source
        self.event = event
        self.taskTag = taskTag
        self.memoryHubReady = memoryHubReady
        self.projectTag = projectTag
        self.payload = payload
    }

    enum CodingKeys: String, CodingKey {
        case ts, source, event, payload
        case taskTag = "task_tag"
        case memoryHubReady = "memory_hub_ready"
        case projectTag = "project_tag"
    }
}

/// Append-only ~/.freewindow/logs/YYYY-MM-DD.jsonl logger with 0600 permissions and 30-day rotation.
public final class EventLogger {
    public let logsDirectory: URL
    public let retentionDays: Int
    private let queue = DispatchQueue(label: "com.freewindow.next.eventlogger")
    private let encoder: JSONEncoder
    private let isoFormatter: ISO8601DateFormatter
    private let dayFormatter: DateFormatter

    public init(
        logsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".freewindow/logs", isDirectory: true),
        retentionDays: Int = 30
    ) {
        self.logsDirectory = logsDirectory
        self.retentionDays = retentionDays
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
        self.isoFormatter = ISO8601DateFormatter()
        self.isoFormatter.timeZone = TimeZone.current
        self.isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dayFormatter = DateFormatter()
        self.dayFormatter.calendar = Calendar(identifier: .gregorian)
        self.dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        self.dayFormatter.timeZone = TimeZone.current
        self.dayFormatter.dateFormat = "yyyy-MM-dd"
    }

    public func log(
        event: String,
        taskTag: String,
        projectTag: String? = nil,
        payload: [String: String] = [:],
        now: Date = Date()
    ) {
        let record = LogRecord(
            ts: isoFormatter.string(from: now),
            event: event,
            taskTag: taskTag,
            memoryHubReady: true,
            projectTag: projectTag,
            payload: payload
        )
        queue.sync {
            writeRecordSync(record, date: now)
        }
    }

    public func logFileURL(for date: Date = Date()) -> URL {
        logsDirectory.appendingPathComponent("\(dayFormatter.string(from: date)).jsonl")
    }

    public func rotateOldLogs(referenceDate: Date = Date()) {
        queue.sync {
            guard let files = try? FileManager.default.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil) else { return }
            let cutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: -retentionDays, to: referenceDate) ?? referenceDate
            for file in files where file.pathExtension == "jsonl" {
                let name = file.deletingPathExtension().lastPathComponent
                if let fileDate = dayFormatter.date(from: name), fileDate < cutoff {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private func writeRecordSync(_ record: LogRecord, date: Date) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logsDirectory.path)

        let url = logFileURL(for: date)
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A) // newline

        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        } else if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
