import AVFoundation
import Foundation
import Vision
import FreeWindowNextCore

/// Pure in-memory AVFoundation + Vision presence & relative posture monitor.
/// Guarantees ZERO disk image writes, thread-safe state access, non-blocking main thread, and <= 1s hardware release on meeting/mic detection (B4).
final class CameraPostureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let sessionQueue = DispatchQueue(label: "com.freewindow.next.camera.session")
    private let stateLock = NSLock()
    private var captureSession: AVCaptureSession?
    private var _sessionActive = false
    private var _desiredRunning = false
    private var lastProcessedAt: TimeInterval = 0
    private let sampleInterval: TimeInterval = 3.0

    private var _latestFaceSample: FaceObservationSample?
    private var _lastFaceSeenAt: TimeInterval = 0
    var onFaceSample: ((FaceObservationSample?) -> Void)?

    var latestFaceSample: FaceObservationSample? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _latestFaceSample
    }

    var isFaceRecentlyPresent: Bool {
        stateLock.lock()
        let seenAt = _lastFaceSeenAt
        stateLock.unlock()
        return (Date().timeIntervalSince1970 - seenAt) <= 10.0
    }

    private var isDesiredRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _desiredRunning
    }

    func startIfAuthorized() {
        stateLock.lock()
        _desiredRunning = true
        let alreadyActive = _sessionActive
        stateLock.unlock()
        if alreadyActive { return }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self, granted, self.isDesiredRunning else { return }
                self.startSession()
            }
        default:
            break
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldRun = self._desiredRunning && !self._sessionActive
            self.stateLock.unlock()
            guard shouldRun else { return }

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                return
            }
            let session = AVCaptureSession()
            session.sessionPreset = .low
            guard session.canAddInput(input) else { return }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: self.sessionQueue)
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)

            // Re-check before starting hardware in case meeting/disable arrived mid-setup
            guard self.isDesiredRunning else { return }

            self.captureSession = session
            self.stateLock.lock()
            self._sessionActive = true
            self.stateLock.unlock()
            session.startRunning()
        }
    }

    /// Stops AVCaptureSession and releases camera hardware (well within <= 1s B4 gate) without blocking the main thread when idle.
    func stopImmediately(synchronous: Bool = false) {
        stateLock.lock()
        _desiredRunning = false
        let wasActive = _sessionActive
        stateLock.unlock()

        guard wasActive else { return }

        let teardown = { [weak self] in
            guard let self else { return }
            // If re-enabled before teardown ran (non-termination), honor latest desired state
            if !synchronous && self.isDesiredRunning { return }
            if let session = self.captureSession {
                if session.isRunning {
                    session.stopRunning()
                }
                for input in session.inputs { session.removeInput(input) }
                for output in session.outputs { session.removeOutput(output) }
                self.captureSession = nil
            }
            self.stateLock.lock()
            self._sessionActive = false
            self._latestFaceSample = nil
            self.stateLock.unlock()
        }

        if synchronous {
            sessionQueue.sync(execute: teardown)
        } else {
            sessionQueue.async(execute: teardown)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isDesiredRunning else { return }
        let now = Date().timeIntervalSince1970
        guard (now - lastProcessedAt) >= sampleInterval else { return }
        lastProcessedAt = now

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
                stateLock.lock()
                _latestFaceSample = sample
                _lastFaceSeenAt = now
                stateLock.unlock()
                DispatchQueue.main.async { [weak self] in
                    self?.onFaceSample?(sample)
                }
            } else {
                stateLock.lock()
                _latestFaceSample = nil
                stateLock.unlock()
                DispatchQueue.main.async { [weak self] in
                    self?.onFaceSample?(nil)
                }
            }
        } catch {
            // Silently ignore transient Vision error
        }
    }
}
