import Foundation

public struct FaceObservationSample: Equatable {
    /// Normalized face bounding-box width in [0, 1]. Larger means closer to camera.
    public let widthRatio: Double
    /// Normalized face bounding-box center Y in [0, 1] (Vision coordinates: 0 = bottom, 1 = top). Lower means slouching/head down.
    public let centerY: Double
    /// Absolute head roll angle in degrees (optional).
    public let rollDegrees: Double

    public init(widthRatio: Double, centerY: Double, rollDegrees: Double = 0) {
        self.widthRatio = widthRatio
        self.centerY = centerY
        self.rollDegrees = rollDegrees
    }
}

public struct PostureBaseline: Codable, Equatable {
    public let widthRatio: Double
    public let centerY: Double
    public let calibratedAtISO: String

    public init(widthRatio: Double, centerY: Double, calibratedAtISO: String) {
        self.widthRatio = widthRatio
        self.centerY = centerY
        self.calibratedAtISO = calibratedAtISO
    }
}

public enum PostureIssue: String, Codable, Equatable {
    case tooClose
    case slouching
    case headTilted
}

/// Evaluates relative posture & screen distance with continuous debounce (30-60s) and cooldown (10m).
public final class PostureEvaluator {
    public var baseline: PostureBaseline?
    public var closeWidthMultiplier: Double
    public var slouchDropThreshold: Double
    public var headTiltDegreesThreshold: Double
    public var debounceSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval

    private var violationStartTime: TimeInterval?
    private var activeIssue: PostureIssue?
    private var lastAlertTime: TimeInterval = -.infinity

    public init(
        baseline: PostureBaseline? = nil,
        closeWidthMultiplier: Double = 1.28,
        slouchDropThreshold: Double = 0.14,
        headTiltDegreesThreshold: Double = 22.0,
        debounceSeconds: TimeInterval = 40.0,
        cooldownSeconds: TimeInterval = 600.0
    ) {
        self.baseline = baseline
        self.closeWidthMultiplier = closeWidthMultiplier
        self.slouchDropThreshold = slouchDropThreshold
        self.headTiltDegreesThreshold = headTiltDegreesThreshold
        self.debounceSeconds = debounceSeconds
        self.cooldownSeconds = cooldownSeconds
    }

    public func calibrate(with sample: FaceObservationSample, nowISO: String) -> PostureBaseline {
        let b = PostureBaseline(widthRatio: sample.widthRatio, centerY: sample.centerY, calibratedAtISO: nowISO)
        self.baseline = b
        self.violationStartTime = nil
        self.activeIssue = nil
        return b
    }

    /// Feed a low-frequency sample. Returns a PostureIssue only when sustained >= debounceSeconds and outside cooldownSeconds.
    public func evaluate(sample: FaceObservationSample?, at now: TimeInterval) -> PostureIssue? {
        guard let sample, let base = baseline else {
            violationStartTime = nil
            activeIssue = nil
            return nil
        }

        let detected: PostureIssue?
        if sample.widthRatio >= base.widthRatio * closeWidthMultiplier {
            detected = .tooClose
        } else if (base.centerY - sample.centerY) >= slouchDropThreshold {
            detected = .slouching
        } else if abs(sample.rollDegrees) >= headTiltDegreesThreshold {
            detected = .headTilted
        } else {
            detected = nil
        }

        guard let issue = detected else {
            violationStartTime = nil
            activeIssue = nil
            return nil
        }

        if activeIssue != issue {
            activeIssue = issue
            violationStartTime = now
            return nil
        }

        guard let start = violationStartTime else {
            violationStartTime = now
            return nil
        }

        if (now - start) >= debounceSeconds && (now - lastAlertTime) >= cooldownSeconds {
            lastAlertTime = now
            violationStartTime = nil
            activeIssue = nil
            return issue
        }
        return nil
    }
}
