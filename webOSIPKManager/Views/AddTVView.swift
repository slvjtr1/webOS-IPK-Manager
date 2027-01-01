import SwiftUI

private enum TVSetupTab: String, CaseIterable, Identifiable {
    case simple = "Simple"
    case advanced = "Advanced"

    var id: String { rawValue }
}

struct AddTVView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let discovered: DiscoveredTV?
    let existing: TVProfile?

    @State private var setupTab: TVSetupTab = .simple

    // Simple (always shown)
    @State private var name = ""
    @State private var host = ""
    @State private var passphrase = ""
    @State private var showPassphrase = false

    // Advanced SSH options
    @State private var authMode: TVAuthMode = .developerMode
    @State private var username = "prisoner"
    @State private var portText = "9922"
    @State private var usesPasswordOnly = false
    @State private var privateKeyPEM = ""
    @State private var fetchedKeyHost = ""
    @State private var keyIsCustom = false
    @State private var keyFingerprint: String?
    @State private var showKeyPicker = false

    @State private var isTesting = false
    @State private var isSaving = false
    @State private var statusText: String?
    @State private var statusBanner: (ok: Bool, text: String)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Setup Mode", selection: $setupTab) {
                        ForEach(TVSetupTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                // Core 3 fields (always visible in both Simple and Advanced)
                Section {
                    TextField("TV Name", text: $name)
                        .textContentType(.name)

                    TextField("IP Address", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: host) { _, newValue in
                            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !keyIsCustom && !fetchedKeyHost.isEmpty && clean != fetchedKeyHost {
                                privateKeyPEM = ""
                                fetchedKeyHost = ""
                                keyFingerprint = nil
                            }
                        }

                    HStack {
                        Group {
                            if showPassphrase {
                                TextField(passphrasePlaceholder, text: $passphrase)
                            } else {
                                SecureField(passphrasePlaceholder, text: $passphrase)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            showPassphrase.toggle()
                        } label: {
                            Image(systemName: showPassphrase ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showPassphrase ? "Hide passphrase" : "Show passphrase")
                    }
                } header: {
                    Text("LG TV Setup")
                } footer: {
                    if setupTab == .simple {
                        Text("Turn on Developer Mode and Key Server on your LG TV. Port, username, and SSH key are fetched and managed automatically in the background.")
                    }
                }

                // Advanced SSH & Key Options
                if setupTab == .advanced {
                    Section("SSH Settings") {
                        Picker("Mode", selection: $authMode) {
                            ForEach(TVAuthMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .onChange(of: authMode) { _, mode in
                            if existing == nil {
                                username = mode.defaultUsername
                                portText = String(mode.defaultPort)
                                usesPasswordOnly = (mode == .customSSH)
                            }
                        }

                        TextField("SSH Username", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("SSH Port", text: $portText)
                            .keyboardType(.numberPad)

                        if authMode == .customSSH {
                            Toggle("Password Only (no SSH key)", isOn: $usesPasswordOnly)
                        }
                    }

                    if !usesPasswordOnly {
                        Section {
                            Button {
                                showKeyPicker = true
                            } label: {
                                Label("Import Key File (webos_rsa)", systemImage: "doc.badge.plus")
                            }

                            if let fp = keyFingerprint {
                                LabeledContent("Key Loaded") {
                                    Text(fp)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.green)
                                }
                            }

                            DisclosureGroup("Paste Private Key Manually") {
                                TextEditor(text: $privateKeyPEM)
                                    .font(.caption.monospaced())
                                    .frame(minHeight: 110)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .onChange(of: privateKeyPEM) { _, val in
                                        if WebOSKeyFetcher.isValidPrivateKeyPEM(val) {
                                            keyIsCustom = true
                                            keyFingerprint = WebOSKeyFetcher.shortFingerprint(of: val)
                                        }
                                    }
                            }
                        } header: {
                            Text("SSH Private Key (Stored in Keychain)")
                        } footer: {
                            Text("Leave empty to automatically fetch webos_rsa from port 9991 when connecting.")
                        }
                    }
                }

                // Single Test & Connect action (fetches key automatically if needed + probes TV)
                Section {
                    Button {
                        Task { await fetchAndTestConnection() }
                    } label: {
                        HStack(spacing: 10) {
                            if isTesting {
                                ProgressView()
                                Text(statusText ?? "Connecting…")
                                    .foregroundStyle(.secondary)
                            } else {
                                Label("Test & Connect", systemImage: "bolt.horizontal.circle.fill")
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canTest || isTesting || isSaving)
                }

                if let banner = statusBanner {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: banner.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(banner.ok ? .green : .red)
                            Text(banner.text)
                                .font(.footnote)
                                .foregroundStyle(banner.ok ? Color.primary : Color.red)
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Add LG TV" : "Edit TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") {
                            Task { await saveAndDismiss() }
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSave || isTesting)
                    }
                }
            }
            .sheet(isPresented: $showKeyPicker) {
                IPKDocumentPicker(
                    allowsMultipleSelection: false,
                    onPick: { urls in
                        showKeyPicker = false
                        guard let url = urls.first else { return }
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer {
                            if scoped { url.stopAccessingSecurityScopedResource() }
                            if url.path.contains("/ipk-staging/") {
                                try? FileManager.default.removeItem(at: url)
                            }
                        }
                        if let data = try? Data(contentsOf: url),
                           let text = String(data: data, encoding: .utf8),
                           WebOSKeyFetcher.isValidPrivateKeyPEM(text) {
                            privateKeyPEM = text
                            keyIsCustom = true
                            fetchedKeyHost = trimmedHost
                            keyFingerprint = WebOSKeyFetcher.shortFingerprint(of: text)
                            statusBanner = (true, "Private key imported securely.")
                        } else {
                            statusBanner = (false, WebOSIPKError.emptyOrInvalidKey.localizedDescription)
                        }
                    },
                    onCancel: {
                        showKeyPicker = false
                    }
                )
                .ignoresSafeArea()
            }
            .onAppear { populateInitial() }
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedUsername: String {
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return u.isEmpty ? authMode.defaultUsername : u
    }
    private var parsedPort: UInt16 { UInt16(portText.trimmingCharacters(in: .whitespaces)) ?? authMode.defaultPort }
    private var trimmedPassphrase: String { passphrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var passphrasePlaceholder: String {
        (setupTab == .advanced && usesPasswordOnly) ? "SSH Password" : "Dev Mode Passphrase"
    }

    private var canTest: Bool {
        !trimmedHost.isEmpty && !trimmedPassphrase.isEmpty
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !trimmedHost.isEmpty && !trimmedPassphrase.isEmpty
    }

    private func populateInitial() {
        if let existing {
            name = existing.name
            host = existing.host
            authMode = existing.authMode
            username = existing.username
            portText = String(existing.port)
            usesPasswordOnly = existing.usesPasswordOnly
            keyFingerprint = existing.keyFingerprint
            if let savedKey = KeychainStore.load(for: existing.id, kind: .privateKey), !savedKey.isEmpty {
                privateKeyPEM = savedKey
                fetchedKeyHost = existing.host
            }
            passphrase = KeychainStore.load(for: existing.id, kind: .passphrase) ?? ""

            // Open Advanced automatically if this TV uses non-default SSH parameters
            let isCustomized = existing.authMode != .developerMode
                || existing.usesPasswordOnly
                || existing.port != TVAuthMode.developerMode.defaultPort
                || existing.username != TVAuthMode.developerMode.defaultUsername
            setupTab = isCustomized ? .advanced : .simple
        } else if let discovered {
            name = discovered.name
            host = discovered.host
            authMode = .developerMode
            username = TVAuthMode.developerMode.defaultUsername
            portText = String(TVAuthMode.developerMode.defaultPort)
            usesPasswordOnly = false
        }
    }

    /// Single action: automatically fetches `webos_rsa` from `:9991` if no key is loaded, then tests SSH connection.
    private func fetchAndTestConnection() async {
        isTesting = true
        statusBanner = nil
        let effectivePasswordOnly = (setupTab == .advanced) ? usesPasswordOnly : false
        let effectivePort = (setupTab == .advanced) ? parsedPort : TVAuthMode.developerMode.defaultPort
        let effectiveUser = (setupTab == .advanced) ? trimmedUsername : TVAuthMode.developerMode.defaultUsername

        do {
            let keyToUse: String?
            if effectivePasswordOnly {
                keyToUse = nil
            } else {
                keyToUse = try await ensureKeyAvailable()
            }

            statusText = "Connecting to TV…"
            let creds = WebOSCredentials(
                host: trimmedHost,
                port: effectivePort,
                username: effectiveUser,
                privateKeyPEM: keyToUse,
                passphrase: trimmedPassphrase
            )
            let info: DevModeInfo
            do {
                info = try await InstallCoordinator.probeTV(credentials: creds)
            } catch WebOSIPKError.authFailed where !effectivePasswordOnly && !keyIsCustom {
                // Retry once after force-refreshing the key in case the TV regenerated webos_rsa
                statusText = "Refreshing TV key…"
                let freshKey = try await ensureKeyAvailable(forceRefresh: true)
                statusText = "Reconnecting…"
                let retryCreds = WebOSCredentials(
                    host: trimmedHost,
                    port: effectivePort,
                    username: effectiveUser,
                    privateKeyPEM: freshKey,
                    passphrase: trimmedPassphrase
                )
                info = try await InstallCoordinator.probeTV(credentials: retryCreds)
            }

            let osPart = info.osRelease.map { " · \($0)" } ?? ""
            let freePart = info.tempFreeSpace.map { " · Free: \($0)" } ?? ""
            statusBanner = (
                info.tempWritable,
                "Connected! Dev Mode: \(info.devModeEnabled ? "ON" : "Check TV") · Temp writable: \(info.tempWritable ? "Yes" : "No")\(freePart)\(osPart)"
            )
        } catch {
            statusBanner = (false, error.localizedDescription)
        }
        statusText = nil
        isTesting = false
    }

    private func ensureKeyAvailable(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, !privateKeyPEM.isEmpty, (keyIsCustom || fetchedKeyHost == trimmedHost) {
            return privateKeyPEM
        }
        statusText = "Fetching TV key…"
        let fetched = try await WebOSKeyFetcher.fetchPrivateKey(fromHost: trimmedHost, port: 9991)
        privateKeyPEM = fetched.pem
        fetchedKeyHost = trimmedHost
        keyIsCustom = false
        keyFingerprint = fetched.fingerprint
        return fetched.pem
    }

    private func saveAndDismiss() async {
        isSaving = true
        statusBanner = nil

        let effectivePasswordOnly = (setupTab == .advanced) ? usesPasswordOnly : false
        let effectiveMode: TVAuthMode = (setupTab == .advanced) ? authMode : .developerMode
        let effectivePort = (setupTab == .advanced) ? parsedPort : TVAuthMode.developerMode.defaultPort
        let effectiveUser = (setupTab == .advanced) ? trimmedUsername : TVAuthMode.developerMode.defaultUsername

        // Best-effort automatic key fetch on Save when no custom or cached key exists yet;
        // if the TV is momentarily unreachable, still save and auto-fetch later on connect/install.
        if !effectivePasswordOnly && (privateKeyPEM.isEmpty || (!keyIsCustom && fetchedKeyHost != trimmedHost)) {
            if let fetched = try? await WebOSKeyFetcher.fetchPrivateKey(fromHost: trimmedHost, port: 9991) {
                privateKeyPEM = fetched.pem
                fetchedKeyHost = trimmedHost
                keyIsCustom = false
                keyFingerprint = fetched.fingerprint
            }
        }

        let hasKey = !effectivePasswordOnly && !privateKeyPEM.isEmpty && (keyIsCustom || fetchedKeyHost == trimmedHost)
        let profile = TVProfile(
            id: existing?.id ?? UUID(),
            name: trimmedName,
            host: trimmedHost,
            port: effectivePort,
            username: effectiveUser,
            authMode: effectiveMode,
            usesPasswordOnly: effectivePasswordOnly,
            hasStoredKey: hasKey,
            keyFingerprint: effectivePasswordOnly ? nil : (hasKey ? keyFingerprint : nil),
            lastConnectedAt: existing?.lastConnectedAt,
            lastDevModeActive: existing?.lastDevModeActive,
            webOSVersionHint: existing?.webOSVersionHint,
            createdAt: existing?.createdAt ?? Date()
        )
        do {
            try store.saveProfile(
                profile,
                privateKeyPEM: effectivePasswordOnly ? "" : (hasKey ? privateKeyPEM : ""),
                passphrase: trimmedPassphrase
            )
            isSaving = false
            dismiss()
        } catch {
            isSaving = false
            statusBanner = (false, "Keychain save failed: \(error.localizedDescription)")
        }
    }
}
