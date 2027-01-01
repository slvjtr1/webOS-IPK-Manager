import SwiftUI

struct TVDetailView: View {
    @Environment(AppStore.self) private var store
    let profile: TVProfile

    @State private var devInfo: DevModeInfo?
    @State private var installedApps: [RemoteAppInfo] = []
    @State private var isLoading = false
    @State private var actionMessage: String?
    @State private var errorMessage: String?
    @State private var pendingUninstall: RemoteAppInfo?
    @State private var showEditSheet = false

    var body: some View {
        List {
            Section("Connection") {
                LabeledContent("Endpoint", value: profile.endpointDisplay)
                LabeledContent("Mode", value: profile.authMode.rawValue)
                if let fp = profile.keyFingerprint {
                    LabeledContent("Key SHA-256") {
                        Text(fp).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                if let info = devInfo {
                    LabeledContent("Developer Mode") {
                        Text(info.devModeEnabled ? "Active" : "Inactive / Expired")
                            .foregroundStyle(info.devModeEnabled ? .green : .red)
                            .fontWeight(.semibold)
                    }
                    LabeledContent("Temp Storage") {
                        Text(info.tempWritable ? "Writable" : "Denied")
                            .foregroundStyle(info.tempWritable ? .green : .red)
                    }
                    if let free = info.tempFreeSpace {
                        LabeledContent("Free Space", value: free)
                    }
                    if let os = info.osRelease {
                        LabeledContent("System", value: os)
                    }
                }

                Button {
                    Task { await refreshTV() }
                } label: {
                    HStack {
                        if isLoading {
                            ProgressView()
                        } else {
                            Label("Connect & Refresh TV", systemImage: "arrow.clockwise")
                        }
                        Spacer()
                    }
                }
                .disabled(isLoading)
            }

            if let actionMessage {
                Section {
                    Text(actionMessage)
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Installed Developer Apps (\(installedApps.count))") {
                if installedApps.isEmpty && !isLoading {
                    Text("Tap Connect & Refresh TV to load apps installed via Developer Mode.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(installedApps) { app in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(app.id)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if let v = app.version {
                                    Text("v\(v)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Launch") {
                                Task { await launch(app) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingUninstall = app
                            } label: {
                                Label("Uninstall", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(profile.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { showEditSheet = true }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            AddTVView(discovered: nil, existing: store.profiles.first(where: { $0.id == profile.id }) ?? profile)
        }
        .confirmationDialog(
            "Uninstall App?",
            isPresented: Binding(
                get: { pendingUninstall != nil },
                set: { if !$0 { pendingUninstall = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let app = pendingUninstall {
                Button("Uninstall \"\(app.title)\"", role: .destructive) {
                    Task { await uninstall(app) }
                }
            }
            Button("Cancel", role: .cancel) { pendingUninstall = nil }
        } message: {
            Text("This removes the app from your LG webOS TV.")
        }
        .task {
            await refreshTV()
        }
    }

    private func refreshTV() async {
        isLoading = true
        errorMessage = nil
        actionMessage = nil
        store.tvStatuses[profile.id] = .connecting
        do {
            let creds = try await store.resolveCredentials(for: profile)
            let info: DevModeInfo
            do {
                info = try await InstallCoordinator.probeTV(credentials: creds)
            } catch WebOSIPKError.authFailed where !profile.usesPasswordOnly {
                let freshCreds = try await store.resolveCredentials(for: profile, forceRefreshKey: true)
                info = try await InstallCoordinator.probeTV(credentials: freshCreds)
            }
            devInfo = info
            store.markProfileConnected(
                profile.id,
                devModeActive: info.devModeEnabled,
                detail: info.tempFreeSpace.map { "Free \($0)" } ?? "Connected",
                osVersion: info.osRelease
            )
            let activeCreds = try await store.resolveCredentials(for: profile)
            installedApps = (try? await InstallCoordinator.listInstalledApps(credentials: activeCreds)) ?? []
        } catch {
            errorMessage = error.localizedDescription
            store.tvStatuses[profile.id] = .failed(error.localizedDescription)
        }
        isLoading = false
    }

    private func launch(_ app: RemoteAppInfo) async {
        errorMessage = nil
        actionMessage = nil
        do {
            let creds = try await store.resolveCredentials(for: profile)
            try await InstallCoordinator.launchApp(appId: app.id, credentials: creds)
            actionMessage = "Launched \(app.title) on \(profile.name)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uninstall(_ app: RemoteAppInfo) async {
        errorMessage = nil
        actionMessage = nil
        do {
            let creds = try await store.resolveCredentials(for: profile)
            try await InstallCoordinator.uninstallApp(appId: app.id, credentials: creds)
            installedApps.removeAll { $0.id == app.id }
            actionMessage = "Uninstalled \(app.title)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
