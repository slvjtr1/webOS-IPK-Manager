import SwiftUI

struct InstallSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let package: IPKPackage

    @State private var selectedTVId: UUID?
    @State private var coordinator = InstallCoordinator()
    @State private var credError: String?

    private var selectedTV: TVProfile? {
        store.profiles.first { $0.id == selectedTVId }
    }

    var body: some View {
        NavigationStack {
            List {
                // Package Summary
                Section("Package") {
                    LabeledContent("Name", value: package.displayName)
                    if let id = package.packageId {
                        LabeledContent("App ID") {
                            Text(id).font(.caption.monospaced())
                        }
                    }
                    if let v = package.version {
                        LabeledContent("Version", value: v)
                    }
                    LabeledContent("Size", value: package.formattedSize)
                }

                // TV Selection
                Section("Target LG webOS TV") {
                    if store.profiles.isEmpty {
                        Text("Add an LG webOS TV in the TVs tab first.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("TV", selection: $selectedTVId) {
                            ForEach(store.profiles) { tv in
                                Text("\(tv.name) (\(tv.host))").tag(Optional(tv.id))
                            }
                        }
                        .disabled(coordinator.stage.isRunning)
                    }
                }

                // Live Progress & Result
                Section("Installation Progress") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            statusIcon
                            Text(coordinator.stage.headline)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if case .uploading(let p, _, _, _) = coordinator.stage {
                                Text("\(Int(p * 100))%")
                                    .font(.caption.monospacedDigit().weight(.bold))
                            } else if case .installing(let pct, _) = coordinator.stage, let pct {
                                Text("\(pct)%")
                                    .font(.caption.monospacedDigit().weight(.bold))
                            }
                        }

                        if coordinator.stage.isRunning || isSucceeded {
                            ProgressView(value: coordinator.stage.overallProgress)
                                .tint(isSucceeded ? .green : AppTheme.accent)
                        }

                        if case .uploading(_, let sent, let total, let method) = coordinator.stage {
                            Text("\(formatBytes(sent)) / \(formatBytes(total)) via \(method)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if case .succeeded(let ver) = coordinator.stage {
                            Text("Verified on TV via dev/listApps\(ver.map { " (v\($0))" } ?? "").")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }

                        if case .failed(_, let message, _) = coordinator.stage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        if let credError {
                            Text(credError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 4)

                    if coordinator.stage.isRunning {
                        Button(role: .destructive) {
                            coordinator.cancel()
                        } label: {
                            Label("Cancel Installation", systemImage: "xmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Button {
                            Task { await beginInstall() }
                        } label: {
                            Label(isSucceeded ? "Reinstall on TV" : "Install Now", systemImage: "arrow.up.to.line.circle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedTV == nil)
                    }
                }

                // Live Console Output
                if !coordinator.logLines.isEmpty {
                    Section("Live TV Log") {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(coordinator.logLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                    }
                }
            }
            .navigationTitle("Install IPK")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(coordinator.stage.isRunning)
                }
            }
            .interactiveDismissDisabled(coordinator.stage.isRunning)
            .onAppear {
                if selectedTVId == nil {
                    selectedTVId = store.profiles.first?.id
                }
            }
        }
    }

    private var isSucceeded: Bool {
        if case .succeeded = coordinator.stage { return true }
        return false
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch coordinator.stage {
        case .idle:
            Image(systemName: "arrow.up.circle").foregroundStyle(.secondary)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "slash.circle.fill").foregroundStyle(.orange)
        default:
            ProgressView().controlSize(.small)
        }
    }

    private func beginInstall() async {
        guard let tv = selectedTV else { return }
        credError = nil
        do {
            let creds = try await store.resolveCredentials(for: tv)
            await coordinator.install(
                package: package,
                fileURL: store.fileURL(for: package),
                tv: tv,
                credentials: creds,
                store: store
            )
        } catch {
            credError = error.localizedDescription
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useMB, .useKB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}
