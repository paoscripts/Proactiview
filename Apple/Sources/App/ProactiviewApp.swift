import SwiftUI

@main
struct ProactiviewApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.load() }
        }
        #if os(macOS)
        .defaultSize(width: 720, height: 620)
        #endif
    }
}
