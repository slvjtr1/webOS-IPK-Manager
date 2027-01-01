import SwiftUI

struct HistoryView: View {
    @Environment(AppStore.self) private var store
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            List {
                if store.history.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No Installation History", systemImage: "clock")
                        } description: {
                            Text("Completed, failed, and cancelled IPK installs appear here.")
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section("Recent Installs (\(store.history.count))") {
                        ForEach(store.history) { record in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(record.packageName)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Spacer()
                                    outcomeBadge(record.outcome)
                                }

                                if let id = record.packageId {
                                    Text("\(id)\(record.version.map { " · v\($0)" } ?? "")")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                HStack {
                                    Text("\(record.tvName) (\(record.tvHost))")
                                    Spacer()
                                    Text(record.timestamp, style: .relative)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                                if !record.detail.isEmpty {
                                    Text(record.detail)
                                        .font(.caption2)
                                        .foregroundStyle(record.outcome == .failed ? .red : .secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .navigationTitle("History")
            .toolbar {
                if !store.history.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Clear", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog("Clear Installation History?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    store.clearHistory()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func outcomeBadge(_ outcome: InstallOutcome) -> some View {
        let color: Color = {
            switch outcome {
            case .succeeded: return .green
            case .failed:    return .red
            case .cancelled: return .orange
            }
        }()
        return Text(outcome.rawValue)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}
