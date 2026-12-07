import Foundation
import CryptoKit

struct GeminiVoiceOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let usesDemo: Bool
}

enum GeminiVoiceService {
    private static let apiBase = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!
    private static let demoBase = "https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-"

    static func voices(apiKey: String, locale: Locale = .current) async throws -> [GeminiVoiceOption] {
        let language = locale.language.languageCode?.identifier ?? "pl"
        var matches: [String: GeminiVoiceOption] = [:]
        var pageToken = ""
        var seenTokens: Set<String> = []
        repeat {
            var components = URLComponents(url: apiBase.appendingPathComponent("voices"), resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "type", value: "prebuilt"),
                URLQueryItem(name: "page_size", value: "1000")
            ]
            if !pageToken.isEmpty {
                components.queryItems?.append(URLQueryItem(name: "page_token", value: pageToken))
            }
            var request = URLRequest(url: components.url!)
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            VoicePreviewDiagnostics.write("catalog language=\(language) status=\(status) bytes=\(data.count)")
            try validate(response)
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let entries = root?["voices"] as? [[String: Any]] ?? []
            for item in entries {
                guard ((item["type"] as? String) ?? "").lowercased() == "prebuilt",
                      let id = item["id"] as? String, !id.isEmpty else { continue }
                let tag = (item["language_code"] as? String) ?? (item["languageCode"] as? String) ?? ""
                guard Locale(identifier: tag).language.languageCode?.identifier == language else { continue }
                let name = (item["display_name"] as? String) ?? (item["displayName"] as? String) ?? id
                matches[id] = GeminiVoiceOption(id: id, name: name, usesDemo: false)
            }
            pageToken = (root?["next_page_token"] as? String)
                ?? (root?["nextPageToken"] as? String)
                ?? ""
            guard pageToken.isEmpty || seenTokens.insert(pageToken).inserted else {
                throw GeminiVoiceError.requestFailed
            }
        } while !pageToken.isEmpty
        VoicePreviewDiagnostics.write("catalog language=\(language) matches=\(matches.count)")
        return matches.values
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func preview(voice: GeminiVoiceOption, apiKey: String, sampleText: String) async throws -> Data {
        if let cached = try? cachedPreview(voiceID: voice.id, sampleText: sampleText) {
            VoicePreviewDiagnostics.write("cache hit voice=\(voice.id.isEmpty ? "default" : voice.id) bytes=\(cached.count)")
            return cached
        }
        VoicePreviewDiagnostics.write("cache miss voice=\(voice.id.isEmpty ? "default" : voice.id)")
        if voice.usesDemo {
            let file: String
            switch voice.id {
            case "": file = "zephyr"
            case "Aoede": file = "aoeda"
            default: file = voice.id.lowercased()
            }
            let (data, response) = try await URLSession.shared.data(from: URL(string: demoBase + file + ".wav")!)
            try validate(response)
            try? savePreview(data, voiceID: voice.id, sampleText: sampleText)
            return data
        }

        var request = URLRequest(url: apiBase.appendingPathComponent("interactions"))
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let previewVoice = voice.id.isEmpty ? "Zephyr" : voice.id
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "gemini-3.8-flash-lite-tts",
            "input": [["type": "user_input", "content": [["type": "text", "text": sampleText]]]],
            "response_format": ["type": "audio"],
            "generation_config": ["speech_config": [["voice": previewVoice]]]
        ])
        var previewResult: Data?
        for attempt in 0..<3 {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            VoicePreviewDiagnostics.write(
                "api voice=\(previewVoice) attempt=\(attempt + 1) status=\(status) bytes=\(data.count)"
            )
            if status == 429 {
                VoicePreviewDiagnostics.write("fallback live voice=\(previewVoice)")
                let audio = try await livePreview(voiceID: voice.id, apiKey: apiKey, sampleText: sampleText)
                try? savePreview(audio, voiceID: voice.id, sampleText: sampleText)
                return audio
            }
            if (500..<600).contains(status), attempt < 2 {
                let retryHeader = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                let fallback = Double((attempt + 1) * 20)
                let delay = min(max(Double(retryHeader ?? "") ?? fallback, 1), 60)
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            try validate(response)
            previewResult = data
            break
        }
        guard let data = previewResult else { throw GeminiVoiceError.requestFailed }
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let steps = root?["steps"] as? [[String: Any]] ?? []
        for step in steps.reversed() where step["type"] as? String == "model_output" {
            let content = step["content"] as? [[String: Any]] ?? []
            for part in content.reversed() where part["type"] as? String == "audio" {
                if let encoded = part["data"] as? String, let audio = Data(base64Encoded: encoded) {
                    try? savePreview(audio, voiceID: voice.id, sampleText: sampleText)
                    VoicePreviewDiagnostics.write("decoded voice=\(previewVoice) bytes=\(audio.count)")
                    return audio
                }
            }
        }
        throw GeminiVoiceError.missingAudio
    }

    private static func livePreview(voiceID: String, apiKey: String, sampleText: String) async throws -> Data {
        let transport = GeminiLiveTransport()
        let stream = await transport.eventStream()
        let configuration = GeminiLiveConfiguration(
            instruction: "Wypowiedz dokładnie tekst użytkownika, bez dodawania żadnych słów.",
            voiceName: voiceID,
            history: []
        )
        try await transport.connect(apiKey: apiKey, configuration: configuration)
        defer { Task { await transport.close() } }

        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                var pcm = Data()
                for try await event in stream {
                    switch event {
                    case .connected:
                        try await transport.sendText(sampleText)
                    case let .audio(chunk):
                        pcm.append(chunk)
                    case .turnComplete:
                        guard !pcm.isEmpty else { throw GeminiVoiceError.missingAudio }
                        return wavData(fromPCM: pcm, sampleRate: 24_000)
                    default:
                        continue
                    }
                }
                throw GeminiVoiceError.missingAudio
            }
            group.addTask {
                try await Task.sleep(for: .seconds(25))
                throw GeminiVoiceError.requestFailed
            }
            guard let result = try await group.next() else { throw GeminiVoiceError.missingAudio }
            group.cancelAll()
            VoicePreviewDiagnostics.write("fallback live complete voice=\(voiceID.isEmpty ? "default" : voiceID) bytes=\(result.count)")
            return result
        }
    }

    private static func wavData(fromPCM pcm: Data, sampleRate: UInt32) -> Data {
        var result = Data("RIFF".utf8)
        append(UInt32(36 + pcm.count), to: &result)
        result.append(Data("WAVEfmt ".utf8))
        append(UInt32(16), to: &result)
        append(UInt16(1), to: &result)
        append(UInt16(1), to: &result)
        append(sampleRate, to: &result)
        append(sampleRate * 2, to: &result)
        append(UInt16(2), to: &result)
        append(UInt16(16), to: &result)
        result.append(Data("data".utf8))
        append(UInt32(pcm.count), to: &result)
        result.append(pcm)
        return result
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw GeminiVoiceError.requestFailed
        }
    }

    private static func cachedPreview(voiceID: String, sampleText: String) throws -> Data? {
        let url = try previewURL(voiceID: voiceID, sampleText: sampleText)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 7 * 24 * 60 * 60 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return try Data(contentsOf: url)
    }

    private static func savePreview(_ data: Data, voiceID: String, sampleText: String) throws {
        let url = try previewURL(voiceID: voiceID, sampleText: sampleText)
        try data.write(to: url, options: .atomic)
    }

    private static func previewURL(voiceID: String, sampleText: String) throws -> URL {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proactiview", isDirectory: true)
            .appendingPathComponent("VoicePreviews", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let identity = Data("gemini-3.8-flash-lite-tts\u{0}\(voiceID)\u{0}\(sampleText)".utf8)
        let filename = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined() + ".audio"
        return directory.appendingPathComponent(filename)
    }
}

enum VoicePreviewDiagnostics {
    private static let lock = NSLock()

    static func write(_ message: String) {
        lock.withLock {
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Proactiview", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("voice-preview-diagnostic.log")
            let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if !FileManager.default.fileExists(atPath: url.path) {
                try? data.write(to: url, options: .atomic)
            } else if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }
    }
}

enum GeminiVoiceError: LocalizedError {
    case requestFailed, missingAudio

    var errorDescription: String? {
        switch self {
        case .requestFailed: "Nie udało się pobrać głosów lub próbki z Gemini."
        case .missingAudio: "Gemini nie zwróciło dźwięku próbki."
        }
    }
}
