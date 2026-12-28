import Foundation

public struct AppConfig: Codable, Equatable {
    public var openAIBaseURL: String
    public var openAIModel: String
    /// Optional fallback key stored in ~/.freewindow/next-config.json (0600).
    public var openAIApiKey: String?
    public var workMinutes: Int
    public var shortBreakMinutes: Int
    public var longBreakMinutes: Int
    public var cameraPostureEnabled: Bool
    public var thrashAlertEnabled: Bool
    public var cycleIntentionEnabled: Bool
    public var launchAtLogin: Bool
    public var currentTaskTag: String
    /// Persisted provenance of the last tag automatically adopted by `AutoTaskTagger`.
    /// When `lastAutoTaskTag == currentTaskTag` (non-empty) after restart, auto-tagging may continue refreshing it;
    /// cleared to `nil` whenever the user manually edits `currentTaskTag`.
    public var lastAutoTaskTag: String?
    public var postureBaseline: PostureBaseline?
    public var petOriginX: Double?
    public var petOriginY: Double?
    /// Optional Hindsight standard REST recall overrides (nil preserves defaults/env without polluting next-config.json).
    public var hindsightBaseURL: String?
    public var hindsightBank: String?
    public var hindsightRecallEnabled: Bool?
    /// Optional extra bundle IDs / process names treated as `.dictationOrIME` audio owners (nil preserves defaults).
    public var audioDictationWhitelist: [String]?
    /// Optional post-break adaptive inbox buffer overrides (nil preserves default enabled=true, 10 minutes).
    public var enablePostBreakBuffer: Bool?
    public var postBreakBufferMinutes: Int?

    public init(
        openAIBaseURL: String = "https://api.openai.com/v1",
        openAIModel: String = "gpt-4o-mini",
        openAIApiKey: String? = nil,
        workMinutes: Int = 45,
        shortBreakMinutes: Int = 5,
        longBreakMinutes: Int = 15,
        cameraPostureEnabled: Bool = false,
        thrashAlertEnabled: Bool = false,
        cycleIntentionEnabled: Bool = true,
        launchAtLogin: Bool = false,
        currentTaskTag: String = "常规专注",
        lastAutoTaskTag: String? = nil,
        postureBaseline: PostureBaseline? = nil,
        petOriginX: Double? = nil,
        petOriginY: Double? = nil,
        hindsightBaseURL: String? = nil,
        hindsightBank: String? = nil,
        hindsightRecallEnabled: Bool? = nil,
        audioDictationWhitelist: [String]? = nil,
        enablePostBreakBuffer: Bool? = nil,
        postBreakBufferMinutes: Int? = nil
    ) {
        self.openAIBaseURL = openAIBaseURL
        self.openAIModel = openAIModel
        self.openAIApiKey = openAIApiKey
        self.workMinutes = workMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.cameraPostureEnabled = cameraPostureEnabled
        self.thrashAlertEnabled = thrashAlertEnabled
        self.cycleIntentionEnabled = cycleIntentionEnabled
        self.launchAtLogin = launchAtLogin
        self.currentTaskTag = currentTaskTag
        self.lastAutoTaskTag = lastAutoTaskTag
        self.postureBaseline = postureBaseline
        self.petOriginX = petOriginX
        self.petOriginY = petOriginY
        self.hindsightBaseURL = hindsightBaseURL
        self.hindsightBank = hindsightBank
        self.hindsightRecallEnabled = hindsightRecallEnabled
        self.audioDictationWhitelist = audioDictationWhitelist
        self.enablePostBreakBuffer = enablePostBreakBuffer
        self.postBreakBufferMinutes = postBreakBufferMinutes
    }

    enum CodingKeys: String, CodingKey {
        case openAIBaseURL
        case openAIModel
        case openAIApiKey
        case workMinutes
        case shortBreakMinutes
        case longBreakMinutes
        case cameraPostureEnabled
        case thrashAlertEnabled
        case cycleIntentionEnabled
        case launchAtLogin
        case currentTaskTag
        case lastAutoTaskTag
        case postureBaseline
        case petOriginX
        case petOriginY
        case hindsightBaseURL
        case hindsightBank
        case hindsightRecallEnabled
        case audioDictationWhitelist
        case enablePostBreakBuffer
        case postBreakBufferMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppConfig()
        self.openAIBaseURL = try c.decodeIfPresent(String.self, forKey: .openAIBaseURL) ?? defaults.openAIBaseURL
        self.openAIModel = try c.decodeIfPresent(String.self, forKey: .openAIModel) ?? defaults.openAIModel
        self.openAIApiKey = try c.decodeIfPresent(String.self, forKey: .openAIApiKey)
        self.workMinutes = try c.decodeIfPresent(Int.self, forKey: .workMinutes) ?? defaults.workMinutes
        self.shortBreakMinutes = try c.decodeIfPresent(Int.self, forKey: .shortBreakMinutes) ?? defaults.shortBreakMinutes
        self.longBreakMinutes = try c.decodeIfPresent(Int.self, forKey: .longBreakMinutes) ?? defaults.longBreakMinutes
        self.cameraPostureEnabled = try c.decodeIfPresent(Bool.self, forKey: .cameraPostureEnabled) ?? defaults.cameraPostureEnabled
        self.thrashAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .thrashAlertEnabled) ?? defaults.thrashAlertEnabled
        self.cycleIntentionEnabled = try c.decodeIfPresent(Bool.self, forKey: .cycleIntentionEnabled) ?? defaults.cycleIntentionEnabled
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.currentTaskTag = try c.decodeIfPresent(String.self, forKey: .currentTaskTag) ?? defaults.currentTaskTag
        self.lastAutoTaskTag = try c.decodeIfPresent(String.self, forKey: .lastAutoTaskTag)
        self.postureBaseline = try c.decodeIfPresent(PostureBaseline.self, forKey: .postureBaseline)
        self.petOriginX = try c.decodeIfPresent(Double.self, forKey: .petOriginX)
        self.petOriginY = try c.decodeIfPresent(Double.self, forKey: .petOriginY)
        self.hindsightBaseURL = try c.decodeIfPresent(String.self, forKey: .hindsightBaseURL)
        self.hindsightBank = try c.decodeIfPresent(String.self, forKey: .hindsightBank)
        self.hindsightRecallEnabled = try c.decodeIfPresent(Bool.self, forKey: .hindsightRecallEnabled)
        self.audioDictationWhitelist = try c.decodeIfPresent([String].self, forKey: .audioDictationWhitelist)
        self.enablePostBreakBuffer = try c.decodeIfPresent(Bool.self, forKey: .enablePostBreakBuffer)
        self.postBreakBufferMinutes = try c.decodeIfPresent(Int.self, forKey: .postBreakBufferMinutes)
    }

    /// Restores persisted auto-tag provenance only when `lastAutoTaskTag` is non-empty and still equals `currentTaskTag`.
    public var effectiveLastAutoTaskTag: String? {
        let cur = currentTaskTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let persisted = lastAutoTaskTag?.trimmingCharacters(in: .whitespacesAndNewlines),
              !persisted.isEmpty,
              !cur.isEmpty,
              persisted == cur else {
            return nil
        }
        return persisted
    }

    public func toPomodoroSettings() -> AutoPomodoroSettings {
        AutoPomodoroSettings(
            workSeconds: TimeInterval(max(1, workMinutes) * 60),
            shortBreakSeconds: TimeInterval(max(1, shortBreakMinutes) * 60),
            longBreakSeconds: TimeInterval(max(1, longBreakMinutes) * 60),
            enablePostBreakBuffer: enablePostBreakBuffer ?? true,
            postBreakBufferSeconds: TimeInterval(max(1, postBreakBufferMinutes ?? 10) * 60)
        )
    }
}

public enum AppConfigStore {
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".freewindow", isDirectory: true)
    }

    public static var defaultConfigURL: URL {
        defaultDirectory.appendingPathComponent("next-config.json")
    }

    public static func load(from url: URL = defaultConfigURL) -> AppConfig {
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return cfg
    }

    public static func save(_ config: AppConfig, to url: URL = defaultConfigURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Atomically reloads the latest on-disk config, applies a scoped mutation, and saves with 0600,
    /// preventing partial updates (e.g. PetHUD drag) from clobbering externally edited fields.
    @discardableResult
    public static func update(
        at url: URL = defaultConfigURL,
        _ mutate: (inout AppConfig) -> Void
    ) throws -> AppConfig {
        var latest = load(from: url)
        mutate(&latest)
        try save(latest, to: url)
        return latest
    }

    /// Saves only user-editable Preferences fields onto the latest on-disk config,
    /// preserving concurrently updated state such as `postureBaseline`, `petOriginX`, and `petOriginY`.
    @discardableResult
    public static func savePreferences(
        from edited: AppConfig,
        trimmedAPIKey: String,
        at url: URL = defaultConfigURL
    ) throws -> AppConfig {
        try update(at: url) { cfg in
            let previousTag = cfg.currentTaskTag.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextTag = edited.currentTaskTag.trimmingCharacters(in: .whitespacesAndNewlines)
            cfg.workMinutes = edited.workMinutes
            cfg.shortBreakMinutes = edited.shortBreakMinutes
            cfg.longBreakMinutes = edited.longBreakMinutes
            cfg.currentTaskTag = edited.currentTaskTag
            if nextTag != previousTag {
                cfg.lastAutoTaskTag = nil
            }
            cfg.thrashAlertEnabled = edited.thrashAlertEnabled
            cfg.cycleIntentionEnabled = edited.cycleIntentionEnabled
            cfg.cameraPostureEnabled = edited.cameraPostureEnabled
            cfg.openAIBaseURL = edited.openAIBaseURL
            cfg.openAIModel = edited.openAIModel
            cfg.openAIApiKey = trimmedAPIKey.isEmpty ? nil : trimmedAPIKey
        }
    }
}
