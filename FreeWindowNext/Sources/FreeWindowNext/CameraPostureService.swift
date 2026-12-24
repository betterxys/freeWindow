import AVFoundation
import Foundation
import Vision
import FreeWindowNextCore

/// Pure in-memory AVFoundation + Vision presence & relative posture monitor.
/// Guarantees ZERO disk image writes and <= 1s synchronous hardware release on meeting/mic detection (B4).
final class CameraPostureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let sessionQueue = DispatchQueue(label: "com.freewindow.next.camera.session")
    private var captureSession: AVCaptureSession?
    private var isRunning = false
    private var lastProcessedAt: TimeInterval = 0
    private let sampleInterval: TimeInterval = 3.0

    private(set) var latestFaceSample: FaceObservationSample?
    private(set) var lastFaceSeenAt: TimeInterval = 0
    var onFaceSample: ((FaceObservationSample?) -> Void)?

    var isFaceRecentlyPresent: Bool {
        (Date().timeIntervalSince1970 - lastFaceSeenAt) <= 10.0
    }

    func startIfAuthorized() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted { self?.startSession() }
            }
        default:
            break
        }
    }

    private func startSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isRunning else { return }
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

            self.captureSession = session
            self.isRunning = true
            session.startRunning()
        }
    }

    /// Immediately stops AVCaptureSession and releases camera hardware (well within <= 1s B4 gate).
    func stopImmediately() {
        sessionQueue.sync {
            guard let session = self.captureSession else {
                self.isRunning = false
                return
            }
            if session.isRunning {
                session.stopRunning()
            }
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
            self.captureSession = nil
            self.isRunning = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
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
                self.latestFaceSample = sample
                self.lastFaceSeenAt = now
                DispatchQueue.main.async { [weak self] in
                    self?.onFaceSample?(sample)
                }
            } else {
                self.latestFaceSample = nil
                DispatchQueue.main.async { [weak self] in
                    self?.onFaceSample?(nil)
                }
            }
        } catch {
            // Silently ignore transient Vision error
        }
    }
}
