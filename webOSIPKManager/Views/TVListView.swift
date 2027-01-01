import SwiftUI

struct TVListView: View {
    @Environment(AppStore.self) private var store
    @State private var discovery = TVDiscoveryService()
    @State private var showAddSheet = false
    @State private var prefillTV: DiscoveredTV?
    @State private var editingProfile: TVProfile?

    var body: some View {
        NavigationStack {
            List {
                if !store.profiles.isEmpty {
                    Section("Saved LG webOS TVs") {
                        ForEach(store.profiles) { profile in
                            NavigationLink {
                                TVDetailView(profile: profile)
                            } label: {
                                tvRow(profile)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.deleteProfile(profile)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    editingProfile = profile
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                } else {
                    Section {
                        ContentUnavailableView {
                            Label("No TVs Added Yet", systemImage: "tv.and.mediabox")
                        } description: {
                            Text("Turn on Developer Mode and Key Server on your LG webOS TV, then discover it below or enter its IP manually.")
                        } actions: {
                            Button("Add TV") {
                                prefillTV = nil
                                showAddSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                // Local SSDP LAN Discovery Section
                Section {
                    if discovery.isScanning {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Scanning local Wi-Fi for LG webOS TVs…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if discovery.discoveredTVs.isEmpty {
                        Button {
                            discovery.startScan()
                        } label: {
                            Label("Scan Local Network for TVs", systemImage: "dot.radiowaves.left.and.right")
                        }
                    } else {
                        ForEach(discovery.discoveredTVs) { tv in
                            Button {
                                prefillTV = tv
                                showAddSheet = true
                            } label: {
                                HStack {
                                    Image(systemName: "tv")
                                        .font(.title3)
                                        .foregroundStyle(AppTheme.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tv.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text([tv.host, tv.model].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("Add")
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .glassBadge(tint: AppTheme.accent)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Local Discovery")
                        Spacer()
                        if !discovery.discoveredTVs.isEmpty && !discovery.isScanning {
                            Button("Rescan") { discovery.startScan() }
                                .font(.caption.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                } footer: {
                    Text("Discovery sends standard SSDP multicast queries directly on your local Wi-Fi. No cloud or external server is used.")
                }

                // Setup Guide
                Section {
                    NavigationLink {
                        DevModeGuideView()
                    } label: {
                        Label {
                            Text("How to download dev manager?")
                                .foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: "questionmark.circle.fill")
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                }
            }
            .navigationTitle("TVs")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        prefillTV = nil
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add TV")
                }
            }
            .refreshable {
                discovery.startScan()
            }
            .sheet(isPresented: $showAddSheet) {
                AddTVView(discovered: prefillTV, existing: nil)
            }
            .sheet(item: $editingProfile) { prof in
                AddTVView(discovered: nil, existing: prof)
            }
        }
    }

    private func tvRow(_ profile: TVProfile) -> some View {
        let status = store.tvStatuses[profile.id] ?? .idle
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.accentSoft)
                    .frame(width: 44, height: 44)
                Image(systemName: "tv.fill")
                    .foregroundStyle(AppTheme.accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(profile.endpointDisplay)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor(status))
                        .frame(width: 7, height: 7)
                    Text(status.shortLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func statusColor(_ status: TVConnectionStatus) -> Color {
        switch status {
        case .idle:                return .secondary.opacity(0.6)
        case .connecting:          return .orange
        case .connected(let d, _): return d ? .green : .orange
        case .failed:              return .red
        }
    }
}
