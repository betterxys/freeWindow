import AppKit
import CoreAudio
import CoreGraphics

struct LiveSystemSignals {
    let idleSeconds: TimeInterval
    let audioInputInUse: Bool
    let screenShareActive: Bool
    let frontmostMeetingApp: Bool
    let frontmostAppName: String
}

/// Collects live meeting & HID idle signals with ZERO EventKit and NEVER treating background meeting apps as active meetings (B2/B4).
final class BusySignalService {
    static let shared = BusySignalService()

    private let meetingAppKeywords = [
        "tencentmeeting", "wemeet", "voov", "zoom", "teams", "feishu meeting", "lark meeting", "webex", "facetime"
    ]

    func collect() -> LiveSystemSignals {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let mic = isAudioInputInUse()
        let share = isDisplayMirrored()
        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front?.localizedName ?? "Unknown"
        let frontBundle = (front?.bundleIdentifier ?? "").lowercased()
        let frontLower = frontName.lowercased()
        let frontMeeting = meetingAppKeywords.contains { kw in
            frontLower.contains(kw) || frontBundle.contains(kw)
        }
        return LiveSystemSignals(
            idleSeconds: max(0, idle),
            audioInputInUse: mic,
            screenShareActive: share,
            frontmostMeetingApp: frontMeeting,
            frontmostAppName: frontName
        )
    }

    private func isDisplayMirrored() -> Bool {
        var displayCount: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displays, &displayCount) == .success else { return false }
        for i in 0..<Int(displayCount) {
            if CGDisplayIsInMirrorSet(displays[i]) != 0 {
                return true
            }
        }
        return false
    }

    private func isAudioInputInUse() -> Bool {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize, &devices) == noErr else {
            return false
        }
        for dev in devices {
            if hasInputStreams(dev) && isDeviceRunningSomewhere(dev) {
                return true
            }
        }
        return false
    }

    private func hasInputStreams(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func isDeviceRunningSomewhere(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
