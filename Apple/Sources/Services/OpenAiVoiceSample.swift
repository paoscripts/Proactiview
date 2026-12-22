import Foundation
import CryptoKit

enum OpenAiVoiceSample {
    static func download(key: String, voice: String, text: String) async throws -> Data {
        if let cached = try? cachedPreview(voice: voice, text: text) {
            VoicePreviewDiagnostics.write("openai cache hit voice=\(voice) bytes=\(cached.count)")
            return cached
        }
        VoicePreviewDiagnostics.write("openai cache miss voice=\(voice)")
        guard !key.isEmpty else { throw GeminiLiveError.missingAPIKey }
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let deadline = Task {
            try await Task.sleep(for: .seconds(16))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await send(socket, value: [
                "type": "session.start", "session": [
                    "model": "gpt-live-1.2", "store": false,
                    "instructions": "Read the sample sentence aloud exactly once.",
                    "audio": ["format": ["type": "audio/pcm", "rate": 24_000], "output": ["voice": voice]],
                    "delegation": ["type": "client"]
                ]
            ])
            var pcm = Data()
            var silence: Task<Void, Error>?
            var finish: Task<Void, Error>?
            defer {
                silence?.cancel()
                finish?.cancel()
            }
            do {
                while pcm.count < 384_000 {
                    let message = try await socket.receive()
                    guard case let .string(raw) = message,
                          let event = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { continue }
                    switch event["type"] as? String {
                    case "session.started":
                        try await send(socket, value: [
                            "type": "session.instructions.append", "event_id": UUID().uuidString,
                            "delegation_id": NSNull(), "content": "Say the following aloud now, exactly once: " + text
                        ])
                        silence = Task {
                            let frame = Data(count: 2400).base64EncodedString()
                            while !Task.isCancelled {
                                try await send(socket, value: ["type": "session.input_audio.append", "audio": frame])
                                try await Task.sleep(for: .milliseconds(50))
                            }
                        }
                    case "session.output_audio.delta":
                        guard let encoded = event["delta"] as? String, let data = Data(base64Encoded: encoded),
                              !pcm.isEmpty || data.contains(where: { $0 != 0 }) else { continue }
                        pcm.append(data.prefix(384_000 - pcm.count))
                        finish?.cancel()
                        finish = Task {
                            try await Task.sleep(for: .milliseconds(1600))
                            try await send(socket, value: ["type": "session.close"])
                        }
                    case "session.closed":
                        guard !pcm.isEmpty else { throw GeminiLiveError.disconnected }
                        let audio = GeminiVoiceService.wavData(fromPCM: pcm, sampleRate: 24_000)
                        try? savePreview(audio, voice: voice, text: text)
                        return audio
                    case "error": throw GeminiLiveError.disconnected
                    default: break
                    }
                }
            } catch {
                if pcm.isEmpty || Task.isCancelled { throw error }
            }
            guard !pcm.isEmpty else { throw GeminiLiveError.disconnected }
            let audio = GeminiVoiceService.wavData(fromPCM: pcm, sampleRate: 24_000)
            try? savePreview(audio, voice: voice, text: text)
            return audio
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private static func send(_ socket: URLSessionWebSocketTask, value: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func cachedPreview(voice: String, text: String) throws -> Data? {
        let url = try previewURL(voice: voice, text: text)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 7 * 24 * 60 * 60 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return try Data(contentsOf: url)
    }

    private static func savePreview(_ data: Data, voice: String, text: String) throws {
        try data.write(to: previewURL(voice: voice, text: text), options: .atomic)
    }

    private static func previewURL(voice: String, text: String) throws -> URL {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proactiview", isDirectory: true)
            .appendingPathComponent("VoicePreviews", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let identity = Data("openai-gpt-live-1.2\u{0}\(voice)\u{0}\(text)".utf8)
        let filename = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined() + ".audio"
        return directory.appendingPathComponent(filename)
    }
}
