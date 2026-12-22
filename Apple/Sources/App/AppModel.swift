import Foundation
import AVFoundation

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published var callState: CallState = .idle
#if os(iOS)
    @Published var shouldOpenCallFromShortcut = false
#endif
    @Published private(set) var liveTranscript: [TranscriptEntry] = []
    @Published var presentedError: String?
    @Published var homeNotice: String?
    @Published private(set) var isMicrophoneEnabled = true
    @Published private(set) var callEchoProtection = false
    @Published private(set) var isCameraEnabled = false
    @Published private(set) var isCameraRequestedEnabled = false
    @Published private(set) var isUsingFrontCamera = false
    @Published private(set) var isLightEnabled = false
    @Published private(set) var isScreenSharing = false
    @Published private(set) var isSavingPhoto = false
    @Published var isTranscriptVisible = false
    @Published private(set) var settings = AppSettings()
    @Published private(set) var didLoad = false
    @Published private(set) var hasCredentials = false
    @Published private(set) var canSwitchModel = false
    @Published private(set) var assistantVoices: [GeminiVoiceOption] = AppSettings.availableVoices.map {
        GeminiVoiceOption(id: $0, name: $0, usesDemo: false)
    }
    @Published private(set) var isLoadingVoices = false
    @Published private(set) var previewingVoiceID: String?
    @Published private(set) var geminiTechnicalState = "Nie połączono"
    @Published private(set) var microphoneTechnicalState = "Nieaktywny"

    let store: ConversationStore
    let keyStore: APIKeyStore
    let openAiKeyStore = APIKeyStore(openAi: true)
    let settingsStore: AppSettingsStore
    private let transport = GeminiLiveTransport()
    private let audio = LiveAudioEngine()
    private let callSounds = CallSoundPlayer()
    private let webSearch = WebSearchService()
    private lazy var camera = LiveCameraController()
    #if os(macOS)
    private let screenCapture = MacScreenCaptureController()
    #elseif os(iOS)
    private let screenCapture = IOSScreenCaptureController()
    #endif
    private var eventTask: Task<Void, Never>?
    private var callID = UUID()
    private var usesOpenAi = false
    private var fallbackUsed = false
    private var switchingModel = false
    private var switchRollbackProvider: Bool?
    private var switchConversation: Conversation?
    private var restoringModelAfterFailedSwitch = false
    private var restoreScreenOnConnect = false
    private var activeTranscriptSpeaker: Bool?
    private var continuedConversationID: UUID?
    private var diagnosticAudioPacketCount = 0
    private var preConnectionResponseAudio: [Data] = []
    private var shouldStartCameraForSession = false
    private var connectionCuePlayed = false
    private var responsePlaybackActive = false
    private var voicePreviewPlayer: AVAudioPlayer?
    private var voicePreviewGeneration = UUID()
    private var shakeRestoreState: (microphone: Bool, camera: Bool, screen: Bool, light: Bool)?
    private var textEntryVideoRestoreState: (camera: Bool, screen: Bool)?
    #if os(iOS)
    private var phoneInterruptionObserver: NSObjectProtocol?
    private var phoneCallMonitor: IOSPhoneCallMonitor?
    private var phoneInterruptionRestoreState: (microphone: Bool, camera: Bool, light: Bool)?
    #endif

    init(
        store: ConversationStore = ConversationStore(),
        keyStore: APIKeyStore = APIKeyStore(),
        settingsStore: AppSettingsStore = AppSettingsStore()
    ) {
        self.store = store
        self.keyStore = keyStore
        self.settingsStore = settingsStore
        #if os(iOS)
        phoneInterruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in await self?.handlePhoneInterruption(notification) }
        }
        phoneCallMonitor = IOSPhoneCallMonitor { [weak self] isActive in
            guard let self else { return }
            if isActive { await self.beginSystemInterruption(source: "CallKit") }
            else { await self.endSystemInterruption(source: "CallKit") }
        }
        #endif
    }

    deinit {
        #if os(iOS)
        if let phoneInterruptionObserver {
            NotificationCenter.default.removeObserver(phoneInterruptionObserver)
        }
        phoneCallMonitor?.stop()
        #endif
    }

    #if os(iOS)
    private func handlePhoneInterruption(_ notification: Notification) async {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            await beginSystemInterruption(source: "AVAudioSession")
        case .ended:
            await endSystemInterruption(source: "AVAudioSession")
        @unknown default:
            break
        }
    }

    private func beginSystemInterruption(source: String) async {
        guard isCallActive, phoneInterruptionRestoreState == nil else { return }
        phoneInterruptionRestoreState = (isMicrophoneEnabled, isCameraEnabled, isLightEnabled)
        audio.setPlaybackSuspended(true)
        audio.interruptPlayback()
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        responsePlaybackActive = false
        audio.setCaptureEnabled(false)
        try? await transport.suspendForSystemInterruption()
        if isCameraEnabled {
            camera.stop()
            isCameraEnabled = false
            isLightEnabled = false
            await transport.stopVideo()
        }
        diagnostic("pauza systemowa: rozpoczęta źródło=\(source)")
    }

    private func endSystemInterruption(source: String) async {
        guard let restore = phoneInterruptionRestoreState else { return }
        phoneInterruptionRestoreState = nil
        audio.setPlaybackSuspended(false)
        diagnostic("pauza systemowa: zakończona źródło=\(source), wznawianie")
        guard isCallActive else { return }
        try? await Task.sleep(for: .milliseconds(500))
        if restore.microphone && isMicrophoneEnabled {
            if usesOpenAi { await transport.resumeAfterSystemInterruption() }
            else { updateAudioCapture() }
            diagnostic("pauza systemowa: mikrofon wznowiony")
        }
        if restore.camera && isCameraRequestedEnabled {
            await applyCameraState(enabled: true)
            if restore.light && isCameraEnabled { try? await setLight(enabled: true) }
            diagnostic("pauza systemowa: kamera wznowiona=\(isCameraEnabled)")
        }
    }
    #endif

    func load() async {
        defer { refreshKeys(); didLoad = true }
        do {
            conversations = try await store.load().sorted { $0.updatedAt > $1.updatedAt }
            var loadedSettings = try await settingsStore.load()
            if !loadedSettings.openAiSearchDefaultMigrated {
                loadedSettings.allowOpenAiSearch = true
                loadedSettings.openAiSearchDefaultMigrated = true
                try await settingsStore.save(loadedSettings)
            }
#if os(iOS)
            if !loadedSettings.iosScreenCommandMigrated {
                if !loadedSettings.callControlMenuCommands.contains(.screen) {
                    loadedSettings.callControlMenuCommands.append(.screen)
                }
                if !loadedSettings.callControlActionCommands.contains(.screen) {
                    loadedSettings.callControlActionCommands.append(.screen)
                }
                loadedSettings.iosScreenCommandMigrated = true
                try await settingsStore.save(loadedSettings)
            }
#endif
            AppLocalization.setLanguage(loadedSettings.languageCode)
            settings = loadedSettings
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func saveSettings(_ newSettings: AppSettings) async {
        do {
            try await settingsStore.save(newSettings)
            AppLocalization.setLanguage(newSettings.languageCode)
            settings = newSettings
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func exportArchive(includeAPIKey: Bool) throws -> ProactiviewArchiveDocument {
        let archive = PortableArchive(
            format: "Proactiview",
            version: 1,
            settings: PortableSettings(
                apiKey: includeAPIKey ? try keyStore.read() : nil,
                voice: settings.voiceName,
                language: settings.languageCode,
                echoProtection: settings.echoProtection,
                allowGoogleSearch: settings.allowGoogleSearch,
                prompts: [settings.languageCode: settings.systemInstruction],
                openAiApiKey: includeAPIKey ? try openAiKeyStore.read() : nil,
                liveProvider: settings.liveProvider, openAiVoice: settings.openAiVoice,
                allowOpenAiSearch: settings.allowOpenAiSearch,
                openAiSystemInstruction: settings.openAiSystemInstruction,
                callShortcutsMobile: .init(firstAction: settings.firstCallShortcut.rawValue,
                                           secondAction: settings.secondCallShortcut.rawValue,
                                           firstMessage: settings.firstCallShortcutMessage,
                                           secondMessage: settings.secondCallShortcutMessage),
                friendlyCaptureNames: settings.friendlyCaptureNames,
                captureNameDateTime: settings.captureNameDateTime
            ),
            conversations: conversations
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return ProactiviewArchiveDocument(data: try encoder.encode(archive))
    }

    func importArchive(_ data: Data) async {
        do {
            let archive = try await store.importArchive(data)
            if let key = archive.settings.apiKey, !key.isEmpty { try keyStore.save(key) }
            if let key = archive.settings.openAiApiKey, !key.isEmpty { try openAiKeyStore.save(key) }
            var importedSettings = settings
            importedSettings.welcomeCompleted = true
            importedSettings.voiceName = archive.settings.voice ?? ""
            if let provider = archive.settings.liveProvider, ["openai", "gemini"].contains(provider) {
                importedSettings.liveProvider = provider
            }
            if let voice = archive.settings.openAiVoice, OpenAiLiveTransport.voices.contains(voice) {
                importedSettings.openAiVoice = voice
            }
            importedSettings.allowOpenAiSearch = archive.settings.allowOpenAiSearch ?? importedSettings.allowOpenAiSearch
            importedSettings.echoProtection = archive.settings.echoProtection ?? false
            importedSettings.friendlyCaptureNames = archive.settings.friendlyCaptureNames ?? importedSettings.friendlyCaptureNames
            importedSettings.captureNameDateTime = archive.settings.captureNameDateTime ?? importedSettings.captureNameDateTime
            if let shortcuts = archive.settings.callShortcutsMobile {
                if let action = IOSCallShortcutAction(rawValue: shortcuts.firstAction) {
                    importedSettings.firstCallShortcut = action
                }
                if let action = IOSCallShortcutAction(rawValue: shortcuts.secondAction) {
                    importedSettings.secondCallShortcut = action
                }
                importedSettings.firstCallShortcutMessage = String(decoding: shortcuts.firstMessage.utf16.prefix(4000), as: UTF16.self)
                importedSettings.secondCallShortcutMessage = String(decoding: shortcuts.secondMessage.utf16.prefix(4000), as: UTF16.self)
            }
            importedSettings.allowGoogleSearch = archive.settings.allowGoogleSearch ?? true
            let importedLanguage = archive.settings.language ?? AppSettings.defaultLanguageCode
            importedSettings.languageCode = AppSettings.localizedLanguageCode(importedLanguage) ?? AppSettings.defaultLanguageCode
            let importedInstruction = archive.settings.prompts?[importedSettings.languageCode]
                ?? archive.settings.prompts?[importedLanguage] ?? ""
            importedSettings.systemInstruction = importedInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppSettings.defaultSystemInstruction(for: importedSettings.languageCode)
                : importedInstruction
            importedSettings.openAiSystemInstruction = archive.settings.openAiSystemInstruction
                ?? importedSettings.systemInstruction
            try await settingsStore.save(importedSettings)
            try await store.save(archive.conversations)
            AppLocalization.setLanguage(importedSettings.languageCode)
            settings = importedSettings
            refreshKeys()
            conversations = archive.conversations.sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func refreshKeys() {
        let gemini = (try? keyStore.read())?.isEmpty == false
        let openAi = (try? openAiKeyStore.read())?.isEmpty == false
        hasCredentials = gemini || openAi
        canSwitchModel = gemini && openAi
    }

    func loadAssistantVoices(languageCode: String? = nil, useOpenAi: Bool = false) async {
        if useOpenAi {
            assistantVoices = OpenAiLiveTransport.voices.map {
                GeminiVoiceOption(id: $0, name: $0.capitalized, usesDemo: false)
            }
            return
        }
        guard !isLoadingVoices else { return }
        isLoadingVoices = true
        defer { isLoadingVoices = false }
        do {
            let standard = AppSettings.availableVoices.map {
                GeminiVoiceOption(id: $0, name: $0, usesDemo: true)
            }
            assistantVoices = standard
            guard let key = try keyStore.read(), !key.isEmpty else { return }
            let code = languageCode ?? settings.languageCode
            let remote = try await GeminiVoiceService.voices(apiKey: key, locale: Locale(identifier: code))
            assistantVoices = standard + remote.filter { candidate in
                !standard.contains(where: { $0.id.caseInsensitiveCompare(candidate.id) == .orderedSame })
            }
        } catch {
            VoicePreviewDiagnostics.write("catalog error=\(error.localizedDescription)")
            assistantVoices = AppSettings.availableVoices.map {
                GeminiVoiceOption(id: $0, name: $0, usesDemo: true)
            }
        }
    }

    func previewAssistantVoice(id: String, useOpenAi: Bool = false, draftKey: String? = nil) async {
        if let current = previewingVoiceID {
            stopVoicePreview()
            if current == id { return }
        }
        guard let voice = assistantVoices.first(where: { $0.id == id }) else { return }
        let generation = UUID()
        voicePreviewGeneration = generation
        previewingVoiceID = id
        defer {
            if voicePreviewGeneration == generation {
                previewingVoiceID = nil
                voicePreviewPlayer = nil
            }
        }
        do {
            let credentialStore = useOpenAi ? openAiKeyStore : keyStore
            let key = try draftKey ?? credentialStore.read() ?? ""
            let sample = L("settings.voice_sample_text")
            let data: Data
            if useOpenAi {
                data = try await OpenAiVoiceSample.download(key: key, voice: voice.id, text: sample)
            } else {
                data = try await GeminiVoiceService.preview(voice: voice, apiKey: key, sampleText: sample)
            }
            guard voicePreviewGeneration == generation else { return }
            let player = try AVAudioPlayer(data: data)
#if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
#endif
            voicePreviewPlayer = player
            player.prepareToPlay()
            let started = player.play()
            VoicePreviewDiagnostics.write(
                "player voice=\(voice.id.isEmpty ? "default" : voice.id) started=\(started) duration=\(player.duration)"
            )
            while player.isPlaying && !Task.isCancelled && voicePreviewGeneration == generation {
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            guard voicePreviewGeneration == generation else { return }
            VoicePreviewDiagnostics.write(
                "error voice=\(voice.id.isEmpty ? "default" : voice.id) type=\(String(describing: type(of: error))) message=\(error.localizedDescription)"
            )
            presentedError = L("settings.voice_preview_error")
        }
    }

    func stopVoicePreview() {
        voicePreviewGeneration = UUID()
        voicePreviewPlayer?.stop()
        voicePreviewPlayer = nil
        previewingVoiceID = nil
    }

    func toggleFavorite(_ id: UUID) async {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].favorite.toggle()
        conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
    }

    func deleteConversation(_ id: UUID) async {
        conversations.removeAll { $0.id == id }
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
    }

    func deleteConversations(_ ids: Set<UUID>) async {
        conversations.removeAll { ids.contains($0.id) }
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
    }

    func setFavorite(_ ids: Set<UUID>, favorite: Bool) async {
        for index in conversations.indices where ids.contains(conversations[index].id) {
            conversations[index].favorite = favorite
            conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        }
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
    }

    func renameConversation(_ id: UUID, name: String) async {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].name = normalized
        conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
    }

    @discardableResult
    func startConversation(continuing conversation: Conversation? = nil, switchTo: Bool? = nil) async -> Bool {
        guard !isCallActive || switchTo != nil else { return false }
        let id = UUID()
        callID = id
        let previousCamera = isCameraRequestedEnabled
        if switchTo == nil {
            fallbackUsed = false
            isMicrophoneEnabled = true
            callEchoProtection = settings.echoProtection
            isUsingFrontCamera = false
            isTranscriptVisible = false
        }
        homeNotice = nil
        if switchTo == nil { resetDiagnostics() }
        connectionCuePlayed = false
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        callSounds.cancelPendingConnectionCue()
        diagnostic("start rozmowy")
        let key: String
        do {
            let gemini = try keyStore.read() ?? ""
            let openAi = try openAiKeyStore.read() ?? ""
            let preferred = switchTo ?? (settings.liveProvider == "openai")
            usesOpenAi = preferred ? !openAi.isEmpty : gemini.isEmpty
            let storedKey = usesOpenAi ? openAi : gemini
            guard !storedKey.isEmpty else {
                presentedError = L("home.no_key")
                return false
            }
            key = storedKey
        } catch {
            presentedError = error.localizedDescription
            return false
        }

        liveTranscript = conversation?.transcript ?? []
        continuedConversationID = conversation?.id

        callState = .connecting
        geminiTechnicalState = "Łączenie i uwierzytelnianie"
        microphoneTechnicalState = "Oczekiwanie na połączenie z Gemini"
        guard await LiveAudioEngine.requestRecordPermission() else {
            callState = .failed(L("call.microphone_permission_error"))
            presentedError = L("call.microphone_permission_error")
            return false
        }

        let cameraAuthorized = await LiveCameraController.requestPermission()
        guard callID == id else { return false }
        #if os(iOS)
        camera.resetAutomaticLighting()
        #endif
        shouldStartCameraForSession = (switchTo == nil || previousCamera) && cameraAuthorized &&
            (camera.hasBackCamera || camera.hasFrontCamera)

        do {
            let stream = await transport.eventStream()
            eventTask = Task { [weak self] in
                do {
                    for try await event in stream {
                        guard let self, self.callID == id, !Task.isCancelled else { return }
                        await self.handle(event)
                    }
                } catch {
                    guard let self, self.callID == id, !Task.isCancelled else { return }
                    await self.finishWithError(error)
                }
            }
            let instruction = usesOpenAi ? settings.openAiSystemInstruction : settings.systemInstruction
            let configuration = GeminiLiveConfiguration(
                instruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? AppSettings.defaultSystemInstruction(for: settings.languageCode)
                    : instruction,
                voiceName: usesOpenAi ? settings.openAiVoice : settings.voiceName,
                history: conversation?.transcript ?? [],
                videoEnabled: shouldStartCameraForSession || Self.screenSharingIsAvailable,
                lightControlEnabled: shouldStartCameraForSession && camera.hasTorch,
                screenSharingAvailable: Self.screenSharingIsAvailable,
                photoCaptureAvailable: shouldStartCameraForSession,
                allowGoogleSearch: usesOpenAi ? settings.allowOpenAiSearch : settings.allowGoogleSearch,
                useOpenAi: usesOpenAi
            )
            try await transport.connect(apiKey: key, configuration: configuration)
            return true
        } catch {
            guard callID == id else { return false }
            diagnostic("błąd zestawiania modelu: \(error.localizedDescription)")
            if switchTo != nil {
                presentedError = error.localizedDescription
            } else {
                await finishWithError(error)
            }
            return false
        }
    }

    var isCallActive: Bool {
        callState == .connecting || callState == .connected || callState == .reconnecting
    }

    var callStatusDescription: String {
        applyingCallProvider(to: callState.accessibilityDescription)
    }

    private func applyingCallProvider(to message: String) -> String {
        usesOpenAi ? message.replacingOccurrences(of: "Gemini", with: OpenAiLiveTransport.name) : message
    }

    func switchModel(automatic: Bool = false) async {
        guard canSwitchModel, !switchingModel else { return }
        switchingModel = true
        if automatic { fallbackUsed = true }
        let id = UUID()
        callID = id
        let other = !usesOpenAi
        var saved = conversations.first { $0.id == continuedConversationID } ?? Conversation(name: "")
        saved.transcript = liveTranscript
        switchRollbackProvider = usesOpenAi
        switchConversation = saved
        restoringModelAfterFailedSwitch = false
        callState = .connecting
        if !automatic { eventTask?.cancel() }
        eventTask = nil
        audio.stop()
        camera.stop()
        isCameraEnabled = false
        isLightEnabled = false
        restoreScreenOnConnect = isScreenSharing
#if os(macOS) || os(iOS)
        await screenCapture.stop()
#endif
        isScreenSharing = false
        await transport.close()
        guard callID == id else {
            switchingModel = false
            return
        }
        activeTranscriptSpeaker = nil
        let switched = await startConversation(continuing: saved, switchTo: other)
        if switched {
            return
        }

        await restoreModelAfterFailedSwitch()
    }

    private func restoreModelAfterFailedSwitch() async {
        guard switchingModel, !restoringModelAfterFailedSwitch,
              let previousProvider = switchRollbackProvider,
              let conversation = switchConversation else { return }
        restoringModelAfterFailedSwitch = true
        diagnostic("przywracanie poprzedniego modelu po nieudanej zmianie")
        callID = UUID()
        eventTask = nil
        audio.stop()
        camera.stop()
        isCameraEnabled = false
        isLightEnabled = false
        await transport.close()
        let restored = await startConversation(continuing: conversation, switchTo: previousProvider)
        if !restored {
            switchingModel = false
            restoringModelAfterFailedSwitch = false
            switchRollbackProvider = nil
            switchConversation = nil
            callState = .failed(presentedError ?? L("call.disconnected"))
        }
    }

    func endConversation() async {
        callID = UUID()
        restoreScreenOnConnect = false
        let wasConnected = callState == .connected || callState == .reconnecting
        eventTask?.cancel()
        eventTask = nil
        audio.stop()
        camera.stop()
        #if os(macOS) || os(iOS)
        await screenCapture.stop()
        #endif
        await transport.close()
        activeTranscriptSpeaker = nil
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        callState = .ended
        homeNotice = L("call.ended_notice")
        isCameraEnabled = false
        isCameraRequestedEnabled = false
        isLightEnabled = false
        isScreenSharing = false
        geminiTechnicalState = "Rozłączono"
        microphoneTechnicalState = "Nieaktywny"
        AccessibilityAnnouncer.announce(L("call.state_ended"))
        if wasConnected { callSounds.play(.disconnect) }
        await saveLiveConversationIfNeeded()
    }

    func toggleMicrophone(playSound: Bool = true) {
        isMicrophoneEnabled.toggle()
        updateAudioCapture()
        if !isMicrophoneEnabled { Task { try? await transport.finishAudioStream() } }
        if playSound { callSounds.play(isMicrophoneEnabled ? .enable : .disable) }
    }

    func toggleCallEchoProtection() {
        callEchoProtection.toggle()
        updateAudioCapture()
        callSounds.play(callEchoProtection ? .enable : .disable)
    }

    private func updateAudioCapture() {
        audio.setCaptureEnabled(isMicrophoneEnabled && !(callEchoProtection && responsePlaybackActive))
    }

    #if os(iOS)
    func runCallShortcut(_ slot: IOSCallShortcutSlot) async {
        guard callState == .connecting || callState == .connected || callState == .reconnecting else {
            AccessibilityAnnouncer.announce(L("call.shortcut_unavailable"))
            return
        }
        let action = slot == .first ? settings.firstCallShortcut : settings.secondCallShortcut
        switch action {
        case .model:
            if canSwitchModel { await switchModel() }
            else { AccessibilityAnnouncer.announce(L("call.shortcut_unavailable")) }
        case .flashlight:
            await toggleLight()
        case .microphone:
            toggleMicrophone()
        case .camera:
            toggleCamera()
        case .end:
            await endConversation()
        case .capture:
            _ = await takePhoto()
        case .message:
            let message = slot == .first ? settings.firstCallShortcutMessage : settings.secondCallShortcutMessage
            if !(await sendTextMessage(message)) { AccessibilityAnnouncer.announce(L("call.message_error")) }
        }
    }
    #endif

    func setTextEntryActive(_ active: Bool) async {
        if active {
            guard textEntryVideoRestoreState == nil else { return }
            textEntryVideoRestoreState = (isCameraEnabled, isScreenSharing)
            if isCameraEnabled {
                camera.stop()
                isCameraEnabled = false
                isCameraRequestedEnabled = false
                isLightEnabled = false
            }
            #if os(macOS) || os(iOS)
            if isScreenSharing { await screenCapture.stop() }
            #endif
            isScreenSharing = false
            await transport.stopVideo()
            return
        }

        guard let restore = textEntryVideoRestoreState else { return }
        textEntryVideoRestoreState = nil
        #if os(macOS) || os(iOS)
        if restore.screen {
            await toggleScreenSharing()
            return
        }
        #endif
        if restore.camera { await applyCameraState(enabled: true) }
    }

    func sendTextMessage(_ text: String) async -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              callState == .connected || callState == .reconnecting else { return false }
        do {
            try await transport.sendText(normalized)
            appendTranscript(gemini: false, text: normalized)
            return true
        } catch {
            presentedError = L("call.message_error")
            return false
        }
    }

    func handleShakeGesture() async {
        guard callState == .connecting || callState == .connected || callState == .reconnecting else { return }
        if let restore = shakeRestoreState {
            shakeRestoreState = nil
            if restore.microphone != isMicrophoneEnabled { toggleMicrophone(playSound: false) }
            if restore.camera, !isCameraEnabled { await applyCameraState(enabled: true, playSound: false) }
            #if os(macOS) || os(iOS)
            if restore.screen, !isScreenSharing { await toggleScreenSharing(playSound: false) }
            #endif
            if restore.light, isCameraEnabled { try? await setLight(enabled: true) }
            AccessibilityAnnouncer.announce(L("call.media_resumed"))
            callSounds.play(.shakeon)
            return
        }

        shakeRestoreState = (isMicrophoneEnabled, isCameraEnabled, isScreenSharing, isLightEnabled)
        if isMicrophoneEnabled { toggleMicrophone(playSound: false) }
        if isCameraEnabled {
            camera.stop()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
        }
        #if os(macOS) || os(iOS)
        if isScreenSharing {
            await screenCapture.stop()
            isScreenSharing = false
        }
        #endif
        await transport.stopVideo()
        AccessibilityAnnouncer.announce(L("call.media_paused"))
        callSounds.play(.shakeoff)
    }

    func disableActiveMedia() async {
        guard isMicrophoneEnabled || isCameraEnabled || isScreenSharing else { return }
        if isMicrophoneEnabled {
            isMicrophoneEnabled = false
            audio.setCaptureEnabled(false)
        }
        if isCameraEnabled {
            camera.stop()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
        }
        #if os(macOS) || os(iOS)
        if isScreenSharing { await screenCapture.stop() }
        #endif
        isScreenSharing = false
        await transport.stopVideo()
        try? await transport.finishAudioStream()
        callSounds.play(.disable)
        AccessibilityAnnouncer.announce(L("call.media_disabled"))
    }

    func toggleCamera() {
        #if os(macOS) || os(iOS)
        if isScreenSharing {
            Task {
                await screenCapture.stop()
                isScreenSharing = false
                await applyCameraState(enabled: true)
            }
            return
        }
        #endif
        let shouldEnable = !isCameraRequestedEnabled
        isCameraRequestedEnabled = shouldEnable
        Task { await applyCameraState(enabled: shouldEnable) }
    }

    #if os(macOS) || os(iOS)
    func toggleScreenSharing(playSound: Bool = true) async {
        if isScreenSharing {
            await screenCapture.stop()
            isScreenSharing = false
            await transport.stopVideo()
            if playSound { callSounds.play(.disable) }
            return
        }
        if isCameraEnabled {
            camera.stop()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
        }
        do {
            try await screenCapture.start { [transport] jpeg in
                Task { await transport.sendVideo(jpeg) }
            }
            isScreenSharing = true
            if playSound { callSounds.play(.enable) }
        } catch {
            presentedError = error.localizedDescription
        }
    }
    #endif

    private func applyCameraState(enabled: Bool, playSound: Bool = true) async {
        if !enabled {
            camera.stop()
            await transport.stopVideo()
            #if os(macOS) || os(iOS)
            await screenCapture.stop()
            #endif
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
            isScreenSharing = false
            if playSound { callSounds.play(.disable) }
            return
        }
        guard await LiveCameraController.requestPermission() else {
            isCameraRequestedEnabled = false
            presentedError = L("call.camera_permission")
            return
        }
        do {
            let position: LiveCameraController.CameraPosition = isUsingFrontCamera ? .front : .back
            try await startCameraVideo(position: position)
            isCameraEnabled = true
            isCameraRequestedEnabled = true
            if playSound { callSounds.play(.enable) }
        } catch {
            isCameraRequestedEnabled = isCameraEnabled
            presentedError = error.localizedDescription
        }
    }

    private func startCameraVideo(position: LiveCameraController.CameraPosition) async throws {
        try await camera.start(position: position) { [weak self] in
            #if os(iOS)
            Task { @MainActor in
                guard let self else { return }
                let status = self.camera.lightStatus
                guard status.enabled || status.checking else { return }
                self.isLightEnabled = true
                self.callSounds.play(.enable)
            }
            #endif
        } frameHandler: { [transport] jpeg in
            Task { await transport.sendVideo(jpeg) }
        }
    }

    func switchCamera() async {
        guard isCameraEnabled else { return }
        let nextFront = !isUsingFrontCamera
        do {
            try await camera.switchCamera(to: nextFront ? .front : .back)
            isUsingFrontCamera = nextFront
            isLightEnabled = false
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func setLight(enabled: Bool) async throws {
        if enabled, isUsingFrontCamera {
            try await camera.switchCamera(to: .back)
            isUsingFrontCamera = false
        }
        try await camera.setTorch(enabled: enabled)
        isLightEnabled = enabled
    }

    func toggleLight() async {
        do {
            let shouldEnable = !isLightEnabled
            try await setLight(enabled: shouldEnable)
            callSounds.play(shouldEnable ? .enable : .disable)
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func takePhoto(announceFailure: Bool = true) async -> CallPhoto.Result? {
        guard !isSavingPhoto, isCameraEnabled,
              let jpeg = camera.photoFrame() else {
            if announceFailure { presentedError = L("call.photo_failed") }
            return nil
        }
        isSavingPhoto = true
        defer { isSavingPhoto = false }
        do {
            let apiKey = settings.friendlyCaptureNames
                ? ((try? keyStore.read()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let suggestedName = settings.friendlyCaptureNames
                ? await CallPhoto.suggestName(jpeg, apiKey: apiKey, languageCode: settings.languageCode)
                : nil
            let result = try await CallPhoto.save(
                jpeg,
                suggestedName: suggestedName,
                includeDate: settings.captureNameDateTime,
                albumIdentifier: settings.captureAlbumIdentifier
            )
            callSounds.play(.photo)
            AccessibilityAnnouncer.announce(L("call.photo_saved"))
            return result
        } catch {
            if announceFailure { presentedError = error.localizedDescription }
            return nil
        }
    }

    private func handle(_ event: GeminiLiveTransport.Event) async {
        switch event {
        case .connected:
            diagnostic("połączono")
            if switchingModel {
                let restored = restoringModelAfterFailedSwitch
                switchingModel = false
                restoringModelAfterFailedSwitch = false
                switchRollbackProvider = nil
                switchConversation = nil
                if !restored { AccessibilityAnnouncer.announce(L("model_switched")) }
            }
            geminiTechnicalState = "Połączono; klucz API zaakceptowany"
            microphoneTechnicalState = "Uruchamianie mikrofonu"
            do {
                #if os(iOS)
                if usesOpenAi {
                    // Mikrofon i głośnik GPT Live obsługuje jeden tor WebRTC w WebKit.
                    // Zapobiega to konfliktowi sesji audio z AVAudioEngine.
                    await transport.sendAudio(Data([0]))
                } else {
                    try startAudioCapture()
                    updateAudioCapture()
                }
                #else
                try startAudioCapture()
                updateAudioCapture()
                #endif
                if usesOpenAi {
                    callState = .connected
                    connectionCuePlayed = true
                    #if os(iOS)
                    // Tor OpenAI na iOS należy wyłącznie do WebRTC, dlatego sygnału
                    // nie wolno kolejkować w nieuruchomionym AVAudioPlayerNode.
                    callSounds.play(.connect)
                    #else
                    do { try audio.enqueueBundledSound(named: "connect") }
                    catch { diagnostic("dźwięk połączenia: \(error.localizedDescription)") }
                    #endif
                    let pending = preConnectionResponseAudio
                    preConnectionResponseAudio.removeAll(keepingCapacity: true)
                    for chunk in pending { await playResponseAudio(chunk) }
                } else if !isMicrophoneEnabled {
                    try? await transport.finishAudioStream()
                    callState = .connected
                    connectionCuePlayed = true
                }
            } catch {
                await finishWithError(error)
                return
            }
            if shouldStartCameraForSession {
                Task { [weak self] in await self?.startDefaultCamera() }
            }
#if os(macOS) || os(iOS)
            if restoreScreenOnConnect {
                restoreScreenOnConnect = false
                await toggleScreenSharing()
            }
#endif
        case .reconnecting:
            diagnostic("ponowne łączenie")
            callState = .reconnecting
        case let .inputTranscript(text):
            diagnostic("transkrypcja wejścia znaki=\(text.count)")
            webSearch.hear(text)
            appendTranscript(gemini: false, text: text)
        case let .outputTranscript(text):
            diagnostic("transkrypcja wyjścia znaki=\(text.count)")
            appendTranscript(gemini: true, text: text)
        case let .audio(data):
            diagnosticAudioPacketCount += 1
            diagnostic("audio pakiet=\(diagnosticAudioPacketCount) bajty=\(data.count)")
            #if os(iOS)
            if phoneInterruptionRestoreState != nil { return }
            #endif
            if !connectionCuePlayed {
                preConnectionResponseAudio.append(data)
                return
            }
            await playResponseAudio(data)
        case .interrupted:
            diagnostic("PRZERWANIE OD GEMINI")
            audio.interruptPlayback()
            preConnectionResponseAudio.removeAll(keepingCapacity: true)
            activeTranscriptSpeaker = nil
        case .turnComplete:
            diagnostic("koniec tury")
            activeTranscriptSpeaker = nil
        case let .mediaDropped(kind, count):
            diagnostic("odrzucono media typ=\(kind) liczba=\(count)")
        case let .mediaSent(kind, count):
            diagnostic("wysłano media typ=\(kind) liczba=\(count)")
            if kind == "audio" {
                microphoneTechnicalState = "Działa; audio jest wysyłane do Gemini"
                if callState == .connecting || callState == .reconnecting {
                    callState = .connected
                }
                if !connectionCuePlayed {
                    connectionCuePlayed = true
                    do { try audio.enqueueBundledSound(named: "connect") }
                    catch { diagnostic("dźwięk połączenia: \(error.localizedDescription)") }
                    let pending = preConnectionResponseAudio
                    preConnectionResponseAudio.removeAll(keepingCapacity: true)
                    for chunk in pending { await playResponseAudio(chunk) }
                }
            }
        case let .mediaMetrics(message):
            diagnostic(message)
        case let .toolRequested(call):
            if call.name == WebSearchService.toolName {
                guard settings.allowGoogleSearch,
                      isMicrophoneEnabled,
                      let query = call.query,
                      let spokenRequest = call.spokenRequest,
                      webSearch.authorize(spokenRequest: spokenRequest),
                      let key = try? keyStore.read(),
                      !key.isEmpty else {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["error": WebSearchService.permissionError]
                    )
                    return
                }
                let response = await webSearch.search(apiKey: key, query: query)
                try? await transport.sendToolResponse(id: call.id, name: call.name, response: response)
                return
            }
            if call.name == "end_call" {
                let canEndByVoice = isMicrophoneEnabled
                    && connectionCuePlayed
                    && (callState == .connected || callState == .reconnecting)
                if canEndByVoice {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["ended": true]
                    )
                    await endConversation()
                } else {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["error": "Live voice input is paused or unavailable"]
                    )
                }
                return
            }
            if call.name == "take_photo" {
                guard isMicrophoneEnabled, connectionCuePlayed,
                      (callState == .connected || callState == .reconnecting) else {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["error": "Live voice input is paused or unavailable"]
                    )
                    return
                }
                if let result = await takePhoto(announceFailure: false) {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: [
                            "saved": true,
                            "fileName": result.fileName,
                            "location": result.location
                        ]
                    )
                } else {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["error": "A fresh frame from the active camera is unavailable"]
                    )
                }
                return
            }
            if call.name == "get_device_light" {
                #if os(iOS)
                let state = camera.lightStatus
                let response = ["enabled": state.enabled, "checking": state.checking, "canOffer": state.canOffer]
                #else
                let response = ["enabled": isLightEnabled, "checking": false, "canOffer": isCameraEnabled && !isScreenSharing]
                #endif
                try? await transport.sendToolResponse(id: call.id, name: call.name, response: response)
                return
            }
            do {
                guard call.name == "set_device_light" else {
                    throw LiveCameraError.cannotConfigure
                }
                if let target = call.target,
                   target != "flashlight", target != "camera_flash" {
                    throw LiveCameraError.cannotConfigure
                }
                guard let enabled = call.enabled else { throw LiveCameraError.cannotConfigure }
                guard isCameraEnabled, !isUsingFrontCamera else {
                    throw LiveCameraError.torchUnavailable
                }
                #if os(iOS)
                let alreadyEnabled = enabled && camera.lightStatus.enabled
                #else
                let alreadyEnabled = enabled && isLightEnabled
                #endif
                if !alreadyEnabled {
                    try await setLight(enabled: enabled)
                }
                try await transport.sendToolResponse(
                    id: call.id,
                    name: call.name,
                    response: [
                        "success": true,
                        "enabled": enabled,
                        "alreadyEnabled": alreadyEnabled
                    ]
                )
            } catch {
                try? await transport.sendToolResponse(
                    id: call.id,
                    name: call.name,
                    response: ["success": false, "error": error.localizedDescription]
                )
            }
        case .ended:
            if switchingModel && !restoringModelAfterFailedSwitch {
                diagnostic("nowy transport zakończył sesję przed ukończeniem zmiany modelu")
                await restoreModelAfterFailedSwitch()
                return
            }
            diagnostic("sesja zakończona")
            audio.stop()
            camera.stop()
            #if os(macOS) || os(iOS)
            await screenCapture.stop()
            #endif
            callState = .ended
            homeNotice = L("call.connection_lost_notice")
        shakeRestoreState = nil
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
            isScreenSharing = false
        }
    }

    private func diagnostic(_ message: String) {
        #if DEBUG
        let timestamp = String(format: "%.3f", Date().timeIntervalSince1970)
        let line = Data("PROACTIVIEW_DIAG \(timestamp) \(message)\n".utf8)
        FileHandle.standardOutput.write(line)
        let url = diagnosticURL
        if FileManager.default.fileExists(atPath: url.path),
           let file = try? FileHandle(forWritingTo: url) {
            try? file.seekToEnd()
            try? file.write(contentsOf: line)
            try? file.close()
        } else {
            try? line.write(to: url, options: .atomic)
        }
        #endif
    }

    private func resetDiagnostics() {
        #if DEBUG
        try? FileManager.default.removeItem(at: diagnosticURL)
        #endif
    }

    private var diagnosticURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("proactiview-audio-diagnostic.log")
    }

    private func appendTranscript(gemini: Bool, text: String) {
        guard !text.isEmpty else { return }
        if activeTranscriptSpeaker == gemini, !liveTranscript.isEmpty {
            liveTranscript[liveTranscript.count - 1].text += text
        } else {
            liveTranscript.append(TranscriptEntry(gemini: gemini, text: text))
            activeTranscriptSpeaker = gemini
        }
    }

    private func finishWithError(_ error: Error) async {
        diagnostic("błąd połączenia: \(error.localizedDescription)")
        if switchingModel && !restoringModelAfterFailedSwitch {
            presentedError = error.localizedDescription
            await restoreModelAfterFailedSwitch()
            return
        }
        if let failure = error as? GeminiLiveError, failure.isQuotaOrBillingError,
           !fallbackUsed, canSwitchModel, !switchingModel {
            await switchModel(automatic: true)
            return
        }
        let shouldPlayDisconnect = connectionCuePlayed
        callSounds.cancelPendingConnectionCue()
        eventTask?.cancel()
        eventTask = nil
        audio.stop()
        camera.stop()
        #if os(macOS) || os(iOS)
        await screenCapture.stop()
        #endif
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        await transport.close()
        callState = .failed(error.localizedDescription)
        isCameraEnabled = false
        isCameraRequestedEnabled = false
        isLightEnabled = false
        isScreenSharing = false
        geminiTechnicalState = "Błąd połączenia"
        microphoneTechnicalState = "Błąd: \(error.localizedDescription)"
        homeNotice = String(
            format: L("call.connection_error_notice"),
            error.localizedDescription
        )
        AccessibilityAnnouncer.announce(String(format: L("call.state_failed"), error.localizedDescription))
        if shouldPlayDisconnect { callSounds.play(.disconnect) }
        await saveLiveConversationIfNeeded()
    }

    private func saveLiveConversationIfNeeded() async {
        guard !liveTranscript.isEmpty else { return }
        if let continuedConversationID,
           let index = conversations.firstIndex(where: { $0.id == continuedConversationID }) {
            conversations[index].transcript = liveTranscript
            conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
            let continued = conversations.remove(at: index)
            conversations.insert(continued, at: 0)
            do { try await store.save(conversations) }
            catch { presentedError = error.localizedDescription }
            liveTranscript = []
            self.continuedConversationID = nil
            return
        }
        let candidateName = liveTranscript.first.map {
            String($0.text.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? ""
        let conversation = Conversation(
            name: candidateName.isEmpty ? L("call.default_name") : candidateName,
            transcript: liveTranscript
        )
        conversations.insert(conversation, at: 0)
        do { try await store.save(conversations) }
        catch { presentedError = error.localizedDescription }
        liveTranscript = []
        continuedConversationID = nil
    }

    private func startAudioCapture() throws {
        microphoneTechnicalState = "Uruchamianie mikrofonu"
        responsePlaybackActive = false
        let session = callID
        audio.setPlaybackActivityHandler { [weak self] playbackActive in
            Task { @MainActor in
                guard let self, self.callID == session else { return }
                self.responsePlaybackActive = playbackActive
                self.updateAudioCapture()
            }
        }
        try audio.start { [transport] pcm in
            Task { await transport.sendAudio(pcm) }
        } diagnosticHandler: { [weak self] message in
            Task { @MainActor in
                self?.diagnostic(message)
                self?.microphoneTechnicalState = message
            }
        }
    }

    private func playResponseAudio(_ data: Data) async {
        do { try audio.enqueuePlayback(data) }
        catch { await finishWithError(error) }
    }

    private func startDefaultCamera() async {
        guard !isCameraEnabled else { return }
        let position: LiveCameraController.CameraPosition = isUsingFrontCamera || !camera.hasBackCamera ? .front : .back
        do {
            try await startCameraVideo(position: position)
            isUsingFrontCamera = position == .front
            isCameraEnabled = true
            isCameraRequestedEnabled = true
            diagnostic("kamera: uruchomiona automatycznie po połączeniu")
        } catch {
            shouldStartCameraForSession = false
            diagnostic("kamera: błąd automatycznego startu \(error.localizedDescription)")
            presentedError = error.localizedDescription
        }
    }

    private static var screenSharingIsAvailable: Bool {
        #if os(macOS) || os(iOS)
        true
        #else
        false
        #endif
    }
}
