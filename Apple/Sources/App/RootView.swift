import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("app.name"))
                            .font(.largeTitle.bold())
                        Text(L("home.subtitle"))
                            .font(.title2.bold())
                        Text(L("home.description"))
                            .foregroundStyle(.primary)
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(L("app.name")). " +
                        "\(L("home.subtitle")). " +
                        L("home.description")
                    )
                    .accessibilityAddTraits(.isHeader)

                    if let notice = model.homeNotice, !notice.isEmpty {
                        Text(notice)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(notice)
                    }

                    NavigationLink {
                        CallView(startsAutomatically: true)
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.start"),
                            systemImage: "waveform"
                        )
                    }
                    .accessibilityHint("Otwiera ekran rozmowy i prosi o wymagane uprawnienia dopiero po rozpoczęciu połączenia.")

                    NavigationLink {
                        HistoryView(favoritesOnly: false)
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.history"),
                            systemImage: "clock"
                        )
                    }

                    NavigationLink {
                        HistoryView(favoritesOnly: true)
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.favorites"),
                            systemImage: "star"
                        )
                    }

                    NavigationLink {
                        SettingsView()
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.settings"),
                            systemImage: "gear"
                        )
                    }
                }
            }
            .navigationTitle("")
            .alert(L("common.error"), isPresented: Binding(
                get: { model.presentedError != nil },
                set: { if !$0 { model.presentedError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.presentedError ?? "")
            }
        }
    }
}

private struct HomeNavigationLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Text(title)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
    }
}

private struct CallView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let startsAutomatically: Bool
    let conversationToContinue: Conversation?
    @State private var didAttemptAutomaticStart = false
#if os(iOS)
    @State private var shakeDetector = ShakeDetector()
#elseif os(macOS)
    @State private var shortcutMonitor = MacCallShortcutMonitor()
#endif

    init(startsAutomatically: Bool, continuing conversation: Conversation? = nil) {
        self.startsAutomatically = startsAutomatically
        self.conversationToContinue = conversation
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(model.callState.accessibilityDescription)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if model.callState == .idle || model.callState == .ended || isFailure {
                Button(L("call.start")) {
                    Task { await model.startConversation() }
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                .accessibilityHint(L("call.start_hint"))
            } else {
                Button(L("call.end"), role: .destructive) {
                    Task { await model.endConversation() }
                }
                .frame(minHeight: 44)
                .keyboardShortcut(.cancelAction)
            }

            if isActive {
                controls
            }

            if model.isTranscriptVisible {
                if model.liveTranscript.isEmpty {
                    ContentUnavailableView(L("call.transcript_empty"), systemImage: "captions.bubble")
                } else {
                    List(model.liveTranscript) { entry in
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
        .padding()
        .navigationTitle(L("call.title"))
        .task {
            guard startsAutomatically, !didAttemptAutomaticStart else { return }
            didAttemptAutomaticStart = true
            await model.startConversation(continuing: conversationToContinue)
        }
        .onChange(of: model.callState) { _, state in
            switch state {
            case .ended, .failed:
                dismiss()
            default:
                break
            }
        }
#if os(iOS)
        .onAppear { configureShakeDetector() }
        .onDisappear { shakeDetector.stop() }
        .onChange(of: model.settings.shakeEnabled) { _, _ in configureShakeDetector() }
        .onChange(of: model.settings.shakeSensitivity) { _, _ in configureShakeDetector() }
#elseif os(macOS)
        .onAppear { configureMacShortcuts() }
        .onDisappear { shortcutMonitor.stop() }
        .onChange(of: model.settings) { _, _ in configureMacShortcuts() }
#endif
    }

#if os(iOS)
    private func configureShakeDetector() {
        guard model.settings.shakeEnabled else {
            shakeDetector.stop()
            return
        }
        shakeDetector.start(sensitivity: model.settings.shakeSensitivity) {
            guard isActive else { return }
            Task { await model.handleShakeGesture() }
        }
    }
#endif

#if os(macOS)
    private func configureMacShortcuts() {
        shortcutMonitor.start(settings: model.settings) { action in
            guard isActive else { return }
            switch action {
            case .microphone: model.toggleMicrophone()
            case .camera: model.toggleCamera()
            case .photo: Task { await model.takePhoto() }
            case .screen: Task { await model.toggleScreenSharing() }
            case .hangUp: Task { await model.endConversation() }
            }
        }
    }
#endif

    private var isFailure: Bool {
        if case .failed = model.callState { return true }
        return false
    }

    private var isActive: Bool {
        model.callState == .connecting || model.callState == .connected || model.callState == .reconnecting
    }

    private var controls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
            Button {
                model.toggleMicrophone()
            } label: {
                Label(
                    model.isMicrophoneEnabled
                        ? L("call.microphone_mute")
                        : L("call.microphone_enable"),
                    systemImage: model.isMicrophoneEnabled ? "mic.fill" : "mic.slash.fill"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityLabel(L("call.microphone"))
            .accessibilityValue(model.isMicrophoneEnabled
                ? L("common.enabled")
                : L("common.disabled"))
            .accessibilityHint(model.isMicrophoneEnabled
                ? L("call.microphone_disable_hint")
                : L("call.microphone_enable_hint"))

            Button {
                model.toggleCamera()
            } label: {
                Label(
                    model.isCameraEnabled
                        ? L("call.camera_disable")
                        : L("call.camera_enable"),
                    systemImage: model.isCameraEnabled ? "video.fill" : "video.slash.fill"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityLabel(L("call.camera"))
            .accessibilityValue(model.isCameraRequestedEnabled
                ? L("common.enabled_feminine")
                : L("common.disabled_feminine"))
            .accessibilityHint(model.isCameraRequestedEnabled
                ? L("call.camera_disable_hint")
                : L("call.camera_enable_hint"))

            Button {
                Task { await model.switchCamera() }
            } label: {
                Label(L("call.camera_switch"), systemImage: "camera.rotate")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!model.isCameraEnabled)
            .accessibilityValue(model.isUsingFrontCamera
                ? L("call.camera_front")
                : L("call.camera_back"))

            Button {
                Task { await model.takePhoto() }
            } label: {
                Label(L("call.photo"), systemImage: "camera.shutter.button")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!model.isCameraEnabled || model.isSavingPhoto)

#if os(macOS)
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
            .disabled(!model.isCameraEnabled)

            Button {
                model.isTranscriptVisible.toggle()
            } label: {
                Label(
                    model.isTranscriptVisible
                        ? L("call.transcript_hide")
                        : L("call.transcript_show"),
                    systemImage: "captions.bubble"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .buttonStyle(.bordered)
    }
}

private struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var conversationToDelete: Conversation?
    @State private var conversationToRename: Conversation?
    @State private var renameText = ""
    @State private var selectedConversationIDs: Set<UUID> = []
    @State private var showsSelectedDeleteConfirmation = false
    @State private var conversationToContinue: Conversation?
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
            if displayedConversations.isEmpty {
                ContentUnavailableView(
                    favoritesOnly
                        ? L("favorites.empty")
                        : L("history.empty"),
                    systemImage: favoritesOnly ? "star" : "text.bubble"
                )
            } else {
                List(displayedConversations) { conversation in
                    NavigationLink(conversation.name) {
                        TranscriptView(conversation: conversation)
                    }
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
                    .accessibilityAction(named: L("history.continue")) {
                        conversationToContinue = conversation
                    }
                    .accessibilityAction(named: conversation.favorite
                        ? L("history.favorite_remove")
                        : L("history.favorite_add")) {
                        Task { await model.toggleFavorite(conversation.id) }
                    }
                    .accessibilityAction(named: L("history.delete")) {
                        conversationToDelete = conversation
                    }
                }
            }
        }
        .navigationTitle(favoritesOnly
            ? L("home.favorites")
            : L("home.history"))
        .navigationDestination(isPresented: Binding(
            get: { conversationToContinue != nil },
            set: { if !$0 { conversationToContinue = nil } }
        )) {
            if let conversationToContinue {
                CallView(startsAutomatically: true, continuing: conversationToContinue)
            }
        }
        .toolbar {
            if !selectedConversationIDs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu(L("history.selected_menu")) {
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
                        Button(L("history.clear_selection")) {
                            selectedConversationIDs.removeAll()
                        }
                    }
                }
            }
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
                conversationToDelete = nil
                Task { await model.deleteConversation(id) }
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
                selectedConversationIDs.removeAll()
                Task { await model.deleteConversations(ids) }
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
}

private struct TranscriptView: View {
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
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                NavigationLink {
                    CallView(startsAutomatically: true, continuing: conversation)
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

private struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var apiKey = ""
    @State private var confirmation = ""
    @State private var showsDeleteConfirmation = false
    @State private var draft = AppSettings()
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportedDocument: ProactiviewArchiveDocument?
    @State private var includeAPIKeyInExport = false
    @State private var settingsSaveTask: Task<Void, Never>?
    @State private var showsVoicePicker = false
    @State private var showsLanguagePicker = false
    @State private var localizationRevision = 0
    @FocusState private var isAPIKeyFocused: Bool


    var body: some View {
        Form {
            Section(L("settings.api_section")) {
                apiKeyField

                Button(L("settings.paste_key")) {
                    pasteAPIKey()
                }

                Link(L("settings.get_key"), destination: URL(string: "https://aistudio.google.com/apikey")!)

                Button(L("settings.delete_key"), role: .destructive) {
                    showsDeleteConfirmation = true
                }
                .frame(minHeight: 44)
                .confirmationDialog(
                    L("settings.delete_key_question"),
                    isPresented: $showsDeleteConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(L("settings.delete_key_confirm"), role: .destructive) {
                        do {
                            try model.keyStore.delete()
                            apiKey = ""
                            confirmation = L("settings.key_deleted")
                        } catch {
                            model.presentedError = error.localizedDescription
                        }
                    }
                    Button(L("common.cancel"), role: .cancel) {}
                }

                if !confirmation.isEmpty {
                    Text(confirmation)
                        .accessibilityLabel(confirmation)
                }
            }

            Section(L("settings.conversation_section")) {
                Button {
                    showsLanguagePicker = true
                } label: {
                    Text("\(L("settings.language")): \(languageName(draft.languageCode))")
                }

                TextEditor(text: $draft.systemInstruction)
                    .frame(minHeight: 120)
                    .accessibilityLabel(L("settings.system_instruction"))

                Button(L("settings.reset_instruction")) {
                    draft.systemInstruction = AppSettings.defaultSystemInstruction(for: draft.languageCode)
                }

                Button {
                    showsVoicePicker = true
                } label: {
                    Text(String(
                        format: L("settings.voice_button"),
                        selectedVoiceName
                    ))
                }
                .disabled(model.isLoadingVoices)

                if model.isLoadingVoices {
                    ProgressView(L("settings.voice_catalog_loading"))
                }

                Toggle(L("settings.echo_protection"), isOn: $draft.echoProtection)
                Text(L("settings.echo_protection_info"))
                    .font(.footnote)
            }

            Section(L("settings.gestures_section")) {
#if os(iOS)
                Toggle(L("settings.shake_enabled"), isOn: $draft.shakeEnabled)
                Picker(L("settings.shake_sensitivity"), selection: $draft.shakeSensitivity) {
                    Text(L("settings.sensitivity_low")).tag(0)
                    Text(L("settings.sensitivity_standard")).tag(1)
                    Text(L("settings.sensitivity_high")).tag(2)
                }
                .disabled(!draft.shakeEnabled)
#else
                Text(L("settings.shortcuts_info"))
                    .font(.footnote)
                Toggle("\(L("settings.shortcut_microphone_global")), Control+Shift+M", isOn: $draft.globalMicrophoneShortcut)
                Toggle("\(L("settings.shortcut_camera_global")), Control+Shift+O", isOn: $draft.globalCameraShortcut)
                Toggle("\(L("settings.shortcut_photo_global")), Control+Shift+P", isOn: $draft.globalPhotoShortcut)
                Toggle("\(L("settings.shortcut_screen_global")), Control+Shift+S", isOn: $draft.globalScreenShortcut)
                Toggle("\(L("settings.shortcut_hangup_global")), Control+Shift+H", isOn: $draft.globalHangUpShortcut)
#endif
            }

            Section(L("settings.data_section")) {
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

            Section {
                Link(L("settings.billing"), destination: URL(string: "https://aistudio.google.com/billing")!)
            }

            Section(L("settings.about_section")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("settings.original_author"))
                        .font(.headline)
                    Text("Paulina Gajoch")
                    Link("paulinagajoch@gmail.com", destination: URL(string: "mailto:paulinagajoch@gmail.com")!)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L("settings.apple_version"))
                        .font(.headline)
                    Text("Kazimierz Parzych")
                    Link("kazek5p@gmail.com", destination: URL(string: "mailto:kazek5p@gmail.com")!)
                }
                .padding(.vertical, 4)
            }
        }
        .id(localizationRevision)
        .navigationTitle("")
        .background {
#if os(iOS)
            BackButtonTitleConfigurator(title: L("home.settings"))
                .frame(width: 0, height: 0)
#endif
        }
        .task {
            draft = model.settings
            apiKey = (try? model.keyStore.read()) ?? ""
            await model.loadAssistantVoices(languageCode: draft.languageCode)
        }
        .onChange(of: draft) { _, newValue in
            settingsSaveTask?.cancel()
            settingsSaveTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await model.saveSettings(newValue)
            }
        }
        .onChange(of: draft.languageCode) { oldLanguage, newLanguage in
            AppLocalization.setLanguage(newLanguage)
            localizationRevision += 1
            if draft.systemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.systemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            draft.voiceName = ""
            Task { await model.loadAssistantVoices(languageCode: newLanguage) }
        }
        .onChange(of: isAPIKeyFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused { saveAPIKeyIfNeeded() }
        }
        .onDisappear {
            settingsSaveTask?.cancel()
            Task { await model.saveSettings(draft) }
            saveAPIKeyIfNeeded()
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                Task {
                    await model.importArchive(data)
                    draft = model.settings
                    apiKey = (try? model.keyStore.read()) ?? ""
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
        .sheet(isPresented: $showsVoicePicker) {
            VoicePickerView(selection: $draft.voiceName)
                .environmentObject(model)
        }
        .sheet(isPresented: $showsLanguagePicker) {
            LanguagePickerView(selection: $draft.languageCode)
        }
    }

    private var selectedVoiceName: String {
        guard !draft.voiceName.isEmpty else { return L("settings.voice_auto") }
        return model.assistantVoices.first(where: { $0.id == draft.voiceName })?.name ?? draft.voiceName
    }

    private func languageName(_ code: String) -> String {
        let locale = Locale(identifier: AppLocalization.languageCode)
        return locale.localizedString(forIdentifier: code)?.capitalized(with: locale) ?? code
    }

    private var apiKeyField: some View {
#if os(iOS)
        TextField(
            L("settings.api_key"),
            text: $apiKey
        )
            .accessibilityLabel(L("settings.api_key"))
            .accessibilityHint(L("settings.api_key_hint"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($isAPIKeyFocused)
            .submitLabel(.done)
            .onSubmit { saveAPIKeyIfNeeded() }
#else
        TextField(
            L("settings.api_key"),
            text: $apiKey
        )
            .accessibilityLabel(L("settings.api_key"))
            .accessibilityHint(L("settings.api_key_hint"))
            .focused($isAPIKeyFocused)
            .onSubmit { saveAPIKeyIfNeeded() }
#endif
    }

    private func saveAPIKeyIfNeeded() {
        let normalizedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-")
        guard normalizedKey.unicodeScalars.allSatisfy(allowed.contains) else {
            model.presentedError = L("settings.key_invalid")
            return
        }
        do {
            try model.keyStore.save(normalizedKey)
            apiKey = normalizedKey
            confirmation = L("settings.key_saved")
        } catch {
            model.presentedError = error.localizedDescription
        }
    }

    private func pasteAPIKey() {
#if os(iOS)
        let clipboardText = UIPasteboard.general.string
#else
        let clipboardText = NSPasteboard.general.string(forType: .string)
#endif
        let normalizedKey = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-")
        guard !normalizedKey.isEmpty,
              normalizedKey.unicodeScalars.allSatisfy(allowed.contains) else {
            model.presentedError = L("settings.key_clipboard_error")
            return
        }
        apiKey = normalizedKey
        saveAPIKeyIfNeeded()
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
        return locale.localizedString(forIdentifier: code)?.capitalized(with: locale) ?? code
    }
}

private struct VoicePickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if model.previewingVoiceID != nil {
                    ProgressView(L("settings.voice_preview_progress"))
                }
                ForEach(model.assistantVoices) { voice in
                    Button {
                        selection = voice.id
                        previewTask?.cancel()
                        model.stopVoicePreview()
                        previewTask = Task { await model.previewAssistantVoice(id: voice.id) }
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
            previousController.navigationItem.backButtonTitle = title
            previousController.navigationItem.backButtonDisplayMode = .default
        }
    }
}
#endif
