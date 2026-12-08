import Foundation

actor GeminiLiveTransport {
    enum Event: Sendable {
        case connected
        case reconnecting
        case inputTranscript(String)
        case outputTranscript(String)
        case audio(Data)
        case interrupted
        case turnComplete
        case toolRequested(GeminiServerMessage.ToolCall)
        case mediaDropped(String, Int)
        case mediaSent(String, Int)
        case mediaMetrics(String)
        case ended
    }

    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var continuation: AsyncThrowingStream<Event, Error>.Continuation?
    private var configuration: GeminiLiveConfiguration?
    private var apiKey: String?
    private var resumptionHandle: String?
    private var seededHistory = false
    private var reconnectAttempts = 0
    private var closed = false
    private var ready = false
    private struct QueuedMedia: Sendable {
        let data: Data
        let kind: String
        let enqueuedAt: TimeInterval
    }
    private var mediaQueue: [QueuedMedia] = []
    private var queuedMediaBytes = 0
    private var drainingMedia = false
    private var droppedAudio = 0
    private var droppedVideo = 0
    private var mediaGeneration = 0
    private var sentAudio = 0
    private var sentVideo = 0
    private var enqueuedAudio = 0

    func eventStream() -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.close() }
            }
        }
    }

    func connect(apiKey: String, configuration: GeminiLiveConfiguration) async throws {
        let normalizedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { throw GeminiLiveError.missingAPIKey }
        await closeSocketOnly()
        self.apiKey = normalizedKey
        self.configuration = configuration
        resumptionHandle = nil
        seededHistory = false
        reconnectAttempts = 0
        closed = false
        try await openSocket()
    }

    func sendAudio(_ pcm: Data) {
        do {
            enqueueMedia(
                try GeminiLiveConfiguration.realtimeAudioMessage(pcm),
                limit: 128 * 1_024,
                kind: "audio"
            )
        } catch {
            continuation?.finish(throwing: error)
        }
    }

    func finishAudioStream() async throws {
        try await send(GeminiLiveConfiguration.audioStreamEndMessage())
    }

    func sendText(_ text: String) async throws {
        guard ready else { throw GeminiLiveError.disconnected }
        try await send(GeminiLiveConfiguration.textTurnMessage(text))
    }

    func sendVideo(_ jpeg: Data) {
        do {
            enqueueMedia(
                try GeminiLiveConfiguration.realtimeVideoMessage(jpeg),
                limit: 32 * 1_024,
                kind: "wideo"
            )
        } catch {
            continuation?.finish(throwing: error)
        }
    }

    func sendToolResponse(id: String, name: String, response: [String: Any]) async throws {
        try await send(GeminiLiveConfiguration.toolResponseMessage(id: id, name: name, response: response))
    }

    func close() async {
        guard !closed else { return }
        closed = true
        ready = false
        clearMediaQueue()
        await closeSocketOnly()
        continuation?.yield(.ended)
        continuation?.finish()
        continuation = nil
        apiKey = nil
        configuration = nil
        resumptionHandle = nil
    }

    private func openSocket() async throws {
        guard let apiKey, let configuration else { throw GeminiLiveError.disconnected }
        var components = URLComponents(url: GeminiLiveConfiguration.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else { throw GeminiLiveError.disconnected }

        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        try await send(configuration.setupMessage(resumptionHandle: resumptionHandle))
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        do {
            while !Task.isCancelled, task == socket {
                let message = try await task.receive()
                let data: Data
                switch message {
                case let .data(value): data = value
                case let .string(value): data = Data(value.utf8)
                @unknown default: throw GeminiLiveError.invalidResponse
                }
                try await handle(GeminiServerMessage.parse(data))
            }
        } catch is CancellationError {
            return
        } catch {
            await recoverOrFinish(error)
        }
    }

    private func handle(_ message: GeminiServerMessage) async throws {
        if let error = message.serviceError { throw error }
        if let handle = message.resumptionHandle {
            resumptionHandle = handle
            reconnectAttempts = 0
        }
        if message.setupComplete {
            if !seededHistory, resumptionHandle == nil,
               let history = try configuration?.historyMessage() {
                try await send(history)
                seededHistory = true
            }
            ready = true
            continuation?.yield(.connected)
        }
        if message.interrupted { continuation?.yield(.interrupted) }
        if let text = message.inputTranscript, !text.isEmpty {
            continuation?.yield(.inputTranscript(text))
        }
        if let text = message.outputTranscript, !text.isEmpty {
            continuation?.yield(.outputTranscript(text))
        }
        for chunk in message.audioChunks { continuation?.yield(.audio(chunk)) }
        for call in message.toolCalls { continuation?.yield(.toolRequested(call)) }
        if message.turnComplete { continuation?.yield(.turnComplete) }
        if let delay = message.goAwayDelay, resumptionHandle != nil {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                await self?.resumeSession()
            }
        }
    }

    private func resumeSession() async {
        guard !closed, resumptionHandle != nil else { return }
        continuation?.yield(.reconnecting)
        await closeSocketOnly()
        do {
            try await openSocket()
        } catch {
            await recoverOrFinish(error)
        }
    }

    private func recoverOrFinish(_ error: Error) async {
        guard !closed else { return }
        if resumptionHandle != nil, reconnectAttempts < 2 {
            reconnectAttempts += 1
            continuation?.yield(.reconnecting)
            if reconnectAttempts > 1 { try? await Task.sleep(for: .seconds(1)) }
            await closeSocketOnly()
            do {
                try await openSocket()
                return
            } catch {
                await recoverOrFinish(error)
                return
            }
        }
        continuation?.finish(throwing: error)
        continuation = nil
        await closeSocketOnly()
    }

    private func send(_ data: Data) async throws {
        guard let socket else { throw GeminiLiveError.disconnected }
        guard let text = String(data: data, encoding: .utf8) else { throw GeminiLiveError.invalidResponse }
        try await socket.send(.string(text))
    }

    private func enqueueMedia(_ data: Data, limit: Int, kind: String) {
        guard ready, socket != nil, queuedMediaBytes < limit else {
            if kind == "audio" {
                droppedAudio += 1
                if droppedAudio.isMultiple(of: 25) {
                    continuation?.yield(.mediaDropped(kind, droppedAudio))
                }
            } else {
                droppedVideo += 1
                continuation?.yield(.mediaDropped(kind, droppedVideo))
            }
            return
        }
        mediaQueue.append(QueuedMedia(
            data: data,
            kind: kind,
            enqueuedAt: Date().timeIntervalSince1970
        ))
        queuedMediaBytes += data.count
        let itemCount = mediaQueue.count
        if kind == "audio" { enqueuedAudio += 1 }
        if kind == "audio", enqueuedAudio == 1 || enqueuedAudio.isMultiple(of: 100) {
            continuation?.yield(.mediaMetrics(
                "kolejka: typ=audio dodano=\(enqueuedAudio) elementy=\(itemCount) bajty=\(queuedMediaBytes)"
            ))
        }
        guard !drainingMedia else { return }
        drainingMedia = true
        let generation = mediaGeneration
        Task { [weak self] in await self?.drainMediaQueue(generation: generation) }
    }

    private func drainMediaQueue(generation: Int) async {
        while !closed, ready, generation == mediaGeneration, let item = mediaQueue.first {
            do {
                try await send(item.data)
            } catch {
                guard generation == mediaGeneration else { return }
                drainingMedia = false
                await recoverOrFinish(error)
                return
            }
            guard generation == mediaGeneration, !mediaQueue.isEmpty else { return }
            mediaQueue.removeFirst()
            queuedMediaBytes -= item.data.count
            let latencyMs = Int((Date().timeIntervalSince1970 - item.enqueuedAt) * 1_000)
            if item.kind == "audio" {
                sentAudio += 1
                if sentAudio == 1 || sentAudio.isMultiple(of: 100) {
                    continuation?.yield(.mediaSent("audio", sentAudio))
                    continuation?.yield(.mediaMetrics(
                        "wysyłka: typ=audio liczba=\(sentAudio) opóźnienieMs=\(latencyMs) " +
                        "pozostało=\(mediaQueue.count) bajty=\(queuedMediaBytes)"
                    ))
                }
            } else {
                sentVideo += 1
                continuation?.yield(.mediaSent("wideo", sentVideo))
                continuation?.yield(.mediaMetrics(
                    "wysyłka: typ=wideo liczba=\(sentVideo) opóźnienieMs=\(latencyMs) " +
                    "pozostało=\(mediaQueue.count) bajty=\(queuedMediaBytes)"
                ))
            }
        }
        if generation == mediaGeneration { drainingMedia = false }
    }

    private func clearMediaQueue() {
        mediaGeneration += 1
        mediaQueue.removeAll(keepingCapacity: true)
        queuedMediaBytes = 0
        drainingMedia = false
    }

    private func closeSocketOnly() async {
        ready = false
        clearMediaQueue()
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }
}
