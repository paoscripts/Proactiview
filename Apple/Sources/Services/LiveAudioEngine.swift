import AVFoundation
import Foundation

final class LiveAudioEngine: @unchecked Sendable {
    static let inputSampleRate: Double = 16_000
    static let outputSampleRate: Double = 24_000

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var captureHandler: (@Sendable (Data) -> Void)?
    private var tapInstalled = false
    private var captureEnabled = true
    private var diagnosticHandler: (@Sendable (String) -> Void)?
    private var inputBufferCount = 0
    private var convertedBufferCount = 0
    private var healthCheckGeneration = 0
    private var playbackPacketCount = 0
    private var observers: [NSObjectProtocol] = []
    private var restartInProgress = false
    private var sessionInterrupted = false
    private var pendingPlaybackBuffers = 0
    private var playbackActivityHandler: (@Sendable (Bool) -> Void)?
    private var playbackSuspended = false

    static func requestRecordPermission() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        return await AVCaptureDevice.requestAccess(for: .audio)
        #endif
    }

    func start(
        captureHandler: @escaping @Sendable (Data) -> Void,
        diagnosticHandler: @escaping @Sendable (String) -> Void = { _ in }
    ) throws {
        guard !engine.isRunning else { return }
        try configurePlatformAudioSession()

        let input = engine.inputNode
        #if os(iOS)
        do {
            try input.setVoiceProcessingEnabled(true)
        } catch {
            throw LiveAudioError.voiceProcessingUnavailable(error.localizedDescription)
        }
        #endif
        let hardwareFormat = input.outputFormat(forBus: 0)
        guard hardwareFormat.channelCount > 0, hardwareFormat.sampleRate > 0 else {
            throw LiveAudioError.microphoneUnavailable
        }
        guard let captureFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.inputSampleRate,
            channels: 1,
            interleaved: false
        ), let playbackFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.outputSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: hardwareFormat, to: captureFormat) else {
            throw LiveAudioError.unsupportedFormat
        }

        self.converter = converter
        self.captureHandler = captureHandler
        self.captureEnabled = true
        self.diagnosticHandler = diagnosticHandler
        self.inputBufferCount = 0
        self.convertedBufferCount = 0
        self.playbackPacketCount = 0
        installDiagnosticsObservers()
        if !engine.attachedNodes.contains(player) { engine.attach(player) }
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)

        input.installTap(onBus: 0, bufferSize: 1_024, format: hardwareFormat) { [weak self] buffer, _ in
            self?.recordInputBuffer()
            self?.convertAndDeliver(buffer, targetFormat: captureFormat)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
            if !lock.withLock({ playbackSuspended }) { player.play() }
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            let inputs = session.currentRoute.inputs.map { "\($0.portType.rawValue):\($0.portName)" }
                .joined(separator: ",")
            diagnosticHandler(
                "audio: silnik uruchomiony=\(engine.isRunning) wejście=\(inputs.isEmpty ? "brak" : inputs) " +
                "sampleRate=\(session.sampleRate) inputAvailable=\(session.isInputAvailable)"
            )
            #else
            diagnosticHandler("audio: silnik uruchomiony=\(engine.isRunning)")
            #endif
            healthCheckGeneration += 1
            scheduleHealthCheck(generation: healthCheckGeneration, attempt: 1)
        } catch {
            stop()
            throw LiveAudioError.cannotStart(error.localizedDescription)
        }
    }

    func enqueuePlayback(_ pcm: Data) throws {
        guard !pcm.isEmpty else { return }
        // Bufor można bezpiecznie zaplanować podczas krótkiego restartu
        // AVAudioEngine; zostanie odtworzony po wznowieniu silnika. Brak
        // podłączenia węzła jest natomiast błędem i wcześniej powodował SIGABRT.
        guard player.engine != nil else {
            throw LiveAudioError.cannotStart("Silnik odtwarzania nie jest uruchomiony")
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.outputSampleRate,
            channels: 1,
            interleaved: false
        ) else { throw LiveAudioError.unsupportedFormat }
        let frames = AVAudioFrameCount(pcm.count / MemoryLayout<Int16>.size)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let destination = buffer.int16ChannelData?[0] else {
            throw LiveAudioError.invalidAudioData
        }
        buffer.frameLength = frames
        _ = pcm.copyBytes(to: UnsafeMutableBufferPointer(start: destination, count: Int(frames)))
        let becameActive = lock.withLock { () -> Bool in
            pendingPlaybackBuffers += 1
            return pendingPlaybackBuffers == 1
        }
        if becameActive { lock.withLock { playbackActivityHandler }?(true) }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.playbackCompleted()
        }
        if !lock.withLock({ playbackSuspended }), !player.isPlaying { player.play() }
        playbackPacketCount += 1
        if playbackPacketCount == 1 || playbackPacketCount.isMultiple(of: 10) {
            lock.withLock { diagnosticHandler }?(
                "odtwarzanie: pakiet=\(playbackPacketCount) klatki=\(frames) " +
                "playerPlaying=\(player.isPlaying) engineRunning=\(engine.isRunning)"
            )
        }
    }

    func enqueueBundledSound(named name: String) throws {
        guard let url = Bundle.main.url(forResource: name, withExtension: "caf", subdirectory: "Sounds")
                ?? Bundle.main.url(forResource: name, withExtension: "caf") else {
            throw LiveAudioError.invalidAudioData
        }
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let sourceFrames = AVAudioFrameCount(file.length)
        guard sourceFrames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceFrames),
              let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Self.outputSampleRate,
                channels: 1,
                interleaved: false
              ),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw LiveAudioError.unsupportedFormat
        }
        try file.read(into: source)
        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let targetCapacity = AVAudioFrameCount(ceil(Double(source.frameLength) * ratio)) + 1
        guard let target = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: targetCapacity) else {
            throw LiveAudioError.unsupportedFormat
        }
        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: target, error: &conversionError) { _, state in
            if suppliedInput {
                state.pointee = .endOfStream
                return nil
            }
            suppliedInput = true
            state.pointee = .haveData
            return source
        }
        guard conversionError == nil, status != .error, target.frameLength > 0,
              let samples = target.int16ChannelData?[0] else {
            throw LiveAudioError.invalidAudioData
        }
        try enqueuePlayback(Data(
            bytes: samples,
            count: Int(target.frameLength) * MemoryLayout<Int16>.size
        ))
    }

    func interruptPlayback() {
        player.stop()
        player.reset()
        let wasActive = lock.withLock { () -> Bool in
            let active = pendingPlaybackBuffers > 0
            pendingPlaybackBuffers = 0
            return active
        }
        if wasActive { lock.withLock { playbackActivityHandler }?(false) }
        if engine.isRunning, !lock.withLock({ playbackSuspended }) { player.play() }
    }

    func setPlaybackActivityHandler(_ handler: @escaping @Sendable (Bool) -> Void) {
        lock.withLock { playbackActivityHandler = handler }
    }

    func setPlaybackSuspended(_ suspended: Bool) {
        let changed = lock.withLock { () -> Bool in
            guard playbackSuspended != suspended else { return false }
            playbackSuspended = suspended
            return true
        }
        guard changed else { return }
        if suspended {
            player.pause()
        } else if engine.isRunning, !player.isPlaying {
            player.play()
        }
    }

    func setCaptureEnabled(_ enabled: Bool) {
        lock.withLock { captureEnabled = enabled }
    }

    func stop() {
        healthCheckGeneration += 1
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        player.stop()
        engine.stop()
        engine.reset()
        lock.withLock {
            converter = nil
            captureHandler = nil
            diagnosticHandler = nil
            pendingPlaybackBuffers = 0
            playbackActivityHandler = nil
            playbackSuspended = false
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        deactivatePlatformAudioSession()
    }

    private func convertAndDeliver(_ source: AVAudioPCMBuffer, targetFormat: AVAudioFormat) {
        let converterAndHandler = lock.withLock {
            captureEnabled ? (converter, captureHandler) : (nil, nil)
        }
        guard let converter = converterAndHandler.0,
              let handler = converterAndHandler.1 else { return }
        let ratio = targetFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * ratio)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if suppliedInput {
                state.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            state.pointee = .haveData
            return source
        }
        guard conversionError == nil,
              status != .error,
              output.frameLength > 0,
              let samples = output.int16ChannelData?[0] else { return }
        handler(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
        let diagnosticAndCount = lock.withLock { () -> ((@Sendable (String) -> Void)?, Int) in
            convertedBufferCount += 1
            let shouldLog = convertedBufferCount == 1 || convertedBufferCount.isMultiple(of: 25)
            return (shouldLog ? diagnosticHandler : nil, convertedBufferCount)
        }
        diagnosticAndCount.0?(
            "mikrofon: bufor skonwertowany nr=\(diagnosticAndCount.1) " +
            "wejścieKlatki=\(source.frameLength) wyjścieKlatki=\(output.frameLength)"
        )
    }

    private func recordInputBuffer() {
        let diagnosticAndCount = lock.withLock { () -> ((@Sendable (String) -> Void)?, Int) in
            inputBufferCount += 1
            let shouldLog = inputBufferCount == 1 || inputBufferCount.isMultiple(of: 25)
            return (shouldLog ? diagnosticHandler : nil, inputBufferCount)
        }
        diagnosticAndCount.0?("mikrofon: bufor wejściowy nr=\(diagnosticAndCount.1)")
    }

    private func playbackCompleted() {
        let becameInactive = lock.withLock { () -> Bool in
            guard pendingPlaybackBuffers > 0 else { return false }
            pendingPlaybackBuffers -= 1
            return pendingPlaybackBuffers == 0
        }
        if becameInactive { lock.withLock { playbackActivityHandler }?(false) }
    }

    private func installDiagnosticsObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.diagnosticHandler }?(
                "zdarzenie: zmiana konfiguracji AVAudioEngine running=\(self.engine.isRunning)"
            )
            if !self.engine.isRunning {
                self.restartAfterConfigurationChange()
            }
        })
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? UInt.max
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if type == AVAudioSession.InterruptionType.began.rawValue {
                self.sessionInterrupted = true
            } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                self.sessionInterrupted = false
                self.restartAfterConfigurationChange()
            }
            self.lock.withLock { self.diagnosticHandler }?(
                "zdarzenie: przerwanie sesji typ=\(type) opcje=\(options)"
            )
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? UInt.max
            let route = session.currentRoute.inputs.map(\.portName).joined(separator: ",")
            self.lock.withLock { self.diagnosticHandler }?(
                "zdarzenie: zmiana trasy powód=\(reason) wejście=\(route)"
            )
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.diagnosticHandler }?("zdarzenie: reset usług audio")
        })
        #endif
    }

    private func scheduleHealthCheck(generation: Int, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self,
                  self.tapInstalled,
                  generation == self.healthCheckGeneration else { return }
            if self.engine.isRunning {
                self.lock.withLock { self.diagnosticHandler }?(
                    "audio: silnik stabilny po kontroli nr \(attempt)"
                )
                if attempt < 3 {
                    self.scheduleHealthCheck(generation: generation, attempt: attempt + 1)
                }
                return
            }
            guard attempt <= 3 else {
                self.lock.withLock { self.diagnosticHandler }?(
                    "audio: silnik zatrzymany po 3 próbach wznowienia"
                )
                return
            }
            do {
                try self.configurePlatformAudioSession()
                self.engine.prepare()
                try self.engine.start()
                if !self.lock.withLock({ self.playbackSuspended }), !self.player.isPlaying {
                    self.player.play()
                }
                self.lock.withLock { self.diagnosticHandler }?(
                    "audio: wznowiono silnik, próba \(attempt)"
                )
            } catch {
                self.lock.withLock { self.diagnosticHandler }?(
                    "audio: błąd wznowienia nr \(attempt): \(error.localizedDescription)"
                )
            }
            self.scheduleHealthCheck(generation: generation, attempt: attempt + 1)
        }
    }

    private func restartAfterConfigurationChange() {
        guard tapInstalled, !sessionInterrupted, !restartInProgress, !engine.isRunning else { return }
        restartInProgress = true
        defer { restartInProgress = false }
        do {
            try configurePlatformAudioSession()
            engine.prepare()
            try engine.start()
            if !lock.withLock({ playbackSuspended }), !player.isPlaying { player.play() }
            lock.withLock { diagnosticHandler }?(
                "audio: natychmiastowe wznowienie po zmianie konfiguracji running=\(engine.isRunning)"
            )
        } catch {
            lock.withLock { diagnosticHandler }?(
                "audio: błąd natychmiastowego wznowienia: \(error.localizedDescription)"
            )
        }
    }

    private func configurePlatformAudioSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetoothHFP, .defaultToSpeaker]
        )
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: [])
        #endif
    }

    private func deactivatePlatformAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

enum LiveAudioError: LocalizedError, Equatable {
    case microphoneUnavailable
    case unsupportedFormat
    case invalidAudioData
    case voiceProcessingUnavailable(String)
    case cannotStart(String)

    var errorDescription: String? {
        switch self {
        case .microphoneUnavailable: L("call.microphone_unavailable")
        case .unsupportedFormat: L("call.audio_unsupported")
        case .invalidAudioData: L("call.audio_invalid")
        case let .voiceProcessingUnavailable(message):
            String(format: L("call.echo_error"), message)
        case let .cannotStart(message): String(format: L("call.audio_start_error"), message)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () -> T) -> T {
        lock()
        defer { unlock() }
        return operation()
    }
}
