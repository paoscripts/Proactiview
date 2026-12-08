import Foundation

struct TranscriptEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var gemini: Bool
    var text: String

    init(id: UUID = UUID(), gemini: Bool, text: String) {
        self.id = id
        self.gemini = gemini
        self.text = text
    }

    private enum CodingKeys: String, CodingKey { case id, gemini, text }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        gemini = try values.decode(Bool.self, forKey: .gemini)
        text = try values.decode(String.self, forKey: .text)
    }
}

struct Conversation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var updatedAt: Int64
    var name: String
    var favorite: Bool
    var transcript: [TranscriptEntry]

    init(
        id: UUID = UUID(),
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        name: String,
        favorite: Bool = false,
        transcript: [TranscriptEntry] = []
    ) {
        self.id = id
        self.updatedAt = updatedAt
        self.name = name
        self.favorite = favorite
        self.transcript = transcript
    }
}

struct PortableSettings: Codable, Equatable, Sendable {
    var apiKey: String?
    var voice: String?
    var language: String?
    var windowsCameraId: String?
    var echoProtection: Bool?
    var prompts: [String: String]?

    init(
        apiKey: String? = nil,
        voice: String? = nil,
        language: String? = nil,
        windowsCameraId: String? = nil,
        echoProtection: Bool? = nil,
        prompts: [String: String]? = nil
    ) {
        self.apiKey = apiKey
        self.voice = voice
        self.language = language
        self.windowsCameraId = windowsCameraId
        self.echoProtection = echoProtection
        self.prompts = prompts
    }
}

struct PortableArchive: Codable, Equatable, Sendable {
    var format: String
    var version: Int
    var settings: PortableSettings
    var conversations: [Conversation]

    func validate() throws {
        guard format == "Proactiview" else { throw ArchiveError.unsupportedFormat }
        guard version == 1 else { throw ArchiveError.unsupportedVersion(version) }
    }
}

enum ArchiveError: LocalizedError, Equatable {
    case unsupportedFormat
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Wybrany plik nie jest archiwum Proactiview."
        case let .unsupportedVersion(version):
            return "Wersja archiwum Proactiview \(version) nie jest obsługiwana."
        }
    }
}

enum CallState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting
    case ended
    case failed(String)

    var accessibilityDescription: String {
        switch self {
        case .idle: L("call.state_idle")
        case .connecting: L("call.state_connecting")
        case .connected: L("call.state_connected")
        case .reconnecting: L("call.state_reconnecting")
        case .ended: L("call.state_ended")
        case let .failed(message): String(format: L("call.state_failed"), message)
        }
    }
}
