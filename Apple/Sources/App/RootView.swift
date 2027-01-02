import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import AppIntents
import UIKit
import Photos
#elseif os(macOS)
import AppKit
#endif

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = "home_tab"
    @State private var choosingModel = false
    @State private var saveSelectedConversation = true
#if os(iOS)
    @ObservedObject private var glasses = RayBan.shared
#endif
    @State private var areMoreControlsExpanded = false
#if os(iOS)
    @State private var shakeDetector = ShakeDetector()
#elseif os(macOS)
    @State private var shortcutMonitor = MacCallShortcutMonitor()
#endif

    var body: some View {
        Group {
            if !model.didLoad {
                if let error = model.startupError {
                    VStack(spacing: 16) {
                        Text(error)
                        Button(L("common.retry")) { Task { await model.load() } }
                    }
                    .padding()
                } else {
                    ProgressView(L("app.name"))
                }
            } else if !model.historyReadFailed && !model.hasCredentials && !model.settings.welcomeCompleted
                && model.conversations.isEmpty && !isCallActive {
                NavigationStack { WelcomeView() }
            } else {
                VStack(spacing: 0) {
                    // Rozmowa zajmuje tylko stronę główną. Szczegóły z innych
                    // zakładek nie mogą przykrywać wybranego ekranu.
                    if selectedTab == "home_tab" && isCallActive {
                        CallView(areMoreControlsExpanded: $areMoreControlsExpanded)
                    } else {
                        NavigationStack {
                            switch selectedTab {
                            case "home.history": HistoryView(favoritesOnly: false)
                            case "home.settings": SettingsView()
                            case "help_contact": HelpView()
                            default: homeList
                            }
                        }
                        .id(selectedTab)
                    }
                    // Nawet po wyłączeniu opcji w ustawieniach musi pozostać droga powrotu.
                    if !isCallActive || selectedTab != "home_tab" || model.settings.showTabsDuringCall {
                        Divider()
                        HStack(spacing: 0) {
                            tab("home_tab", icon: "house")
                            tab("home.history", icon: "text.bubble")
                            tab("help_contact", icon: "questionmark.circle")
                            tab("home.settings", icon: "gear")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .alert(L("common.error"), isPresented: Binding(
            get: { model.presentedError != nil },
            set: { if !$0 { model.presentedError = nil } }
        )) {
            if model.canRetryHistory {
                Button(L("common.retry")) { Task { await model.retryHistory() } }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.presentedError ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.resumeStorage() }
            } else {
                model.flushSettings()
            }
        }
        .onChange(of: isCallActive, initial: true) { _, active in
            if active { selectTab("home_tab") }
            else { areMoreControlsExpanded = false }
#if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = active
            configureShakeDetector()
#elseif os(macOS)
            configureMacShortcuts()
#endif
        }
#if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Task { await model.resumeStorage() }
        }
        .onChange(of: model.didLoad, initial: true) { _, _ in openShortcutCallIfReady() }
        .onChange(of: model.shouldOpenCallFromShortcut, initial: true) { _, _ in openShortcutCallIfReady() }
        .onChange(of: model.settings.shakeEnabled) { _, _ in configureShakeDetector() }
        .onChange(of: model.isShakePaused) { _, paused in
            if !paused && !model.settings.shakeEnabled { configureShakeDetector() }
        }
        .onChange(of: model.settings.shakeSensitivity) { _, _ in configureShakeDetector() }
        .onDisappear { shakeDetector.stop() }
#elseif os(macOS)
        .onChange(of: model.settings) { _, _ in configureMacShortcuts() }
        .onDisappear { shortcutMonitor.stop() }
#endif
    }

    private func selectTab(_ tab: String) {
        guard selectedTab != tab else { return }
        if selectedTab == "home.settings" && tab != selectedTab { model.flushSettings() }
        // Zablokuj przekazywanie obrazu, zanim pokażesz np. klucze w ustawieniach.
        model.setInterruption(.otherTab, active: tab != "home_tab")
        selectedTab = tab
    }

    private func tab(_ title: String, icon: String) -> some View {
        let paused = title == "home_tab" && isCallActive && (model.isMediaSuspended || model.isShakePaused)
        return Button {
            selectTab(title)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: paused ? "pause.circle.fill" : icon)
                Text(L(title))
                    .font(.system(size: 11))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 2)
                    .accessibilityHidden(true)
                Capsule()
                    .fill(selectedTab == title ? Color.primary : Color.clear)
                    .frame(width: 32, height: 3)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
        .accessibilityLabel(L(title))
        .accessibilityValue(paused ? L("call.state_paused") : "")
        .accessibilityAddTraits(selectedTab == title ? .isSelected : [])
        .accessibilityActions {
            if title == "home_tab" { TabCallAction() }
        }
    }

    private var homeList: some View {
        List {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "video.bubble.fill")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("app.name"))
                                .font(.largeTitle.bold())
                            Text(L("home.description"))
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(L("app.name")). " + L("home.description")
                    )
                    .accessibilityAddTraits(.isHeader)

                    if let notice = model.homeNotice, !notice.isEmpty {
                        Text(notice)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(notice)
                    }

                    startButton(choose: false)
                    startButton(choose: true)

                    NavigationLink {
                        HistoryView(favoritesOnly: true)
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.favorites"),
                            systemImage: "star"
                        )
                    }

                    #if os(iOS)
                    NavigationLink {
                        CapturedImagesView()
                    } label: {
                        HomeNavigationLabel(title: L("home.capture_open"), systemImage: "photo.on.rectangle")
                    }
                    #elseif os(macOS)
                    Button {
                        do {
                            let folder = try CallPhoto.captureDirectory()
                            if !NSWorkspace.shared.open(folder) {
                                model.presentedError = L("capture.open_error")
                            }
                        } catch {
                            model.presentedError = L("capture.open_error")
                        }
                    } label: {
                        HomeNavigationLabel(title: L("home.capture_open"), systemImage: "photo.on.rectangle")
                    }
                    #endif

                }
            }
        .navigationTitle("")
        .confirmationDialog(L("choose_model"), isPresented: $choosingModel, titleVisibility: .visible) {
            ForEach(model.availableProviders, id: \.self) { provider in
                Button(AppSettings.modelName(provider)) {
                    Task { await model.startConversation(preferredProvider: provider, saveHistory: saveSelectedConversation) }
                }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
#if os(iOS)
        .task(id: scenePhase) {
            guard scenePhase == .active, glasses.enabled else { return }
            glasses.refresh()
            if glasses.registered { await glasses.checkCamera() }
        }
#endif
    }

    private var isCallActive: Bool {
        model.isCallActive
    }

    private var startTitle: String {
#if os(iOS)
        if glasses.cameraAvailable { return L("home.start") + ", " + L("using_glasses") }
#endif
        return L("home.start")
    }

    private func startButton(choose: Bool) -> some View {
        let save = model.settings.saveHistory
        let alternate = L(save ? "start_without_history" : "save_this_history")
        return Button {
            start(choose: choose, save: save)
        } label: {
            HomeNavigationLabel(title: choose ? L("choose_model") : startTitle,
                                systemImage: choose ? "list.bullet" : "waveform", prominent: !choose)
        }
        .accessibilityHint(L("call.start_hint"))
        .accessibilityActions {
            Button(alternate) { start(choose: choose, save: !save) }
        }
        .contextMenu {
            if !voiceOver { Button(alternate) { start(choose: choose, save: !save) } }
        }
    }

    private func start(choose: Bool, save: Bool) {
        if choose {
            model.refreshKeys()
            saveSelectedConversation = save
            choosingModel = true
        } else {
            Task { await model.startConversation(saveHistory: save) }
        }
    }

#if os(iOS)
    private func openShortcutCallIfReady() {
        guard model.didLoad, model.shouldOpenCallFromShortcut else { return }
        model.shouldOpenCallFromShortcut = false
        selectTab("home_tab")
        guard model.hasCredentials, !isCallActive else { return }
        Task { await model.startConversation() }
    }

    private func configureShakeDetector() {
        // Po wyłączeniu gestu podczas ręcznej pauzy nadal można ją zakończyć.
        guard isCallActive, model.settings.shakeEnabled || model.isShakePaused else {
            shakeDetector.stop()
            return
        }
        shakeDetector.start(sensitivity: model.settings.shakeSensitivity) {
            guard model.isCallActive else { return }
            Task { await model.handleShakeGesture() }
        }
    }
#elseif os(macOS)
    private func configureMacShortcuts() {
        guard isCallActive else {
            shortcutMonitor.stop()
            return
        }
        shortcutMonitor.start(settings: model.settings) { action in
            guard model.isCallActive else { return }
            switch action {
            case .microphone: model.toggleMicrophone()
            case .camera: model.toggleCamera()
            case .photo: Task { await model.takePhoto() }
            case .screen: Task { await model.toggleScreenSharing() }
            case .disableMedia: Task { await model.disableActiveMedia() }
            case .hangUp: Task { await model.endConversation() }
            }
        }
    }
#endif
}

private struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var gemini = ""
    @State private var openAi = ""
    @State private var duplex = ""
    @State private var live = ""
    @State private var draft = AppSettings()
    @State private var loadedDraft = false
    @State private var importing = false

    var body: some View {
        Form {
            Section {
                Text(L("welcome.description"))
                NavigationLink(L("model_order")) { ModelOrderView(draft: $draft) }
                ProviderKeyField(title: L("settings.api_key") + " (Gemini)", key: $gemini, openAi: false)
                ProviderKeyField(title: L("openai_api_key") + " (OpenAI)", key: $openAi, openAi: true)
                Toggle(DuplexProtocol.name + ". " + L("duplex_shared"), isOn: $draft.duplexUseGemini)
                if !draft.duplexUseGemini {
                    ProviderKeyField(title: L("settings.api_key") + " (" + DuplexProtocol.name + ")",
                                     key: $duplex, openAi: false, duplex: true)
                }
                Toggle("Gemini Live 1. " + L("duplex_shared"), isOn: $draft.liveUseGemini)
                if !draft.liveUseGemini {
                    ProviderKeyField(title: L("settings.api_key") + " (Gemini Live 1)",
                                     key: $live, openAi: false, live: true)
                }
                Button(L("welcome_start")) { save() }
                Button(L("settings.import")) { importing = true }
            } header: {
                Text(L("app.name"))
                    .foregroundStyle(Color.primary)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .tint(.primary)
        .onAppear {
            guard !loadedDraft else { return }
            draft = model.settings
            loadedDraft = true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                Task { _ = await model.importArchive(data) }
            } catch { model.presentedError = error.localizedDescription }
        }
    }

    private func save() {
        let google = normalKey(gemini)
        let gpt = normalKey(openAi)
        let separate = draft.duplexUseGemini ? "" : normalKey(duplex)
        let liveKey = draft.liveUseGemini ? "" : normalKey(live)
        guard validKey(google), validKey(gpt), validKey(separate), validKey(liveKey) else {
            model.presentedError = L("settings.key_invalid")
            return
        }
        guard !google.isEmpty || !gpt.isEmpty || !separate.isEmpty || !liveKey.isEmpty else {
            model.presentedError = L("settings.key_empty")
            return
        }
        do {
            if !google.isEmpty { try model.keyStore.save(google) }
            if !gpt.isEmpty { try model.openAiKeyStore.save(gpt) }
            if !separate.isEmpty { try model.duplexKeyStore.save(separate) }
            if !liveKey.isEmpty { try model.liveKeyStore.save(liveKey) }
            var settings = draft
            settings.welcomeCompleted = true
            Task {
                await model.saveSettings(settings)
            }
        } catch { model.presentedError = error.localizedDescription }
    }
}

private struct ProviderKeyField: View {
    let title: String
    @Binding var key: String
    let openAi: Bool
    var duplex = false
    var live = false
    var didPaste: (() -> Void)? = nil
    var removeKey: (() -> Void)? = nil
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .accessibilityRepresentation { EmptyView() }
            TextField("", text: $key)
                .accessibilityLabel(Text(title))
                .focused($keyFocused)
                .onSubmit { didPaste?() }
                .onChange(of: keyFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused { didPaste?() }
                }
#if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: 44)
                .contentShape([.interaction, .accessibility], Rectangle())
#endif
        }
        ProviderKeyActions(key: $key, openAi: openAi, duplex: duplex, live: live, didPaste: didPaste, removeKey: removeKey)
    }
}

private struct ProviderKeyActions: View {
    @EnvironmentObject private var model: AppModel
    @Binding var key: String
    let openAi: Bool
    let duplex: Bool
    let live: Bool
    let didPaste: (() -> Void)?
    let removeKey: (() -> Void)?

    private var provider: String { live ? "Gemini Live 1" : duplex ? "Gemini Live Duplex 1" : openAi ? "OpenAI" : "Gemini" }

    var body: some View {
        if normalKey(key).isEmpty {
            Button("\(L("settings.paste_key")) · \(provider)") {
                #if os(iOS)
                let clipboard = UIPasteboard.general.string
                #else
                let clipboard = NSPasteboard.general.string(forType: .string)
                #endif
                let value = normalKey(clipboard ?? "")
                guard !value.isEmpty, validKey(value) else {
                    model.presentedError = L("settings.key_invalid")
                    return
                }
                key = value
                didPaste?()
            }
            Link("\(L("settings.get_key")) · \(provider)", destination: URL(string: openAi
                 ? "https://platform.openai.com/api-keys" : "https://aistudio.google.com/apikey")!)
        } else {
            Button("\(L("settings.delete_key")) · \(provider)", role: .destructive) {
                if let removeKey { removeKey() }
                else { key = "" }
            }
            Link(L("settings.billing") + " · " + provider, destination: URL(string: openAi
                    ? "https://platform.openai.com/settings/organization/billing/overview"
                    : "https://aistudio.google.com/billing")!)
        }
    }
}

private func normalKey(_ key: String) -> String {
    key.unicodeScalars.filter { $0.properties.generalCategory != .format }.map { String($0) }.joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func validKey(_ key: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-")
    return key.unicodeScalars.allSatisfy(allowed.contains)
}

enum AppleSupport {
    static let email = "kazek5p@gmail.com"
}

private struct HelpView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            NavigationLink(L("tips")) { TipsView() }
            #if os(iOS)
            NavigationLink(L("settings.quick_start")) { QuickStartSettingsView() }
            #endif
            NavigationLink(L("home.whats_new")) { WhatsNewView() }
            ProblemReportButton(version: installedAppVersion)
            Button(L("help_github")) { openURL(URL(string: "https://github.com/paoscripts/Proactiview")!) }
            Button(L("help_telegram")) { openURL(URL(string: "https://t.me/proactiview")!) }
            Section(L("settings.about_section")) {
                Text(String(format: L("settings.version"), installedAppVersion))
                contact(L("settings.original_author"), name: "Paulina Gajoch", email: "paulinagajoch@gmail.com")
                contact(L("settings.apple_version"), name: "Kazimierz Parzych", email: AppleSupport.email)
            }
        }
        .navigationTitle(L("help_contact"))
    }

    private func contact(_ role: String, name: String, email: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(role).font(.headline)
            Text(name)
            Link(email, destination: URL(string: "mailto:" + email)!)
        }
        .padding(.vertical, 4)
    }
}

private struct TipsView: View {
    var body: some View {
        List {
            Section(L("help.voice_commands")) {
                Text(L("help.voice_examples"))
            }
            Section(L("help.accessibility")) {
                Text(L("help.accessibility_text"))
            }
            Section(L("help.privacy")) {
                Text(L("help.search_privacy"))
            }
        }
        .navigationTitle(L("tips"))
    }
}

private struct WhatsNewView: View {
    var body: some View {
        List {
            Section(
                "\(L("home.whats_new")) — "
                    + String(format: L("settings.version"), installedAppVersion)
            ) {
                ForEach(L("release_notes").components(separatedBy: "\n\n"), id: \.self) { paragraph in
                    Text(paragraph)
                }
            }
        }
        .navigationTitle(L("home.whats_new"))
    }
}

private var installedAppVersion: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.3.4"
    let releaseBuild = Bundle.main.object(forInfoDictionaryKey: "ProactiviewReleaseBuild") as? String
    guard let build = releaseBuild ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
          !build.isEmpty else { return version }
    return "\(version) (\(build))"
}

private struct HomeNavigationLabel: View {
    let title: String
    let systemImage: String
    var alignment: Alignment = .leading
    var prominent = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(prominent ? Color.primary : Color.accentColor)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: alignment)
        .padding(.horizontal, prominent ? 12 : 0)
        .padding(.vertical, prominent ? 8 : 4)
        .background {
            if prominent {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
            }
        }
    }
}

private struct CallView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var areMoreControlsExpanded: Bool
    @State private var showsMessageComposer = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(model.callStatusDescription)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilitySortPriority(1)

                Button(L("call.end"), role: .destructive) {
                    Task { await model.endConversation() }
                }
                .frame(minHeight: 44)
                .keyboardShortcut(.cancelAction)
                .accessibilityActions {
                    Button(L(model.savesHistory ? "end_without_history" : "end_with_history")) {
                        Task { await model.endConversation(saveHistory: !model.savesHistory) }
                    }
                }
                .contextMenu {
                    if !voiceOver {
                        Button(L(model.savesHistory ? "end_without_history" : "end_with_history")) {
                            Task { await model.endConversation(saveHistory: !model.savesHistory) }
                        }
                    }
                }

                controls.disabled(model.isMediaSuspended)

                if model.isTranscriptVisible {
                    if model.liveTranscript.isEmpty {
                        ContentUnavailableView(L("call.transcript_empty"), systemImage: "captions.bubble")
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(model.liveTranscript) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.gemini ? L("speaker.gemini") : L("speaker.user"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(entry.text)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(entry.gemini ? L("speaker.gemini") : L("speaker.user"))
                                .accessibilityValue(entry.text)
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .sheet(isPresented: $showsMessageComposer) {
            NavigationStack { MessageComposerView() }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            primaryControls
            moreControlsDisclosure
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var moreControlsDisclosure: some View {
        let disclosure = DisclosureGroup(L("call.options"), isExpanded: $areMoreControlsExpanded) {
            moreControls
        }
        .accessibilityActions { callControlAccessibilityActions }

#if os(iOS)
        if areMoreControlsExpanded {
            disclosure.accessibilityAction(.escape) {
                areMoreControlsExpanded = false
            }
        } else {
            disclosure
        }
#else
        disclosure
#endif
    }

    @ViewBuilder
    private var callControlAccessibilityActions: some View {
        ForEach(model.settings.callControlAccessibilityCommands) { command in
            accessibilityAction(command)
        }
    }

    @ViewBuilder
    private func accessibilityAction(_ command: CallControlCommand) -> some View {
        switch command {
        case .microphone, .camera, .lens, .transcript, .end:
            if primaryAvailable(command) {
                Button(primaryTitle(command)) { performPrimary(command) }
            }
        case .photo:
            Button(L("call.photo")) {
            if model.isCameraEnabled && !model.isSavingPhoto {
                Task { await model.takePhoto() }
            } else {
                AccessibilityAnnouncer.announce(L("call.camera_enable"))
            }
        }
        case .flashlight:
            Button(model.isLightEnabled ? L("call.light_disable") : L("call.light_enable")) {
            Task { await model.toggleLight() }
        }
        case .screen:
#if os(macOS) || os(iOS)
            Button(model.isScreenSharing ? L("call.screen_stop") : L("call.screen_start")) {
                Task { await model.toggleScreenSharing() }
            }
#endif
        case .message:
            Button(L("call.message_open")) { showsMessageComposer = true }.disabled(model.usesDuplex || model.isShakePaused)
        case .preparedMessage:
            Button(L("call.prepared_message_send")) {
                let message = model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else { return }
                Task { _ = await model.sendTextMessage(message) }
            }.disabled(model.usesDuplex || model.isShakePaused)
        case .model:
            if model.canSwitchModel {
            Button(L("switch_model")) { Task { await model.switchModel() } }
        }
        case .echoProtection:
            Button(echoProtectionActionLabel) {
            model.toggleCallEchoProtection()
            AccessibilityAnnouncer.announce(echoProtectionActionLabel)
        }.disabled(model.usesDuplex)
        }
    }

    private var echoProtectionActionLabel: String {
        L("settings.echo_protection") + ". "
            + L(model.callEchoProtection ? "common.enabled" : "common.disabled")
    }

    private var primaryControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
            primaryControl(.microphone)
            primaryControl(.camera)
            primaryControl(.lens)
        }
    }

    private func primaryAvailable(_ command: CallControlCommand) -> Bool {
        if command == .lens { return model.isCameraEnabled && !model.usingRayBan }
        if command == .microphone || command == .camera { return !model.isShakePaused }
        return true
    }

    private func primaryTitle(_ command: CallControlCommand) -> String {
        switch command {
        case .microphone: L(model.isMicrophoneEnabled ? "call.microphone_mute" : "call.microphone_enable")
        case .camera: L(model.isCameraRequestedEnabled ? "call.camera_disable" : "call.camera_enable")
        case .lens: L(model.isUsingFrontCamera ? "switch_to_back" : "switch_to_front")
        case .transcript: L(model.isTranscriptVisible ? "call.transcript_hide" : "call.transcript_show")
        case .end: L("call.end")
        default: command.title
        }
    }

    private func performPrimary(_ command: CallControlCommand) {
        guard primaryAvailable(command) else { return }
        switch command {
        case .microphone: model.toggleMicrophone()
        case .camera: model.toggleCamera()
        case .lens: Task { await model.switchCamera() }
        case .transcript: model.isTranscriptVisible.toggle()
        case .end: Task { await model.endConversation() }
        default: break
        }
    }

    @ViewBuilder
    private func primaryControl(_ command: CallControlCommand) -> some View {
        if command == .lens {
            #if os(iOS)
            if model.usingRayBan {
                Label(L("rayban.active"), systemImage: "eyeglasses")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Toggle(isOn: Binding(
                    get: { model.isUsingFrontCamera },
                    set: { front in
                        if front != model.isUsingFrontCamera { performPrimary(.lens) }
                    }
                )) {
                    Text(primaryTitle(.lens)).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
                .disabled(!primaryAvailable(.lens))
                .frame(minHeight: 44)
            }
            #else
            Button { performPrimary(.lens) } label: {
                Label(L("call.camera_switch"), systemImage: "camera.rotate")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!primaryAvailable(.lens))
            .accessibilityValue(L(model.isUsingFrontCamera ? "call.camera_front" : "call.camera_back"))
            #endif
        } else {
            let microphone = command == .microphone
            let camera = command == .camera
            let enabled = microphone ? model.isMicrophoneEnabled : model.isCameraRequestedEnabled
            let symbol = microphone ? (enabled ? "mic.fill" : "mic.slash.fill")
                : camera ? (enabled ? "video.fill" : "video.slash.fill")
                : command == .end ? "phone.down" : "captions.bubble"
            Button(role: command == .end ? .destructive : nil) {
                performPrimary(command)
            } label: {
                Label(primaryTitle(command), systemImage: symbol)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!primaryAvailable(command))
            .accessibilityLabel(microphone ? L("call.microphone") : camera ? L("call.camera") : primaryTitle(command))
            .accessibilityValue(microphone || camera ? L(enabled
                ? (camera ? "common.enabled_feminine" : "common.enabled")
                : (camera ? "common.disabled_feminine" : "common.disabled")) : "")
            .accessibilityHint(microphone ? L(enabled ? "call.microphone_disable_hint" : "call.microphone_enable_hint")
                : camera ? L(enabled ? "call.camera_disable_hint" : "call.camera_enable_hint") : "")
        }
    }

    private var moreControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
            ForEach(model.settings.callControlMenuCommands) { command in
                if command != .lens || !model.usingRayBan { moreControl(command) }
            }
        }
    }

    @ViewBuilder
    private func moreControl(_ command: CallControlCommand) -> some View {
        switch command {
        case .microphone, .camera, .lens, .transcript, .end:
            primaryControl(command)
        case .photo:
            Button {
                Task { await model.takePhoto() }
            } label: {
                Label(L("call.photo"), systemImage: "camera.shutter.button")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!model.isCameraEnabled || model.isSavingPhoto)

        case .screen:
#if os(macOS) || os(iOS)
            Button {
                Task { await model.toggleScreenSharing() }
            } label: {
                Label(
                    model.isScreenSharing ? L("call.screen_stop") : L("call.screen_start"),
                    systemImage: model.isScreenSharing ? "rectangle.slash" : "rectangle.on.rectangle"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityValue(model.isScreenSharing ? L("common.enabled") : L("common.disabled"))
#endif

        case .flashlight:
            Button {
                Task { await model.toggleLight() }
            } label: {
                Label(
                    model.isLightEnabled
                        ? L("call.light_disable")
                        : L("call.light_enable"),
                    systemImage: model.isLightEnabled ? "flashlight.on.fill" : "flashlight.off.fill"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!model.isCameraEnabled || model.usingRayBan)

        case .message:
            Button {
                showsMessageComposer = true
            } label: {
                Label(L("call.message_open"), systemImage: "keyboard")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }.disabled(model.usesDuplex || model.isShakePaused)
        case .preparedMessage:
            Button {
                let message = model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else { return }
                Task { _ = await model.sendTextMessage(message) }
            } label: {
                Label(L("call.prepared_message_send"), systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(model.isShakePaused || model.usesDuplex || model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case .model:
            if model.canSwitchModel {
                Button {
                    Task { await model.switchModel() }
                } label: {
                    Label(L("switch_model"), systemImage: "arrow.triangle.swap")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        case .echoProtection:
            Toggle(L("settings.echo_protection"), isOn: Binding(
                get: { model.callEchoProtection },
                set: { if $0 != model.callEchoProtection { model.toggleCallEchoProtection() } }
            )).disabled(model.usesDuplex)
        }
    }
}

private struct MessageComposerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var isSending = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Form {
            TextEditor(text: $message)
                .frame(minHeight: 160)
                .focused($isFocused)
                .accessibilityLabel(L("call.message_open"))
        }
        .navigationTitle(L("call.message_open"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("common.cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L("call.message_send")) {
                    isSending = true
                    Task {
                        if await model.sendTextMessage(message) { dismiss() }
                        isSending = false
                    }
                }
                .disabled(isSending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task {
            await model.setTextEntryActive(true)
            isFocused = true
        }
        .onDisappear {
            Task { await model.setTextEntryActive(false) }
        }
    }
}

private struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var conversationToDelete: Conversation?
    @State private var conversationToRename: Conversation?
    @State private var renameText = ""
    @State private var selectedConversationIDs: Set<UUID> = []
    @State private var showsSelectedDeleteConfirmation = false
    @State private var showsSelectedActions = false
    @AccessibilityFocusState private var focusedConversationID: UUID?
    @AccessibilityFocusState private var isEmptyStateFocused: Bool
    let favoritesOnly: Bool

    private var displayedConversations: [Conversation] {
        favoritesOnly ? model.conversations.filter(\.favorite) : model.conversations
    }

    private var allSelectedAreFavorites: Bool {
        let selected = model.conversations.filter { selectedConversationIDs.contains($0.id) }
        return !selected.isEmpty && selected.allSatisfy(\.favorite)
    }

    var body: some View {
        Group {
            if model.historyReadFailed {
                VStack(spacing: 16) {
                    Text(L("history.error"))
                    Button(L("common.retry")) { Task { await model.retryHistory() } }
                }
                .padding()
            } else if displayedConversations.isEmpty {
                ContentUnavailableView(
                    favoritesOnly
                        ? L("favorites.empty")
                        : L("history.empty"),
                    systemImage: favoritesOnly ? "star" : "text.bubble"
                )
                .accessibilityFocused($isEmptyStateFocused)
            } else {
                List(displayedConversations) { conversation in
                    NavigationLink(conversation.name) {
                        TranscriptView(conversation: conversation)
                    }
                    .accessibilityFocused($focusedConversationID, equals: conversation.id)
                    .accessibilityValue([
                        conversation.favorite ? L("history.favorite_value") : "",
                        selectedConversationIDs.contains(conversation.id)
                            ? L("history.selected_value") : ""
                    ].filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityAction(named: selectedConversationIDs.contains(conversation.id)
                        ? L("history.deselect")
                        : L("history.select")) {
                        if selectedConversationIDs.contains(conversation.id) {
                            selectedConversationIDs.remove(conversation.id)
                        } else {
                            selectedConversationIDs.insert(conversation.id)
                        }
                    }
                    .accessibilityAction(named: L("history.rename")) {
                        renameText = conversation.name
                        conversationToRename = conversation
                    }
                    .accessibilityActions {
                        if !model.isCallActive {
                            Button(L("history.continue")) {
                                Task { await model.startConversation(continuing: conversation) }
                            }
                        }
                    }
                    .accessibilityAction(named: conversation.favorite
                        ? L("history.favorite_remove")
                        : L("history.favorite_add")) {
                        Task { await model.toggleFavorite(conversation.id) }
                    }
                    .accessibilityActions {
                        if model.canDeleteConversation(conversation.id) {
                            Button(L("history.delete")) { conversationToDelete = conversation }
                        }
                    }
                }
            }
        }
        .navigationTitle(favoritesOnly
            ? L("home.favorites")
            : L("home.history"))
        .toolbar {
            if !selectedConversationIDs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(L("history.selected_menu")) {
                        showsSelectedActions = true
                    }
                }
            }
        }
        .confirmationDialog(L("history.selected_menu"), isPresented: $showsSelectedActions) {
            Button(allSelectedAreFavorites
                ? L("history.favorite_remove_selected")
                : L("history.favorite_add_selected")) {
                let ids = selectedConversationIDs
                let newFavoriteValue = !allSelectedAreFavorites
                selectedConversationIDs.removeAll()
                Task { await model.setFavorite(ids, favorite: newFavoriteValue) }
            }
            Button(L("history.delete_selected"), role: .destructive) {
                showsSelectedDeleteConfirmation = true
            }
            .disabled(!selectedConversationIDs.allSatisfy { model.canDeleteConversation($0) })
            Button(L("history.clear_selection")) {
                selectedConversationIDs.removeAll()
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            L("history.delete_question"),
            isPresented: Binding(
                get: { conversationToDelete != nil },
                set: { if !$0 { conversationToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L("history.delete_confirm"), role: .destructive) {
                guard let id = conversationToDelete?.id else { return }
                let focusID = focusTarget(afterDeleting: id)
                conversationToDelete = nil
                Task {
                    await model.deleteConversation(id)
                    await moveAccessibilityFocus(to: focusID)
                }
            }
            Button(L("common.cancel"), role: .cancel) {
                conversationToDelete = nil
            }
        }
        .confirmationDialog(
            L("history.delete_selected_question"),
            isPresented: $showsSelectedDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(L("history.delete_selected"), role: .destructive) {
                let ids = selectedConversationIDs
                let focusID = displayedConversations.first { !ids.contains($0.id) }?.id
                selectedConversationIDs.removeAll()
                Task {
                    await model.deleteConversations(ids)
                    await moveAccessibilityFocus(to: focusID)
                }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .alert(
            L("history.rename"),
            isPresented: Binding(
                get: { conversationToRename != nil },
                set: { if !$0 { conversationToRename = nil } }
            )
        ) {
            TextField(L("history.rename_field"), text: $renameText)
            Button(L("common.save")) {
                guard let id = conversationToRename?.id else { return }
                conversationToRename = nil
                Task { await model.renameConversation(id, name: renameText) }
            }
            Button(L("common.cancel"), role: .cancel) {
                conversationToRename = nil
            }
        }
    }

    private func focusTarget(afterDeleting id: UUID) -> UUID? {
        guard let index = displayedConversations.firstIndex(where: { $0.id == id }) else {
            return displayedConversations.first?.id
        }
        let remaining = displayedConversations.filter { $0.id != id }
        guard !remaining.isEmpty else { return nil }
        return remaining[min(index, remaining.count - 1)].id
    }

    @MainActor
    private func moveAccessibilityFocus(to conversationID: UUID?) async {
        await Task.yield()
        if let conversationID {
            focusedConversationID = conversationID
        } else {
            isEmptyStateFocused = true
        }
    }
}

private struct TranscriptView: View {
    @EnvironmentObject private var model: AppModel
    let conversation: Conversation

    var body: some View {
        List(conversation.transcript) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.gemini ? L("speaker.gemini") : L("speaker.user"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.text)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.gemini ? L("speaker.gemini") : L("speaker.user"))
            .accessibilityValue(entry.text)
        }
        .navigationTitle(conversation.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(
                    item: conversationShareText(conversation),
                    subject: Text(conversation.name)
                ) {
                    Label(L("history.share"), systemImage: "square.and.arrow.up")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.isCallActive {
                HStack {
                    Spacer()
                    Button {
                        Task { await model.startConversation(continuing: conversation) }
                    } label: {
                        Label(L("history.continue"), systemImage: "arrow.forward.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
    }
}

private func conversationShareText(_ conversation: Conversation) -> String {
    conversation.transcript.map { entry in
        "\(entry.gemini ? L("speaker.gemini") : L("speaker.user")): \(entry.text)"
    }.joined(separator: "\n\n")
}

private struct SettingsView: View {
    #if os(iOS)
    @AccessibilityFocusState private var glassesFocused: Bool
    @State private var returningFromGlasses = false
    #endif
    @EnvironmentObject private var model: AppModel
    @State private var confirmation = ""
    @State private var draft = AppSettings()
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportedDocument: ProactiviewArchiveDocument?
    @State private var includeAPIKeyInExport = false
    @State private var showsLanguagePicker = false
    @State private var showsShakeSensitivityPicker = false
    @State private var showsCaptureAlbumPicker = false
    @State private var localizationRevision = 0
    @State private var didLoadDraft = false


    var body: some View {
        Form {
            NavigationLink(L("settings.model_configuration")) {
                ModelSettingsView(draft: Binding(get: { draft }, set: {
                    draft = $0
                    model.stageSettings($0)
                }))
            }
            #if os(iOS)
            if RayBan.configured {
                NavigationLink(L("rayban.title")) {
                    RayBanSettings().onAppear { returningFromGlasses = true }
                }
                .accessibilityFocused($glassesFocused)
            }
            #endif

            Section(L("settings.conversation_section")) {
                Button {
                    showsLanguagePicker = true
                } label: {
                    Text("\(L("settings.language")): \(languageName(draft.languageCode))")
                }

                Toggle(L("save_history"), isOn: $draft.saveHistory)
                Toggle(L("settings.echo_protection"), isOn: $draft.echoProtection)
                Text(L("settings.echo_protection_info"))
                    .font(.footnote)

            }

            Section(L("settings.call_controls")) {
                Toggle(L("settings.show_call_tabs"), isOn: $draft.showTabsDuringCall)
                Text(L("settings.show_call_tabs_info"))
                    .font(.footnote)
                Toggle(L("settings.call_controls_linked"), isOn: $draft.callControlListsLinked)
                if draft.callControlListsLinked {
                    NavigationLink(L("settings.call_controls_edit")) {
                        CallControlCommandsEditor(
                            commands: $draft.callControlMenuCommands,
                            preparedMessage: $draft.callControlPreparedMessage
                        )
                    }
                } else {
                    NavigationLink(L("settings.call_actions_edit")) {
                        CallControlCommandsEditor(
                            commands: $draft.callControlActionCommands,
                            preparedMessage: $draft.callControlPreparedMessage
                        )
                    }
                    NavigationLink(L("settings.call_menu_edit")) {
                        CallControlCommandsEditor(
                            commands: $draft.callControlMenuCommands,
                            preparedMessage: $draft.callControlPreparedMessage
                        )
                    }
                }
            }

            Section(L("settings.gestures_section")) {
#if os(iOS)
                Toggle(L("settings.shake_enabled"), isOn: $draft.shakeEnabled)
                Button {
                    showsShakeSensitivityPicker = true
                } label: {
                    Text("\(L("settings.shake_sensitivity")): \(shakeSensitivityName)")
                }
                .disabled(!draft.shakeEnabled)
                NavigationLink(L("settings.quick_start")) {
                    QuickStartSettingsView()
                }
                callShortcutSettings(slot: .first, action: $draft.firstCallShortcut, message: $draft.firstCallShortcutMessage)
                callShortcutSettings(slot: .second, action: $draft.secondCallShortcut, message: $draft.secondCallShortcutMessage)
#else
                Text(L("settings.shortcuts_info"))
                    .font(.footnote)
                Toggle("\(L("settings.shortcut_microphone_global")), Control+Shift+M", isOn: $draft.globalMicrophoneShortcut)
                Toggle("\(L("settings.shortcut_camera_global")), Control+Shift+O", isOn: $draft.globalCameraShortcut)
                Toggle("\(L("settings.shortcut_photo_global")), Control+Shift+P", isOn: $draft.globalPhotoShortcut)
                Toggle("\(L("settings.shortcut_screen_global")), Control+Shift+S", isOn: $draft.globalScreenShortcut)
                Toggle("\(L("settings.shortcut_disable_media_global")), Control+Shift+A", isOn: $draft.globalDisableMediaShortcut)
                Toggle("\(L("settings.shortcut_hangup_global")), Control+Shift+H", isOn: $draft.globalHangUpShortcut)
#endif
            }

            Section {
                Toggle(L("settings.capture_friendly_names"), isOn: $draft.friendlyCaptureNames)
                Toggle(L("settings.capture_date_name"), isOn: $draft.captureNameDateTime)
#if os(iOS)
                Button {
                    showsCaptureAlbumPicker = true
                } label: {
                    Text(String(
                        format: L("settings.capture_path"),
                        draft.captureAlbumName ?? L("settings.capture_default_name")
                    ))
                }
                .accessibilityHint(L("settings.capture_change"))
                if draft.captureAlbumIdentifier != nil {
                    Button(L("settings.capture_default")) {
                        draft.captureAlbumIdentifier = nil
                        draft.captureAlbumName = nil
                    }
                }
#endif
            }

            Section(L("settings.data_section")) {
                if !confirmation.isEmpty { Text(confirmation) }
                Button(L("settings.import")) {
                    showsImporter = true
                }

                Button(L("settings.export")) {
                    do {
                        exportedDocument = try model.exportArchive(includeAPIKey: includeAPIKeyInExport)
                        showsExporter = true
                    } catch {
                        model.presentedError = error.localizedDescription
                    }
                }

                Toggle(L("settings.export_api_key"), isOn: $includeAPIKeyInExport)
                Text(L(includeAPIKeyInExport
                    ? "settings.export_api_key_warning"
                    : "settings.export_api_key_safe"))
                    .font(.footnote)
            }

        }
        #if os(iOS)
        .toggleStyle(.switch)
        #endif
        .id(localizationRevision)
        .navigationTitle("")
        .background {
#if os(iOS)
            BackButtonTitleConfigurator(title: L("home.settings"))
                .frame(width: 0, height: 0)
#endif
        }
        #if os(iOS)
        .onAppear {
            if returningFromGlasses {
                returningFromGlasses = false
                glassesFocused = true
            }
        }
        #endif
        .task {
            guard !didLoadDraft else { return }
            didLoadDraft = true
            draft = model.settings
        }
        .onChange(of: draft) { _, newValue in
            if didLoadDraft { model.stageSettings(newValue) }
        }
        .onChange(of: draft.languageCode) { oldLanguage, newLanguage in
            AppLocalization.setLanguage(newLanguage)
            localizationRevision += 1
            // Wczytanie ustawień z innym językiem niż systemowy nie jest
            // wyborem nowego języka i nie powinno zerować zapisanego głosu.
            guard draft != model.settings else { return }
            if draft.systemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.systemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            if draft.openAiSystemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.openAiSystemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            if draft.liveSystemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.liveSystemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            if draft.duplexSystemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.duplexSystemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            draft.voiceName = ""
        }
        .onDisappear {
            model.flushSettings()
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                Task {
                    guard await model.importArchive(data) else { return }
                    draft = model.settings
                    confirmation = L("settings.imported")
                }
            } catch {
                model.presentedError = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $showsExporter,
            document: exportedDocument,
            contentType: .json,
            defaultFilename: "proactiview-backup"
        ) { result in
            if case let .failure(error) = result {
                model.presentedError = error.localizedDescription
            } else {
                confirmation = L("settings.exported")
            }
            exportedDocument = nil
        }
        .sheet(isPresented: $showsLanguagePicker) {
            LanguagePickerView(selection: $draft.languageCode)
        }
        .sheet(isPresented: $showsShakeSensitivityPicker) {
            ShakeSensitivityPickerView(selection: $draft.shakeSensitivity)
        }
#if os(iOS)
        .sheet(isPresented: $showsCaptureAlbumPicker) {
            CaptureAlbumPickerView(
                identifier: $draft.captureAlbumIdentifier,
                name: $draft.captureAlbumName
            )
        }
#endif
    }

    private var shakeSensitivityName: String {
        switch draft.shakeSensitivity {
        case 0: L("settings.sensitivity_low")
        case 2: L("settings.sensitivity_high")
        default: L("settings.sensitivity_standard")
        }
    }

    private func languageName(_ code: String) -> String {
        let locale = Locale(identifier: AppLocalization.languageCode)
        let identifier = code == "pt" ? "pt-BR" : code
        return locale.localizedString(forIdentifier: identifier)?.capitalized(with: locale) ?? identifier
    }

    #if os(iOS)
    @ViewBuilder
    private func callShortcutSettings(slot: IOSCallShortcutSlot, action: Binding<IOSCallShortcutAction>,
                                      message: Binding<String>) -> some View {
        Picker(L(slot.titleKey), selection: action) {
            ForEach(IOSCallShortcutAction.allCases, id: \.self) { value in
                Text(L(value.titleKey)).tag(value)
            }
        }
        .pickerStyle(.navigationLink)
        if action.wrappedValue == .message {
            TextField(L("call.send_shortcut_message"), text: Binding(get: { message.wrappedValue }, set: {
                message.wrappedValue = String(decoding: $0.utf16.prefix(4000), as: UTF16.self)
            }), axis: .vertical)
                .lineLimit(1...4)
        }
    }
    #endif
}

#if os(iOS)
private struct CaptureAlbumPickerView: View {
    private struct Album: Identifiable {
        let id: String
        let name: String
    }

    @Environment(\.dismiss) private var dismiss
    @Binding var identifier: String?
    @Binding var name: String?
    @State private var albums: [Album] = []
    @State private var denied = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    identifier = nil
                    name = nil
                    dismiss()
                } label: {
                    albumRow(name: L("settings.capture_default_name"), selected: identifier == nil)
                }
                ForEach(albums) { album in
                    Button {
                        identifier = album.id
                        name = album.name
                        dismiss()
                    } label: {
                        albumRow(name: album.name, selected: identifier == album.id)
                    }
                }
                if denied {
                    Text(L("call.photo_permission"))
                }
            }
            .navigationTitle(L("settings.capture_change"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.back")) { dismiss() }
                }
            }
            .task { await loadAlbums() }
        }
    }

    private func albumRow(name: String, selected: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            if selected {
                Image(systemName: "checkmark").accessibilityHidden(true)
            }
        }
        .accessibilityValue(selected ? L("settings.voice_selected") : "")
    }

    private func loadAlbums() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            denied = true
            return
        }
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var loaded: [Album] = []
        result.enumerateObjects { album, _, _ in
            guard let title = album.localizedTitle, !title.isEmpty else { return }
            loaded.append(Album(id: album.localIdentifier, name: title))
        }
        albums = loaded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
#endif

#if os(iOS)
private struct QuickStartSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            Section {
                Text(String(format: L("settings.quick_start_intro"), L("home.start")))
                ForEach(IOSCallShortcutSlot.allCases, id: \.self) { slot in
                    let name = L(slot.titleKey)
                    let action = L(slot.action(in: model.settings).titleKey)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.headline)
                        Text(action)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(name))
                    .accessibilityValue(Text(action))
                }
                ShortcutsLink()
                    .accessibilityLabel(Text(L("settings.open_shortcuts")))
            }
            if UIDevice.current.userInterfaceIdiom == .phone {
                Section(L("settings.quick_start_back_tap")) {
                    let steps = L("settings.quick_start_back_tap_info").components(separatedBy: "\n")
                    ForEach(steps.indices, id: \.self) { index in
                        Text("\(index + 1). \(steps[index])")
                    }
                }
            }
            Section(L("settings.quick_start_widget")) {
                Text(L("settings.quick_start_widget_info"))
            }
        }
        .navigationTitle(L("settings.quick_start"))
        .onAppear { model.flushSettings() }
    }
}
#endif

private struct CallControlCommandsEditor: View {
    @Binding var commands: [CallControlCommand]
    @Binding var preparedMessage: String
    @State private var editedCommand: CallControlCommand?
    @State private var showsAddCommands = false

    var body: some View {
        List {
            ForEach(commands) { command in
                Button(command.title) { editedCommand = command }
            }
            Button(L("settings.call_command_add")) { showsAddCommands = true }
            if commands.contains(.preparedMessage) {
                TextField(L("call.prepared_message"), text: $preparedMessage, axis: .vertical)
                    .lineLimit(1...4)
            }
        }
        .navigationTitle(L("settings.call_controls_edit"))
        .confirmationDialog(
            editedCommand?.title ?? L("settings.call_command_edit"),
            isPresented: Binding(get: { editedCommand != nil }, set: { if !$0 { editedCommand = nil } })
        ) {
            if let command = editedCommand, let index = commands.firstIndex(of: command) {
                Button(L("settings.call_command_remove"), role: .destructive) { commands.remove(at: index) }
                Button(L("settings.call_command_up")) { commands.swapAt(index, index - 1) }
                    .disabled(index == commands.startIndex)
                Button(L("settings.call_command_down")) { commands.swapAt(index, index + 1) }
                    .disabled(index == commands.index(before: commands.endIndex))
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("settings.call_command_add"), isPresented: $showsAddCommands) {
            ForEach(availableCommands) { command in
                Button(command.title) { commands.append(command) }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
    }

    private var availableCommands: [CallControlCommand] {
        CallControlCommand.platformCommands.filter { !commands.contains($0) }
    }
}

private extension CallControlCommand {
    var title: String {
        switch self {
        case .microphone: L("call.toggle_microphone")
        case .camera: L("call.toggle_camera")
        case .lens: L("call.camera_switch")
        case .transcript: L("call.transcript_show")
        case .end: L("call.end")
        case .photo: L("call.photo")
        case .flashlight: L("call.toggle_light")
        case .screen: L("call.screen_toggle")
        case .message: L("call.message_open")
        case .preparedMessage: L("call.prepared_message_send")
        case .model: L("switch_model")
        case .echoProtection: L("call.echo_toggle")
        }
    }
}

private struct ModelSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var draft: AppSettings
    @State private var geminiKey = ""
    @State private var openAiKey = ""
    @State private var duplexKey = ""
    @State private var deletingDuplex = false
    @State private var liveKey = ""
    @State private var deletingLive = false
    @State private var deletingOpenAi: Bool?
    @State private var didLoadKeys = false
    @State private var showsGeminiVoicePicker = false
    @State private var showsOpenAiVoicePicker = false
    @State private var showsDuplexVoicePicker = false
    @State private var showsLiveVoicePicker = false
    @State private var selectedSettingsProvider = "gemini"

    var body: some View {
        Form {
            NavigationLink(L("model_order")) { ModelOrderView(draft: $draft) }
#if os(macOS)
            Picker(L("settings.model_configuration"), selection: $selectedSettingsProvider) {
                Text("Gemini").tag("gemini")
                Text("OpenAI").tag("openai")
                Text("Gemini Live Duplex 1").tag("duplex")
                Text("Gemini Live 1").tag("live")
            }
            .pickerStyle(.segmented)
            if selectedSettingsProvider == "duplex" { duplexSettings }
            else if selectedSettingsProvider == "live" { liveSettings }
            else if selectedSettingsProvider == "openai" { openAiSettings }
            else { geminiSettings }
#else
            geminiSettings
            openAiSettings
            duplexSettings
            liveSettings
#endif
        }
#if os(iOS)
        .toggleStyle(.switch)
#endif
        .navigationTitle(L("settings.model_configuration"))
        .onAppear {
            guard !didLoadKeys else { return }
            geminiKey = (try? model.keyStore.read()) ?? ""
            openAiKey = (try? model.openAiKeyStore.read()) ?? ""
            duplexKey = (try? model.duplexKeyStore.read()) ?? ""
            liveKey = (try? model.liveKeyStore.read()) ?? ""
            selectedSettingsProvider = draft.liveProvider
            didLoadKeys = true
        }
        .onDisappear {
            saveKey(openAi: false)
            saveKey(openAi: true)
            saveDuplexKey()
            saveLiveKey()
        }
        .confirmationDialog(L("settings.delete_key") + " · Gemini Live 1", isPresented: $deletingLive) {
            Button(L("settings.delete_key"), role: .destructive) {
                do {
                    try model.liveKeyStore.delete()
                    liveKey = ""
                    model.refreshKeys()
                } catch { model.presentedError = error.localizedDescription }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("settings.delete_key") + " · Gemini Live Duplex 1", isPresented: $deletingDuplex) {
            Button(L("settings.delete_key"), role: .destructive) {
                do {
                    try model.duplexKeyStore.delete()
                    duplexKey = ""
                    model.refreshKeys()
                } catch { model.presentedError = error.localizedDescription }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .confirmationDialog(deleteKeyLabel, isPresented: Binding(
            get: { deletingOpenAi != nil },
            set: { if !$0 { deletingOpenAi = nil } }
        ), titleVisibility: .visible) {
            Button(deleteKeyLabel, role: .destructive) {
                guard let openAi = deletingOpenAi else { return }
                do {
                    try (openAi ? model.openAiKeyStore : model.keyStore).delete()
                    if openAi { openAiKey = "" } else { geminiKey = "" }
                    model.refreshKeys()
                } catch { model.presentedError = error.localizedDescription }
            }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $showsGeminiVoicePicker) {
            VoicePickerView(selection: $draft.voiceName, useOpenAi: false, apiKey: normalKey(geminiKey))
                .environmentObject(model)
        }
        .sheet(isPresented: $showsLiveVoicePicker) {
            VoicePickerView(selection: $draft.liveVoice, useOpenAi: false, apiKey: normalKey(liveKey))
                .environmentObject(model)
        }
        .sheet(isPresented: $showsDuplexVoicePicker) {
            VoicePickerView(selection: $draft.duplexVoice, useOpenAi: false, apiKey: normalKey(duplexKey))
                .environmentObject(model)
        }
        .sheet(isPresented: $showsOpenAiVoicePicker) {
            VoicePickerView(selection: $draft.openAiVoice, useOpenAi: true, apiKey: normalKey(openAiKey))
                .environmentObject(model)
        }
    }

    private var liveSettings: some View {
        Section("Gemini Live 1") {
            Toggle(L("duplex_shared"), isOn: $draft.liveUseGemini)
            if !draft.liveUseGemini {
                ProviderKeyField(title: L("settings.api_key") + " (Gemini Live 1)", key: $liveKey, openAi: false, live: true,
                                 didPaste: saveLiveKey, removeKey: { deletingLive = true })
                Button("\(L("settings.voice")) Gemini Live 1: \(draft.liveVoice.isEmpty ? L("settings.voice_auto") : draft.liveVoice)") {
                    Task {
                        await model.loadAssistantVoices(languageCode: draft.languageCode, draftKey: normalKey(liveKey))
                        showsLiveVoicePicker = true
                    }
                }
                Toggle(L("settings.allow_google_search"), isOn: $draft.allowLiveSearch)
                systemInstruction($draft.liveSystemInstruction, provider: "Gemini Live 1")
            }
        }
    }

    private func saveLiveKey() {
        let key = normalKey(liveKey)
        guard !key.isEmpty else { return }
        guard validKey(key) else { model.presentedError = L("settings.key_invalid"); return }
        do {
            if try model.liveKeyStore.read() != key { try model.liveKeyStore.save(key) }
            model.refreshKeys()
        } catch { model.presentedError = error.localizedDescription }
    }

    private var duplexSettings: some View {
        Section(DuplexProtocol.name) {
            Toggle(L("duplex_shared"), isOn: $draft.duplexUseGemini)
            if !draft.duplexUseGemini {
                ProviderKeyField(title: L("settings.api_key") + " (Gemini Live Duplex 1)", key: $duplexKey, openAi: false, duplex: true,
                                 didPaste: saveDuplexKey, removeKey: { deletingDuplex = true })
                Button("\(L("settings.voice")) Gemini Live Duplex 1: \(draft.duplexVoice.isEmpty ? L("settings.voice_auto") : draft.duplexVoice)") {
                    Task {
                        await model.loadAssistantVoices(languageCode: draft.languageCode, draftKey: normalKey(duplexKey))
                        showsDuplexVoicePicker = true
                    }
                }
                Toggle(L("settings.allow_google_search"), isOn: $draft.allowDuplexSearch)
                systemInstruction($draft.duplexSystemInstruction, provider: "Gemini Live Duplex 1")
            }
        }
    }

    private func saveDuplexKey() {
        let key = normalKey(duplexKey)
        guard !key.isEmpty else { return }
        guard validKey(key) else { model.presentedError = L("settings.key_invalid"); return }
        do {
            if try model.duplexKeyStore.read() != key { try model.duplexKeyStore.save(key) }
            model.refreshKeys()
        } catch { model.presentedError = error.localizedDescription }
    }

    private var geminiSettings: some View {
        Section("Gemini") {
            ProviderKeyField(title: L("settings.api_key") + " (Gemini)", key: $geminiKey, openAi: false,
                             didPaste: { saveKey(openAi: false) }, removeKey: { deletingOpenAi = false })
            voiceButton(openAi: false)
            if model.isLoadingVoices { ProgressView(L("settings.voice_catalog_loading")) }
            Toggle(L("settings.allow_google_search"), isOn: $draft.allowGoogleSearch)
            Text(L("settings.allow_google_search_info")).font(.footnote)
            systemInstruction($draft.systemInstruction, provider: "Gemini")
        }
    }

    private var openAiSettings: some View {
        Section("OpenAI") {
            ProviderKeyField(title: L("openai_api_key") + " (OpenAI)", key: $openAiKey, openAi: true,
                             didPaste: { saveKey(openAi: true) }, removeKey: { deletingOpenAi = true })
            voiceButton(openAi: true)
            Toggle(L("allow_openai_search"), isOn: $draft.allowOpenAiSearch)
            systemInstruction($draft.openAiSystemInstruction, provider: "OpenAI")
        }
    }

    private var deleteKeyLabel: String {
        "\(L("settings.delete_key")) · \(deletingOpenAi == true ? "OpenAI" : "Gemini")"
    }

    @ViewBuilder
    private func voiceButton(openAi: Bool) -> some View {
        let provider = openAi ? "OpenAI" : "Gemini"
        let selected = openAi
            ? draft.openAiVoice.capitalized
            : (draft.voiceName.isEmpty ? L("settings.voice_auto") : draft.voiceName)
        Button {
            Task {
                await model.loadAssistantVoices(languageCode: draft.languageCode, useOpenAi: openAi)
                if openAi { showsOpenAiVoicePicker = true }
                else { showsGeminiVoicePicker = true }
            }
        } label: {
            Text("\(L("settings.voice")) \(provider): \(selected)")
        }
        .disabled(!openAi && model.isLoadingVoices)
    }

    private func systemInstruction(_ instruction: Binding<String>, provider: String) -> some View {
        let label = String(format: L("settings.provider_instruction"), provider)
        let defaultInstruction = AppSettings.defaultSystemInstruction(for: draft.languageCode)
        return VStack(alignment: .leading, spacing: 8) {
            Text(label).accessibilityHidden(true)
            TextEditor(text: instruction)
                .frame(minHeight: 120)
                .accessibilityLabel(label)
            if instruction.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) != defaultInstruction {
                Button(String(format: L("settings.provider_reset_instruction"), provider)) {
                    instruction.wrappedValue = defaultInstruction
                }
            }
        }
    }

    private func saveKey(openAi: Bool) {
        let key = normalKey(openAi ? openAiKey : geminiKey)
        guard !key.isEmpty else { return }
        guard validKey(key) else { model.presentedError = L("settings.key_invalid"); return }
        do {
            let store = openAi ? model.openAiKeyStore : model.keyStore
            if try store.read() != key { try store.save(key) }
            if openAi { openAiKey = key } else { geminiKey = key }
            model.refreshKeys()
        } catch { model.presentedError = error.localizedDescription }
    }
}

private struct ModelOrderView: View {
    @Binding var draft: AppSettings
    @State private var selected = 0
    @State private var showingActions = false

    var body: some View {
        List {
            Text(L("order_info"))
            ForEach(draft.modelOrder, id: \.self) { id in
                Button(AppSettings.modelName(id)) {
                    selected = draft.modelOrder.firstIndex(of: id) ?? 0
                    showingActions = true
                }
                .accessibilityActions {
                    if id != draft.modelOrder.first {
                        Button(L("move_up")) { move(-1, id: id) }
                    }
                    if id != draft.modelOrder.last {
                        Button(L("move_down")) { move(1, id: id) }
                    }
                }
            }
        }
        .navigationTitle(L("model_order"))
        .confirmationDialog(AppSettings.modelName(draft.modelOrder[selected]), isPresented: $showingActions, titleVisibility: .visible) {
            Button(L("move_up")) { move(-1) }.disabled(selected == 0)
            Button(L("move_down")) { move(1) }.disabled(selected == draft.modelOrder.count - 1)
            Button(L("common.cancel"), role: .cancel) {}
        }
    }

    private func move(_ step: Int, id: String? = nil) {
        if let id {
            guard let index = draft.modelOrder.firstIndex(of: id) else { return }
            selected = index
        }
        let target = selected + step
        guard draft.modelOrder.indices.contains(target) else { return }
        var reordered = draft
        reordered.modelOrder.swapAt(selected, target)
        reordered.liveProvider = reordered.modelOrder[0]
        draft = reordered
    }
}

private struct LanguagePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String

    var body: some View {
        NavigationStack {
            List(AppSettings.supportedLanguageCodes, id: \.self) { code in
                Button {
                    selection = code
                    dismiss()
                } label: {
                    HStack {
                        Text(languageName(code))
                        Spacer()
                        if code == selection {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityValue(code == selection ? L("settings.voice_selected") : "")
            }
            .navigationTitle(L("settings.language"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.back")) { dismiss() }
                }
            }
        }
    }

    private func languageName(_ code: String) -> String {
        let locale = Locale(identifier: AppLocalization.languageCode)
        let identifier = code == "pt" ? "pt-BR" : code
        return locale.localizedString(forIdentifier: identifier)?.capitalized(with: locale) ?? identifier
    }
}

private struct ShakeSensitivityPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: Int

    var body: some View {
        NavigationStack {
            List {
                ForEach(0..<3, id: \.self) { value in
                    Button {
                        selection = value
                        dismiss()
                    } label: {
                        HStack {
                            Text(sensitivityName(value))
                            Spacer()
                            if selection == value {
                                Image(systemName: "checkmark")
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityValue(selection == value
                        ? L("settings.voice_selected")
                        : "")
                }
            }
            .navigationTitle(L("settings.shake_sensitivity"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.back")) { dismiss() }
                }
            }
        }
    }

    private func sensitivityName(_ value: Int) -> String {
        switch value {
        case 0: L("settings.sensitivity_low")
        case 2: L("settings.sensitivity_high")
        default: L("settings.sensitivity_standard")
        }
    }
}

private struct TabCallAction: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.canToggleInTab {
            Button(L(model.isMediaSuspended || model.isShakePaused ? "call.resume" : "call.pause")) {
                Task { await model.handleShakeGesture() }
            }
        }
    }
}

private struct VoicePickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String
    let useOpenAi: Bool
    let apiKey: String
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if model.previewingVoiceID != nil {
                    ProgressView(L("settings.voice_preview_progress"))
                }
                let choices = model.assistantVoices
                ForEach(choices) { voice in
                    Button {
                        if model.canToggleInTab && !model.isMediaSuspended && !model.isShakePaused {
                            model.setInterruption(.otherTab, active: true)
                        }
                        selection = voice.id
                        previewTask?.cancel()
                        model.stopVoicePreview()
                        previewTask = Task {
                            await model.previewAssistantVoice(id: voice.id, useOpenAi: useOpenAi, draftKey: apiKey)
                        }
                    } label: {
                        HStack {
                            Text(voice.id.isEmpty ? L("settings.voice_auto") : voice.name)
                            Spacer()
                            if selection == voice.id {
                                Image(systemName: "checkmark")
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityValue(selection == voice.id
                        ? L("settings.voice_selected")
                        : "")
                    .accessibilityHint(L("settings.voice_choice_hint"))
                    .accessibilityActions { TabCallAction() }
                }
            }
            .navigationTitle(L("settings.voice"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.back")) { dismiss() }
                }
                if model.previewingVoiceID != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("settings.voice_preview_stop")) {
                            previewTask?.cancel()
                            model.stopVoicePreview()
                        }
                    }
                }
            }
        }
        .onDisappear {
            previewTask?.cancel()
            model.stopVoicePreview()
        }
    }
}

#if os(iOS)
private struct BackButtonTitleConfigurator: UIViewControllerRepresentable {
    let title: String

    final class Coordinator {
        weak var previousController: UIViewController?
        var originalTitle: String?
        var originalDisplayMode: UINavigationItem.BackButtonDisplayMode = .default
        var appliedTitle: String?

        func restore() {
            guard let previousController,
                  previousController.navigationItem.backButtonTitle == appliedTitle else { return }
            previousController.navigationItem.backButtonTitle = originalTitle
            previousController.navigationItem.backButtonDisplayMode = originalDisplayMode
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        DispatchQueue.main.async {
            guard let navigationController = controller.navigationController,
                  navigationController.viewControllers.count >= 2 else { return }
            let previousController = navigationController.viewControllers[
                navigationController.viewControllers.count - 2
            ]
            if context.coordinator.previousController !== previousController {
                context.coordinator.restore()
                context.coordinator.previousController = previousController
                context.coordinator.originalTitle = previousController.navigationItem.backButtonTitle
                context.coordinator.originalDisplayMode = previousController.navigationItem.backButtonDisplayMode
            }
            context.coordinator.appliedTitle = title
            previousController.navigationItem.backButtonTitle = title
            previousController.navigationItem.backButtonDisplayMode = .default
        }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.restore()
    }
}
#endif
