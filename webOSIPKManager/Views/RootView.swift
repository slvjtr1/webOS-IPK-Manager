import SwiftUI

enum AppTab: Hashable {
    case tvs
    case packages
    case history
}

/// Native iOS 26 TabView adopting authentic system Liquid Glass tab bar styling
/// and handling external "Open in IPK Manager" `.ipk` URLs cleanly.
struct RootView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedTab: AppTab = .tvs
    @State private var openURLError: String?

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("TVs", systemImage: "tv", value: AppTab.tvs) {
                TVListView()
            }

            Tab("Packages", systemImage: "shippingbox.fill", value: AppTab.packages) {
                PackagesView()
            }

            Tab("History", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                HistoryView()
            }
        }
        .onOpenURL { url in
            selectedTab = .packages
            Task {
                do {
                    _ = try await store.importIPKAsync(from: url)
                } catch {
                    openURLError = error.localizedDescription
                }
            }
        }
        .alert("Could Not Open Package", isPresented: Binding(
            get: { openURLError != nil },
            set: { if !$0 { openURLError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(openURLError ?? "")
        }
    }
}
