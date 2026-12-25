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

    public static func makeLocalISOString(from date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.timeZone = timeZone
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    /// Formats `calibratedAtISO` (supporting both UTC `Z` and local-offset ISO8601 strings) into local `HH:mm`.
    public func localHHmmString(timeZone: TimeZone = .current) -> String {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        let parsed = withFrac.date(from: calibratedAtISO) ?? standard.date(from: calibratedAtISO)
        if let date = parsed {
            let df = DateFormatter()
            df.calendar = Calendar(identifier: .gregorian)
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = timeZone
            df.dateFormat = "HH:mm"
            return df.string(from: date)
        }
        return String(calibratedAtISO.prefix(16))
    }
}

public enum PostureIssue: String, Codable, Equatable {
    case tooClose
    case slouching
    case headTilted
}

/// Evaluates relative posture & screen distance with continuous debounce (~40s, e.g. 2-3 consecutive 20s samples) and cooldown (10m).
public final class PostureEvaluator {
    public var baseline: PostureBaseline?
    public var closeWidthMultiplier: Double
    public var slouchDropThreshold: Double
    public var headTiltDegreesThreshold: Double
    public var debounceSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval
    /// Maximum allowed gap between consecutive samples before resetting continuous violation tracking.
    public var maxSampleGapSeconds: TimeInterval

    private var violationStartTime: TimeInterval?
    private var lastViolationSampleTime: TimeInterval?
    private var activeIssue: PostureIssue?
    private var lastAlertTime: TimeInterval = -.infinity

    public init(
        baseline: PostureBaseline? = nil,
        closeWidthMultiplier: Double = 1.28,
        slouchDropThreshold: Double = 0.14,
        headTiltDegreesThreshold: Double = 22.0,
        debounceSeconds: TimeInterval = 40.0,
        cooldownSeconds: TimeInterval = 600.0,
        maxSampleGapSeconds: TimeInterval = 90.0
    ) {
        self.baseline = baseline
        self.closeWidthMultiplier = closeWidthMultiplier
        self.slouchDropThreshold = slouchDropThreshold
        self.headTiltDegreesThreshold = headTiltDegreesThreshold
        self.debounceSeconds = debounceSeconds
        self.cooldownSeconds = cooldownSeconds
        self.maxSampleGapSeconds = maxSampleGapSeconds
    }

    public func calibrate(with sample: FaceObservationSample, nowISO: String) -> PostureBaseline {
        let b = PostureBaseline(widthRatio: sample.widthRatio, centerY: sample.centerY, calibratedAtISO: nowISO)
        self.baseline = b
        self.violationStartTime = nil
        self.lastViolationSampleTime = nil
        self.activeIssue = nil
        return b
    }

    /// Feed a low-frequency sample. Returns a PostureIssue only when sustained >= debounceSeconds and outside cooldownSeconds.
    public func evaluate(sample: FaceObservationSample?, at now: TimeInterval) -> PostureIssue? {
        guard let sample, let base = baseline else {
            violationStartTime = nil
            lastViolationSampleTime = nil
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
            lastViolationSampleTime = nil
            activeIssue = nil
            return nil
        }

        if activeIssue != issue {
            activeIssue = issue
            violationStartTime = now
            lastViolationSampleTime = now
            return nil
        }

        // If sampling was paused (e.g. battery/meeting/lock) for longer than maxSampleGapSeconds, restart debounce window.
        if let lastTime = lastViolationSampleTime, (now - lastTime) > maxSampleGapSeconds {
            violationStartTime = now
            lastViolationSampleTime = now
            return nil
        }
        lastViolationSampleTime = now

        guard let start = violationStartTime else {
            violationStartTime = now
            return nil
        }

        if (now - start) >= debounceSeconds && (now - lastAlertTime) >= cooldownSeconds {
            lastAlertTime = now
            violationStartTime = nil
            lastViolationSampleTime = nil
            activeIssue = nil
            return issue
        }
        return nil
    }
}
