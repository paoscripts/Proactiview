import SwiftUI

@main
@MainActor
struct ProactiviewApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ProactiviewAppDelegate.self) private var appDelegate
    @StateObject private var model = IOSCallShortcutBridge.model
    #else
    @StateObject private var model = AppModel()
    #endif

    var body: some Scene {
        let locale = Locale(identifier: model.settings.languageCode)
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environment(\.locale, locale)
                .environment(\.layoutDirection, locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
                .task { await model.load() }
                .onOpenURL(perform: handleOpenURL)
        }
        #if os(macOS)
        .defaultSize(width: 720, height: 620)
        #endif
    }

    private func handleOpenURL(_ url: URL) {
        #if os(iOS)
        guard url.host == "start" else { return }
        model.shouldOpenCallFromShortcut = true
        #endif
    }
}

#if os(iOS)
final class ProactiviewAppDelegate: NSObject, UIApplicationDelegate {
    private let shortcutType = "pl.proactivelive.app.start-conversation"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if let item = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem,
           item.type == shortcutType {
            IOSCallShortcutBridge.model.shouldOpenCallFromShortcut = true
        }
        return true
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard shortcutItem.type == shortcutType else {
            completionHandler(false)
            return
        }
        IOSCallShortcutBridge.model.shouldOpenCallFromShortcut = true
        completionHandler(true)
    }
}
#endif
