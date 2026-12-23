import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
import Photos
#elseif os(macOS)
import AppKit
#endif

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var navigationPath = NavigationPath()
#if os(iOS)
    private enum ShortcutDestination: Hashable { case conversation }
#endif

    var body: some View {
        NavigationStack(path: $navigationPath) {
            if model.didLoad && !model.hasCredentials && !model.settings.welcomeCompleted
                && model.conversations.isEmpty && !isCallActive {
                WelcomeView()
            } else {
                homeList
#if os(iOS)
                    .navigationDestination(for: ShortcutDestination.self) { _ in
                        CallView(startsAutomatically: !model.isCallActive)
                    }
#endif
            }
        }
        .alert(L("common.error"), isPresented: Binding(
            get: { model.presentedError != nil },
            set: { if !$0 { model.presentedError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.presentedError ?? "")
        }
        .onChange(of: model.settings.welcomeCompleted) { _, completed in
            if completed {
                navigationPath = NavigationPath()
            }
        }
#if os(iOS)
        .onChange(of: model.didLoad, initial: true) { _, _ in openShortcutCallIfReady() }
        .onChange(of: model.shouldOpenCallFromShortcut, initial: true) { _, _ in openShortcutCallIfReady() }
        .onChange(of: model.isCallActive, initial: true) { _, active in
            UIApplication.shared.isIdleTimerDisabled = active
        }
#endif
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

                    NavigationLink {
                        CallView(startsAutomatically: !isCallActive)
                    } label: {
                        HomeNavigationLabel(
                            title: isCallActive ? L("call.title") : L("home.start"),
                            systemImage: "waveform",
                            prominent: true
                        )
                    }
                    .accessibilityHint(isCallActive
                        ? model.callStatusDescription
                        : L("call.start_hint"))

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

                    NavigationLink {
                        HelpView()
                    } label: {
                        HomeNavigationLabel(title: L("home.help"), systemImage: "questionmark.circle")
                    }

                    #if os(macOS)
                    NavigationLink {
                        SettingsView()
                    } label: {
                        HomeNavigationLabel(
                            title: L("home.settings"),
                            systemImage: "gear",
                            alignment: .trailing
                        )
                    }
                    #endif
                }
            }
        .navigationTitle("")
#if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                NavigationLink {
                    SettingsView()
                } label: {
                    Label(L("home.settings"), systemImage: "gear")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .background(Color(uiColor: .systemBackground))
        }
#endif
    }

    private var isCallActive: Bool {
        model.isCallActive
    }

#if os(iOS)
    private func openShortcutCallIfReady() {
        guard model.didLoad, model.shouldOpenCallFromShortcut else { return }
        model.shouldOpenCallFromShortcut = false
        guard model.hasCredentials || model.isCallActive else {
            navigationPath = NavigationPath()
            return
        }
        navigationPath = NavigationPath([ShortcutDestination.conversation])
    }
#endif
}

private struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var gemini = ""
    @State private var openAi = ""
    @State private var provider = "gemini"
    @State private var importing = false

    var body: some View {
        Form {
            Section(L("app.name")) {
                Text(L("welcome.description"))
                Picker(L("live_model"), selection: $provider) {
                    Text("Gemini 4 Live").tag("gemini")
                    Text(OpenAiLiveTransport.name).tag("openai")
                }
                ProviderKeyField(title: L("settings.api_key"), key: $gemini, openAi: false)
                ProviderKeyField(title: L("openai_api_key"), key: $openAi, openAi: true)
                Button(L("settings.key_use")) { save() }
                Button(L("settings.import")) { importing = true }
            }
        }
        .onAppear { provider = model.settings.liveProvider }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                Task { await model.importArchive(data) }
            } catch { model.presentedError = error.localizedDescription }
        }
    }

    private func save() {
        let google = normalKey(gemini)
        let gpt = normalKey(openAi)
        guard validKey(google), validKey(gpt) else { model.presentedError = L("settings.key_invalid"); return }
        guard !(provider == "openai" ? gpt : google).isEmpty else {
            model.presentedError = L("settings.key_empty")
            return
        }
        do {
            if !google.isEmpty { try model.keyStore.save(google) }
            if !gpt.isEmpty { try model.openAiKeyStore.save(gpt) }
            var settings = model.settings
            settings.liveProvider = provider
            settings.welcomeCompleted = true
            Task {
                await model.saveSettings(settings)
                model.refreshKeys()
            }
        } catch { model.presentedError = error.localizedDescription }
    }
}

private struct ProviderKeyField: View {
    let title: String
    @Binding var key: String
    let openAi: Bool
    var didPaste: (() -> Void)? = nil
    var removeKey: (() -> Void)? = nil
    @FocusState private var keyFocused: Bool

    var body: some View {
        TextField(title, text: $key)
            .focused($keyFocused)
            .onSubmit { didPaste?() }
            .onChange(of: keyFocused) { wasFocused, isFocused in
                if wasFocused && !isFocused { didPaste?() }
            }
#if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
#endif
        ProviderKeyActions(key: $key, openAi: openAi, didPaste: didPaste, removeKey: removeKey)
    }
}

private struct ProviderKeyActions: View {
    @EnvironmentObject private var model: AppModel
    @Binding var key: String
    let openAi: Bool
    let didPaste: (() -> Void)?
    let removeKey: (() -> Void)?

    private var provider: String { openAi ? "OpenAI" : "Gemini" }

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
            Link(openAi ? L("settings.billing").replacingOccurrences(of: "Google AI Studio", with: "OpenAI Platform")
                : L("settings.billing") + " · Gemini", destination: URL(string: openAi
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

private struct HelpView: View {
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
            Section(
                "\(L("home.whats_new")) — "
                    + String(format: L("settings.version"), installedAppVersion)
            ) {
                ForEach(L("release_notes").components(separatedBy: "\n\n"), id: \.self) { paragraph in
                    Text(paragraph)
                }
                #if os(iOS)
                Text(L("release_notes_ios"))
                #endif
            }
        }
        .navigationTitle(L("home.help"))
    }
}

private var installedAppVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.0.3"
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
    @Environment(\.dismiss) private var dismiss
    let startsAutomatically: Bool
    let conversationToContinue: Conversation?
    @State private var didAttemptAutomaticStart = false
    @State private var showsMessageComposer = false
    @State private var areMoreControlsExpanded = false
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
            Text(model.callStatusDescription)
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
        .navigationBarBackButtonHidden(isActive)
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
        .sheet(isPresented: $showsMessageComposer) {
            NavigationStack { MessageComposerView() }
        }
        .onAppear { configureShakeDetector() }
        .onDisappear { shakeDetector.stop() }
        .onChange(of: model.settings.shakeEnabled) { _, _ in configureShakeDetector() }
        .onChange(of: model.settings.shakeSensitivity) { _, _ in configureShakeDetector() }
#elseif os(macOS)
        .sheet(isPresented: $showsMessageComposer) {
            NavigationStack { MessageComposerView() }
        }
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
            case .disableMedia: Task { await model.disableActiveMedia() }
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
        ForEach(accessibilityCommands) { command in
            accessibilityAction(command)
        }
    }

    private var accessibilityCommands: [CallControlCommand] {
        model.settings.callControlListsLinked
            ? model.settings.callControlMenuCommands
            : model.settings.callControlActionCommands
    }

    @ViewBuilder
    private func accessibilityAction(_ command: CallControlCommand) -> some View {
        switch command {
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
            Button(L("call.message_open")) { showsMessageComposer = true }
        case .preparedMessage:
            Button(L("call.prepared_message_send")) {
                let message = model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else { return }
                Task { _ = await model.sendTextMessage(message) }
            }
        case .model:
            if model.canSwitchModel {
            Button(L("switch_model")) { Task { await model.switchModel() } }
        }
        case .echoProtection:
            Button(echoProtectionActionLabel) {
            model.toggleCallEchoProtection()
            AccessibilityAnnouncer.announce(echoProtectionActionLabel)
        }
        }
    }

    private var echoProtectionActionLabel: String {
        L("settings.echo_protection") + ". "
            + L(model.callEchoProtection ? "common.enabled" : "common.disabled")
    }

    private var primaryControls: some View {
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
                model.isTranscriptVisible.toggle()
            } label: {
                Label(model.isTranscriptVisible ? L("call.transcript_hide") : L("call.transcript_show"),
                      systemImage: "captions.bubble")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    private var moreControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
            ForEach(model.settings.callControlMenuCommands) { command in
                moreControl(command)
            }
        }
    }

    @ViewBuilder
    private func moreControl(_ command: CallControlCommand) -> some View {
        switch command {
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
            .disabled(!model.isCameraEnabled)

        case .message:
            Button {
                showsMessageComposer = true
            } label: {
                Label(L("call.message_open"), systemImage: "keyboard")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        case .preparedMessage:
            Button {
                let message = model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else { return }
                Task { _ = await model.sendTextMessage(message) }
            } label: {
                Label(L("call.prepared_message_send"), systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(model.settings.callControlPreparedMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            ))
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
    @State private var conversationToContinue: Conversation?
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
            if displayedConversations.isEmpty {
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

private func conversationShareText(_ conversation: Conversation) -> String {
    conversation.transcript.map { entry in
        "\(entry.gemini ? L("speaker.gemini") : L("speaker.user")): \(entry.text)"
    }.joined(separator: "\n\n")
}

private struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmation = ""
    @State private var draft = AppSettings()
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportedDocument: ProactiviewArchiveDocument?
    @State private var includeAPIKeyInExport = false
    @State private var settingsSaveTask: Task<Void, Never>?
    @State private var showsLanguagePicker = false
    @State private var showsShakeSensitivityPicker = false
    @State private var showsCaptureAlbumPicker = false
    @State private var localizationRevision = 0
    @State private var didLoadDraft = false


    var body: some View {
        Form {
            NavigationLink(L("settings.model_configuration")) {
                ModelSettingsView(draft: $draft)
            }

            Section(L("settings.conversation_section")) {
                Button {
                    showsLanguagePicker = true
                } label: {
                    Text("\(L("settings.language")): \(languageName(draft.languageCode))")
                }

                Toggle(L("settings.echo_protection"), isOn: $draft.echoProtection)
                Text(L("settings.echo_protection_info"))
                    .font(.footnote)

            }

            Section(L("settings.call_controls")) {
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

            Section(L("settings.about_section")) {
                Text(String(format: L("settings.version"), installedAppVersion))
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
        .task {
            guard !didLoadDraft else { return }
            didLoadDraft = true
            draft = model.settings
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
            if draft.openAiSystemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                == AppSettings.defaultSystemInstruction(for: oldLanguage) {
                draft.openAiSystemInstruction = AppSettings.defaultSystemInstruction(for: newLanguage)
            }
            draft.voiceName = ""
        }
        .onDisappear {
            settingsSaveTask?.cancel()
            if didLoadDraft { Task { await model.saveSettings(draft) } }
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
    var body: some View {
        List {
            Section(L("settings.quick_start_widget")) {
                Text(L("settings.quick_start_widget_info"))
            }
            Section(L("settings.quick_start_back_tap")) {
                Text(L("settings.quick_start_back_tap_info"))
            }
            Section {
                Link(L("settings.open_shortcuts"), destination: URL(string: "shortcuts://")!)
            }
        }
        .navigationTitle(L("settings.quick_start"))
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
                Button(L("history.delete"), role: .destructive) { commands.remove(at: index) }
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
    @State private var deletingOpenAi: Bool?
    @State private var didLoadKeys = false
    @State private var showsGeminiVoicePicker = false
    @State private var showsOpenAiVoicePicker = false
    @State private var selectedSettingsProvider = "gemini"

    var body: some View {
        Form {
            Picker(L("settings.default_model"), selection: $draft.liveProvider) {
                Text("Gemini 4 Live").tag("gemini")
                Text(OpenAiLiveTransport.name).tag("openai")
            }
            #if os(iOS)
            .pickerStyle(.navigationLink)
            #else
            .pickerStyle(.menu)
            #endif

#if os(macOS)
            Picker(L("settings.model_configuration"), selection: $selectedSettingsProvider) {
                Text("Gemini").tag("gemini")
                Text("OpenAI").tag("openai")
            }
            .pickerStyle(.segmented)
            if selectedSettingsProvider == "openai" { openAiSettings }
            else { geminiSettings }
#else
            geminiSettings
            openAiSettings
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
            selectedSettingsProvider = draft.liveProvider
            didLoadKeys = true
        }
        .onDisappear {
            saveKey(openAi: false)
            saveKey(openAi: true)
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
        .sheet(isPresented: $showsOpenAiVoicePicker) {
            VoicePickerView(selection: $draft.openAiVoice, useOpenAi: true, apiKey: normalKey(openAiKey))
                .environmentObject(model)
        }
    }

    private var geminiSettings: some View {
        Section("Gemini") {
            ProviderKeyField(title: L("settings.api_key"), key: $geminiKey, openAi: false,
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
            ProviderKeyField(title: L("openai_api_key"), key: $openAiKey, openAi: true,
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
                ForEach(model.assistantVoices) { voice in
                    Button {
                        selection = voice.id
                        previewTask?.cancel()
                        model.stopVoicePreview()
                        previewTask = Task { await model.previewAssistantVoice(id: voice.id, useOpenAi: useOpenAi, draftKey: apiKey) }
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
