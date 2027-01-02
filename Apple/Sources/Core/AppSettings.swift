import Foundation

enum CallControlCommand: String, Codable, CaseIterable, Identifiable, Sendable {
    case photo, flashlight, screen, message, preparedMessage, model, echoProtection
    case microphone, camera, lens, transcript, end

    var id: String { rawValue }

    static var platformCommands: [Self] {
        #if os(macOS) || os(iOS)
        allCases
        #else
        allCases.filter { $0 != .screen }
        #endif
    }

    static var defaultCommands: [Self] {
        platformCommands.filter { [.photo, .flashlight, .screen, .message, .model, .echoProtection, .transcript].contains($0) }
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
#if DEBUG && targetEnvironment(simulator)
        if let requested = ProcessInfo.processInfo.environment["PROACTIVIEW_UI_LANGUAGE"],
           let code = localizedLanguageCode(requested) { return code }
#endif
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
    var modelOrder = ["gemini", "openai", "duplex", "live"]
    static func modelName(_ id: String) -> String {
        switch id {
        case "openai": OpenAiLiveTransport.name
        case "duplex": DuplexProtocol.name
        case "live": "Gemini Live 1"
        default: "Gemini 4 Live"
        }
    }

    var liveProvider = "gemini"
    var duplexUseGemini = true
    var duplexSystemInstruction: String
    var allowDuplexSearch = true
    var duplexVoice = ""
    var saveHistory = true
    var liveUseGemini = true
    var liveSystemInstruction: String
    var allowLiveSearch = true
    var liveVoice = ""

    // Tylko parametry faktycznie przekazywane przy otwieraniu danej sesji.
    struct LiveOptions: Equatable, Sendable {
        let instruction: String
        let voice: String
        let search: Bool
        let usesSharedKey: Bool
    }

    func liveOptions(for provider: String) -> LiveOptions {
        let duplex = provider == "duplex" && !duplexUseGemini
        let live = provider == "live" && !liveUseGemini
        let openAI = provider == "openai"
        let prompt = live ? liveSystemInstruction : duplex ? duplexSystemInstruction : openAI ? openAiSystemInstruction : systemInstruction
        return LiveOptions(
            instruction: prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.defaultSystemInstruction(for: languageCode) : prompt,
            voice: live ? liveVoice : duplex ? duplexVoice : openAI ? (openAiVoice.isEmpty ? "marin" : openAiVoice) : voiceName,
            search: live ? allowLiveSearch : duplex ? allowDuplexSearch : openAI ? allowOpenAiSearch : allowGoogleSearch,
            usesSharedKey: (provider == "duplex" && duplexUseGemini) || (provider == "live" && liveUseGemini)
        )
    }

    static func normalizedOrder(_ order: [String]?, preferred: String = "gemini") -> [String] {
        let supported = ["gemini", "openai", "duplex", "live"]
        var result: [String] = []
        for id in (order ?? [preferred]) + supported where supported.contains(id) && !result.contains(id) {
            result.append(id)
        }
        return result
    }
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
    var showTabsDuringCall = false
    var callControlListsLinked = true
    var callControlMenuCommands = CallControlCommand.defaultCommands
    var callControlActionCommands = CallControlCommand.defaultCommands
    var callControlAccessibilityCommands: [CallControlCommand] {
        callControlListsLinked ? callControlMenuCommands : callControlActionCommands
    }

    var hasTranscriptControl: Bool {
        callControlMenuCommands.contains(.transcript) || callControlAccessibilityCommands.contains(.transcript)
    }

    var callControlPreparedMessage = ""
    var iosScreenCommandMigrated = false
    private var transcriptCommandMigrated = true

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
        case modelOrder, duplexUseGemini, duplexSystemInstruction, allowDuplexSearch, duplexVoice
        case saveHistory, liveUseGemini, liveSystemInstruction, allowLiveSearch, liveVoice
        case liveProvider, openAiVoice, openAiSystemInstruction, allowOpenAiSearch, openAiSearchDefaultMigrated,
             welcomeCompleted
        case firstCallShortcut, secondCallShortcut, firstCallShortcutMessage, secondCallShortcutMessage
        case showTabsDuringCall, callControlListsLinked, callControlMenuCommands, callControlActionCommands, callControlPreparedMessage
        case iosScreenCommandMigrated, transcriptCommandMigrated
    }

    init() {
        languageCode = Self.defaultLanguageCode
        systemInstruction = Self.defaultSystemInstruction(for: languageCode)
        openAiSystemInstruction = systemInstruction
        duplexSystemInstruction = systemInstruction
        liveSystemInstruction = systemInstruction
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
        let preferred = try values.decodeIfPresent(String.self, forKey: .liveProvider) ?? "gemini"
        modelOrder = Self.normalizedOrder(try values.decodeIfPresent([String].self, forKey: .modelOrder), preferred: preferred)
        liveProvider = modelOrder[0]
        duplexUseGemini = try values.decodeIfPresent(Bool.self, forKey: .duplexUseGemini) ?? true
        duplexSystemInstruction = try values.decodeIfPresent(String.self, forKey: .duplexSystemInstruction) ?? systemInstruction
        allowDuplexSearch = try values.decodeIfPresent(Bool.self, forKey: .allowDuplexSearch) ?? true
        duplexVoice = try values.decodeIfPresent(String.self, forKey: .duplexVoice) ?? ""
        saveHistory = try values.decodeIfPresent(Bool.self, forKey: .saveHistory) ?? true
        liveUseGemini = try values.decodeIfPresent(Bool.self, forKey: .liveUseGemini) ?? true
        liveSystemInstruction = try values.decodeIfPresent(String.self, forKey: .liveSystemInstruction) ?? systemInstruction
        allowLiveSearch = try values.decodeIfPresent(Bool.self, forKey: .allowLiveSearch) ?? true
        liveVoice = try values.decodeIfPresent(String.self, forKey: .liveVoice) ?? ""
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
        showTabsDuringCall = try values.decodeIfPresent(Bool.self, forKey: .showTabsDuringCall) ?? false
        callControlListsLinked = try values.decodeIfPresent(Bool.self, forKey: .callControlListsLinked) ?? true
        // Nieznane polecenie z innej wersji nie unieważnia ustawień modeli.
        func commands(_ key: CodingKeys) throws -> [CallControlCommand] {
            let names = try values.decodeIfPresent([String].self, forKey: key)
            return Self.normalizedCommands(names?.compactMap(CallControlCommand.init(rawValue:)))
        }
        callControlMenuCommands = try commands(.callControlMenuCommands)
        callControlActionCommands = try commands(.callControlActionCommands)
        // W starszych ustawieniach transkrypcja miała własny przycisk. Po zapisaniu
        // układu z nowej wersji zachowujemy również świadome usunięcie polecenia.
        if try values.decodeIfPresent(Bool.self, forKey: .transcriptCommandMigrated) != true {
            if !callControlMenuCommands.contains(.transcript) { callControlMenuCommands.append(.transcript) }
            if !callControlActionCommands.contains(.transcript) { callControlActionCommands.append(.transcript) }
        }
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
#if DEBUG && targetEnvironment(simulator)
        // Próba z zamknięciem procesu korzysta z osobnego pliku przez oba uruchomienia.
        if fileURL == nil, let run = ProcessInfo.processInfo.environment["PROACTIVIEW_UI_SETTINGS"],
           let id = UUID(uuidString: run) {
            self.fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("settings-\(id.uuidString).json")
            return
        }
#endif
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
        // fileExists może też zwrócić false przy braku dostępu do pliku.
        do {
            return try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: fileURL))
        } catch CocoaError.fileReadNoSuchFile {
            return AppSettings()
        }
    }

    func save(_ settings: AppSettings) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
