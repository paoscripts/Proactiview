#if os(macOS)
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

final class MacScreenCaptureController: NSObject, SCStreamOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "pl.proactivelive.screen-capture")
    private let context = CIContext()
    private var stream: SCStream?
    private var frameHandler: (@Sendable (Data) -> Void)?
    private var lastFrameTime = Date.distantPast

    func start(frameHandler: @escaping @Sendable (Data) -> Void) async throws {
        guard stream == nil else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw MacScreenCaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        let scale = min(1, 1280 / max(1, Double(display.width)))
        configuration.width = max(1, Int(Double(display.width) * scale))
        configuration.height = max(1, Int(Double(display.height) * scale))
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 2
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.frameHandler = frameHandler
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        frameHandler = nil
        try? await stream.stopCapture()
        try? stream.removeStreamOutput(self, type: .screen)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              Date().timeIntervalSince(lastFrameTime) >= 0.9,
              let imageBuffer = sampleBuffer.imageBuffer else { return }
        lastFrameTime = Date()
        let image = CIImage(cvImageBuffer: imageBuffer)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let jpeg = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.68
        ]) else { return }
        frameHandler?(jpeg)
    }
}

enum MacScreenCaptureError: LocalizedError {
    case noDisplay

    var errorDescription: String? { L("call.screen_error") }
}
#endif
