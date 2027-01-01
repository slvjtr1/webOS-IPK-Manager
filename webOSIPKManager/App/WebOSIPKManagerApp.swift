import SwiftUI

@main
struct WebOSIPKManagerApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(AppTheme.accent)
        }
    }
}
