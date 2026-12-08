#if os(macOS)
import AppKit

@MainActor
final class MacCallShortcutMonitor {
    enum Action { case microphone, camera, photo, screen, hangUp }
    private var localMonitor: Any?
    private var globalMonitor: Any?

    func start(settings: AppSettings, handler: @escaping @MainActor (Action) -> Void) {
        stop()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let action = Self.action(for: event, settings: settings) else { return event }
            handler(action)
            return nil
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard let action = Self.action(for: event, settings: settings),
                  Self.isGlobal(action, settings: settings) else { return }
            Task { @MainActor in handler(action) }
        }
    }

    func stop() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    private static func action(for event: NSEvent, settings: AppSettings) -> Action? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers == [.control, .shift], let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        switch key {
        case "m": return .microphone
        case "o": return .camera
        case "p": return .photo
        case "s": return .screen
        case "h": return .hangUp
        default: return nil
        }
    }

    private static func isGlobal(_ action: Action, settings: AppSettings) -> Bool {
        switch action {
        case .microphone: settings.globalMicrophoneShortcut
        case .camera: settings.globalCameraShortcut
        case .photo: settings.globalPhotoShortcut
        case .screen: settings.globalScreenShortcut
        case .hangUp: settings.globalHangUpShortcut
        }
    }
}
#endif
