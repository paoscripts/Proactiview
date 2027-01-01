import Foundation
import AVFoundation
#if os(iOS)
import UIKit
#endif

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published var callState: CallState = .idle {
        didSet { if !isCallActive { resetInterruptions() } }
    }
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
    private var pendingSettings: AppSettings?
    private var settingsSaveTask: Task<Void, Never>?
    private var settingsWriteTask: Task<Void, Never>?
    private var retrySettingsWrite = false
    private var loading = false
    private var resumeAfterLoad = false
    private let protectedDataAvailable: @MainActor () -> Bool
    private var historyWriteTask: Task<Void, Never>?
    private var retryHistoryWrite = false
    @Published private(set) var historyReadFailed = false
    var canRetryHistory: Bool {
        (historyReadFailed || retryHistoryWrite) && presentedError == L("history.error")
    }
    @Published private(set) var startupError: String?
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
    let duplexKeyStore = APIKeyStore(duplex: true)
    let liveKeyStore = APIKeyStore(live: true)
    let openAiKeyStore = APIKeyStore(openAi: true)
    let settingsStore: AppSettingsStore
    private let transport: GeminiLiveTransport
    private let audio = LiveAudioEngine()
    private let callSounds = CallSoundPlayer()
    private let webSearch = WebSearchService()
    private var pendingSearch: Task<Void, Never>?
    private var searchID: String?
    private lazy var camera = LiveCameraController()
    #if os(macOS)
    private let screenCapture = MacScreenCaptureController()
    #elseif os(iOS)
    private let screenCapture = IOSScreenCaptureController()
    #endif
    private var eventTask: Task<Void, Never>?
    private var callID = UUID()
    private var usesOpenAi = false
    @Published private var activeProvider = "gemini"
    private(set) var savesHistory = true
    private var commandSpeech = ""
    private var changingCamera = false
    private let log = DiagnosticLog.shared
    private var connectionStart = ProcessInfo.processInfo.systemUptime
    private var firstResponseStart: TimeInterval?
    private var sentAudio = false
    private var droppedMedia = Set<String>()
    var usesDuplex: Bool { activeProvider == "duplex" }
    private var usesWebRTCAudio: Bool {
#if os(iOS)
        usesOpenAi || usesDuplex
#else
        usesOpenAi
#endif
    }
    private var attempts = 1
    private var sessionReady = false
    @Published private(set) var availableProviders: [String] = []
    private var switchingModel = false
    private var sessionOptions: AppSettings.LiveOptions?
    private var previousOptions: AppSettings.LiveOptions?
    private var refreshingOptions = false
    private var refreshAfterConnect = false
    private var switchRollbackProvider: String?
    private var switchConversation: Conversation?
    private var restoringModelAfterFailedSwitch = false
    private var restoreScreenOnConnect = false
    private var activeTranscriptSpeaker: Bool?
    private var continuedConversationID: UUID?
    private var diagnosticAudioPacketCount = 0
    private var preConnectionResponseAudio: [Data] = []
    private var readyCue = CallSoundPlayer.ReadyCue(refreshingOptions: false)
    private var connectionCuePlayed: Bool { readyCue.pending == nil }
    private var responsePlaybackActive = false
    private var echoMonitor = EchoMonitor()
    private var voicePreviewPlayer: AVAudioPlayer?
    private var voicePreviewGeneration = UUID()
    @Published private(set) var isShakePaused = false
    private var drainingReply = false
    private var duplexToolIDs = Set<String>()
    private var lastDuplexAction: (name: String, tool: Bool, time: TimeInterval)?
    private var lastSpeechEnd: TimeInterval = 0
    private var audioEnd: TimeInterval = 0
    private var shakeRestoreState: (microphone: Bool, camera: Bool, screen: Bool, light: Bool)?
    private var textEntryVideoRestoreState: (camera: Bool, screen: Bool)?
    enum Interruption: Hashable { case otherTab, phoneCall, audioSession }
    @Published private var interruptions = Set<Interruption>()
    @Published private(set) var awayFromCall = false
    private var changingPause = false
    var canToggleInTab: Bool {
        isCallActive && awayFromCall && interruptions.isSubset(of: [.otherTab])
            && (!isMediaSuspended || interruptions.contains(.otherTab))
    }
    @Published private(set) var isMediaSuspended = false
    private var interruptionTask: Task<Void, Never>?
    private var interruptionID = UUID()
    private var restoreLightAfterPause = false
    private var restoreScreenAfterPause = false
    private var screenID = UUID()
    #if os(iOS)
    private var phoneInterruptionObserver: NSObjectProtocol?
    private var phoneCallMonitor: IOSPhoneCallMonitor?
    #endif

    init(
        store: ConversationStore = ConversationStore(),
        keyStore: APIKeyStore = APIKeyStore(),
        settingsStore: AppSettingsStore = AppSettingsStore(),
        transport: GeminiLiveTransport = GeminiLiveTransport(),
        protectedDataAvailable: @escaping @MainActor () -> Bool = {
#if os(iOS)
            UIApplication.shared.isProtectedDataAvailable
#else
            true
#endif
        }
    ) {
        self.store = store
        self.keyStore = keyStore
        self.settingsStore = settingsStore
        self.transport = transport
        self.protectedDataAvailable = protectedDataAvailable
        log.record(.appStart)
        #if os(iOS)
        phoneInterruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in self?.handlePhoneInterruption(notification) }
        }
        phoneCallMonitor = IOSPhoneCallMonitor { [weak self] isActive in
            self?.setInterruption(.phoneCall, active: isActive)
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
    private func handlePhoneInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            setInterruption(.audioSession, active: true)
        case .ended:
            setInterruption(.audioSession, active: false)
        @unknown default:
            break
        }
    }
    #endif

    // Zmiana zakładki, telefon i sesja audio kończą się niezależnie. Ręczna
    // pauza ma własny stan i nigdy nie jest cofana przez powrót na stronę główną.
    @discardableResult
    func setInterruption(_ reason: Interruption, active: Bool, stayInTab: Bool = false) -> Task<Void, Never>? {
        guard isCallActive else { return nil }
        if reason == .otherTab {
            awayFromCall = active || stayInTab
            if !active { stopVoicePreview() }
            if !awayFromCall && !isShakePaused && !isMediaSuspended && (restoreScreenAfterPause || restoreScreenOnConnect) {
                let id = interruptionID
                return Task { [weak self] in
                    guard let self, self.interruptionID == id, !self.awayFromCall, self.isCallActive,
                          !self.isMediaSuspended, !self.isShakePaused, !self.isScreenSharing else { return }
                    self.restoreScreenAfterPause = false
                    self.restoreScreenOnConnect = false
                    await self.toggleScreenSharing(playSound: false)
                }
            }
        }
        if active {
            stopVoicePreview()
            guard interruptions.insert(reason).inserted else { return interruptionTask }
            guard interruptions.count == 1 else { return interruptionTask }
        } else {
            guard interruptions.remove(reason) != nil else { return interruptionTask }
            guard interruptions.isEmpty else { return interruptionTask }
        }

        let stopScreen = active && isScreenSharing
        if active {
            interruptionTask?.cancel()
            let firstPause = !isMediaSuspended
            cancelSearch()
            isMediaSuspended = true
            restoreLightAfterPause = restoreLightAfterPause || isLightEnabled
            restoreScreenAfterPause = restoreScreenAfterPause || stopScreen
            screenID = UUID()
            isScreenSharing = false
            audio.setCaptureEnabled(false)
            audio.setPlaybackSuspended(true)
            audio.interruptPlayback()
            endReply()
            preConnectionResponseAudio.removeAll(keepingCapacity: true)
            responsePlaybackActive = false
            if isCameraEnabled || cameraWanted { stopVideoSources() }
            isCameraEnabled = false
            isLightEnabled = false
            if firstPause {
                log.record(reason == .otherTab ? .tabPause : .phonePause)
                if reason == .otherTab && !isShakePaused { callSounds.play(.shakeoff) }
            }
        }

        // Przy szybkich kliknięciach wznawianie czeka na zakończenie zatrzymywania.
        let previous = interruptionTask
        let id = interruptionID
        interruptionTask = Task { [weak self] in
            if active {
                guard let self, self.interruptionID == id, self.isCallActive else { return }
                // Nie czekaj z wyciszeniem WebRTC na uruchomienie aparatu albo ReplayKit.
                await self.transport.suspendMedia()
                await previous?.value
                if stopScreen && self.interruptionID == id { await self.screenCapture.stop() }
                return
            }
            await previous?.value
            guard let self, self.interruptionID == id, self.isCallActive else { return }
            if reason != .otherTab { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled, self.interruptionID == id, self.interruptions.isEmpty, self.isMediaSuspended else { return }
            if self.switchingModel { self.refreshAfterConnect = true }
            if !self.isShakePaused && self.needsSessionRefresh {
                self.isMediaSuspended = false
                self.audio.setPlaybackSuspended(false)
                self.log.record(reason == .otherTab ? .tabResume : .phoneResume)
                // Stary transport pozostaje wyciszony aż do zamknięcia.
                self.interruptionTask = nil
                await self.refreshSession()
                return
            }
            await self.transport.resumeMedia(microphoneEnabled: self.isMicrophoneEnabled && !self.isShakePaused)
            guard !Task.isCancelled, self.interruptionID == id, self.interruptions.isEmpty else { return }
            self.isMediaSuspended = false
            self.audio.setPlaybackSuspended(false)
            self.updateAudioCapture()
            self.log.record(reason == .otherTab ? .tabResume : .phoneResume)
            guard !self.isShakePaused else { return }
            if reason == .otherTab { self.signalResume() }
            if !self.awayFromCall && (self.restoreScreenAfterPause || self.restoreScreenOnConnect) {
                self.restoreScreenOnConnect = false
                await self.toggleScreenSharing(playSound: false)
                if self.interruptionID == id && !self.isMediaSuspended { self.restoreScreenAfterPause = false }
            } else if self.sessionReady && self.isCameraRequestedEnabled {
                await self.startDefaultCamera()
            }
        }
        return interruptionTask
    }

    private func resetInterruptions() {
        cancelSearch()
        interruptionID = UUID()
        interruptionTask?.cancel()
        interruptionTask = nil
        interruptions.removeAll()
        awayFromCall = false
        isMediaSuspended = false
        restoreLightAfterPause = false
        restoreScreenAfterPause = false
    }

    func load() async {
        // Skrót może otworzyć aplikację, zanim system odblokuje chronione pliki.
        guard !didLoad, !loading, protectedDataAvailable() else { return }
        loading = true
        startupError = nil
        defer {
            loading = false
            // Odblokowanie może nadejść, gdy wciąż trwa poprzednia próba odczytu.
            if resumeAfterLoad {
                resumeAfterLoad = false
                Task { await self.resumeStorage() }
            }
        }
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestLocalCall") {
            if !ProcessInfo.processInfo.arguments.contains("-UITestWelcome") {
                conversations = [Conversation(name: "Próba historii", transcript: [
                    TranscriptEntry(gemini: true, text: "Poprzednia odpowiedź")
                ])]
            }
            didLoad = true
            return
        }
#endif
        do {
            var loadedSettings = try await settingsStore.load()
            let original = loadedSettings
            // Dekoder ustawia domyślną zgodę tylko przy braku pola w starszym pliku.
            loadedSettings.openAiSearchDefaultMigrated = true
#if os(iOS)
            if !loadedSettings.iosScreenCommandMigrated {
                if !loadedSettings.callControlMenuCommands.contains(.screen) {
                    loadedSettings.callControlMenuCommands.append(.screen)
                }
                if !loadedSettings.callControlActionCommands.contains(.screen) {
                    loadedSettings.callControlActionCommands.append(.screen)
                }
                loadedSettings.iosScreenCommandMigrated = true
            }
#endif
            AppLocalization.setLanguage(loadedSettings.languageCode)
            settings = loadedSettings
            if loadedSettings != original { await persistSettings(loadedSettings) }
        } catch {
            if protectedDataAvailable() { startupError = error.localizedDescription }
            return
        }
        guard protectedDataAvailable() else { return }
        do {
            try await loadHistory()
        } catch {
            // Uszkodzone dane można zastąpić świadomym importem. Odmowa dostępu
            // nie może otworzyć pustej historii ani uruchomić oczekującego skrótu.
            guard error is DecodingError else {
                if protectedDataAvailable() { startupError = L("history.error") }
                return
            }
            presentedError = L("history.error")
        }
        guard protectedDataAvailable() else { return }
        refreshKeys()
        didLoad = true
    }

    func resumeStorage() async {
        guard protectedDataAvailable() else { return }
        if loading {
            resumeAfterLoad = true
            return
        }
        if !didLoad { await load(); return }
        // Gdy powiadomienie o odblokowaniu wyprzedzi wynik zapisu, zaczekaj
        // na niego przed sprawdzeniem, czy trzeba powtórzyć operację.
        await settingsWriteTask?.value
        await historyWriteTask?.value
        if retrySettingsWrite {
            retrySettingsWrite = false
            await enqueueSettingsWrite(settings).value
        }
        if retryHistoryWrite { await saveHistory() }
    }

    private func loadHistory() async throws {
        do {
            conversations = try await store.load().sorted { $0.updatedAt > $1.updatedAt }
            if historyReadFailed {
                log.record(.historyReadRecovered)
                if presentedError == L("history.error") { presentedError = nil }
            }
            historyReadFailed = false
        } catch {
            historyReadFailed = true
            if case CocoaError.fileReadNoPermission = error {
                log.record(.historyReadDenied)
            } else {
                log.record(.historyError)
            }
            throw error
        }
    }

    func retryHistory() async {
        guard didLoad, protectedDataAvailable() else { return }
        if historyReadFailed {
            do { try await loadHistory() }
            catch { presentedError = L("history.error") }
        } else if retryHistoryWrite {
            await saveHistory()
        }
    }

    // Każda operacja zapisuje całą listę. Po odblokowaniu wystarczy zapisać
    // jej najnowszy stan, bez powtarzania dodawania lub usuwania rozmów.
    private func saveHistory() async {
        guard !historyReadFailed else { return }
        let previous = historyWriteTask
        let task = Task {
            await previous?.value
            guard protectedDataAvailable() else {
                if !retryHistoryWrite { log.record(.historyWriteDeferred) }
                retryHistoryWrite = true
                return
            }
            do {
                try await store.save(conversations)
                if retryHistoryWrite {
                    log.record(.historyWriteRecovered)
                    if presentedError == L("history.error") { presentedError = nil }
                }
                retryHistoryWrite = false
            } catch {
                retryHistoryWrite = true
                log.record(.historyWriteError)
                if protectedDataAvailable() { presentedError = L("history.error") }
            }
        }
        historyWriteTask = task
        await task.value
    }

    func stageSettings(_ value: AppSettings) {
        guard didLoad, value != pendingSettings else { return }
        if awayFromCall && !isMediaSuspended && !isShakePaused,
           settings.liveOptions(for: activeProvider) != value.liveOptions(for: activeProvider) {
            setInterruption(.otherTab, active: true)
        }
        settingsSaveTask?.cancel()
        pendingSettings = value == settings ? nil : value
        guard pendingSettings != nil else { return }
        // Zmiana modelu lub zgody na wyszukiwanie obowiązuje od razu, nawet
        // gdy zaraz potem użytkownik uruchomi skrót albo zablokuje telefon.
        if value.modelOrder != settings.modelOrder || value.duplexUseGemini != settings.duplexUseGemini
            || value.allowOpenAiSearch != settings.allowOpenAiSearch
            || value.allowGoogleSearch != settings.allowGoogleSearch
            || value.allowLiveSearch != settings.allowLiveSearch
            || value.liveUseGemini != settings.liveUseGemini
            || value.saveHistory != settings.saveHistory
            || value.allowDuplexSearch != settings.allowDuplexSearch {
            flushSettings()
            return
        }
        settingsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.flushSettings()
        }
    }

    // Nawet przy bezpośrednim powrocie z edytora modelu nowe wartości są już
    // dostępne przed wznowieniem. Na zapis na dysku nie musi czekać interfejs.
    func flushSettings() {
        guard let value = pendingSettings else { return }
        settingsSaveTask?.cancel()
        pendingSettings = nil
        applySettings(value)
        enqueueSettingsWrite(value)
    }

    // Zapis starszej kopii ustawień nie może zakończyć się po nowszej.
    @discardableResult
    private func enqueueSettingsWrite(_ value: AppSettings) -> Task<Void, Never> {
        let previous = settingsWriteTask
        let task = Task {
            await previous?.value
            await persistSettings(value)
        }
        settingsWriteTask = task
        return task
    }

    func finishSettingsWrites() async {
        flushSettings()
        await settingsWriteTask?.value
    }

    private func applySettings(_ newSettings: AppSettings) {
        AppLocalization.setLanguage(newSettings.languageCode)
        let echoChanged = settings.echoProtection != newSettings.echoProtection
        settings = newSettings
        if isTranscriptVisible && !newSettings.hasTranscriptControl {
            isTranscriptVisible = false
        }
        if isCallActive && echoChanged {
            setCallEchoProtection(newSettings.echoProtection)
        }
        refreshKeys()
    }

    func saveSettings(_ newSettings: AppSettings) async {
        guard didLoad else { return }
        settingsSaveTask?.cancel()
        pendingSettings = nil
        applySettings(newSettings)
        await enqueueSettingsWrite(newSettings).value
    }

    private func persistSettings(_ newSettings: AppSettings) async {
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestLocalCall") { return }
#endif
        guard protectedDataAvailable() else {
            retrySettingsWrite = true
            return
        }
        do {
            try await settingsStore.save(newSettings)
            retrySettingsWrite = false
        } catch {
            retrySettingsWrite = true
            if protectedDataAvailable() { presentedError = error.localizedDescription }
        }
    }

    func exportArchive(includeAPIKey: Bool) throws -> ProactiviewArchiveDocument {
        guard didLoad, !historyReadFailed, protectedDataAvailable() else { throw HistoryUnavailable() }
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
                modelOrder: settings.modelOrder,
                liveVoice: settings.liveVoice,
                liveApiKey: includeAPIKey ? try liveKeyStore.read() : nil,
                liveUseGemini: settings.liveUseGemini,
                liveSystemInstruction: settings.liveSystemInstruction,
                allowLiveSearch: settings.allowLiveSearch,
                saveHistory: settings.saveHistory,
                duplexVoice: settings.duplexVoice,
                duplexApiKey: includeAPIKey ? try duplexKeyStore.read() : nil,
                duplexUseGemini: settings.duplexUseGemini,
                duplexSystemInstruction: settings.duplexSystemInstruction,
                allowDuplexSearch: settings.allowDuplexSearch,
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

    @discardableResult
    func importArchive(_ data: Data) async -> Bool {
        guard didLoad, protectedDataAvailable() else { return false }
        await finishSettingsWrites()
        await historyWriteTask?.value
        if retryHistoryWrite { await saveHistory() }
        guard !retryHistoryWrite, protectedDataAvailable() else { return false }
        do {
            let archive = try await store.importArchive(data)
            if let key = archive.settings.apiKey, !key.isEmpty { try keyStore.save(key) }
            if let key = archive.settings.duplexApiKey, !key.isEmpty { try duplexKeyStore.save(key) }
            if let key = archive.settings.liveApiKey, !key.isEmpty { try liveKeyStore.save(key) }
            if let key = archive.settings.openAiApiKey, !key.isEmpty { try openAiKeyStore.save(key) }
            var importedSettings = settings
            importedSettings.welcomeCompleted = true
            importedSettings.voiceName = archive.settings.voice ?? ""
            if archive.settings.modelOrder != nil || archive.settings.liveProvider != nil {
                importedSettings.modelOrder = AppSettings.normalizedOrder(archive.settings.modelOrder,
                    preferred: archive.settings.liveProvider ?? "gemini")
                importedSettings.liveProvider = importedSettings.modelOrder[0]
            }
            if let voice = archive.settings.liveVoice {
                importedSettings.liveVoice = voice
            }
            importedSettings.liveUseGemini = archive.settings.liveUseGemini ?? importedSettings.liveUseGemini
            importedSettings.liveSystemInstruction = archive.settings.liveSystemInstruction ?? importedSettings.liveSystemInstruction
            importedSettings.allowLiveSearch = archive.settings.allowLiveSearch ?? importedSettings.allowLiveSearch
            importedSettings.saveHistory = archive.settings.saveHistory ?? importedSettings.saveHistory
            if let voice = archive.settings.duplexVoice {
                importedSettings.duplexVoice = voice
            }
            importedSettings.duplexUseGemini = archive.settings.duplexUseGemini ?? importedSettings.duplexUseGemini
            importedSettings.duplexSystemInstruction = archive.settings.duplexSystemInstruction ?? importedSettings.duplexSystemInstruction
            importedSettings.allowDuplexSearch = archive.settings.allowDuplexSearch ?? importedSettings.allowDuplexSearch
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
            importedSettings.allowGoogleSearch = archive.settings.allowGoogleSearch ?? importedSettings.allowGoogleSearch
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
            try await store.save(archive.conversations, replacingHistory: true)
            AppLocalization.setLanguage(importedSettings.languageCode)
            settings = importedSettings
            refreshKeys()
            conversations = archive.conversations.sorted { $0.updatedAt > $1.updatedAt }
            historyReadFailed = false
            return true
        } catch {
            presentedError = error.localizedDescription
            return false
        }
    }

    func refreshKeys() {
        availableProviders = settings.modelOrder.filter { provider in
            return (try? credentials(for: provider).read())?.isEmpty == false
        }
        hasCredentials = !availableProviders.isEmpty
        canSwitchModel = availableProviders.count > 1
    }

    private func credentials(for provider: String) -> APIKeyStore {
        switch provider {
        case "duplex": settings.duplexUseGemini ? keyStore : duplexKeyStore
        case "live": settings.liveUseGemini ? keyStore : liveKeyStore
        case "openai": openAiKeyStore
        default: keyStore
        }
    }

    func loadAssistantVoices(languageCode: String? = nil, useOpenAi: Bool = false, draftKey: String? = nil) async {
        if useOpenAi {
            assistantVoices = OpenAiLiveTransport.voicesFor(languageCode ?? settings.languageCode).map {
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
            guard let key = try draftKey ?? keyStore.read(), !key.isEmpty else { return }
            let code = languageCode ?? settings.languageCode
            let remote = try await GeminiVoiceService.voices(apiKey: key, locale: Locale(identifier: code))
            assistantVoices = standard + remote.filter { candidate in
                !standard.contains(where: { $0.id.caseInsensitiveCompare(candidate.id) == .orderedSame })
            }
        } catch {
            log.record(.voiceError)
            assistantVoices = AppSettings.availableVoices.map {
                GeminiVoiceOption(id: $0, name: $0, usesDemo: true)
            }
        }
    }

    func previewAssistantVoice(id: String, useOpenAi: Bool = false, draftKey: String? = nil) async {
        guard !Task.isCancelled, !isCallActive || (canToggleInTab && (isMediaSuspended || isShakePaused)) else { return }
        if let current = previewingVoiceID {
            stopVoicePreview()
            if current == id { return }
        }
        let voice = assistantVoices.first(where: { $0.id == id })
        guard let voice else { return }
        let generation = UUID()
        voicePreviewGeneration = generation
        previewingVoiceID = id
        defer {
            if voicePreviewGeneration == generation {
                stopVoicePreview()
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
#if os(iOS)
            // Podczas rozmowy próbka korzysta z istniejącej sesji z mikrofonem.
            if !isCallActive {
                try await audio.session.activate(.preview)
            }
#endif
            guard voicePreviewGeneration == generation, !Task.isCancelled else { return }
            let player = try AVAudioPlayer(data: data)
            voicePreviewPlayer = player
            player.prepareToPlay()
            let started = player.play()
            log.record(started ? .voicePlayback : .voiceError)
            while player.isPlaying && !Task.isCancelled && voicePreviewGeneration == generation {
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            guard voicePreviewGeneration == generation, !Task.isCancelled else { return }
            log.record(.voiceError)
            presentedError = L("settings.voice_preview_error")
        }
    }

    func stopVoicePreview() {
        voicePreviewGeneration = UUID()
        voicePreviewPlayer?.stop()
        voicePreviewPlayer = nil
        previewingVoiceID = nil
#if os(iOS)
        audio.session.release(.preview)
#endif
    }

    func toggleFavorite(_ id: UUID) async {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].favorite.toggle()
        conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        await saveHistory()
    }

    func deleteConversation(_ id: UUID) async {
        guard canDeleteConversation(id) else { return }
        conversations.removeAll { $0.id == id }
        await saveHistory()
    }

    func canDeleteConversation(_ id: UUID) -> Bool {
        !isCallActive || id != continuedConversationID
    }

    func deleteConversations(_ ids: Set<UUID>) async {
        guard ids.allSatisfy({ canDeleteConversation($0) }) else { return }
        conversations.removeAll { ids.contains($0.id) }
        await saveHistory()
    }

    func setFavorite(_ ids: Set<UUID>, favorite: Bool) async {
        for index in conversations.indices where ids.contains(conversations[index].id) {
            conversations[index].favorite = favorite
            conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        }
        await saveHistory()
    }

    func renameConversation(_ id: UUID, name: String) async {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].name = normalized
        conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
        await saveHistory()
    }

    @discardableResult
    func startConversation(continuing conversation: Conversation? = nil, switchTo: String? = nil,
                           preferredProvider: String? = nil, saveHistory: Bool? = nil) async -> Bool {
        flushSettings()
        let shouldSave = saveHistory ?? settings.saveHistory
        guard didLoad, !isCallActive || switchTo != nil else { return false }
        if switchTo == nil && shouldSave && historyReadFailed {
            presentedError = L("history.error")
            return false
        }
        stopVoicePreview()
        let id = UUID()
        callID = id
        prepareConversation(continuing: conversation, switching: switchTo != nil, saveHistory: shouldSave)
        if switchTo == nil {
            sessionOptions = nil
            previousOptions = nil
            refreshingOptions = false
            refreshAfterConnect = false
            attempts = 1
            switchingModel = false
            restoringModelAfterFailedSwitch = false
            resetShake()
            duplexToolIDs.removeAll()
            lastDuplexAction = nil
            isMicrophoneEnabled = true
            isCameraRequestedEnabled = true
            callEchoProtection = settings.echoProtection
            log.record(callEchoProtection ? .echoSettingOn : .echoSettingOff)
            isUsingFrontCamera = false
            isTranscriptVisible = false
        }
        homeNotice = nil
#if DEBUG && targetEnvironment(simulator)
        // Test nawigacji bez kluczy, mikrofonu, kamery i połączenia z dostawcą.
        if ProcessInfo.processInfo.arguments.contains("-UITestLocalCall") {
            savesHistory = false
            if ProcessInfo.processInfo.arguments.contains("-UITestGlassesVideo") {
                usingRayBan = true
                isCameraEnabled = true
            }
            callState = .connected
            return true
        }
#endif
        connectionStart = ProcessInfo.processInfo.systemUptime
        firstResponseStart = nil
        sentAudio = false
        droppedMedia.removeAll()
        readyCue = CallSoundPlayer.ReadyCue(refreshingOptions: refreshingOptions)
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        callSounds.cancelPendingConnectionCue()
        diagnostic("start rozmowy")
        let key: String
        do {
            refreshKeys()
            if let preferredProvider, !availableProviders.contains(preferredProvider) {
                presentedError = L("home.no_key")
                return false
            }
            activeProvider = switchTo ?? preferredProvider ?? availableProviders.first ?? "gemini"
            log.record(usesDuplex ? .geminiLiveDuplex1 : activeProvider == "openai" ? .gptLive12 : activeProvider == "live" ? .geminiLive1 : .gemini4Live)
            usesOpenAi = activeProvider == "openai"
            echoMonitor = EchoMonitor()
            log.record(callEchoProtection ? .echoCallOn : .echoCallOff)
            if usesDuplex { log.record(.echoBypassDuplex) }
            if usesWebRTCAudio { log.record(.echoWebRTC) }
            let storedKey = try credentials(for: activeProvider).read() ?? ""
            guard !storedKey.isEmpty else {
                log.record(.keyError)
                presentedError = L("home.no_key")
                return false
            }
            key = storedKey
        } catch {
            log.record(.keyError)
            presentedError = error.localizedDescription
            return false
        }

        sessionReady = false
        callState = .connecting
        geminiTechnicalState = "Łączenie i uwierzytelnianie"
        microphoneTechnicalState = "Oczekiwanie na połączenie z modelem"
        let microphoneAuthorized = await LiveAudioEngine.requestRecordPermission()
        guard callID == id else { return false }
        guard microphoneAuthorized else {
            log.record(.microphoneError)
            isCameraRequestedEnabled = false
            clearCallContext()
            callState = .failed(L("call.microphone_permission_error"))
            presentedError = L("call.microphone_permission_error")
            return false
        }

        let cameraAuthorized = isCameraRequestedEnabled ? await LiveCameraController.requestPermission() : false
        guard callID == id else { return false }
        let phoneCameraAvailable = cameraAuthorized && (camera.hasBackCamera || camera.hasFrontCamera)
        #if os(iOS)
        camera.resetAutomaticLighting()
        if isCameraRequestedEnabled && !phoneCameraAvailable && !RayBan.shared.enabled {
            isCameraRequestedEnabled = false
            log.record(.cameraError)
        }
        #else
        isCameraRequestedEnabled = isCameraRequestedEnabled && phoneCameraAvailable
        #endif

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
            let current = settings.liveOptions(for: activeProvider)
            let options: AppSettings.LiveOptions
            if restoringModelAfterFailedSwitch, let previousOptions {
                // Wycofanie zmiany głosu nie może przywrócić wyłączonego wyszukiwania.
                options = .init(instruction: previousOptions.instruction, voice: previousOptions.voice,
                                search: previousOptions.search && current.search, usesSharedKey: current.usesSharedKey)
            } else {
                options = current
            }
            sessionOptions = options
            let configuration = GeminiLiveConfiguration(
                instruction: options.instruction,
                voiceName: options.voice,
                history: conversation?.transcript ?? [],
                videoEnabled: isCameraRequestedEnabled || shakeRestoreState?.camera == true || Self.screenSharingIsAvailable,
                lightControlEnabled: (isCameraRequestedEnabled || shakeRestoreState?.camera == true) && camera.hasTorch,
                screenSharingAvailable: Self.screenSharingIsAvailable,
                photoCaptureAvailable: isCameraRequestedEnabled || shakeRestoreState?.camera == true,
                allowGoogleSearch: options.search,
                useOpenAi: usesOpenAi,
                useDuplex: activeProvider == "duplex",
                useLiveOne: activeProvider == "live"
            )
            log.record(configuration.allowGoogleSearch ? .searchOn : .searchOff)
#if os(iOS)
            // WebKit sam zarządza dźwiękiem. Nie może go wyłączyć spóźniona operacja po próbce.
            await audio.session.waitForRelease()
            guard callID == id else { return false }
#endif
            try await transport.connect(apiKey: key, configuration: configuration, suspended: isMediaSuspended)
            return true
        } catch {
            guard callID == id else { return false }
            if switchTo != nil {
                log.record(.failure(error))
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
        isCallActive ? activeModelDescription : callState.accessibilityDescription
    }

    var activeModelDescription: String {
        String(format: L("talking_to"), AppSettings.modelName(activeProvider))
    }

    func switchModel(automatic: Bool = false) async {
        guard (!isMediaSuspended || automatic), canSwitchModel, !switchingModel,
              let index = availableProviders.firstIndex(of: activeProvider) else { return }
        log.record(automatic ? .automaticSwitch : .switchModel)
        let other = availableProviders[(index + 1) % availableProviders.count]
        await replaceSession(provider: other, automatic: automatic)
    }

    private var needsSessionRefresh: Bool {
        guard let sessionOptions, !switchingModel,
              sessionOptions != settings.liveOptions(for: activeProvider) else { return false }
        guard (try? credentials(for: activeProvider).read())?.isEmpty == false else {
            presentedError = L("home.no_key")
            return false
        }
        return true
    }

    private func refreshSession() async {
        refreshingOptions = true
        previousOptions = sessionOptions
        await replaceSession(provider: activeProvider, automatic: false)
    }

    private func replaceSession(provider: String, automatic: Bool) async {
        cancelSearch()
        switchingModel = true
        attempts = automatic ? attempts + 1 : 1
        let id = UUID()
        callID = id
        var saved = conversations.first { $0.id == continuedConversationID } ?? Conversation(name: "")
        saved.transcript = liveTranscript
        switchRollbackProvider = automatic ? nil : activeProvider
        switchConversation = saved
        restoringModelAfterFailedSwitch = false
        callState = .connecting
        if !automatic { eventTask?.cancel() }
        eventTask = nil
        stopVideoSources()
        await audio.stop()
        guard callID == id else { return }
        isCameraEnabled = false
        isLightEnabled = false
        restoreScreenOnConnect = isScreenSharing || restoreScreenAfterPause || restoreScreenOnConnect
        restoreScreenAfterPause = false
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
        let switched = await startConversation(continuing: saved, switchTo: provider)
        if !switched && switchingModel && isCallActive { await finishWithError(GeminiLiveError.disconnected) }
    }

    private func restoreModelAfterFailedSwitch() async {
        guard switchingModel, !restoringModelAfterFailedSwitch,
              let previousProvider = switchRollbackProvider,
              let conversation = switchConversation else { return }
        restoringModelAfterFailedSwitch = true
        diagnostic("przywracanie poprzedniego modelu po nieudanej zmianie")
        let id = UUID()
        callID = id
        eventTask = nil
        stopVideoSources()
        await audio.stop()
        guard callID == id else { return }
        isCameraEnabled = false
        isLightEnabled = false
        await transport.close()
        guard callID == id, switchingModel, isCallActive else { return }
        let restored = await startConversation(continuing: conversation, switchTo: previousProvider)
        if !restored {
            switchingModel = false
            restoringModelAfterFailedSwitch = false
            switchRollbackProvider = nil
            switchConversation = nil
            callState = .failed(presentedError ?? L("call.disconnected"))
            await saveLiveConversationIfNeeded()
        }
    }

    func endConversation(saveHistory: Bool? = nil) async {
        if let saveHistory {
            guard !saveHistory || !historyReadFailed else {
                presentedError = L("history.error")
                return
            }
            savesHistory = saveHistory
        }
        log.record(.callEnd)
        switchingModel = false
        refreshAfterConnect = false
        resetInterruptions()
        resetShake()
        let id = UUID()
        callID = id
        restoreScreenOnConnect = false
        let wasConnected = callState == .connected || callState == .reconnecting
        eventTask?.cancel()
        eventTask = nil
        stopVoicePreview()
        stopVideoSources()
        await audio.stop()
        guard callID == id else { return }
        #if os(macOS) || os(iOS)
        await screenCapture.stop()
        #endif
        await transport.close()
        guard callID == id else { return }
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
        guard (!isMediaSuspended && !isShakePaused) || !playSound else { return }
        isMicrophoneEnabled.toggle()
        if !isMicrophoneEnabled { cancelSearch() }
        log.record(isMicrophoneEnabled ? .microphoneOn : .microphoneOff)
        updateAudioCapture()
#if os(iOS)
        if usesDuplex {
            let id = callID
            Task { [weak self] in
                guard let self, self.callID == id else { return }
                await self.transport.setDuplexMicrophone(self.isMicrophoneEnabled)
            }
        } else if !isMicrophoneEnabled { Task { try? await transport.finishAudioStream() } }
        else if usesOpenAi { Task { await transport.sendAudio(Data([0])) } }
#else
        if !isMicrophoneEnabled { Task { try? await transport.finishAudioStream() } }
#endif
        if playSound { callSounds.play(isMicrophoneEnabled ? .enable : .disable) }
    }

    func toggleCallEchoProtection() {
        setCallEchoProtection(!callEchoProtection)
        callSounds.play(callEchoProtection ? .enable : .disable)
    }

    private func setCallEchoProtection(_ enabled: Bool) {
        guard callEchoProtection != enabled else { return }
        callEchoProtection = enabled
        log.record(callEchoProtection ? .echoCallOn : .echoCallOff)
        updateAudioCapture()
    }

    private func updateAudioCapture() {
        let blocked = isMicrophoneEnabled && !usesDuplex && callEchoProtection && responsePlaybackActive
        audio.setCaptureEnabled(isCallActive && !isMediaSuspended && !isShakePaused && isMicrophoneEnabled && !blocked)
        // W GPT Live na Apple o wysyłaniu dźwięku decyduje osobna ścieżka WebRTC.
        if !usesOpenAi, let event = echoMonitor.transition(blocked: blocked) { log.record(event) }
    }

    #if os(iOS)
    func runCallShortcut(_ slot: IOSCallShortcutSlot) async {
        guard callState == .connecting || callState == .connected || callState == .reconnecting else {
            AccessibilityAnnouncer.announce(L("call.shortcut_unavailable"))
            return
        }
        let action = slot.action(in: settings)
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
            textEntryVideoRestoreState = (isCameraRequestedEnabled, isScreenSharing)
            if isCameraRequestedEnabled {
                stopVideoSources()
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
        guard !isMediaSuspended, !isShakePaused, !usesDuplex, !normalized.isEmpty,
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
        guard isCallActive, !changingPause, !awayFromCall || canToggleInTab else { return }
        changingPause = true
        defer { changingPause = false }
        if awayFromCall {
            let id = interruptionID
            stopVoicePreview()
            flushSettings()
            if interruptions.contains(.otherTab) {
                await setInterruption(.otherTab, active: false, stayInTab: true)?.value
                // Ręczna pauza sprzed zmiany zakładki wymaga również przywrócenia źródeł.
                guard interruptionID == id, isCallActive, isShakePaused, canToggleInTab else { return }
            }
        }
        guard !isMediaSuspended else { return }
        if let restore = shakeRestoreState {
            resetShake()
            if needsSessionRefresh {
                isMicrophoneEnabled = restore.microphone
                isCameraRequestedEnabled = restore.camera
                restoreScreenOnConnect = restore.screen || restoreScreenAfterPause || restoreScreenOnConnect
                restoreLightAfterPause = restore.light
                await refreshSession()
                return
            }
            if restore.microphone != isMicrophoneEnabled { toggleMicrophone(playSound: false) }
            await transport.setReplyPaused(false)
            if restore.camera, !isCameraEnabled { await applyCameraState(enabled: true, playSound: false) }
            #if os(macOS) || os(iOS)
            if restore.screen || restoreScreenAfterPause || restoreScreenOnConnect {
                if awayFromCall { restoreScreenAfterPause = true }
                else if !isScreenSharing && !isMediaSuspended {
                    restoreScreenAfterPause = false
                    restoreScreenOnConnect = false
                    await toggleScreenSharing(playSound: false)
                }
            }
            #endif
            if restore.light, isCameraEnabled { try? await setLight(enabled: true) }
            AccessibilityAnnouncer.announce(L("call.media_resumed"))
            signalResume()
            return
        }

        isShakePaused = true
        drainingReply = lastSpeechEnd > 0 && ProcessInfo.processInfo.systemUptime < lastSpeechEnd + 0.55
        shakeRestoreState = (isMicrophoneEnabled, isCameraRequestedEnabled, isScreenSharing, isLightEnabled)
        if isMicrophoneEnabled { toggleMicrophone(playSound: false) }
        await transport.setReplyPaused(true)
        if isCameraEnabled || isCameraRequestedEnabled {
            stopVideoSources()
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
        guard !isMediaSuspended else { return }
        guard isMicrophoneEnabled || isCameraRequestedEnabled || isScreenSharing else { return }
        if isMicrophoneEnabled {
            isMicrophoneEnabled = false
            audio.setCaptureEnabled(false)
        }
        if isCameraRequestedEnabled {
            stopVideoSources()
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
        guard !isShakePaused, !isMediaSuspended else { return }
        if !sessionReady {
            isCameraRequestedEnabled.toggle()
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-UITestGlassesVideo") {
                usingRayBan = false
                isCameraEnabled = isCameraRequestedEnabled
            }
            #endif
            return
        }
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
        let id = callID
        Task {
            guard id == callID, isCameraRequestedEnabled == shouldEnable else { return }
            await applyCameraState(enabled: shouldEnable)
        }
    }

    #if os(macOS) || os(iOS)
    func toggleScreenSharing(playSound: Bool = true) async {
        guard !awayFromCall, !isShakePaused, !isMediaSuspended else { return }
        if isScreenSharing {
            screenID = UUID()
            log.record(.screenOff)
            await screenCapture.stop()
            isScreenSharing = false
            await transport.stopVideo()
            if playSound { callSounds.play(.disable) }
            return
        }
        if isCameraRequestedEnabled {
            stopVideoSources()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
        }
        let id = UUID()
        screenID = id
        do {
            try await screenCapture.start { [weak self] jpeg in
                Task { @MainActor in
                    guard let self, self.screenID == id, self.isScreenSharing,
                          !self.isMediaSuspended, self.isCallActive else { return }
                    await self.transport.sendVideo(jpeg)
                }
            }
            guard screenID == id, !isMediaSuspended, isCallActive else {
                await screenCapture.stop()
                return
            }
            isScreenSharing = true
            log.record(.screenOn)
            if playSound { callSounds.play(.enable) }
        } catch {
            log.record(.screenError)
            presentedError = error.localizedDescription
        }
    }
    #endif

    private func applyCameraState(enabled: Bool, playSound: Bool = true) async {
        isCameraRequestedEnabled = enabled
        if !enabled {
            log.record(.cameraOff)
            stopVideoSources()
            isCameraEnabled = false
            isLightEnabled = false
            isScreenSharing = false
            await transport.stopVideo()
            #if os(macOS) || os(iOS)
            await screenCapture.stop()
            #endif
            if playSound { callSounds.play(.disable) }
            return
        }
        let id = callID
        let cameraAuthorized = await LiveCameraController.requestPermission()
        guard id == callID, isCameraRequestedEnabled, !isShakePaused, !isMediaSuspended else { return }
        #if os(iOS)
        let canUseGlasses = RayBan.shared.enabled
        #else
        let canUseGlasses = false
        #endif
        guard cameraAuthorized || canUseGlasses else {
            log.record(.cameraError)
            isCameraRequestedEnabled = false
            presentedError = L("call.camera_permission")
            return
        }
        if sessionReady { await startDefaultCamera(playSound: playSound) }
    }

    @Published private(set) var usingRayBan=false
    private var videoID=UUID()
    private var monitor:Task<Void,Never>?
    private var glassesPhoto:(Data,Date)?
    #if os(iOS)
    private var preferredRayBanInput: String?
    private func releaseRayBanAudio() {
        let session = AVAudioSession.sharedInstance()
        if let preferredRayBanInput, session.preferredInput?.uid == preferredRayBanInput {
            try? session.setPreferredInput(nil)
        }
        preferredRayBanInput = nil
    }
    #endif
    private var lastSent=Date.distantPast
    private var glassesFPS: UInt = 7
    private var nextFrame = 0.0
    private var fallbackTask: Task<Void, Never>?
    private var cameraWanted=false
    private func activePhoto()->Data? {
        guard usingRayBan else { return camera.photoFrame() }
        guard let (data,stamp)=glassesPhoto, -stamp.timeIntervalSinceNow<3 else {return nil}
        return data
    }
    private func stopVideoSources() {
        fallbackTask?.cancel(); fallbackTask=nil; nextFrame=0
        cameraWanted=false; videoID=UUID();monitor?.cancel();monitor=nil
        #if os(iOS)
        releaseRayBanAudio()
        #endif
        glassesPhoto=nil;usingRayBan=false;camera.stop()
    }
    private func forwardVideo(_ jpeg:Data,id:UUID,glasses:Bool) {
        guard !isMediaSuspended, cameraWanted, videoID==id, glasses==usingRayBan else {return}
        if glasses && usesOpenAi {
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextFrame else { return }
            let interval = 1.0 / Double(glassesFPS)
            nextFrame = max(nextFrame + interval, now + 0.8 * interval)
        } else if glasses && !usesOpenAi && -lastSent.timeIntervalSinceNow < 1 { return }
        lastSent = Date()
        Task { [weak self] in
            guard let self, self.videoID==id, self.usingRayBan==glasses else {return}
            await self.transport.sendVideo(jpeg)
        }
    }
    private func startCameraVideo(position:LiveCameraController.CameraPosition) async throws {
        stopVideoSources();cameraWanted=true
        let id=videoID
        #if os(iOS)
        let useGlasses = RayBan.shared.enabled
        // Selekcja okularów może już działać podczas uruchamiania aparatu telefonu.
        if useGlasses { RayBan.shared.refresh() }
        var phoneError: Error?
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                throw NSError(domain: "Camera", code: 2, userInfo: [NSLocalizedDescriptionKey: L("call.camera_permission")])
            }
            try await startPhone(position:position,id:id)
        }
        catch {
            guard videoID == id else { throw CancellationError() }
            if Task.isCancelled { stopVideoSources(); throw CancellationError() }
            guard useGlasses else { stopVideoSources(); throw error }
            phoneError = error
        }
        guard videoID==id, !Task.isCancelled else { if videoID == id { stopVideoSources() }; throw CancellationError() }
        glassesFPS = usesOpenAi ? 7 : 2
        guard useGlasses else { return }
        #else
        do {try await startPhone(position:position,id:id)} catch { if videoID==id {stopVideoSources()};throw error }
        guard videoID==id else {throw CancellationError()}
        #endif
        #if os(iOS)
        monitor=Task { [weak self] in
            await RayBan.shared.watch(fps: self?.glassesFPS ?? 7, onAvailable: { [weak self] in
                guard let self, self.videoID == id, self.cameraWanted, !self.usingRayBan else { return }
                // Dostępne okulary nie muszą jeszcze przesyłać obrazu.
                AccessibilityAnnouncer.announce(L("rayban.ready"))
            }) { [weak self] data in
                guard let self, self.videoID==id, self.cameraWanted else {return}
                if let data {
                    if !self.usingRayBan {
                        self.fallbackTask?.cancel(); self.fallbackTask=nil
                        self.usingRayBan = true
                        self.isLightEnabled = false
                        AccessibilityAnnouncer.announce(L("rayban.active"))
                        self.camera.stop()
                        let audioSession = AVAudioSession.sharedInstance()
                        if !audioSession.currentRoute.inputs.contains(where: { $0.portType == .bluetoothHFP }),
                           let input = audioSession.availableInputs?.first(where: {
                               $0.portType == .bluetoothHFP && $0.portName.lowercased().filter { $0.isLetter }.contains("rayban")
                           }) {
                            if (try? audioSession.setPreferredInput(input)) != nil {
                                self.preferredRayBanInput = input.uid
                            }
                        }
                    }
                    self.glassesPhoto=(data,Date());self.forwardVideo(data,id:id,glasses:true)
                } else if self.usingRayBan {
                    self.releaseRayBanAudio()
                    self.usingRayBan=false;self.glassesPhoto=nil
                    self.fallbackTask = Task { [weak self] in
                        while UIApplication.shared.applicationState != .active {
                            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        }
                        guard !Task.isCancelled, let self, self.videoID==id, !self.usingRayBan else {return}
                        do {
                            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                                throw NSError(domain: "Camera", code: 2, userInfo: [NSLocalizedDescriptionKey: L("call.camera_permission")])
                            }
                            try await self.startPhone(position:self.isUsingFrontCamera ? .front:.back,id:id)
                            guard self.videoID==id else {return}
                            if self.usingRayBan { self.camera.stop(); return }
                            UIAccessibility.post(notification:.announcement,argument:L("rayban.fallback"))
                        } catch {
                            guard !Task.isCancelled, self.videoID==id, !self.usingRayBan else {return}
                            self.stopVideoSources();self.isCameraEnabled=false;self.isCameraRequestedEnabled=false
                            self.presentedError=error.localizedDescription
                        }
                    }
                }
            }
        }
        if phoneError != nil {
            let deadline = ContinuousClock.now.advanced(by: .seconds(35))
            do {
                while videoID == id && !usingRayBan && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(200))
                }
                try Task.checkCancellation()
                guard videoID == id else { throw CancellationError() }
                guard usingRayBan else {
                    stopVideoSources()
                    throw NSError(domain: "Camera", code: 1, userInfo: [NSLocalizedDescriptionKey:
                        L("rayban.unavailable")])
                }
            } catch {
                if videoID == id { stopVideoSources() }
                throw error
            }
        }
        #endif
    }
    private func startPhone(position: LiveCameraController.CameraPosition,id:UUID) async throws {
        #if os(iOS)
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw NSError(domain: "Camera", code: 2, userInfo: [NSLocalizedDescriptionKey: L("call.camera_permission")])
        }
        #endif
        try await camera.start(position: position) { [weak self] in
            #if os(iOS)
            Task { @MainActor in
                guard let self, self.videoID==id, !self.usingRayBan else { return }
                let status = self.camera.lightStatus
                guard status.enabled || status.checking else { return }
                self.isLightEnabled = true
                self.callSounds.play(.enable)
            }
            #endif
        } frameHandler: { [weak self] jpeg in
            Task { @MainActor in self?.forwardVideo(jpeg,id:id,glasses:false) }
        }
    }

    func switchCamera() async {
        guard isCameraEnabled, !changingCamera, !usingRayBan else { return }
        changingCamera = true
        defer { changingCamera = false }
        let id = callID
        let nextFront = !isUsingFrontCamera
        do {
            try await camera.switchCamera(to: nextFront ? .front : .back)
            guard id == callID, isCameraEnabled else { return }
            isUsingFrontCamera = nextFront
            log.record(nextFront ? .cameraFront : .cameraBack)
            isLightEnabled = false
        } catch {
            log.record(.cameraError)
            presentedError = error.localizedDescription
        }
    }

    func setLight(enabled: Bool) async throws {
        guard !isMediaSuspended, !usingRayBan else { throw LiveCameraError.torchUnavailable }
        if enabled, isUsingFrontCamera {
            try await camera.switchCamera(to: .back)
            isUsingFrontCamera = false
        }
        try await camera.setTorch(enabled: enabled)
        isLightEnabled = enabled
    }

    func toggleLight() async {
        guard !isMediaSuspended else { return }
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
              let jpeg = activePhoto() else {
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

    private func signalResume() {
        if !connectionCuePlayed && callState == .connecting {
            readyCue = CallSoundPlayer.ReadyCue(refreshingOptions: true)
        } else {
            callSounds.play(.shakeon)
        }
    }

    private func signalAudioReady() {
        guard let cue = readyCue.take(suspended: isMediaSuspended || isShakePaused,
                                      microphoneEnabled: isMicrophoneEnabled) else { return }
        if cue == .shakeon {
            callSounds.play(cue)
            return
        }
        #if os(iOS)
        if usesWebRTCAudio {
            callSounds.play(cue)
            return
        }
        #endif
        do { try audio.enqueueBundledSound(named: cue.rawValue) }
        catch { log.record(.audioError) }
    }

    private func handle(_ event: GeminiLiveTransport.Event) async {
        switch event {
        case .connected:
            let connection = callID
            if isMediaSuspended { await transport.suspendMedia() }
            if isShakePaused { await transport.setReplyPaused(true) }
            guard connection == callID, !Task.isCancelled else { return }
            if usesDuplex && sessionReady && callState == .reconnecting {
                callState = .connected
                return
            }
            sessionReady = true
            attempts = 1
            let now = ProcessInfo.processInfo.systemUptime
            firstResponseStart = now
            log.record(.connectedMs, elapsed: now - connectionStart)
            diagnostic("połączono")
            if switchingModel {
                let restored = restoringModelAfterFailedSwitch
                switchingModel = false
                restoringModelAfterFailedSwitch = false
                switchRollbackProvider = nil
                switchConversation = nil
                if !restored && !refreshingOptions {
                    AccessibilityAnnouncer.announce(L("model_switched") + ". " + AppSettings.modelName(activeProvider))
                }
                previousOptions = nil
                refreshingOptions = false
                if refreshAfterConnect {
                    refreshAfterConnect = false
                    if !restored && !isMediaSuspended && !isShakePaused && needsSessionRefresh {
                        await refreshSession()
                        return
                    }
                }
            }
            geminiTechnicalState = "Połączono; klucz API zaakceptowany"
            microphoneTechnicalState = "Uruchamianie mikrofonu"
            do {
                #if os(iOS)
                if usesDuplex {
                    await transport.setDuplexMicrophone(isMicrophoneEnabled)
                    microphoneTechnicalState = "WebRTC – Gemini Duplex"
                } else if usesOpenAi {
                    // Mikrofon i głośnik GPT Live obsługuje jeden tor WebRTC w WebKit.
                    // Zapobiega to konfliktowi sesji audio z AVAudioEngine.
                    if isMicrophoneEnabled && !isMediaSuspended { await transport.sendAudio(Data([0])) }
                } else {
                    try await startAudioCapture()
                    updateAudioCapture()
                }
                #else
                try await startAudioCapture()
                updateAudioCapture()
                #endif
                guard connection == callID, !Task.isCancelled else { return }
                if isMediaSuspended {
                    callState = .connected
                    signalAudioReady()
                } else if usesWebRTCAudio {
                    callState = .connected
                    signalAudioReady()
                    let pending = preConnectionResponseAudio
                    preConnectionResponseAudio.removeAll(keepingCapacity: true)
                    for chunk in pending { await playResponseAudio(chunk) }
                } else if !isMicrophoneEnabled {
                    try? await transport.finishAudioStream()
                    guard connection == callID, !Task.isCancelled else { return }
                    callState = .connected
                    signalAudioReady()
                }
            } catch {
                guard connection == callID, !Task.isCancelled else { return }
                await finishWithError(error)
                return
            }
            if isShakePaused { await transport.setReplyPaused(true) }
            if isCameraRequestedEnabled && !isShakePaused && !isMediaSuspended {
                let id = callID
                Task { [weak self] in
                    guard let self, self.callID == id else { return }
                    await self.startDefaultCamera()
                }
            }
#if os(macOS) || os(iOS)
            if restoreScreenOnConnect && !awayFromCall && !isShakePaused && !isMediaSuspended {
                restoreScreenOnConnect = false
                await toggleScreenSharing()
            }
#endif
        case .reconnecting:
            cancelSearch()
            endReply()
            log.record(.reconnecting)
            connectionStart = ProcessInfo.processInfo.systemUptime
            diagnostic("ponowne łączenie")
            callState = .reconnecting
        case let .inputTranscript(text):
            guard !isShakePaused, !isMediaSuspended else { return }
            diagnostic("transkrypcja wejścia znaki=\(text.count)")
            if canSearch { webSearch.hear(text) }
            if !usesDuplex && !usesOpenAi && isMicrophoneEnabled && commandSpeech.count < 512 {
                commandSpeech += text
            }
            appendTranscript(gemini: false, text: text)
            if usesDuplex && isMicrophoneEnabled && sessionReady {
                await handleSpokenCommand(text)
            }
        case let .outputTranscript(text):
            guard !isMediaSuspended, !isShakePaused || drainingReply || usesWebRTCAudio else { return }
            diagnostic("transkrypcja wyjścia znaki=\(text.count)")
            appendTranscript(gemini: true, text: text)
        case let .audio(data):
            guard !isMediaSuspended, acceptsAudio(data) else { return }
            if let start = firstResponseStart, !data.isEmpty {
                log.record(.firstAudioAfterConnectMs, elapsed: ProcessInfo.processInfo.systemUptime - start)
                firstResponseStart = nil
            }
            diagnosticAudioPacketCount += 1
            diagnostic("audio pakiet=\(diagnosticAudioPacketCount) bajty=\(data.count)")
            if !connectionCuePlayed {
                preConnectionResponseAudio.append(data)
                return
            }
            await playResponseAudio(data)
        case .interrupted:
            cancelSearch()
            endReply()
            log.record(.interrupted)
            diagnostic("PRZERWANIE OD MODELU")
            audio.interruptPlayback()
            preConnectionResponseAudio.removeAll(keepingCapacity: true)
            activeTranscriptSpeaker = nil
        case .replyFinished:
            endReply()
        case .turnComplete:
            webSearch.completeTurn()
            let command = commandSpeech
            commandSpeech = ""
            if !command.isEmpty && !usesDuplex && !usesOpenAi && isMicrophoneEnabled && !isShakePaused && !isMediaSuspended {
                await handleSpokenCommand(command)
            }
            if !usesDuplex { endReply() }
            diagnostic("koniec tury")
            activeTranscriptSpeaker = nil
        case let .mediaDropped(kind, count):
            if droppedMedia.insert(kind).inserted {
                log.record(kind == "audio" ? .audioDropped : .videoDropped)
            }
            diagnostic("odrzucono media typ=\(kind) liczba=\(count)")
        case let .mediaSent(kind, count):
            guard !isMediaSuspended else { return }
            diagnostic("wysłano media typ=\(kind) liczba=\(count)")
            if kind == "audio" {
                if !sentAudio {
                    sentAudio = true
                    log.record(.microphoneStreaming)
                }
                microphoneTechnicalState = "Działa; audio jest wysyłane do modelu"
                if callState == .connecting || callState == .reconnecting {
                    callState = .connected
                }
                if !connectionCuePlayed {
                    signalAudioReady()
                    let pending = preConnectionResponseAudio
                    preConnectionResponseAudio.removeAll(keepingCapacity: true)
                    for chunk in pending { await playResponseAudio(chunk) }
                }
            }
        case let .mediaMetrics(message):
            diagnostic(message)
        case let .toolsCancelled(ids):
            if let searchID, ids.contains(searchID) { cancelSearch() }
        case let .toolRequested(call):
            if usesDuplex && !duplexToolIDs.insert(call.id).inserted { return }
            if isMediaSuspended || isShakePaused || (usesDuplex && !isMicrophoneEnabled) {
                try? await transport.sendToolResponse(id: call.id, name: call.name, response: ["error": "Call paused"])
                return
            }
            if call.name == WebSearchService.toolName {
                guard pendingSearch == nil, canSearch, let query = call.query,
                      let quote = call.spokenRequest, !quote.isEmpty, quote.count <= 2_000 else {
                    try? await transport.sendToolResponse(
                        id: call.id,
                        name: call.name,
                        response: ["error": WebSearchService.permissionError]
                    )
                    return
                }
                startSearch(id: call.id, query: query, quote: quote)
                return
            }
            if call.name == "end_call" || call.name == "set_device_light" { commandSpeech = "" }
            if call.name == "end_call" {
                let canEndByVoice = isMicrophoneEnabled
                    && sessionReady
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
                if usesDuplex && duplicateDuplexAction("take_photo", tool: true) {
                    try? await transport.sendToolResponse(id: call.id, name: call.name, response: ["handled": true])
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
                guard call.name == "set_device_light", isMicrophoneEnabled, sessionReady else {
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
                let repeated = usesDuplex && duplicateDuplexAction(enabled ? "light_on" : "light_off", tool: true)
                if !alreadyEnabled && !repeated {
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
            if switchingModel || !sessionReady {
                await finishWithError(GeminiLiveError.disconnected)
                return
            }
            diagnostic("sesja zakończona")
            log.record(.disconnected)
            let connection = callID
            stopVoicePreview()
            stopVideoSources()
            await audio.stop()
            guard callID == connection else { return }
            #if os(macOS) || os(iOS)
            await screenCapture.stop()
            #endif
            await transport.close()
            callState = .ended
            homeNotice = L("call.connection_lost_notice")
            resetShake()
            isCameraEnabled = false
            isCameraRequestedEnabled = false
            isLightEnabled = false
            isScreenSharing = false
            await saveLiveConversationIfNeeded()
        }
    }

    private func diagnostic(_ message: @autoclosure () -> String) {
        #if DEBUG
        let timestamp = String(format: "%.3f", Date().timeIntervalSince1970)
        let line = Data("PROACTIVIEW_DIAG \(timestamp) \(message())\n".utf8)
        FileHandle.standardOutput.write(line)
        #endif
    }

    // Cofnięcie nieudanej zmiany modelu także należy do tej samej rozmowy.
    func prepareConversation(continuing conversation: Conversation?, switching: Bool, saveHistory: Bool) {
        if !switching {
            savesHistory = saveHistory
            clearCallContext()
        }
        liveTranscript = conversation?.transcript ?? []
        continuedConversationID = conversation?.id
    }

    private var canSearch: Bool {
        isCallActive && !usesDuplex && !usesOpenAi && isMicrophoneEnabled && !isShakePaused
            && !isMediaSuspended && sessionOptions?.search == true && settings.liveOptions(for: activeProvider).search
    }

    private func cancelSearch() {
        commandSpeech = ""
        pendingSearch?.cancel()
        pendingSearch = nil
        searchID = nil
        webSearch.reset()
    }

    // Transkrypcja i żądanie narzędzia docierają osobno. Odbiór głosu i zdarzeń
    // musi działać także wtedy, gdy czekamy na brakujący fragment lub wynik Google.
    private func startSearch(id: String, query: String, quote: String) {
        let session = callID
        searchID = id
        pendingSearch = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled && self.searchID == id {
                    self.pendingSearch = nil
                    self.searchID = nil
                }
            }
            var response: [String: Any] = ["error": WebSearchService.permissionError]
            for attempt in 0...10 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled, self.callID == session, self.canSearch else { return }
                if self.sentAudio && self.webSearch.authorize(spokenRequest: quote) {
                    if let key = try? self.credentials(for: self.activeProvider).read(), !key.isEmpty {
                        response = await self.webSearch.search(apiKey: key, query: query)
                    }
                    break
                }
            }
            guard !Task.isCancelled, self.callID == session, self.canSearch else { return }
            try? await self.transport.sendToolResponse(id: id, name: WebSearchService.toolName, response: response)
        }
    }

    private func clearCallContext() {
        liveTranscript = []
        continuedConversationID = nil
        activeTranscriptSpeaker = nil
        switchConversation = nil
        switchRollbackProvider = nil
        cancelSearch()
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
        log.record(.failure(error))
        if switchingModel && !restoringModelAfterFailedSwitch && switchRollbackProvider != nil {
            if refreshingOptions { presentedError = error.localizedDescription }
            await restoreModelAfterFailedSwitch()
            return
        }
        switchingModel = false
        let quota = (error as? GeminiLiveError)?.isQuotaOrBillingError == true
        if (!sessionReady || quota), attempts < availableProviders.count, canSwitchModel,
           !restoringModelAfterFailedSwitch, !refreshingOptions, availableProviders.contains(activeProvider) {
            await switchModel(automatic: true)
            return
        }
        restoringModelAfterFailedSwitch = false
        let shouldPlayDisconnect = connectionCuePlayed
        callSounds.cancelPendingConnectionCue()
        let connection = callID
        eventTask?.cancel()
        eventTask = nil
        stopVoicePreview()
        stopVideoSources()
        await audio.stop()
        guard callID == connection else { return }
        #if os(macOS) || os(iOS)
        await screenCapture.stop()
        #endif
        preConnectionResponseAudio.removeAll(keepingCapacity: true)
        await transport.close()
        callState = .failed(error.localizedDescription)
        resetShake()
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

    func saveLiveConversationIfNeeded() async {
        let transcript = liveTranscript
        let continuedConversationID = self.continuedConversationID
        clearCallContext()
        guard savesHistory, !transcript.isEmpty else { return }
        if let continuedConversationID,
           let index = conversations.firstIndex(where: { $0.id == continuedConversationID }) {
            conversations[index].transcript = transcript
            conversations[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1_000)
            let continued = conversations.remove(at: index)
            conversations.insert(continued, at: 0)
            await saveHistory()
            return
        }
        let candidateName = transcript.first.map {
            String($0.text.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? ""
        let conversation = Conversation(
            name: candidateName.isEmpty ? L("call.default_name") : candidateName,
            transcript: transcript
        )
        conversations.insert(conversation, at: 0)
        await saveHistory()
    }

    private func startAudioCapture() async throws {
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
        try await audio.start(captureEnabled: isMicrophoneEnabled && !isShakePaused && !isMediaSuspended) { [transport] pcm in
            Task { await transport.sendAudio(pcm) }
        } diagnosticHandler: { [weak self] message in
            Task { @MainActor in
                guard let self, self.callID == session else { return }
                self.diagnostic(message)
                self.microphoneTechnicalState = message
            }
        }
    }

    private func duplicateDuplexAction(_ name: String, tool: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastDuplexAction, last.name == name, last.tool != tool, now - last.time < 4 {
            lastDuplexAction = nil
            return true
        }
        lastDuplexAction = (name, tool, now)
        return false
    }

    private func handleSpokenCommand(_ text: String) async {
        func normalized(_ value: String) -> String {
            value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".?!…")))
        }
        let spoken = normalized(text)
        guard !spoken.isEmpty else { return }
        if [normalized(L("call.end")), "rozłącz się", "zakończ połączenie", "hang up", "end the call"].contains(spoken) {
            await endConversation()
        } else if [normalized(L("call.light_enable")), "turn on the flashlight", "włącz latarkę", "włącz flesz", "włącz flash"].contains(spoken) {
            if !duplicateDuplexAction("light_on", tool: false) && !isLightEnabled { try? await setLight(enabled: true) }
        } else if [normalized(L("call.light_disable")), "turn off the flashlight", "wyłącz latarkę", "wyłącz flesz", "wyłącz flash"].contains(spoken) {
            if !duplicateDuplexAction("light_off", tool: false) && isLightEnabled { try? await setLight(enabled: false) }
        } else if usesDuplex && spoken == normalized(L("call.photo")) && !duplicateDuplexAction("take_photo", tool: false) {
            _ = await takePhoto(announceFailure: false)
        }
    }

    private func resetShake() {
        shakeRestoreState = nil
        isShakePaused = false
        endReply()
    }

    private func endReply() {
        drainingReply = false
        lastSpeechEnd = 0
        audioEnd = 0
    }

    private func acceptsAudio(_ data: Data) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if isShakePaused && (!drainingReply || now >= lastSpeechEnd + 0.55) {
            endReply()
            return false
        }
        let start = max(audioEnd, now)
        audioEnd = start + Double(data.count) / 48_000
        // Duplex can deliver continuous silent PCM between spoken replies.
        let lastVoice = data.withUnsafeBytes { bytes -> Int? in
            for index in stride(from: bytes.count - 2, through: 0, by: -2) {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: Int16.self))
                if abs(Int(sample)) > 160 { return index }
            }
            return nil
        }
        if let lastVoice {
            lastSpeechEnd = start + Double(lastVoice + 2) / 48_000
        } else if audioEnd >= lastSpeechEnd + 0.55 {
            endReply()
        }
        return !isShakePaused || drainingReply
    }

    private func playResponseAudio(_ data: Data) async {
        guard !isMediaSuspended else { return }
        do { try audio.enqueuePlayback(data) }
        catch { log.record(.audioError); await finishWithError(error) }
    }

    private func startDefaultCamera(playSound: Bool = false) async {
        guard isCallActive, isCameraRequestedEnabled, !cameraWanted, !isCameraEnabled,
              !isShakePaused, !isMediaSuspended else { return }
        let id = callID
        let position: LiveCameraController.CameraPosition = isUsingFrontCamera || !camera.hasBackCamera ? .front : .back
        do {
            try await startCameraVideo(position: position)
            guard id == callID, isCameraRequestedEnabled, cameraWanted, !isShakePaused, !isMediaSuspended else { return }
            isUsingFrontCamera = position == .front
            isCameraEnabled = true
            if restoreLightAfterPause {
                restoreLightAfterPause = false
                try? await setLight(enabled: true)
            }
            if playSound { callSounds.play(.enable) }
            diagnostic("kamera: uruchomiona automatycznie po połączeniu")
            log.record(.cameraReady)
        } catch is CancellationError {
            return
        } catch {
            guard id == callID, isCameraRequestedEnabled else { return }
            stopVideoSources()
            log.record(.cameraError)
            isCameraRequestedEnabled = false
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
