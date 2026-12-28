import AVFoundation
import Foundation
import Vision
import FreeWindowNextCore

enum CalibrationCaptureResult {
    case sample(FaceObservationSample)
    case noFaceDetected
    case permissionDenied
    case unavailable
    case interrupted
}

/// Pure in-memory intermittent AVFoundation + Vision presence & relative posture monitor.
/// Guarantees ZERO disk image writes, ~20s duty-cycled single-frame bursts (session immediately torn down after capture),
/// on-demand single-frame capture for calibration, and <= 1s hardware release on meeting/mic/battery/lock/sleep.
final class CameraPostureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private struct BurstState {
        let id: UInt64
        let isCalibration: Bool
        let startedAt: TimeInterval
        let deadline: TimeInterval
        var framesReceived: Int = 0
        var lastVisionAttemptAt: TimeInterval = 0
        var timeoutItem: DispatchWorkItem?
        var calibrationCompletion: ((CalibrationCaptureResult) -> Void)?
    }

    private let sessionQueue = DispatchQueue(label: "com.freewindow.next.camera.session")
    private let stateLock = NSLock()

    private var captureSession: AVCaptureSession?
    private var activeBurst: BurstState?

    private var _generation: UInt64 = 0
    private var _isSamplingActive = false
    private var _lastBurstScheduledAt: TimeInterval = 0
    private var _latestFaceSample: FaceObservationSample?
    private var _lastFaceSeenAt: TimeInterval = 0
    private var _lastSampleUpdatedAt: TimeInterval = 0

    let sampleInterval: TimeInterval = CameraGatePolicy.defaultSampleIntervalSeconds
    let faceFreshWindow: TimeInterval = CameraGatePolicy.defaultFaceFreshWindowSeconds
    private let calibrationReuseWindow: TimeInterval = 3.0
    private let periodicNoFaceWindow: TimeInterval = 1.2
    private let burstTimeoutSeconds: TimeInterval = 2.8
    private let warmupFramesToSkip = 2
    private let visionRetryInterval: TimeInterval = 0.25

    var onFaceSample: ((FaceObservationSample?) -> Void)?

    var isSamplingActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isSamplingActive
    }

    var latestFaceSample: FaceObservationSample? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _latestFaceSample
    }

    var isFaceRecentlyPresent: Bool {
        stateLock.lock()
        let seenAt = _lastFaceSeenAt
        stateLock.unlock()
        return CameraGatePolicy.isFaceRecentlyPresent(
            lastFaceSeenAt: seenAt,
            now: Date().timeIntervalSince1970,
            freshWindow: faceFreshWindow
        )
    }

    func resetScheduleForImmediateSample() {
        stateLock.lock()
        _lastBurstScheduledAt = 0
        stateLock.unlock()
    }

    /// Triggers one short intermittent burst every `sampleInterval` (~20s) when allowed by CameraGatePolicy.
    /// Does nothing between bursts so the camera hardware stays powered off most of the time.
    func scheduleIntermittentSampleIfDue(now: TimeInterval = Date().timeIntervalSince1970) {
        stateLock.lock()
        if _isSamplingActive {
            stateLock.unlock()
            return
        }
        if _lastBurstScheduledAt > 0 && (now - _lastBurstScheduledAt) < sampleInterval {
            stateLock.unlock()
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            _generation &+= 1
            let gen = _generation
            _isSamplingActive = true
            _lastBurstScheduledAt = now
            stateLock.unlock()
            sessionQueue.async { [weak self] in
                self?.beginBurstOnQueue(generation: gen, isCalibration: false, completion: nil)
            }
        case .notDetermined:
            _generation &+= 1
            let gen = _generation
            _lastBurstScheduledAt = now
            stateLock.unlock()
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self, granted else { return }
                self.stateLock.lock()
                guard self._generation == gen, !self._isSamplingActive else {
                    self.stateLock.unlock()
                    return
                }
                self._isSamplingActive = true
                self._lastBurstScheduledAt = Date().timeIntervalSince1970
                self.stateLock.unlock()
                self.sessionQueue.async { [weak self] in
                    self?.beginBurstOnQueue(generation: gen, isCalibration: false, completion: nil)
                }
            }
        default:
            _lastBurstScheduledAt = now
            stateLock.unlock()
        }
    }

    /// Captures a single face observation on demand for posture calibration, then immediately tears down the camera.
    /// Reuses a fresh sample captured within the last 3 seconds if available.
    func captureSingleSampleForCalibration(completion: @escaping (CalibrationCaptureResult) -> Void) {
        let now = Date().timeIntervalSince1970
        stateLock.lock()
        if let fresh = _latestFaceSample,
           _lastSampleUpdatedAt > 0,
           (now - _lastSampleUpdatedAt) <= calibrationReuseWindow {
            stateLock.unlock()
            DispatchQueue.main.async {
                completion(.sample(fresh))
            }
            return
        }
        stateLock.unlock()

        let launchCapture = { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            self._generation &+= 1
            let gen = self._generation
            self._isSamplingActive = true
            self._lastBurstScheduledAt = Date().timeIntervalSince1970
            self.stateLock.unlock()
            self.sessionQueue.async { [weak self] in
                self?.beginBurstOnQueue(generation: gen, isCalibration: true, completion: completion)
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            launchCapture()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    launchCapture()
                } else {
                    DispatchQueue.main.async {
                        completion(.permissionDenied)
                    }
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async {
                completion(.permissionDenied)
            }
        @unknown default:
            DispatchQueue.main.async {
                completion(.unavailable)
            }
        }
    }

    /// Immediately cancels any active burst and releases camera hardware (<= 1s B4 gate).
    func stopImmediately(synchronous: Bool = false) {
        stateLock.lock()
        _generation &+= 1
        let hadActivity = _isSamplingActive
        _isSamplingActive = false
        stateLock.unlock()

        let teardown = { [weak self] in
            guard let self else { return }
            if let pending = self.activeBurst {
                pending.timeoutItem?.cancel()
                let cb = pending.calibrationCompletion
                self.activeBurst = nil
                self.teardownSessionOnQueue()
                if let cb {
                    DispatchQueue.main.async { cb(.interrupted) }
                }
            } else if self.captureSession != nil || hadActivity {
                self.teardownSessionOnQueue()
            }
        }

        if synchronous {
            sessionQueue.sync(execute: teardown)
        } else {
            sessionQueue.async(execute: teardown)
        }
    }

    private func isGenerationCurrent(_ gen: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _generation == gen
    }

    private func beginBurstOnQueue(
        generation: UInt64,
        isCalibration: Bool,
        completion: ((CalibrationCaptureResult) -> Void)?
    ) {
        // Clean up any prior burst before starting a new one
        if let prev = activeBurst {
            prev.timeoutItem?.cancel()
            let prevCb = prev.calibrationCompletion
            activeBurst = nil
            teardownSessionOnQueue()
            if let prevCb {
                DispatchQueue.main.async { prevCb(.interrupted) }
            }
        }

        guard isGenerationCurrent(generation) else {
            clearSamplingFlagIfGeneration(generation)
            if let completion {
                DispatchQueue.main.async { completion(.interrupted) }
            }
            return
        }

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            clearSamplingFlagIfGeneration(generation)
            if let completion {
                DispatchQueue.main.async { completion(.unavailable) }
            }
            return
        }

        let session = AVCaptureSession()
        session.sessionPreset = .low
        guard session.canAddInput(input) else {
            clearSamplingFlagIfGeneration(generation)
            if let completion {
                DispatchQueue.main.async { completion(.unavailable) }
            }
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: sessionQueue)
        guard session.canAddOutput(output) else {
            clearSamplingFlagIfGeneration(generation)
            if let completion {
                DispatchQueue.main.async { completion(.unavailable) }
            }
            return
        }
        session.addOutput(output)

        // Re-check before activating hardware in case meeting/battery/lock arrived mid-setup
        guard isGenerationCurrent(generation) else {
            clearSamplingFlagIfGeneration(generation)
            if let completion {
                DispatchQueue.main.async { completion(.interrupted) }
            }
            return
        }

        let now = Date().timeIntervalSince1970
        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.handleBurstTimeoutOnQueue(generation: generation)
        }
        activeBurst = BurstState(
            id: generation,
            isCalibration: isCalibration,
            startedAt: now,
            deadline: now + burstTimeoutSeconds,
            timeoutItem: timeoutItem,
            calibrationCompletion: completion
        )
        captureSession = session
        sessionQueue.asyncAfter(deadline: .now() + burstTimeoutSeconds, execute: timeoutItem)
        session.startRunning()
    }

    private func handleBurstTimeoutOnQueue(generation: UInt64) {
        guard let burst = activeBurst, burst.id == generation else { return }
        finishBurstOnQueue(generation: generation, sample: nil, calibrationResult: .noFaceDetected)
    }

    private func finishBurstOnQueue(
        generation: UInt64,
        sample: FaceObservationSample?,
        calibrationResult: CalibrationCaptureResult?
    ) {
        guard let burst = activeBurst, burst.id == generation else { return }
        burst.timeoutItem?.cancel()
        let isCalibration = burst.isCalibration
        let cb = burst.calibrationCompletion
        activeBurst = nil

        teardownSessionOnQueue()

        let now = Date().timeIntervalSince1970
        stateLock.lock()
        if _generation == generation {
            _isSamplingActive = false
            _lastBurstScheduledAt = now
        }
        if let sample {
            _latestFaceSample = sample
            _lastFaceSeenAt = now
            _lastSampleUpdatedAt = now
        } else if !isCalibration {
            _latestFaceSample = nil
            _lastSampleUpdatedAt = now
        }
        stateLock.unlock()

        if isCalibration {
            if let cb {
                let result = calibrationResult ?? (sample.map { .sample($0) } ?? .noFaceDetected)
                DispatchQueue.main.async { cb(result) }
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onFaceSample?(sample)
            }
        }
    }

    private func teardownSessionOnQueue() {
        if let session = captureSession {
            if session.isRunning {
                session.stopRunning()
            }
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
            captureSession = nil
        }
    }

    private func clearSamplingFlagIfGeneration(_ gen: UInt64) {
        stateLock.lock()
        if _generation == gen {
            _isSamplingActive = false
        }
        stateLock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard var burst = activeBurst else {
            teardownSessionOnQueue()
            return
        }
        guard isGenerationCurrent(burst.id) else {
            burst.timeoutItem?.cancel()
            let cb = burst.calibrationCompletion
            activeBurst = nil
            teardownSessionOnQueue()
            if let cb {
                DispatchQueue.main.async { cb(.interrupted) }
            }
            return
        }

        burst.framesReceived += 1
        let now = Date().timeIntervalSince1970

        // Skip initial frames while camera auto-exposure settles
        if burst.framesReceived <= warmupFramesToSkip && now < burst.deadline {
            activeBurst = burst
            return
        }

        // Throttle Vision retries within the brief burst window
        if burst.lastVisionAttemptAt > 0 && (now - burst.lastVisionAttemptAt) < visionRetryInterval && now < burst.deadline {
            activeBurst = burst
            return
        }
        burst.lastVisionAttemptAt = now
        activeBurst = burst

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            if let face = request.results?.first {
                let rollDeg = (face.roll?.doubleValue ?? 0.0) * 180.0 / .pi
                let sample = FaceObservationSample(
                    widthRatio: Double(face.boundingBox.width),
                    centerY: Double(face.boundingBox.midY),
                    rollDegrees: rollDeg
                )
                finishBurstOnQueue(generation: burst.id, sample: sample, calibrationResult: .sample(sample))
                return
            }
        } catch {
            // Transient Vision error; allow retry until window ends
        }

        if burst.isCalibration {
            if now >= burst.deadline {
                finishBurstOnQueue(generation: burst.id, sample: nil, calibrationResult: .noFaceDetected)
            }
        } else {
            if (now - burst.startedAt) >= periodicNoFaceWindow || now >= burst.deadline {
                finishBurstOnQueue(generation: burst.id, sample: nil, calibrationResult: nil)
            }
        }
    }
}
