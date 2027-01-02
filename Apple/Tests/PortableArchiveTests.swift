import XCTest
@testable import Proactiview

final class PortableArchiveTests: XCTestCase {
    private func settingsFiles() throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return (directory.appendingPathComponent("settings.json"), directory.appendingPathComponent("conversations.json"))
    }

    private var customOrder: AppSettings {
        var saved = AppSettings()
        saved.modelOrder = ["duplex", "openai", "gemini", "live"]
        saved.liveProvider = "duplex"
        saved.allowGoogleSearch = false
        saved.allowOpenAiSearch = false
        saved.allowDuplexSearch = false
        saved.duplexUseGemini = false
        return saved
    }

    private func checkOrderAndSearch(_ settings: AppSettings) {
        XCTAssertEqual(settings.modelOrder, customOrder.modelOrder)
        XCTAssertEqual(settings.liveProvider, "duplex")
        for id in customOrder.modelOrder {
            XCTAssertFalse(settings.liveOptions(for: id).search, id)
        }
    }

    @MainActor
    func testBladHistoriiNieResetujeModeliAniWyszukiwania() async throws {
        let (preferences, history) = try settingsFiles()
        let store = AppSettingsStore(fileURL: preferences)
        try await store.save(customOrder)
        let unreadable = Data("[".utf8)
        try unreadable.write(to: history)
        let historyStore = ConversationStore(fileURL: history)
        let model = AppModel(store: historyStore, settingsStore: store)
        await model.load()
        XCTAssertTrue(model.didLoad)
        checkOrderAndSearch(model.settings)
        XCTAssertTrue(model.historyReadFailed)
        XCTAssertThrowsError(try model.exportArchive(includeAPIKey: false))
        let started = await model.startConversation()
        XCTAssertFalse(started)
        do {
            try await historyStore.save([])
            XCTFail("Zapis zastąpiłby nieodczytaną historię")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: history), unreadable)
        let repaired = [Conversation(name: "Odzyskana")]
        try JSONEncoder().encode(repaired).write(to: history, options: .atomic)
        await model.retryHistory()
        XCTAssertFalse(model.historyReadFailed)
        XCTAssertNil(model.presentedError)
        XCTAssertEqual(model.conversations, repaired)
    }

    @MainActor
    func testOdmowaOdczytuHistoriiPonawiaPoOdzyskaniuDostepu() async throws {
        let (preferences, history) = try settingsFiles()
        let settings = AppSettingsStore(fileURL: preferences)
        try await settings.save(customOrder)
        let saved = [Conversation(name: "Historia testowa", favorite: true)]
        let data = try JSONEncoder().encode(saved)
        let files = FileManager.default
        XCTAssertTrue(files.createFile(atPath: history.path, contents: data, attributes: [.posixPermissions: 0o000]))
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: history.path) }
        XCTAssertThrowsError(try Data(contentsOf: history)) { error in
            XCTAssertEqual((error as NSError).code, CocoaError.fileReadNoPermission.rawValue)
        }
        let store = ConversationStore(fileURL: history)
        let model = AppModel(store: store, settingsStore: settings)
        model.shouldOpenCallFromShortcut = true
        await model.load()
        XCTAssertFalse(model.didLoad)
        XCTAssertTrue(model.shouldOpenCallFromShortcut)
        XCTAssertNotNil(model.startupError)
        XCTAssertEqual(model.startupError, L("history.error"))
        XCTAssertNil(model.presentedError)
        XCTAssertThrowsError(try model.exportArchive(includeAPIKey: false))
        checkOrderAndSearch(model.settings)
        let backup = PortableArchive(format: "Proactiview", version: 1, settings: PortableSettings(), conversations: [])
        let imported = try await model.importArchive(JSONEncoder().encode(backup))
        XCTAssertFalse(imported)
        await model.resumeStorage()
        XCTAssertFalse(model.didLoad)
        XCTAssertTrue(model.shouldOpenCallFromShortcut)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: history.path)
        await model.resumeStorage()
        XCTAssertTrue(model.didLoad)
        XCTAssertNil(model.startupError)
        XCTAssertEqual(model.conversations, saved)
        XCTAssertEqual(try Data(contentsOf: history), data)
        checkOrderAndSearch(model.settings)
        let next = Conversation(name: "Nowa", transcript: [.init(gemini: false, text: "Nowe zdanie")])
        model.prepareConversation(continuing: next, switching: false, saveHistory: true)
        await model.saveLiveConversationIfNeeded()
        let result = try await store.load()
        XCTAssertEqual(result.map(\.name), ["Nowe zdanie", "Historia testowa"])
        XCTAssertEqual(result.last, saved.first)
        let exported = try model.exportArchive(includeAPIKey: false)
        XCTAssertEqual(try JSONDecoder().decode(PortableArchive.self, from: exported.data).conversations, result)
    }

    @MainActor
    func testPonowienieZapisuHistoriiPoOdmowieZachowujeKolejneZmiany() async throws {
        let (preferences, history) = try settingsFiles()
        let directory = history.deletingLastPathComponent().appendingPathComponent("historia")
        let file = directory.appendingPathComponent("conversations.json")
        let store = ConversationStore(fileURL: file)
        let saved = Conversation(name: "Poprzednia")
        try await store.save([saved])
        let model = AppModel(store: store, settingsStore: AppSettingsStore(fileURL: preferences))
        await model.load()
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let next = Conversation(name: "Nowa", transcript: [.init(gemini: false, text: "Nowa")])
        model.prepareConversation(continuing: next, switching: false, saveHistory: true)
        await model.saveLiveConversationIfNeeded()
        await model.renameConversation(saved.id, name: "Po zmianie")
        await model.toggleFavorite(saved.id)
        XCTAssertNotNil(model.presentedError)
        XCTAssertTrue(model.canRetryHistory)
        let onDisk = try JSONDecoder().decode([Conversation].self, from: Data(contentsOf: file))
        XCTAssertEqual(onDisk, [saved])
        XCTAssertEqual(model.conversations.map(\.name), ["Nowa", "Po zmianie"])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        await model.resumeStorage()
        await model.resumeStorage()
        let result = try await store.load()
        XCTAssertEqual(result, model.conversations)
        XCTAssertEqual(result.last?.favorite, true)
        XCTAssertNil(model.presentedError)
    }

    @MainActor
    func testZablokowanyStartSkrotuIPonawianiePoOdblokowaniu() async throws {
        let (preferences, history) = try settingsFiles()
        let settings = AppSettingsStore(fileURL: preferences)
        try await settings.save(customOrder)
        let original = Conversation(name: "Zachowana", transcript: [.init(gemini: false, text: "Pierwsze zdanie")])
        let store = ConversationStore(fileURL: history)
        try await store.save([original])
        let before = try Data(contentsOf: history)
        var available = false
        let model = AppModel(store: store, settingsStore: settings, protectedDataAvailable: { available })
        model.shouldOpenCallFromShortcut = true
        await model.load()
        await model.resumeStorage()
        XCTAssertFalse(model.didLoad)
        XCTAssertNil(model.startupError)
        XCTAssertNil(model.presentedError)
        XCTAssertTrue(model.shouldOpenCallFromShortcut)
        available = true
        await model.resumeStorage()
        XCTAssertTrue(model.didLoad)
        XCTAssertEqual(model.conversations, [original])
        checkOrderAndSearch(model.settings)

        var continued = original
        continued.transcript.append(.init(gemini: true, text: "Drugie zdanie"))
        model.prepareConversation(continuing: continued, switching: false, saveHistory: true)
        available = false
        await model.saveLiveConversationIfNeeded()
        await model.resumeStorage()
        XCTAssertNil(model.presentedError)
        XCTAssertEqual(try Data(contentsOf: history), before)
        XCTAssertThrowsError(try model.exportArchive(includeAPIKey: false))
        available = true
        await model.resumeStorage()
        let updated = try await store.load()
        XCTAssertEqual(updated.map(\.id), [original.id])
        XCTAssertEqual(updated.first?.transcript, continued.transcript)

        available = false
        let privateCall = Conversation(name: "Bez zapisu", transcript: [.init(gemini: false, text: "Prywatna")])
        model.prepareConversation(continuing: privateCall, switching: false, saveHistory: false)
        await model.saveLiveConversationIfNeeded()
        await model.setFavorite([original.id], favorite: true)
        available = true
        await model.resumeStorage()
        await model.resumeStorage()
        let after = try await store.load()
        XCTAssertEqual(after.map(\.id), [original.id])
        XCTAssertEqual(after.first?.favorite, true)
        XCTAssertEqual(after.first?.transcript, continued.transcript)
        XCTAssertNil(model.presentedError)
    }

    @MainActor
    func testBrakPlikuPoOdmowieNieOtwieraPustejHistorii() async throws {
        let (preferences, history) = try settingsFiles()
        let files = FileManager.default
        try files.createDirectory(at: history, withIntermediateDirectories: false)
        let store = ConversationStore(fileURL: history)
        let model = AppModel(store: store, settingsStore: AppSettingsStore(fileURL: preferences))
        await model.load()
        XCTAssertFalse(model.didLoad)
        try files.removeItem(at: history)
        await model.resumeStorage()
        XCTAssertFalse(model.didLoad)
        do {
            try await store.save([], replacingHistory: true)
            XCTFail("Import po odmowie dostępu nie może zastąpić pliku")
        } catch { }
        XCTAssertFalse(files.fileExists(atPath: history.path))
        let original = [Conversation(name: "Rozmowa po odzyskaniu dostępu")]
        try JSONEncoder().encode(original).write(to: history, options: .atomic)
        await model.load()
        XCTAssertTrue(model.didLoad)
        XCTAssertEqual(model.conversations, original)
    }

    @MainActor
    func testMigracjaSzanujeWylaczenieOpenAI() async throws {
        let (preferences, history) = try settingsFiles()
        let store = AppSettingsStore(fileURL: preferences)
        try Data(#"{"allowOpenAiSearch":false,"liveProvider":"openai"}"#.utf8).write(to: preferences)
        let model = AppModel(store: ConversationStore(fileURL: history), settingsStore: store)
        await model.load()
        XCTAssertTrue(model.didLoad)
        XCTAssertFalse(model.settings.allowOpenAiSearch)
        XCTAssertEqual(model.settings.liveProvider, "openai")
        let disk = try await store.load()
        XCTAssertFalse(disk.allowOpenAiSearch)
        XCTAssertTrue(AppSettings().allowOpenAiSearch)
    }

    @MainActor
    func testSkrotCzekaNaPoprawnyOdczytIChroniPlik() async throws {
        let (preferences, history) = try settingsFiles()
        let store = AppSettingsStore(fileURL: preferences)
        let damaged = Data("{".utf8)
        try damaged.write(to: preferences)
        let model = AppModel(store: ConversationStore(fileURL: history), settingsStore: store)
        model.shouldOpenCallFromShortcut = true
        await model.load()
        XCTAssertFalse(model.didLoad)
        XCTAssertNotNil(model.startupError)
        XCTAssertTrue(model.shouldOpenCallFromShortcut)
        let started = await model.startConversation()
        XCTAssertFalse(started)
        model.stageSettings(AppSettings())
        await model.finishSettingsWrites()
        await model.saveSettings(AppSettings())
        XCTAssertEqual(try Data(contentsOf: preferences), damaged)
        try await store.save(customOrder)
        await model.load()
        XCTAssertTrue(model.didLoad)
        XCTAssertNil(model.startupError)
        checkOrderAndSearch(model.settings)
    }

    @MainActor
    func testSzybkieZmianyModeliNieGinaPoWznowieniuIRestarcie() async throws {
        let (preferences, history) = try settingsFiles()
        let model = AppModel(store: ConversationStore(fileURL: history),
                             settingsStore: AppSettingsStore(fileURL: preferences))
        await model.load()
        XCTAssertTrue(model.didLoad)
        XCTAssertTrue(model.settings.allowGoogleSearch)
        var draft = model.settings
        draft.showTabsDuringCall = true
        model.stageSettings(draft)
        draft.modelOrder = customOrder.modelOrder
        draft.liveProvider = customOrder.liveProvider
        model.stageSettings(draft)
        XCTAssertEqual(model.settings.modelOrder, customOrder.modelOrder)
        draft.duplexUseGemini = false
        model.stageSettings(draft)
        draft.allowGoogleSearch = false
        model.stageSettings(draft)
        draft.allowOpenAiSearch = false
        model.stageSettings(draft)
        draft.allowDuplexSearch = false
        model.stageSettings(draft)
        checkOrderAndSearch(model.settings)
        await model.load()
        await model.resumeStorage()
        await model.finishSettingsWrites()
        let second = AppModel(store: ConversationStore(fileURL: history),
                              settingsStore: AppSettingsStore(fileURL: preferences))
        second.shouldOpenCallFromShortcut = true
        await second.load()
        checkOrderAndSearch(second.settings)
        XCTAssertTrue(second.settings.showTabsDuringCall)
        XCTAssertTrue(second.shouldOpenCallFromShortcut)
        let archive = PortableArchive(format: "Proactiview", version: 1, settings: PortableSettings(), conversations: [])
        try await second.importArchive(JSONEncoder().encode(archive))
        XCTAssertNil(second.presentedError)
        let saved = try await second.settingsStore.load()
        checkOrderAndSearch(saved)
    }

    @MainActor
    func testPonowienieZapisuPoOdzyskaniuDostepu() async throws {
        let (preferences, history) = try settingsFiles()
        let store = AppSettingsStore(fileURL: preferences)
        let model = AppModel(store: ConversationStore(fileURL: history), settingsStore: store)
        await model.load()
        try FileManager.default.removeItem(at: preferences)
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: false)
        model.stageSettings(customOrder)
        await model.finishSettingsWrites()
        XCTAssertNotNil(model.presentedError)
        checkOrderAndSearch(model.settings)
        try FileManager.default.removeItem(at: preferences)
        await model.resumeStorage()
        let saved = try await store.load()
        checkOrderAndSearch(saved)
    }

    func testNieznanePolecenieNieUniewazniaPreferencji() throws {
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(customOrder)) as? [String: Any])
        record["callControlMenuCommands"] = ["photo", "futureAction", "model"]
        let data = try JSONSerialization.data(withJSONObject: record)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        checkOrderAndSearch(settings)
        XCTAssertEqual(settings.callControlMenuCommands, [.photo, .model])
    }

    #if os(iOS)
    func testGotoweSkrotyKorzystajaZBiezacychPrzypisan() {
        XCTAssertEqual(ProactiviewShortcuts.appShortcuts.count, 3)
        var settings = AppSettings()
        XCTAssertEqual(IOSCallShortcutSlot.first.action(in: settings), .capture)
        XCTAssertEqual(IOSCallShortcutSlot.second.action(in: settings), .end)

        settings.firstCallShortcut = .message
        settings.secondCallShortcut = .microphone
        XCTAssertEqual(IOSCallShortcutSlot.first.action(in: settings), .message)
        XCTAssertEqual(IOSCallShortcutSlot.second.action(in: settings), .microphone)
    }
    #endif

    func testExtraCallCommandsAreOptionalAndSurviveSettingsRoundTrip() throws {
        let optional: [CallControlCommand] = [.microphone, .camera, .lens, .end]
        var settings = AppSettings()
        XCTAssertTrue(settings.callControlListsLinked)
        XCTAssertEqual(settings.callControlMenuCommands.last, .transcript)
        XCTAssertEqual(settings.callControlAccessibilityCommands, settings.callControlMenuCommands)
        XCTAssertEqual(settings.callControlActionCommands.last, .transcript)
        for command in optional {
            XCTAssertTrue(CallControlCommand.platformCommands.contains(command))
            XCTAssertFalse(settings.callControlMenuCommands.contains(command))
            XCTAssertFalse(settings.callControlActionCommands.contains(command))
        }
        settings.callControlListsLinked = false
        settings.callControlMenuCommands = optional
        settings.callControlActionCommands = [.microphone, .end]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.callControlMenuCommands, optional)
        XCTAssertEqual(decoded.callControlActionCommands, [.microphone, .end])
        XCTAssertFalse(decoded.hasTranscriptControl)
    }

    func testTranskrypcjaTrafiaDoStarszychUkladowTylkoRaz() throws {
        let json = Data(#"{"callControlListsLinked":false,"callControlMenuCommands":["model","photo"],"callControlActionCommands":["transcript","microphone","transcript"]}"#.utf8)
        var settings = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(settings.callControlMenuCommands, [.model, .photo, .transcript])
        XCTAssertEqual(settings.callControlAccessibilityCommands, [.transcript, .microphone])
        settings.callControlMenuCommands.removeLast()
        let saved = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(AppSettings.self, from: saved)
        XCTAssertEqual(restored.callControlMenuCommands, [.model, .photo])
        XCTAssertTrue(restored.hasTranscriptControl)
        restored.callControlListsLinked = true
        XCTAssertFalse(restored.hasTranscriptControl)
        let other = Data(#"{"callControlMenuCommands":["transcript","photo"],"callControlActionCommands":[]}"#.utf8)
        let linked = try JSONDecoder().decode(AppSettings.self, from: other)
        XCTAssertEqual(linked.callControlAccessibilityCommands, [.transcript, .photo])
        XCTAssertEqual(linked.callControlActionCommands, [.transcript])
    }

    func testLegacySystemInstructionIsKeptForBothProviders() throws {
        let data = Data(#"{"languageCode":"en","systemInstruction":"Keep my instruction."}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.systemInstruction, "Keep my instruction.")
        XCTAssertEqual(settings.openAiSystemInstruction, "Keep my instruction.")
    }

    @MainActor
    func testOpenAiServiceKeepsTheProviderAndRedactsErrorMessage() {
        let body = Data(#"{"error":{"code":"invalid_api_key","message":"The credential was rejected."}}"#.utf8)
        let failure = OpenAiLiveTransport.serviceError(code: 401, body: body)
        XCTAssertEqual(failure, .openAiService(code: 401, reason: "invalid_api_key"))
        XCTAssertFalse(failure.isQuotaOrBillingError)
        XCTAssertTrue(GeminiLiveError.openAiService(code: 429, reason: "insufficient_quota").isQuotaOrBillingError)
    }

    func testWyczerpaneKredytySaRozpoznawaneJakoBladRozliczen() {
        let error = GeminiLiveError.service(
            code: 1011,
            status: "WebSocket",
            message: "Your prepayment credits are depleted."
        )
        XCTAssertTrue(error.isQuotaOrBillingError)
    }

    func testNieprawidlowyKluczNieJestBledemRozliczen() {
        let error = GeminiLiveError.service(code: 1008, status: "PERMISSION_DENIED", message: "Invalid API key")
        XCTAssertFalse(error.isQuotaOrBillingError)
    }

    func testImportujeFormatProactiviewWersjaPierwsza() throws {
        let json = #"""
        {
          "format": "Proactiview",
          "version": 1,
          "settings": {
            "apiKey": "testowy-klucz",
            "voice": "Kore",
            "language": "pl",
            "windowsCameraId": "",
            "echoProtection": true,
            "prompts": {"pl": "Pomagaj zwięźle."}
          },
          "conversations": [{
            "id": "1BB447ED-1D39-4B8F-A708-B018FF9A7F87",
            "updatedAt": 1796515200000,
            "name": "Próba",
            "favorite": true,
            "transcript": [
              {"gemini": false, "text": "Co widzisz?"},
              {"gemini": true, "text": "Widzę drzwi."}
            ]
          }]
        }
        """#

        let archive = try JSONDecoder().decode(PortableArchive.self, from: Data(json.utf8))
        try archive.validate()

        XCTAssertEqual(archive.conversations.count, 1)
        XCTAssertEqual(archive.conversations[0].transcript.count, 2)
        XCTAssertEqual(archive.settings.language, "pl")
    }

    func testOdrzucaNieznanaWersje() throws {
        let archive = PortableArchive(
            format: "Proactiview",
            version: 2,
            settings: PortableSettings(),
            conversations: []
        )
        XCTAssertThrowsError(try archive.validate()) { error in
            XCTAssertEqual(error as? ArchiveError, .unsupportedVersion(2))
        }
    }

    func testStanPolaczeniaMaNazweDlaVoiceOver() {
        XCTAssertEqual(CallState.connected.accessibilityDescription, L("call.state_connected"))
        XCTAssertTrue(CallState.failed("brak sieci").accessibilityDescription.contains("brak sieci"))
    }

    func testKonfiguracjaGeminiDeklarujeTylkoDostepneFunkcje() throws {
        let configuration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: []
        )
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: configuration.setupMessage()) as? [String: Any]
        )
        let setup = try XCTUnwrap(root["setup"] as? [String: Any])
        let proactivity = try XCTUnwrap(setup["proactivity"] as? [String: Any])
        let generation = try XCTUnwrap(setup["generationConfig"] as? [String: Any])

        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
        XCTAssertEqual(proactivity["proactiveAudio"] as? Bool, true)
        XCTAssertEqual(proactivity["proactiveVideo"] as? Bool, false)
        let tools = try XCTUnwrap(setup["tools"] as? [[String: Any]])
        let declarations = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations.compactMap { $0["name"] as? String }, ["end_call"])
        XCTAssertEqual(generation["responseModalities"] as? [String], ["AUDIO"])

        let cameraConfiguration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: [],
            videoEnabled: true,
            lightControlEnabled: true
        )
        let cameraRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: cameraConfiguration.setupMessage()) as? [String: Any]
        )
        let cameraSetup = try XCTUnwrap(cameraRoot["setup"] as? [String: Any])
        let cameraProactivity = try XCTUnwrap(cameraSetup["proactivity"] as? [String: Any])
        XCTAssertEqual(cameraProactivity["proactiveVideo"] as? Bool, true)
        let cameraTools = try XCTUnwrap(cameraSetup["tools"] as? [[String: Any]])
        let cameraDeclarations = try XCTUnwrap(
            cameraTools.first?["functionDeclarations"] as? [[String: Any]]
        )
        XCTAssertEqual(
            cameraDeclarations.compactMap { $0["name"] as? String },
            ["get_device_light", "set_device_light", "end_call"]
        )

        let statusTool = try XCTUnwrap(cameraDeclarations.first)
        XCTAssertEqual(statusTool["behavior"] as? String, "BLOCKING")

        let photoConfiguration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: [],
            videoEnabled: true,
            photoCaptureAvailable: true
        )
        let photoRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: photoConfiguration.setupMessage()) as? [String: Any]
        )
        let photoSetup = try XCTUnwrap(photoRoot["setup"] as? [String: Any])
        let photoTools = try XCTUnwrap(photoSetup["tools"] as? [[String: Any]])
        let photoDeclarations = try XCTUnwrap(
            photoTools.first?["functionDeclarations"] as? [[String: Any]]
        )
        XCTAssertEqual(
            photoDeclarations.compactMap { $0["name"] as? String },
            ["end_call", "take_photo"]
        )
    }

    func testParserOdczytujeTranskrypcjeAudioIWznowienie() throws {
        let audio = Data([1, 2, 3, 4])
        let json: [String: Any] = [
            "sessionResumptionUpdate": ["resumable": true, "newHandle": "uchwyt"],
            "serverContent": [
                "inputTranscription": ["text": "Pytanie"],
                "outputTranscription": ["text": "Odpowiedź"],
                "modelTurn": ["parts": [[
                    "inlineData": ["mimeType": "audio/pcm;rate=24000", "data": audio.base64EncodedString()]
                ]]],
                "turnComplete": true
            ]
        ]
        let parsed = try GeminiServerMessage.parse(JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(parsed.resumptionHandle, "uchwyt")
        XCTAssertEqual(parsed.inputTranscript, "Pytanie")
        XCTAssertEqual(parsed.outputTranscript, "Odpowiedź")
        XCTAssertEqual(parsed.audioChunks, [audio])
        XCTAssertTrue(parsed.turnComplete)
    }

    func testHistoriaJestOgraniczonaBezUszkadzaniaZnakow() {
        let longText = String(repeating: "ą", count: GeminiLiveConfiguration.historyCharacterLimit + 10)
        let configuration = GeminiLiveConfiguration(
            instruction: "",
            voiceName: "",
            history: [TranscriptEntry(gemini: false, text: longText)]
        )
        let turns = configuration.recentTurns()
        let parts = turns.first?["parts"] as? [[String: String]]

        XCTAssertEqual(parts?.first?["text"]?.count, GeminiLiveConfiguration.historyCharacterLimit)
    }

    func testFormatyAudioSaZgodneZGeminiLive() {
        XCTAssertEqual(LiveAudioEngine.inputSampleRate, 16_000)
        XCTAssertEqual(LiveAudioEngine.outputSampleRate, 24_000)
    }

    func testWyszukiwanieGoogleJestDeklarowaneTylkoPoWlaczeniu() throws {
        let configuration = GeminiLiveConfiguration(
            instruction: "Pomagaj zwięźle.",
            voiceName: "",
            history: [],
            allowGoogleSearch: true
        )
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: configuration.setupMessage()) as? [String: Any]
        )
        let setup = try XCTUnwrap(root["setup"] as? [String: Any])
        let tools = try XCTUnwrap(setup["tools"] as? [[String: Any]])
        let declarations = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations.compactMap { $0["name"] as? String }, ["end_call", "search_web"])
    }

    func testKonfiguracjaDuplexJestZgodnaZInterfejsemInteractions() throws {
        let configuration = GeminiLiveConfiguration(
            instruction: "Pomagaj zwięźle.",
            voiceName: "Kore",
            history: [TranscriptEntry(gemini: false, text: "Poprzednie pytanie")],
            videoEnabled: true,
            lightControlEnabled: true,
            allowGoogleSearch: true,
            useDuplex: true
        )
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: DuplexProtocol.setup(configuration)) as? [String: Any]
        )

        XCTAssertEqual(root["event_type"] as? String, "interaction.create")
        XCTAssertEqual(root["model"] as? String, "gemini-live-duplex-1")
        XCTAssertEqual(root["store"] as? Bool, false)
        XCTAssertTrue((root["system_instruction"] as? String)?.contains("Poprzednie pytanie") == true)

        let generation = try XCTUnwrap(root["generation_config"] as? [String: Any])
        XCTAssertEqual(generation["thinking_level"] as? String, "low")
        let speech = try XCTUnwrap(generation["speech_config"] as? [[String: Any]])
        let selectedVoice = speech.first?["voice"] as? String
        XCTAssertEqual(selectedVoice, "Kore")

        let tools = try XCTUnwrap(root["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["type"] as? String == "google_search" })
        let functions = tools.filter { $0["type"] as? String == "function" }
        XCTAssertEqual(functions.compactMap { $0["name"] as? String }, ["get_device_light", "set_device_light", "end_call"])
        XCTAssertTrue(functions.allSatisfy { $0["behavior"] == nil })
    }

    func testKolejnoscModeliUsuwaDuplikatyIUzupełniaBraki() {
        XCTAssertEqual(
            AppSettings.normalizedOrder(["openai", "openai", "nieznany"], preferred: "gemini"),
            ["openai", "gemini", "duplex", "live"]
        )
    }
}
