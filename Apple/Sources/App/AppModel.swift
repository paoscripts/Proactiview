import Foundation
import AVFoundation

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published var callState: CallState = .idle
    @Published private(set) var liveTranscript: [TranscriptEntry] = []
    @Published var presentedError: String?
    @Published var homeNotice: String?
    @Published private(set) var isMicrophoneEnabled = true
    @Published private(set) var isCameraEnabled = false
    @Published private(set) var isCameraRequestedEnabled = false
    @Published private(set) var isUsingFrontCamera = false
    @Published private(set) var isLightEnabled = false
    @Published private(set) var isScreenSharing = false
    @Published private(set) var isSavingPhoto = false
    @Published var isTranscriptVisible = true
    @Published private(set) var settings = AppSettings()
    @Published private(set) var assistantVoices: [GeminiVoiceOption] = AppSettings.availableVoices.map {
        GeminiVoiceOption(id: $0, name: $0, usesDemo: false)
    }
    @Published private(set) var isLoadingVoices = false
    @Published private(set) var previewingVoiceID: String?
    @Published private(set) var geminiTechnicalState = "Nie połączono"
    @Published private(set) var microphoneTechnicalState = "Nieaktywny"

    let store: ConversationStore
    let keyStore: APIKeyStore
    let settingsStore: AppSettingsStore
    private let transport = GeminiLiveTransport()
    private let audio = LiveAudioEngine()
    private let callSounds = CallSoundPlayer()
    private lazy var camera = LiveCameraController()
    #if os(macOS)
    private let screenCapture = MacScreenCaptureController()
    #endif
    private var eventTask: Task<Void, Never>?
    private var activeTranscriptSpeaker: Bool?
    private var continuedConversationID: UUID?
    private var diagnosticAudioPacketCount = 0
    private var preConnectionResponseAudio: [Data] = []
    private var shouldStartCameraForSession = false
    private var connectionCuePlayed = false
    private var voicePreviewPlayer: AVAudioPlayer?
    private var voicePreviewGeneration = UUID()
    private var shakeRestoreState: (microphone: Bool, camera: Bool, light: Bool)?

    init(
        store: ConversationStore = ConversationStore(),
        keyStore: APIKeyStore = APIKeyStore(),
        settingsStore: AppSettingsStore = AppSettingsStore()
    ) {
        self.store = store
        self.keyStore = keyStore
        self.settingsStore = settingsStore
    }

    func load() async {
        do {
            conversations = try await store.load().sorted { $0.updatedAt > $1.updatedAt }
            let loadedSettings = try await settingsStore.load()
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
                prompts: [settings.languageCode: settings.systemInstruction]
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
            var importedSettings = settings
            importedSettings.voiceName = archive.settings.voice ?? ""
            importedSettings.echoProtection = archive.settings.echoProtection ?? false
            let importedLanguage = archive.settings.language ?? AppSettings.defaultLanguageCode
            importedSettings.languageCode = AppSettings.supportedLanguageCodes.contains(importedLanguage)
                ? importedLanguage
                : AppSettings.defaultLanguageCode
            let importedInstruction = archive.settings.prompts?[importedSettings.languageCode] ?? ""
            importedSettings.systemInstruction = importedInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppSettings.defaultSystemInstruction(for: importedSettings.languageCode)
                : importedInstruction
            try await settingsStore.save(importedSettings)
            try await store.save(archive.conversations)
            AppLocalization.setLanguage(importedSettings.languageCode)
            settings = importedSettings
            conversations = archive.conversations.sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            presentedError = error.localizedDescription
        }
    }

    func hasAPIKey() -> Bool {
        do { return try keyStore.read()?.isEmpty == false }
        catch {
            presentedError = error.localizedDescription
            return false
        }
    }

    func loadAssistantVoices(languageCode: String? = nil) async {
        guard !isLoadingVoices else { return }
        isLoadingVoices = true
        defer { isLoadingVoices = false }
        do {
            guard let key = try keyStore.read(), !key.isEmpty else { return }
            let code = languageCode ?? settings.languageCode
            let remote = try await GeminiVoiceService.voices(apiKey: key, locale: Locale(identifier: code))
            let standard = AppSettings.availableVoices.map {
                GeminiVoiceOption(id: $0, name: $0, usesDemo: false)
            }
            assistantVoices = standard + remote.filter { candidate in
                !standard.contains(where: { $0.id.caseInsensitiveCompare(candidate.id) == .orderedSame })
            }
        } catch {
            VoicePreviewDiagnostics.write("catalog error=\(error.localizedDescription)")
            assistantVoices = AppSettings.availableVoices.map {
                GeminiVoiceOption(id: $0, name: $0, usesDemo: false)
            }
        }
    }

    func previewAssistantVoice(id: String) async {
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
            let key = try keyStore.read() ?? ""
            let data = try await GeminiVoiceService.preview(
                voice: voice,
                apiKey: key,
                sampleText: L("settings.voice_sample_text")
            )
            guard voicePreviewGeneration == generation else { return }
            let player = try AVAudioPlayer(data: data)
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

    func startConversation(continuing conversation: Conversation? = nil) async {
        guard callState == .idle || callState == .ended else { return }
        homeNotice = nil
        resetDiagnostics()
        connectionCuePlayed = false
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        callSounds.cancelPendingConnectionCue()
        diagnostic("start rozmowy")
        let key: String
        do {
            guard let storedKey = try keyStore.read(), !storedKey.isEmpty else {
                presentedError = L("home.no_key")
                return
            }
            key = storedKey
        } catch {
            presentedError = error.localizedDescription
            return
        }

        liveTranscript = conversation?.transcript ?? []
        continuedConversationID = conversation?.id

        callState = .connecting
        geminiTechnicalState = "Łączenie i uwierzytelnianie"
        microphoneTechnicalState = "Oczekiwanie na połączenie z Gemini"
        guard await LiveAudioEngine.requestRecordPermission() else {
            callState = .failed(L("call.microphone_permission_error"))
            presentedError = L("call.microphone_permission_error")
            return
        }

        let cameraAuthorized = await LiveCameraController.requestPermission()
        shouldStartCameraForSession = cameraAuthorized && (camera.hasBackCamera || camera.hasFrontCamera)

        do {
            let stream = await transport.eventStream()
            eventTask = Task { [weak self] in
                do {
                    for try await event in stream {
                        guard let self else { return }
                        await self.handle(event)
                    }
                } catch {
                    guard let self else { return }
                    await self.finishWithError(error)
                }
            }
            let configuration = GeminiLiveConfiguration(
                instruction: settings.systemInstruction.isEmpty
                    ? AppSettings.defaultSystemInstruction(for: settings.languageCode)
                    : settings.systemInstruction,
                voiceName: settings.voiceName,
                history: conversation?.transcript ?? [],
                videoEnabled: shouldStartCameraForSession || Self.screenSharingIsAvailable,
                lightControlEnabled: shouldStartCameraForSession && camera.hasTorch,
                screenSharingAvailable: Self.screenSharingIsAvailable,
                photoCaptureAvailable: shouldStartCameraForSession
            )
            try await transport.connect(apiKey: key, configuration: configuration)
        } catch {
            await finishWithError(error)
        }
    }

    func endConversation() async {
        let wasConnected = callState == .connected || callState == .reconnecting
        eventTask?.cancel()
        eventTask = nil
        audio.stop()
        camera.stop()
        #if os(macOS)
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

    func toggleMicrophone() {
        isMicrophoneEnabled.toggle()
        audio.setCaptureEnabled(isMicrophoneEnabled)
        callSounds.play(isMicrophoneEnabled ? .enable : .disable)
    }

    func handleShakeGesture() async {
        guard callState == .connecting || callState == .connected || callState == .reconnecting else { return }
        if let restore = shakeRestoreState {
            shakeRestoreState = nil
            if restore.microphone != isMicrophoneEnabled { toggleMicrophone() }
            if restore.camera, !isCameraEnabled { toggleCamera() }
            if restore.light, isCameraEnabled { try? await setLight(enabled: true) }
            AccessibilityAnnouncer.announce(L("call.media_resumed"))
            callSounds.play(.shakeon)
            return
        }

        shakeRestoreState = (isMicrophoneEnabled, isCameraEnabled, isLightEnabled)
        if isMicrophoneEnabled { toggleMicrophone() }
        if isCameraEnabled {
            camera.stop()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
        }
        AccessibilityAnnouncer.announce(L("call.media_paused"))
        callSounds.play(.shakeoff)
    }

    func toggleCamera() {
        #if os(macOS)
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

    #if os(macOS)
    func toggleScreenSharing() async {
        if isScreenSharing {
            await screenCapture.stop()
            isScreenSharing = false
            callSounds.play(.disable)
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
            callSounds.play(.enable)
        } catch {
            presentedError = error.localizedDescription
        }
    }
    #endif

    private func applyCameraState(enabled: Bool) async {
        if !enabled {
            camera.stop()
            #if os(macOS)
            await screenCapture.stop()
            #endif
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
            isScreenSharing = false
            callSounds.play(.disable)
            return
        }
        guard await LiveCameraController.requestPermission() else {
            isCameraRequestedEnabled = false
            presentedError = "Proactiview potrzebuje dostępu do kamery, aby opisywać otoczenie."
            return
        }
        do {
            let position: LiveCameraController.CameraPosition = isUsingFrontCamera ? .front : .back
            try await camera.start(position: position) { [transport] jpeg in
                Task { await transport.sendVideo(jpeg) }
            }
            isCameraEnabled = true
            isCameraRequestedEnabled = true
            callSounds.play(.enable)
        } catch {
            isCameraRequestedEnabled = isCameraEnabled
            presentedError = error.localizedDescription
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
            try await setLight(enabled: !isLightEnabled)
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
            let result = try await CallPhoto.save(jpeg)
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
            geminiTechnicalState = "Połączono; klucz API zaakceptowany"
            microphoneTechnicalState = "Uruchamianie mikrofonu"
            do {
                try startAudioCapture()
            } catch {
                await finishWithError(error)
                return
            }
            if shouldStartCameraForSession {
                Task { [weak self] in await self?.startDefaultCamera() }
            }
        case .reconnecting:
            diagnostic("ponowne łączenie")
            callState = .reconnecting
        case let .inputTranscript(text):
            diagnostic("transkrypcja wejścia znaki=\(text.count)")
            appendTranscript(gemini: false, text: text)
        case let .outputTranscript(text):
            diagnostic("transkrypcja wyjścia znaki=\(text.count)")
            appendTranscript(gemini: true, text: text)
        case let .audio(data):
            diagnosticAudioPacketCount += 1
            diagnostic("audio pakiet=\(diagnosticAudioPacketCount) bajty=\(data.count)")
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
            do {
                guard call.name == "set_device_light" else {
                    throw LiveCameraError.cannotConfigure
                }
                guard let enabled = call.enabled else { throw LiveCameraError.cannotConfigure }
                try await setLight(enabled: enabled)
                try await transport.sendToolResponse(
                    id: call.id,
                    name: call.name,
                    response: ["success": true, "enabled": enabled]
                )
            } catch {
                try? await transport.sendToolResponse(
                    id: call.id,
                    name: call.name,
                    response: ["success": false, "error": error.localizedDescription]
                )
            }
        case .ended:
            diagnostic("sesja zakończona")
            audio.stop()
            camera.stop()
            #if os(macOS)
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
        let shouldPlayDisconnect = connectionCuePlayed
        callSounds.cancelPendingConnectionCue()
        eventTask?.cancel()
        eventTask = nil
        audio.stop()
        camera.stop()
        #if os(macOS)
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
        audio.setPlaybackActivityHandler { [weak self] playbackActive in
            Task { @MainActor in
                guard let self, self.settings.echoProtection else { return }
                self.audio.setCaptureEnabled(!playbackActive && self.isMicrophoneEnabled)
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
        let position: LiveCameraController.CameraPosition = camera.hasBackCamera ? .back : .front
        do {
            try await camera.start(position: position) { [transport] jpeg in
                Task { await transport.sendVideo(jpeg) }
            }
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
        #if os(macOS)
        true
        #else
        false
        #endif
    }
}
