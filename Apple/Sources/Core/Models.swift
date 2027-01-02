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
    struct CallShortcuts: Codable, Equatable, Sendable {
        var firstAction: String
        var secondAction: String
        var firstMessage: String
        var secondMessage: String
    }

    var apiKey: String?
    var modelOrder: [String]?
    var liveVoice: String?
    var liveApiKey: String?
    var liveUseGemini: Bool?
    var liveSystemInstruction: String?
    var allowLiveSearch: Bool?
    var saveHistory: Bool?
    var duplexVoice: String?
    var duplexApiKey: String?
    var duplexUseGemini: Bool?
    var duplexSystemInstruction: String?
    var allowDuplexSearch: Bool?
    var openAiApiKey: String?
    var liveProvider: String?
    var openAiVoice: String?
    var allowOpenAiSearch: Bool?
    var openAiSystemInstruction: String?
    var voice: String?
    var language: String?
    var windowsCameraId: String?
    var echoProtection: Bool?
    var allowGoogleSearch: Bool?
    var prompts: [String: String]?
    var callShortcutsMobile: CallShortcuts?
    var friendlyCaptureNames: Bool?
    var captureNameDateTime: Bool?

    init(
        apiKey: String? = nil,
        voice: String? = nil,
        language: String? = nil,
        windowsCameraId: String? = nil,
        echoProtection: Bool? = nil,
        allowGoogleSearch: Bool? = nil,
        prompts: [String: String]? = nil,
        modelOrder: [String]? = nil,
        liveVoice: String? = nil,
        liveApiKey: String? = nil,
        liveUseGemini: Bool? = nil,
        liveSystemInstruction: String? = nil,
        allowLiveSearch: Bool? = nil,
        saveHistory: Bool? = nil,
        duplexVoice: String? = nil,
        duplexApiKey: String? = nil,
        duplexUseGemini: Bool? = nil,
        duplexSystemInstruction: String? = nil,
        allowDuplexSearch: Bool? = nil,
        openAiApiKey: String? = nil,
        liveProvider: String? = nil,
        openAiVoice: String? = nil,
        allowOpenAiSearch: Bool? = nil,
        openAiSystemInstruction: String? = nil,
        callShortcutsMobile: CallShortcuts? = nil,
        friendlyCaptureNames: Bool? = nil,
        captureNameDateTime: Bool? = nil
    ) {
        self.apiKey = apiKey
        self.modelOrder = modelOrder
        self.liveVoice = liveVoice
        self.liveApiKey = liveApiKey
        self.liveUseGemini = liveUseGemini
        self.liveSystemInstruction = liveSystemInstruction
        self.allowLiveSearch = allowLiveSearch
        self.saveHistory = saveHistory
        self.duplexVoice = duplexVoice
        self.duplexApiKey = duplexApiKey
        self.duplexUseGemini = duplexUseGemini
        self.duplexSystemInstruction = duplexSystemInstruction
        self.allowDuplexSearch = allowDuplexSearch
        self.openAiApiKey = openAiApiKey
        self.liveProvider = liveProvider
        self.openAiVoice = openAiVoice
        self.allowOpenAiSearch = allowOpenAiSearch
        self.openAiSystemInstruction = openAiSystemInstruction
        self.voice = voice
        self.language = language
        self.windowsCameraId = windowsCameraId
        self.echoProtection = echoProtection
        self.allowGoogleSearch = allowGoogleSearch
        self.prompts = prompts
        self.callShortcutsMobile = callShortcutsMobile
        self.friendlyCaptureNames = friendlyCaptureNames
        self.captureNameDateTime = captureNameDateTime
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
            return L("archive.unsupported_format")
        case let .unsupportedVersion(version):
            return String(format: L("archive.unsupported_version"), String(version))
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
