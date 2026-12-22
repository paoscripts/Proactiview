#if os(iOS)
import CoreImage
import CoreMedia
import Foundation
import ReplayKit

final class IOSScreenCaptureController: @unchecked Sendable {
    private let recorder = RPScreenRecorder.shared()
    private let queue = DispatchQueue(label: "pl.proactivelive.ios-screen-capture")
    private let context = CIContext()
    private var frameHandler: (@Sendable (Data) -> Void)?
    private var lastFrameTime = Date.distantPast

    func start(frameHandler: @escaping @Sendable (Data) -> Void) async throws {
        guard !recorder.isRecording else { return }
        self.frameHandler = frameHandler
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            recorder.startCapture { [weak self] sample, type, error in
                guard error == nil, type == .video else { return }
                self?.handle(sample)
            } completionHandler: { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    func stop() async {
        frameHandler = nil
        guard recorder.isRecording else { return }
        await withCheckedContinuation { continuation in
            recorder.stopCapture { _ in continuation.resume() }
        }
    }

    private func handle(_ sample: CMSampleBuffer) {
        guard sample.isValid, let imageBuffer = sample.imageBuffer else { return }
        queue.async { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastFrameTime) >= 0.9 else { return }
            self.lastFrameTime = Date()
            let source = CIImage(cvImageBuffer: imageBuffer)
            let scale = min(1, 1280 / max(1, source.extent.width))
            let image = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let jpeg = self.context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.68
            ]) else { return }
            self.frameHandler?(jpeg)
        }
    }
}
#endif
