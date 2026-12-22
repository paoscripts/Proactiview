import Foundation

enum CallControlCommand: String, Codable, CaseIterable, Identifiable, Sendable {
    case photo, flashlight, screen, message, preparedMessage, model, echoProtection

    var id: String { rawValue }

    static var platformCommands: [Self] {
        #if os(macOS) || os(iOS)
        [.photo, .flashlight, .screen, .message, .preparedMessage, .model, .echoProtection]
        #else
        [.photo, .flashlight, .message, .preparedMessage, .model, .echoProtection]
        #endif
    }

    static var defaultCommands: [Self] {
        platformCommands.filter { $0 != .preparedMessage }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    static let supportedLanguageCodes = [
        "af", "ak", "am", "ar", "as", "az", "be", "bg", "bn", "bs", "ca", "ceb", "cs", "cy", "da", "de",
        "el", "en", "es", "et", "eu", "fa", "fi", "fil", "fo", "fr", "fy", "ga", "gl", "gu", "ha", "he",
        "hi", "hr", "hu", "hy", "id", "is", "it", "ja", "ka", "kk", "km", "kn", "ko", "ku", "lt", "lv",
        "mi", "mk", "ml", "mn", "mr", "ms", "mt", "my", "nb", "ne", "nl", "om", "or", "pa", "pl", "ps",
        "pt", "pt-PT", "qu", "rm", "ro", "ru", "rw", "sd", "si", "sk", "sl", "so", "sq", "sr", "st", "sv",
        "sw", "ta", "te", "tg", "th", "tk", "tn", "tr", "uk", "ur", "uz", "vi", "wo", "yo", "zh-Hans",
        "zh-Hant"
    ]

    static func localizedLanguageCode(_ code: String) -> String? {
        switch code {
        case "pt-BR": "pt"
        case "no": "nb"
        case "in": "id"
        case "iw": "he"
        case "en-US", "en-GB", "en-AU", "en-IN", "en-NG", "en-SG": "en"
        default: supportedLanguageCodes.contains(code) ? code : nil
        }
    }

    static var defaultLanguageCode: String {
        let preferred = Bundle.main.preferredLocalizations.first ?? "en"
        let primary = Locale(identifier: preferred).language.languageCode?.identifier ?? "en"
        return localizedLanguageCode(preferred) ?? localizedLanguageCode(primary) ?? "en"
    }

    static func defaultSystemInstruction(for languageCode: String) -> String {
        AppLocalization.string("assistant_instruction", languageCode: localizedLanguageCode(languageCode) ?? "en")
    }

    var languageCode: String
    var systemInstruction: String
    var openAiSystemInstruction: String
    var voiceName = ""
    var liveProvider = "gemini"
    var openAiVoice = "marin"
    var allowOpenAiSearch = true
    var openAiSearchDefaultMigrated = false
    var welcomeCompleted = false
    var echoProtection = false
    var allowGoogleSearch = true
    var shakeEnabled = true
    var shakeSensitivity = 1
    var friendlyCaptureNames = true
    var captureNameDateTime = true
    var captureAlbumIdentifier: String?
    var captureAlbumName: String?
    var globalMicrophoneShortcut = false
    var globalCameraShortcut = false
    var globalScreenShortcut = false
    var globalDisableMediaShortcut = false
    var globalHangUpShortcut = false
    var globalPhotoShortcut = false
    var firstCallShortcut = IOSCallShortcutAction.capture
    var secondCallShortcut = IOSCallShortcutAction.end
    var firstCallShortcutMessage = ""
    var secondCallShortcutMessage = ""
    var callControlListsLinked = true
    var callControlMenuCommands = CallControlCommand.defaultCommands
    var callControlActionCommands = CallControlCommand.defaultCommands
    var callControlPreparedMessage = ""
    var iosScreenCommandMigrated = false

    static let availableVoices = [
        "", "Aoede", "Charon", "Fenrir", "Kore", "Leda", "Orus", "Puck", "Zephyr"
    ]

    private enum CodingKeys: String, CodingKey {
        case languageCode, systemInstruction, voiceName, echoProtection, allowGoogleSearch, shakeEnabled, shakeSensitivity
        case friendlyCaptureNames, captureNameDateTime
        case captureAlbumIdentifier, captureAlbumName
        case globalMicrophoneShortcut, globalCameraShortcut, globalScreenShortcut, globalDisableMediaShortcut
        case globalHangUpShortcut
        case globalPhotoShortcut
        case liveProvider, openAiVoice, openAiSystemInstruction, allowOpenAiSearch, openAiSearchDefaultMigrated,
             welcomeCompleted
        case firstCallShortcut, secondCallShortcut, firstCallShortcutMessage, secondCallShortcutMessage
        case callControlListsLinked, callControlMenuCommands, callControlActionCommands, callControlPreparedMessage
        case iosScreenCommandMigrated
    }

    init() {
        languageCode = Self.defaultLanguageCode
        systemInstruction = Self.defaultSystemInstruction(for: languageCode)
        openAiSystemInstruction = systemInstruction
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedLanguage = try values.decodeIfPresent(String.self, forKey: .languageCode) ?? Self.defaultLanguageCode
        languageCode = Self.localizedLanguageCode(decodedLanguage) ?? Self.defaultLanguageCode
        let decodedInstruction = try values.decodeIfPresent(String.self, forKey: .systemInstruction) ?? ""
        let normalizedInstruction = decodedInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLegacyPolishDefault = normalizedInstruction == Self.defaultSystemInstruction(for: "pl")
        systemInstruction = normalizedInstruction.isEmpty || (isLegacyPolishDefault && languageCode != "pl")
            ? Self.defaultSystemInstruction(for: languageCode)
            : decodedInstruction
        openAiSystemInstruction = try values.decodeIfPresent(String.self, forKey: .openAiSystemInstruction)
            ?? systemInstruction
        voiceName = try values.decodeIfPresent(String.self, forKey: .voiceName) ?? ""
        liveProvider = try values.decodeIfPresent(String.self, forKey: .liveProvider) ?? "gemini"
        openAiVoice = try values.decodeIfPresent(String.self, forKey: .openAiVoice) ?? "marin"
        allowOpenAiSearch = try values.decodeIfPresent(Bool.self, forKey: .allowOpenAiSearch) ?? true
        openAiSearchDefaultMigrated = try values.decodeIfPresent(Bool.self, forKey: .openAiSearchDefaultMigrated) ?? false
        welcomeCompleted = try values.decodeIfPresent(Bool.self, forKey: .welcomeCompleted) ?? false
        echoProtection = try values.decodeIfPresent(Bool.self, forKey: .echoProtection) ?? false
        allowGoogleSearch = try values.decodeIfPresent(Bool.self, forKey: .allowGoogleSearch) ?? true
        shakeEnabled = try values.decodeIfPresent(Bool.self, forKey: .shakeEnabled) ?? true
        shakeSensitivity = try values.decodeIfPresent(Int.self, forKey: .shakeSensitivity) ?? 1
        friendlyCaptureNames = try values.decodeIfPresent(Bool.self, forKey: .friendlyCaptureNames) ?? true
        captureNameDateTime = try values.decodeIfPresent(Bool.self, forKey: .captureNameDateTime) ?? true
        captureAlbumIdentifier = try values.decodeIfPresent(String.self, forKey: .captureAlbumIdentifier)
        captureAlbumName = try values.decodeIfPresent(String.self, forKey: .captureAlbumName)
        globalMicrophoneShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalMicrophoneShortcut) ?? false
        globalCameraShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalCameraShortcut) ?? false
        globalScreenShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalScreenShortcut) ?? false
        globalDisableMediaShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalDisableMediaShortcut) ?? false
        globalHangUpShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalHangUpShortcut) ?? false
        globalPhotoShortcut = try values.decodeIfPresent(Bool.self, forKey: .globalPhotoShortcut) ?? false
        firstCallShortcut = (try? values.decode(IOSCallShortcutAction.self, forKey: .firstCallShortcut)) ?? .capture
        secondCallShortcut = (try? values.decode(IOSCallShortcutAction.self, forKey: .secondCallShortcut)) ?? .end
        firstCallShortcutMessage = try values.decodeIfPresent(String.self, forKey: .firstCallShortcutMessage) ?? ""
        secondCallShortcutMessage = try values.decodeIfPresent(String.self, forKey: .secondCallShortcutMessage) ?? ""
        callControlListsLinked = try values.decodeIfPresent(Bool.self, forKey: .callControlListsLinked) ?? true
        callControlMenuCommands = Self.normalizedCommands(
            try values.decodeIfPresent([CallControlCommand].self, forKey: .callControlMenuCommands)
        )
        callControlActionCommands = Self.normalizedCommands(
            try values.decodeIfPresent([CallControlCommand].self, forKey: .callControlActionCommands)
        )
        callControlPreparedMessage = try values.decodeIfPresent(String.self, forKey: .callControlPreparedMessage) ?? ""
        iosScreenCommandMigrated = try values.decodeIfPresent(Bool.self, forKey: .iosScreenCommandMigrated) ?? false
    }

    private static func normalizedCommands(_ commands: [CallControlCommand]?) -> [CallControlCommand] {
        let allowed = Set(CallControlCommand.platformCommands)
        let unique = (commands ?? CallControlCommand.defaultCommands).reduce(into: [CallControlCommand]()) {
            if allowed.contains($1), !$0.contains($1) { $0.append($1) }
        }
        return unique
    }
}

actor AppSettingsStore {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = support
                .appendingPathComponent("Proactiview", isDirectory: true)
                .appendingPathComponent("settings.json")
        }
    }

    func load() throws -> AppSettings {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return AppSettings() }
        return try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: fileURL))
    }

    func save(_ settings: AppSettings) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
