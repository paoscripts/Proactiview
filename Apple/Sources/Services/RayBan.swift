#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation
import MWDATCore
import MWDATCamera
import VideoToolbox
import CoreImage

private final class StreamDecodeResult: @unchecked Sendable {
    private let lock = NSLock()
    private var image: CVPixelBuffer?
    func set(_ value: CVPixelBuffer?) { lock.lock(); defer { lock.unlock() }; image = value }
    func get() -> CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return image }
}

private struct DecodedFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
}

private final class HEVCStreamDecoder: @unchecked Sendable {
    private let context = CIContext(options: [.useSoftwareRenderer: true])
    private let lock = NSLock()
    func jpeg(_ frame: DecodedFrame) -> Data? {
        let image = CIImage(cvPixelBuffer: frame.pixels)
        guard let cg = context.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.82)
    }
    private var session: VTDecompressionSession?
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }
    func decode(_ buffer: CMSampleBuffer) -> CVPixelBuffer? {
        if let pixels = CMSampleBufferGetImageBuffer(buffer) { return pixels }
        lock.lock(); defer { lock.unlock() }
        guard let format = CMSampleBufferGetFormatDescription(buffer) else { return nil }
        if let session, !VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) {
            VTDecompressionSessionInvalidate(session); self.session = nil
        }
        if session == nil {
            var created: VTDecompressionSession?
            guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: false] as CFDictionary,
                imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil,
                decompressionSessionOut: &created) == noErr else { return nil }
            session = created
        }
        guard let session else { return nil }
        let output = StreamDecodeResult()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: buffer, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { output.set(image) }
        }
        if status == kVTInvalidSessionErr { VTDecompressionSessionInvalidate(session); self.session = nil }
        guard status == noErr else { return nil }
        return output.get()
    }
}

private struct Problem: LocalizedError {
    let errorDescription:String?
    init(_ message:String,_ cause:Error?=nil) {
        errorDescription = message }
}
enum MetaReturn {
    static func accepts(_ url: URL, callback: String) -> Bool {
        guard let expected = URLComponents(string: callback),
              let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
              expected.scheme == "https", actual.scheme?.lowercased() == "https",
              actual.host?.lowercased() == expected.host?.lowercased(),
              actual.user == nil, actual.password == nil, actual.port == nil,
              !actual.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return false }
        let path = expected.percentEncodedPath
        return actual.percentEncodedPath == path || actual.percentEncodedPath.hasPrefix(path + "/")
    }
}
struct GlassesControls {
    let registered: Bool
    let cameraGranted: Bool?
    var showInstructions: Bool { !registered }
    var showPermission: Bool { registered && cameraGranted == false }
    var showConfirmation: Bool { registered && cameraGranted == true }
}

@MainActor final class RayBan:ObservableObject {
    static let shared=RayBan()
    static var configured: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") { return true }
        #endif
        guard let settings = Bundle.main.object(forInfoDictionaryKey: "MWDAT") as? [String: Any],
              let app = settings["MetaAppID"] as? String, let id = UInt64(app), id > 0,
              let token = settings["ClientToken"] as? String, !token.isEmpty, !token.hasPrefix("$("),
              let team = settings["TeamID"] as? String, !team.isEmpty else { return false }
        return true
    }
    @Published var status = L("rayban.disconnected")
    @Published var registered=false
    @Published private(set) var cameraGranted: Bool?
    @Published private(set) var cameraCheckFailed = false
    private var permissionCheck = UUID()
    @Published var busy=false
    @Published var failure:String?
    private(set) var enabled: Bool {
        get { Self.configured && UserDefaults.standard.bool(forKey:"rayban.enabled") }
        set { UserDefaults.standard.set(newValue,forKey:"rayban.enabled") }
    }
    private var selector: AutoDeviceSelector?
    private var ending: DeviceSession?
    private var endingStream: MWDATCamera.Stream?
    private func configure() throws -> any WearablesInterface {
        if selector == nil {
            try Wearables.configure()
            selector = AutoDeviceSelector(wearables: Wearables.shared)
        }
        return Wearables.shared
    }
    func refresh() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") { return }
        #endif
        let connected = enabled && (try? configure().registrationState) == .registered
        if registered != connected {
            permissionCheck = UUID()
            cameraGranted = nil
            cameraCheckFailed = false
            if failure == L("rayban.denied") || failure == L("rayban.retry") { failure = nil }
            registered = connected
        }
        let next = !connected ? L("rayban.disconnected") : selector?.activeDevice == nil ? L("rayban.waiting") : L("rayban.ready")
        if status != next { status = next }
    }

    var cameraAvailable: Bool {
        enabled && registered && selector?.activeDevice != nil && cameraGranted == true
    }

    func checkCamera() async {
        guard registered, !busy else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") { return }
        #endif
        let id = UUID()
        permissionCheck = id
        var permission = try? await configure().checkPermissionStatus(.camera)
        if permission == nil, permissionCheck == id, !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard permissionCheck == id, registered, !busy else { return }
            permission = try? await configure().checkPermissionStatus(.camera)
        }
        guard permissionCheck == id, !Task.isCancelled, registered, !busy else { return }
        // Brak wyniku z Meta nie jest odmową i nie powinien ponownie pokazywać przycisku zgody.
        cameraCheckFailed = permission == nil
        let granted = permission.map { $0 == .granted }
        if cameraGranted != granted { cameraGranted = granted }
        if granted == true && (failure == L("rayban.denied") || failure == L("rayban.retry")) { failure = nil }
    }
    func perform(_ action:() async throws -> Void) async {
        guard !busy else {return};busy=true;failure=nil
        permissionCheck = UUID()
        defer { busy=false;refresh() }
        do {try await action()} catch {failure = (error as? Problem)?.errorDescription ?? L("rayban.failed")}
    }
    func connect() async throws {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") {
            registered = true
            cameraGranted = false
            status = L("rayban.ready")
            return
        }
        #endif
        enabled=true
        try await register()
    }
    func disconnect() async throws {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") {
            registered = false
            cameraGranted = nil
            status = L("rayban.disconnected")
            return
        }
        #endif
        let api=try configure()
        try await api.startUnregistration()
        enabled=false
    }
    func accepts(_ url: URL) -> Bool {
        guard Self.configured, let settings = Bundle.main.object(forInfoDictionaryKey: "MWDAT") as? [String: Any],
              let link = settings["AppLinkURLScheme"] as? String else { return false }
        return MetaReturn.accepts(url, callback: link)
    }
    func register() async throws {
        let api = try configure()
        if api.registrationState != .registered { try await api.startRegistration() }
    }
    func callback(_ url: URL) async throws {
        guard accepts(url) else { return }
        _ = try configure()
        _ = try await Wearables.shared.handleUrl(url)
    }
    func authorize() async throws {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestMeta") {
            cameraGranted = true
            return
        }
        #endif
        let api = try configure()
        guard api.registrationState == .registered else { throw Problem(L("rayban.connect_first")) }
        if try await api.checkPermissionStatus(.camera) != .granted {
            guard try await api.requestPermission(.camera) == .granted else { throw Problem(L("rayban.denied")) }
        }
        cameraCheckFailed = false
        cameraGranted = true
    }
    private var owner = UUID()
    private var streaming = false
    func watch(fps: UInt, onAvailable: () -> Void, _ deliver:@escaping (Data?)->Void) async {
        guard enabled, !Task.isCancelled else {return}
        let id = UUID()
        owner = id
        let retryDelays = [4, 12, 30, 60]
        var retries = 0
        var readySince: ContinuousClock.Instant?
        var reportedAvailability = false
        while !Task.isCancelled && enabled && owner == id {
            refresh()
            if registered, selector?.activeDevice != nil, !reportedAvailability {
                reportedAvailability = true
                onAvailable()
            }
            guard registered, selector?.activeDevice != nil, !streaming else {
                readySince = nil
                do {try await Task.sleep(for:.milliseconds(500))} catch {return}
                continue
            }
            if readySince == nil {readySince = .now}
            guard let since = readySince, since.duration(to:.now) >= .seconds(1) else {
                do {try await Task.sleep(for:.milliseconds(250))} catch {return}
                continue
            }
            streaming = true
            var reason = L("rayban.stopped")
            var deliverySince: ContinuousClock.Instant?
            var lastDelivery: ContinuousClock.Instant?
            do {try await streamFrames(id, fps: fps) { data in
                if data != nil {
                    let now = ContinuousClock.now
                    if lastDelivery.map({ $0.duration(to:now) > .seconds(2) }) ?? true {
                        deliverySince = now
                    }
                    lastDelivery = now
                    if let since = deliverySince, since.duration(to:now) >= .seconds(30) {
                        retries = 0
                    }
                }
                deliver(data)
            }} catch {
                reason = (error as? Problem)?.errorDescription ?? L("rayban.failed")
            }
            streaming = false
            guard owner == id, !Task.isCancelled else {return}
            deliver(nil)
            guard enabled else {return}
            failure = reason
            guard retries < retryDelays.count else {
                failure = L("rayban.paused")
                return
            }
            let wait = retryDelays[retries]
            retries += 1
            readySince = nil
            do {try await Task.sleep(for:.seconds(wait))} catch {return}
        }
    }
    private func streamFrames(_ id:UUID, fps: UInt, _ deliver:@escaping (Data?)->Void) async throws {
        let api = try configure()
        guard api.registrationState == .registered else { throw Problem(L("rayban.connect_first")) }
        guard try await api.checkPermissionStatus(.camera) == .granted else { throw Problem(L("rayban.retry")) }
        guard let selector else { throw Problem(L("rayban.failed")) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while selector.activeDevice == nil || ending.map({ $0.state != .stopped && $0.state != .idle }) == true || endingStream.map({ $0.state != .stopped }) == true {
            guard enabled, owner == id else { return }
            guard ContinuousClock.now < deadline else { throw Problem(L("rayban.failed")) }
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard enabled, owner == id else { return }
        ending = nil; endingStream = nil
        let device = try api.createSession(deviceSelector: selector)
        var stream: MWDATCamera.Stream?
        let decoder = HEVCStreamDecoder()
        let (frames, pipe) = AsyncThrowingStream<DecodedFrame, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var tokens: [any AnyListenerToken] = [device.errorPublisher.listen { pipe.finish(throwing: Problem(L("rayban.failed"), $0)) }, device.statePublisher.listen { if $0 == .stopped { pipe.finish(throwing: Problem(L("rayban.stopped")) ) } }]
        defer {
            pipe.finish(); stream?.stop(); device.stop(); ending = device; endingStream = stream
            let old = tokens
            Task { for token in old { await token.cancel() } }
        }
        try device.start()
        let startedBy = ContinuousClock.now.advanced(by: .seconds(12))
        while device.state != .started {
            guard enabled, owner == id else { return }
            if device.state == .stopped || ContinuousClock.now >= startedBy { throw Problem(L("rayban.failed")) }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard enabled, owner == id else { return }
        let config=StreamConfiguration(videoCodec:.hvc1, resolution: .high, frameRate: fps)
        guard let camera = try device.addCamera(config: config) else { throw Problem(L("rayban.failed")) }
        let video = camera.stream
        stream = video
        tokens += [video.videoFramePublisher.listen { frame in
            if let pixels = decoder.decode(frame.sampleBuffer) { pipe.yield(DecodedFrame(pixels: pixels)) }
        }, video.errorPublisher.listen { error in
            let stage: String
            switch error {
            case .audioStreamingError: stage = L("rayban.failed")
            case .videoStreamingError: stage = L("rayban.failed")
            case .permissionDenied: stage = L("rayban.denied")
            default: stage = L("rayban.failed")
            }
            pipe.finish(throwing: Problem(stage, error))
        }]
        let start = ContinuousClock.now
        var last: ContinuousClock.Instant?
        var streak = 0
        var active = false
        var deadlineFrame = start.advanced(by:.seconds(20))
        let watchdog = Task { @MainActor in
            while !Task.isCancelled {
                try await Task.sleep(for:.milliseconds(500))
                guard enabled, owner == id else { pipe.finish(); return }
                // Dostępność selektora nie przesądza o stanie otwartej sesji.
                if ContinuousClock.now >= deadlineFrame {
                    pipe.finish(throwing:Problem(L("rayban.timeout")))
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        video.start()
        for try await value in frames {
            try Task.checkCancellation()
            guard enabled, owner == id else {return}
            guard let jpeg = await Task.detached(priority: .utility, operation: {
                decoder.jpeg(value)
            }).value else { continue }
            guard enabled, owner == id, !Task.isCancelled else { return }
            let now = ContinuousClock.now
            if let previous = last, previous.duration(to:now) > .seconds(2) {
                streak = 0
            }
            last = now
            streak += 1
            guard streak >= 3 else {continue}
            if !active {
                active = true
                failure = nil
            }
            deadlineFrame = now.advanced(by:.seconds(18))
            deliver(jpeg)
        }
    }
}

struct RayBanSettings:View {
    @ObservedObject private var ray=RayBan.shared
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var permissionFocused: Bool
    var body:some View {
        let controls = GlassesControls(registered: ray.registered, cameraGranted: ray.cameraGranted)
        Form {
            Text(ray.status)
            if controls.showInstructions { Text(L("rayban.instructions")) }
            if let error=ray.failure { Text(error) }
            else if ray.cameraCheckFailed { Text(L("rayban.failed")) }
            Button(ray.registered ? L("rayban.disconnect"):L("rayban.connect")) {
                Task { await ray.perform { if ray.registered {try await ray.disconnect()} else {try await ray.connect()} } }
            }.disabled(ray.busy)
            if controls.showPermission {
                Button(L("rayban.allow")) {
                    Task { await ray.perform { try await ray.authorize() } }
                }
                .disabled(ray.busy)
                .accessibilityHint(L("rayban.hint"))
            } else if controls.showConfirmation {
                Text(L("rayban.allowed"))
                    .accessibilityFocused($permissionFocused)
            }
        }
        .navigationTitle(L("rayban.title"))
        .onChange(of: controls.showPermission) { wasVisible, visible in
            if wasVisible && !visible && ray.cameraGranted == true { permissionFocused = true }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            var checked = false
            while !Task.isCancelled {
                ray.refresh()
                if !ray.registered { checked = false }
                if ray.registered && !checked && !ray.busy {
                    await ray.checkCamera()
                    checked = ray.cameraGranted != nil || ray.cameraCheckFailed
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
#endif
