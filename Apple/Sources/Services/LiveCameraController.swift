import AVFoundation
import CoreImage
import Foundation
import ImageIO

final class LiveCameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum CameraPosition: Sendable {
        case front
        case back
    }

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "pl.proactivelive.camera.session")
    private let outputQueue = DispatchQueue(label: "pl.proactivelive.camera.frames")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var currentDevice: AVCaptureDevice?
    private var frameHandler: (@Sendable (Data) -> Void)?
    private var lastFrameTime = Date.distantPast
    private var position: CameraPosition = .back
    private var isDeliveringFrames = false
    private var latestPhotoFrame: (data: Data, date: Date)?

    override init() {
        #if os(iOS)
        session.automaticallyConfiguresApplicationAudioSession = false
        #endif
        super.init()
    }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    var hasFrontCamera: Bool { device(for: .front) != nil }
    var hasBackCamera: Bool { device(for: .back) != nil }

    var hasTorch: Bool {
        lock.withCameraLock { currentDevice?.hasTorch == true } || device(for: .back)?.hasTorch == true
    }

    func start(position: CameraPosition, frameHandler: @escaping @Sendable (Data) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LiveCameraError.cameraUnavailable)
                    return
                }
                do {
                    try self.configure(position: position)
                    self.lock.withCameraLock {
                        self.frameHandler = frameHandler
                        self.isDeliveringFrames = true
                    }
                    if !self.session.isRunning { self.session.startRunning() }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func switchCamera(to position: CameraPosition) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LiveCameraError.cameraUnavailable)
                    return
                }
                do {
                    try self.configure(position: position)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func setTorch(enabled: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LiveCameraError.cameraUnavailable)
                    return
                }
                do {
                    guard let device = self.lock.withCameraLock({ self.currentDevice }), device.hasTorch else {
                        throw LiveCameraError.torchUnavailable
                    }
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    if enabled {
                        try device.setTorchModeOn(level: min(AVCaptureDevice.maxAvailableTorchLevel, 1))
                    } else {
                        device.torchMode = .off
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        lock.withCameraLock {
            isDeliveringFrames = false
            frameHandler = nil
            latestPhotoFrame = nil
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let device = self.lock.withCameraLock({ self.currentDevice }), device.hasTorch,
               device.torchMode != .off, (try? device.lockForConfiguration()) != nil {
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = Date()
        guard now.timeIntervalSince(lastFrameTime) >= 1 else { return }
        lastFrameTime = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let jpeg = context.jpegRepresentation(
            of: image,
            colorSpace: colorSpace,
            options: [
                CIImageRepresentationOption(
                    rawValue: kCGImageDestinationLossyCompressionQuality as String
                ): 0.62
            ]
        ) else { return }
        let handler = lock.withCameraLock { isDeliveringFrames ? frameHandler : nil }
        lock.withCameraLock { latestPhotoFrame = (jpeg, now) }
        handler?(jpeg)
    }

    func photoFrame(maximumAge: TimeInterval = 3) -> Data? {
        lock.withCameraLock {
            guard let frame = latestPhotoFrame,
                  Date().timeIntervalSince(frame.date) <= maximumAge else { return nil }
            return frame.data
        }
    }

    private func configure(position: CameraPosition) throws {
        let avPosition: AVCaptureDevice.Position = position == .front ? .front : .back
        guard let device = device(for: avPosition) else { throw LiveCameraError.cameraUnavailable }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: outputQueue)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .medium
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw LiveCameraError.cannotConfigure
        }
        session.addInput(input)
        session.addOutput(output)
        self.position = position
        lock.withCameraLock { currentDevice = device }
    }

    private func device(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        #if os(iOS)
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
        #else
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: position
        )
        return discovery.devices.first ?? AVCaptureDevice.default(for: .video)
        #endif
    }
}

enum LiveCameraError: LocalizedError {
    case cameraUnavailable
    case cannotConfigure
    case torchUnavailable

    var errorDescription: String? {
        switch self {
        case .cameraUnavailable: "Kamera jest niedostępna."
        case .cannotConfigure: "Nie udało się skonfigurować kamery."
        case .torchUnavailable: "Latarka nie jest dostępna dla wybranego aparatu."
        }
    }
}

private extension NSLock {
    func withCameraLock<T>(_ operation: () -> T) -> T {
        lock()
        defer { unlock() }
        return operation()
    }
}
