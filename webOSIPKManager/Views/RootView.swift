import SwiftUI

/// Native iOS 26 TabView adopting authentic system Liquid Glass tab bar styling
/// and supporting both Dark and Light appearances seamlessly.
struct RootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        TabView {
            Tab("TVs", systemImage: "tv") {
                TVListView()
            }

            Tab("Packages", systemImage: "shippingbox.fill") {
                PackagesView()
            }

            Tab("History", systemImage: "clock.arrow.circlepath") {
                HistoryView()
            }
        }
    }
}
