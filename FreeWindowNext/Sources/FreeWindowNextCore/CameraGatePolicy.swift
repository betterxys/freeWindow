import Foundation

public struct CameraGateSignals: Equatable {
    public var cameraPostureEnabled: Bool
    public var isOnACPower: Bool
    public var isScreenLocked: Bool
    public var isScreenAsleep: Bool
    public var isSystemAsleep: Bool
    public var phase: AutoPomodoroPhase
    public var shouldReleaseCameraImmediately: Bool
    public var manualDND: Bool

    public init(
        cameraPostureEnabled: Bool,
        isOnACPower: Bool,
        isScreenLocked: Bool = false,
        isScreenAsleep: Bool = false,
        isSystemAsleep: Bool = false,
        phase: AutoPomodoroPhase = .working,
        shouldReleaseCameraImmediately: Bool = false,
        manualDND: Bool = false
    ) {
        self.cameraPostureEnabled = cameraPostureEnabled
        self.isOnACPower = isOnACPower
        self.isScreenLocked = isScreenLocked
        self.isScreenAsleep = isScreenAsleep
        self.isSystemAsleep = isSystemAsleep
        self.phase = phase
        self.shouldReleaseCameraImmediately = shouldReleaseCameraImmediately
        self.manualDND = manualDND
    }
}

public enum CameraGateBlockReason: String, Equatable {
    case disabled
    case onBattery
    case systemAsleep
    case screenLocked
    case screenAsleep
    case meetingOrMic
    case pausedDND
    case breaking
    case pausedAway
}

public struct CameraGateDecision: Equatable {
    public let allowed: Bool
    public let reason: CameraGateBlockReason?

    public init(allowed: Bool, reason: CameraGateBlockReason?) {
        self.allowed = allowed
        self.reason = reason
    }
}

/// Pure policy determining whether intermittent camera sampling is allowed right now.
/// Requires AC power, unlocked/awake screen & system, active non-break/non-away/non-DND phase,
/// and zero active mic/meeting/screen-share signals.
public enum CameraGatePolicy {
    public static let defaultSampleIntervalSeconds: TimeInterval = 20.0
    public static let defaultFaceFreshWindowSeconds: TimeInterval = 30.0

    public static func evaluate(_ signals: CameraGateSignals) -> CameraGateDecision {
        if !signals.cameraPostureEnabled {
            return CameraGateDecision(allowed: false, reason: .disabled)
        }
        if !signals.isOnACPower {
            return CameraGateDecision(allowed: false, reason: .onBattery)
        }
        if signals.isSystemAsleep {
            return CameraGateDecision(allowed: false, reason: .systemAsleep)
        }
        if signals.isScreenLocked {
            return CameraGateDecision(allowed: false, reason: .screenLocked)
        }
        if signals.isScreenAsleep {
            return CameraGateDecision(allowed: false, reason: .screenAsleep)
        }
        if signals.shouldReleaseCameraImmediately || signals.phase == .pausedMeeting {
            return CameraGateDecision(allowed: false, reason: .meetingOrMic)
        }
        if signals.manualDND || signals.phase == .pausedDND {
            return CameraGateDecision(allowed: false, reason: .pausedDND)
        }
        if signals.phase == .breaking {
            return CameraGateDecision(allowed: false, reason: .breaking)
        }
        if signals.phase == .pausedAway {
            return CameraGateDecision(allowed: false, reason: .pausedAway)
        }
        return CameraGateDecision(allowed: true, reason: nil)
    }

    public static func isFaceRecentlyPresent(
        lastFaceSeenAt: TimeInterval,
        now: TimeInterval,
        freshWindow: TimeInterval = defaultFaceFreshWindowSeconds
    ) -> Bool {
        guard lastFaceSeenAt > 0, now >= lastFaceSeenAt else { return false }
        return (now - lastFaceSeenAt) <= freshWindow
    }
}
