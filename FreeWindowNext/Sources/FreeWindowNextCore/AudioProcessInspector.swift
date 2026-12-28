import AppKit
import CoreAudio
import Darwin
import Foundation

/// High-level semantic category of a process currently holding macOS audio input or output.
public enum AudioOwnerCategory: String, Codable, Equatable, Hashable, Sendable {
    /// System dictation, Input Method Editors (IME), and dedicated voice-to-text tools.
    case dictationOrIME = "dictation_or_ime"
    /// Real conferencing / calling clients (dedicated meeting apps, IM apps, or browsers on meeting pages).
    case meetingOrCall = "meeting_or_call"
    /// Ordinary media players, system sound daemons, or unclassified apps.
    case other = "other"
}

/// Snapshot of a single macOS process currently holding audio input and/or output.
public struct AudioProcessOwner: Codable, Equatable, Hashable, Sendable {
    public let pid: pid_t
    public let bundleID: String
    public let executableName: String
    public let localizedName: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(
        pid: pid_t,
        bundleID: String = "",
        executableName: String = "",
        localizedName: String = "",
        isRunningInput: Bool = false,
        isRunningOutput: Bool = false
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.executableName = executableName
        self.localizedName = localizedName
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }

    /// Sanitized identifier for JSONL telemetry (prefers Bundle ID, falls back to executable / localized name).
    public var telemetryIdentifier: String {
        let raw: String
        if !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = bundleID
        } else if !executableName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = executableName
        } else if !localizedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = localizedName
        } else {
            raw = "pid:\(pid)"
        }
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "_")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "unknown" : String(cleaned.prefix(64))
    }

    /// Human-friendly display name for post-meeting summary attribution.
    public var displayName: String {
        let loc = localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { return loc }
        let exe = executableName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !exe.isEmpty { return exe }
        let bid = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bid.isEmpty { return bid }
        return "Unknown"
    }
}

/// Point-in-time snapshot of all processes actively using audio input (microphone) and output (speaker).
public struct AudioOwnershipSnapshot: Codable, Equatable, Sendable {
    public let inputOwners: [AudioProcessOwner]
    public let outputOwners: [AudioProcessOwner]
    /// True when the OS supports process-level CoreAudio inspection and the query succeeded.
    public let isAvailable: Bool

    public init(
        inputOwners: [AudioProcessOwner] = [],
        outputOwners: [AudioProcessOwner] = [],
        isAvailable: Bool = true
    ) {
        self.inputOwners = inputOwners
        self.outputOwners = outputOwners
        self.isAvailable = isAvailable
    }

    public static let unavailable = AudioOwnershipSnapshot(
        inputOwners: [],
        outputOwners: [],
        isAvailable: false
    )

    public static let empty = AudioOwnershipSnapshot(
        inputOwners: [],
        outputOwners: [],
        isAvailable: true
    )

    /// Comma-separated sanitized identifiers of active mic owners ("none" when empty, "unavailable" when unsupported).
    public var micOwnersSummary: String {
        guard isAvailable else { return "unavailable" }
        return Self.summarize(inputOwners)
    }

    /// Comma-separated sanitized identifiers of active audio output owners ("none" when empty, "unavailable" when unsupported).
    public var audioOutOwnersSummary: String {
        guard isAvailable else { return "unavailable" }
        return Self.summarize(outputOwners)
    }

    private static func summarize(_ owners: [AudioProcessOwner]) -> String {
        guard !owners.isEmpty else { return "none" }
        var seen: Set<String> = []
        var ordered: [String] = []
        for owner in owners {
            let id = owner.telemetryIdentifier
            if seen.insert(id).inserted {
                ordered.append(id)
            }
        }
        return ordered.joined(separator: ",")
    }
}

/// Injectable protocol for querying process-level audio ownership.
public protocol AudioProcessInspecting: AnyObject {
    func snapshot() -> AudioOwnershipSnapshot
}

/// Pure, deterministic classifier mapping `AudioProcessOwner` to `AudioOwnerCategory`
/// and distinguishing voice-message-capable IM apps from dedicated conferencing apps.
public enum AudioOwnerClassifier {
    // MARK: - Dictation & IME Identifiers

    private static let dictationBundlePrefixes = [
        "com.apple.inputmethod.",
        "com.tencent.inputmethod.",
        "com.sogou.inputmethod",
        "com.iflytek.inputmethod",
        "com.baidu.inputmethod",
        "com.bytedance.inputmethod",
        "com.apple.speech."
    ]

    private static let dictationBundleKeywords = [
        "com.apple.corespeech",
        "com.apple.siri.embeddedspeech",
        "com.apple.speech.recognitionserver",
        "com.tencent.inputmethod.wetype",
        "com.sogou.inputmethod",
        "com.iflytek.inputmethod",
        "com.baidu.inputmethod",
        "com.bytedance.doubao",
        "now.typeless.desktop",
        "com.electron.wispr",
        "com.wispr",
        "com.superduper.superwhisper",
        "com.prakashjoshipax.voiceink",
        "com.goodsnooze.macwhisper",
        "com.spokenly",
        "com.aquavoice"
    ]

    private static let dictationExecutableOrNameKeywords = [
        "corespeechd",
        "corespeechd_system",
        "dictationim",
        "speechrecognitionserver",
        "embeddedspeech",
        "speechmaintenanced",
        "imklaunchagent",
        "inputmethod",
        "wetype",
        "微信输入法",
        "sogouinput",
        "搜狗输入法",
        "iflytek",
        "讯飞输入法",
        "讯飞语音",
        "baiduinput",
        "百度输入法",
        "doubao",
        "豆包",
        "typeless",
        "wispr",
        "superwhisper",
        "voiceink",
        "macwhisper",
        "spokenly",
        "aquavoice",
        "capswriter"
    ]

    // MARK: - Dedicated Meeting / Call Process Identifiers

    private static let dedicatedMeetingBundleKeywords = [
        "com.tencent.meeting",
        "com.tencent.wemeet",
        "com.tencent.voov",
        "com.tencent.wwmapp",
        "us.zoom.",
        "com.microsoft.teams",
        "com.cisco.webex",
        "com.apple.facetime",
        "com.apple.avconferenced",
        "com.apple.telephonyutilities",
        "com.google.meet",
        "com.hnc.discord",
        "com.tinyspeck.slackmacgap"
    ]

    private static let dedicatedMeetingExecutableOrNameKeywords = [
        "tencentmeeting",
        "腾讯会议",
        "wemeet",
        "voov",
        "wwmapp",
        "企业微信·会议",
        "zoom.us",
        "zoom workplace",
        "cpthost",
        "microsoft teams",
        "msteams",
        "webex",
        "facetime",
        "avconferenced",
        "callservicesd",
        "discord",
        "slack"
    ]

    // MARK: - Voice-Message-Capable IM Process Identifiers (also `.meetingOrCall`)

    private static let imBundleKeywords = [
        "com.tencent.weworkmac",
        "com.tencent.xinwechat",
        "com.tencent.flue.wechatappex",
        "com.bytedance.feishu",
        "com.electron.lark",
        "com.alibaba.dingtalkmac",
        "com.tencent.qq",
        "ru.keepcoder.telegram",
        "net.whatsapp.whatsapp"
    ]

    private static let imExecutableOrNameKeywords = [
        "企业微信",
        "wework",
        "wecom",
        "wechat",
        "wechatappex",
        "微信",
        "feishu",
        "lark",
        "飞书",
        "dingtalk",
        "钉钉",
        "telegram",
        "whatsapp"
    ]

    // MARK: - Browser Process Identifiers (meeting-page context aware)

    private static let browserBundleKeywords = [
        "com.google.chrome",
        "com.apple.safari",
        "com.apple.webkit.gpu",
        "company.thebrowser.browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.browser",
        "com.operasoftware.opera"
    ]

    private static let browserExecutableKeywords = [
        "google chrome",
        "safari",
        "arc",
        "microsoft edge",
        "firefox",
        "brave browser"
    ]

    private static let browserMeetingTitleKeywords = [
        "google meet",
        "meet.google.com",
        "zoom meeting",
        "zoom workplace",
        "tencent meeting",
        "腾讯会议",
        "飞书会议",
        "feishu meeting",
        "lark meeting",
        "webex",
        "microsoft teams",
        "huddle"
    ]

    /// Classifies an `AudioProcessOwner` into `.dictationOrIME`, `.meetingOrCall`, or `.other`.
    public static func classify(
        _ owner: AudioProcessOwner,
        frontAppBundleId: String = "",
        frontWindowTitle: String? = nil,
        extraDictationWhitelist: [String] = []
    ) -> AudioOwnerCategory {
        let bid = owner.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let exe = owner.executableName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = owner.localizedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. User-configured extra dictation/IME whitelist takes highest priority for dictation overrides
        if matchesExtraWhitelist(bid: bid, exe: exe, name: name, whitelist: extraDictationWhitelist) {
            return .dictationOrIME
        }

        // 2. Built-in dictation & IME processes (must be checked BEFORE IM because "微信输入法" contains "微信")
        if isBuiltInDictationOrIME(bid: bid, exe: exe, name: name) {
            return .dictationOrIME
        }

        // 3. Dedicated meeting & calling apps (including WeCom's standalone meeting process `com.tencent.wwmapp`
        //    and WebKit GPU processes explicitly named "企业微信·会议 Graphics and Media")
        if isDedicatedMeetingOwner(bid: bid, exe: exe, name: name) {
            return .meetingOrCall
        }

        // 4. IM apps (WeCom / WeChat / Feishu / Lark / DingTalk / etc.)
        if isVoiceMessageCapableIMOwner(bid: bid, exe: exe, name: name) {
            return .meetingOrCall
        }

        // 5. Browser audio helper processes when the active browser window is on a meeting page
        if isBrowserProcess(bid: bid, exe: exe, name: name)
            && isBrowserOnMeetingPage(
                ownerBundleId: bid,
                frontAppBundleId: frontAppBundleId,
                frontWindowTitle: frontWindowTitle
            ) {
            return .meetingOrCall
        }

        return .other
    }

    /// True when the owner is an IM process that supports both short voice messages and live calls
    /// (as opposed to dedicated conferencing clients like Tencent Meeting / Zoom / FaceTime / `wwmapp`).
    public static func isVoiceMessageCapableIM(_ owner: AudioProcessOwner) -> Bool {
        let bid = owner.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let exe = owner.executableName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = owner.localizedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isBuiltInDictationOrIME(bid: bid, exe: exe, name: name) { return false }
        if isDedicatedMeetingOwner(bid: bid, exe: exe, name: name) { return false }
        return isVoiceMessageCapableIMOwner(bid: bid, exe: exe, name: name)
    }

    /// True when `owner` is a dedicated meeting/call process (or browser actively on a meeting page).
    public static func isDedicatedMeetingOrCall(
        _ owner: AudioProcessOwner,
        frontAppBundleId: String = "",
        frontWindowTitle: String? = nil,
        extraDictationWhitelist: [String] = []
    ) -> Bool {
        let cat = classify(
            owner,
            frontAppBundleId: frontAppBundleId,
            frontWindowTitle: frontWindowTitle,
            extraDictationWhitelist: extraDictationWhitelist
        )
        guard cat == .meetingOrCall else { return false }
        return !isVoiceMessageCapableIM(owner)
    }

    /// Normalizes a process owner to a stable app-family key so helper processes (e.g. `com.google.Chrome.helper`
    /// and `com.google.Chrome`, or `com.tencent.xinWeChat` and `com.tencent.flue.WeChatAppEx`) match for bidirectional checks.
    public static func appFamilyKey(for owner: AudioProcessOwner) -> String {
        let bid = owner.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !bid.isEmpty {
            if bid.hasPrefix("com.google.chrome") { return "com.google.chrome" }
            if bid.hasPrefix("com.microsoft.edgemac") { return "com.microsoft.edgemac" }
            if bid.hasPrefix("company.thebrowser.browser") { return "company.thebrowser.browser" }
            if bid.hasPrefix("com.brave.browser") { return "com.brave.browser" }
            if bid.hasPrefix("org.mozilla.firefox") { return "org.mozilla.firefox" }
            if bid.hasPrefix("com.apple.safari") { return "com.apple.safari" }
            if bid == "com.apple.webkit.gpu" {
                let n = owner.localizedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if n.contains("企业微信·会议") { return "com.tencent.wwmapp" }
                if n.contains("企业微信") { return "com.tencent.weworkmac" }
                if n.contains("safari") { return "com.apple.safari" }
                return n.isEmpty ? "com.apple.webkit.gpu" : "webkit:\(n)"
            }
            if bid.contains("xinwechat") || bid.contains("wechatappex") { return "com.tencent.xinwechat" }
            if bid.contains("weworkmac") { return "com.tencent.weworkmac" }
            if bid.hasPrefix("us.zoom.") { return "us.zoom" }
            if bid.hasPrefix("com.microsoft.teams") { return "com.microsoft.teams" }
            if bid.hasSuffix(".helper") {
                return String(bid.dropLast(".helper".count))
            }
            return bid
        }
        let exe = owner.executableName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !exe.isEmpty { return exe }
        return "pid:\(owner.pid)"
    }

    /// True when `owner` is actively running output itself OR shares a PID / app family with an active output owner.
    public static func hasMatchingOutputOwner(_ owner: AudioProcessOwner, in outputOwners: [AudioProcessOwner]) -> Bool {
        if owner.isRunningOutput { return true }
        let key = appFamilyKey(for: owner)
        return outputOwners.contains { out in
            (owner.pid > 0 && out.pid == owner.pid) || appFamilyKey(for: out) == key
        }
    }

    // MARK: - Internal Match Helpers

    private static func matchesExtraWhitelist(bid: String, exe: String, name: String, whitelist: [String]) -> Bool {
        for rawEntry in whitelist {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !entry.isEmpty else { continue }
            if (!bid.isEmpty && bid.contains(entry))
                || (!exe.isEmpty && exe.contains(entry))
                || (!name.isEmpty && name.contains(entry)) {
                return true
            }
        }
        return false
    }

    private static func isBuiltInDictationOrIME(bid: String, exe: String, name: String) -> Bool {
        if !bid.isEmpty {
            if dictationBundlePrefixes.contains(where: { bid.hasPrefix($0) }) { return true }
            if dictationBundleKeywords.contains(where: { bid.contains($0) }) { return true }
        }
        if !exe.isEmpty && dictationExecutableOrNameKeywords.contains(where: { exe.contains($0) }) {
            return true
        }
        if !name.isEmpty && dictationExecutableOrNameKeywords.contains(where: { name.contains($0) }) {
            return true
        }
        return false
    }

    private static func isDedicatedMeetingOwner(bid: String, exe: String, name: String) -> Bool {
        if !bid.isEmpty && dedicatedMeetingBundleKeywords.contains(where: { bid.contains($0) }) {
            return true
        }
        if !exe.isEmpty {
            if exe == "zoom" || dedicatedMeetingExecutableOrNameKeywords.contains(where: { exe.contains($0) }) {
                return true
            }
        }
        if !name.isEmpty {
            if name == "zoom" || dedicatedMeetingExecutableOrNameKeywords.contains(where: { name.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func isVoiceMessageCapableIMOwner(bid: String, exe: String, name: String) -> Bool {
        if !bid.isEmpty && imBundleKeywords.contains(where: { bid.contains($0) }) {
            return true
        }
        if !exe.isEmpty && imExecutableOrNameKeywords.contains(where: { exe.contains($0) }) {
            return true
        }
        if !name.isEmpty && imExecutableOrNameKeywords.contains(where: { name.contains($0) }) {
            return true
        }
        return false
    }

    private static func isBrowserProcess(bid: String, exe: String, name: String) -> Bool {
        if !bid.isEmpty && browserBundleKeywords.contains(where: { bid.contains($0) }) {
            return true
        }
        if !exe.isEmpty && browserExecutableKeywords.contains(where: { exe.contains($0) }) {
            return true
        }
        if !name.isEmpty && browserExecutableKeywords.contains(where: { name.contains($0) }) {
            return true
        }
        return false
    }

    private static func isBrowserOnMeetingPage(
        ownerBundleId: String,
        frontAppBundleId: String,
        frontWindowTitle: String?
    ) -> Bool {
        guard let rawTitle = frontWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty else {
            return false
        }
        let frontLower = frontAppBundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // If frontmost bundle ID is provided, ensure it belongs to the same browser family
        if !frontLower.isEmpty && !ownerBundleId.isEmpty {
            let ownerFamily = appFamilyKey(for: AudioProcessOwner(pid: 0, bundleID: ownerBundleId))
            let frontFamily = appFamilyKey(for: AudioProcessOwner(pid: 0, bundleID: frontLower))
            guard ownerFamily == frontFamily else { return false }
        }
        let titleLower = rawTitle.lowercased()
        return MeetingSignalMatcher.isHybridMeetingWindowTitle(titleLower)
            || browserMeetingTitleKeywords.contains(where: { titleLower.contains($0) })
    }
}

/// Native zero-permission CoreAudio process inspector using `kAudioHardwarePropertyProcessObjectList` (macOS 14.2+).
/// Safely degrades to `.unavailable` on older macOS versions or if CoreAudio rejects the query.
public final class CoreAudioProcessInspector: AudioProcessInspecting {
    public init() {}

    public func snapshot() -> AudioOwnershipSnapshot {
        if #available(macOS 14.2, *) {
            return queryProcessObjects()
        }
        return .unavailable
    }

    @available(macOS 14.2, *)
    private func queryProcessObjects() -> AudioOwnershipSnapshot {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr else {
            return .unavailable
        }
        guard dataSize > 0 else {
            return .empty
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &dataSize,
            &objectIDs
        )
        guard dataStatus == noErr else {
            return .unavailable
        }

        let actualCount = min(count, Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        var inputOwners: [AudioProcessOwner] = []
        var outputOwners: [AudioProcessOwner] = []

        for idx in 0..<actualCount {
            let objID = objectIDs[idx]
            let isInput = (readUInt32Property(objID, selector: kAudioProcessPropertyIsRunningInput) ?? 0) != 0
            let isOutput = (readUInt32Property(objID, selector: kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            guard isInput || isOutput else { continue }

            let pid = readPIDProperty(objID) ?? 0
            let caBundleID = readCFStringProperty(objID, selector: kAudioProcessPropertyBundleID) ?? ""
            let runningApp = pid > 0 ? NSRunningApplication(processIdentifier: pid) : nil

            let resolvedBundleID = !caBundleID.isEmpty ? caBundleID : (runningApp?.bundleIdentifier ?? "")
            let resolvedLocalizedName = runningApp?.localizedName ?? ""
            let resolvedExecutableName: String = {
                if pid > 0, let path = resolveExecutableName(for: pid), !path.isEmpty {
                    return path
                }
                return runningApp?.executableURL?.lastPathComponent ?? ""
            }()

            let owner = AudioProcessOwner(
                pid: pid,
                bundleID: resolvedBundleID,
                executableName: resolvedExecutableName,
                localizedName: resolvedLocalizedName,
                isRunningInput: isInput,
                isRunningOutput: isOutput
            )
            if isInput {
                inputOwners.append(owner)
            }
            if isOutput {
                outputOwners.append(owner)
            }
        }

        return AudioOwnershipSnapshot(
            inputOwners: inputOwners,
            outputOwners: outputOwners,
            isAvailable: true
        )
    }

    @available(macOS 14.2, *)
    private func readUInt32Property(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    @available(macOS 14.2, *)
    private func readPIDProperty(_ objectID: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    @available(macOS 14.2, *)
    private func readCFStringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &ref)
        guard status == noErr, let cfStr = ref?.takeRetainedValue() else { return nil }
        return cfStr as String
    }

    private func resolveExecutableName(for pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is 4096 bytes on macOS
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = String(cString: buffer)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}
