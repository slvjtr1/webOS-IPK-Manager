import SwiftUI
import UniformTypeIdentifiers

struct AddTVView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let discovered: DiscoveredTV?
    let existing: TVProfile?

    @State private var name = ""
    @State private var host = ""
    @State private var authMode: TVAuthMode = .developerMode
    @State private var username = "prisoner"
    @State private var portText = "9922"
    @State private var usesPasswordOnly = false
    @State private var privateKeyPEM = ""
    @State private var keyFingerprint: String?
    @State private var passphrase = ""

    @State private var isFetchingKey = false
    @State private var isTesting = false
    @State private var showKeyFileImporter = false
    @State private var statusBanner: (ok: Bool, text: String)?

    var body: some View {
        NavigationStack {
            Form {
                Section("TV Details") {
                    TextField("TV Name (e.g. Living Room OLED)", text: $name)
                    TextField("IP Address (e.g. 192.168.1.50)", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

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
                }

                Section {
                    if authMode == .customSSH {
                        Toggle("Password Only (no SSH key)", isOn: $usesPasswordOnly)
                    }

                    if !usesPasswordOnly {
                        Button {
                            Task { await fetchKeyFromTV() }
                        } label: {
                            HStack {
                                if isFetchingKey {
                                    ProgressView()
                                } else {
                                    Label("Fetch Key from TV (:9991)", systemImage: "key.radiowaves.forward")
                                }
                                Spacer()
                            }
                        }
                        .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || isFetchingKey)

                        Button {
                            showKeyFileImporter = true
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
                                        keyFingerprint = WebOSKeyFetcher.shortFingerprint(of: val)
                                    }
                                }
                        }
                    }

                    SecureField(
                        usesPasswordOnly ? "SSH Password" : "Dev Mode Passphrase (6 characters)",
                        text: $passphrase
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                } header: {
                    Text("Authentication (Stored in iOS Keychain)")
                } footer: {
                    Text("On your LG TV, open Developer Mode and toggle Dev Mode Status ON and Key Server ON. Keys and passphrases are saved strictly in the iOS Keychain.")
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                            } else {
                                Label("Test Connection", systemImage: "checkmark.shield")
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canTest || isTesting)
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
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveAndDismiss() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .fileImporter(isPresented: $showKeyFileImporter, allowedContentTypes: [.data, .plainText, .item]) { result in
                if case .success(let url) = result {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let text = String(data: data, encoding: .utf8),
                       WebOSKeyFetcher.isValidPrivateKeyPEM(text) {
                        privateKeyPEM = text
                        keyFingerprint = WebOSKeyFetcher.shortFingerprint(of: text)
                        statusBanner = (true, "Private key imported securely.")
                    } else {
                        statusBanner = (false, WebOSIPKError.emptyOrInvalidKey.localizedDescription)
                    }
                }
            }
            .onAppear { populateInitial() }
        }
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedPort: UInt16 { UInt16(portText) ?? authMode.defaultPort }

    private var canTest: Bool {
        !trimmedHost.isEmpty && !username.isEmpty && (usesPasswordOnly ? !passphrase.isEmpty : (!privateKeyPEM.isEmpty || existing?.hasStoredKey == true))
    }

    private var canSave: Bool {
        !trimmedHost.isEmpty && !name.trimmingCharacters(in: .whitespaces).isEmpty && canTest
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
            privateKeyPEM = KeychainStore.load(for: existing.id, kind: .privateKey) ?? ""
            passphrase = KeychainStore.load(for: existing.id, kind: .passphrase) ?? ""
        } else if let discovered {
            name = discovered.name
            host = discovered.host
            authMode = .developerMode
            username = "prisoner"
            portText = "9922"
        }
    }

    private func fetchKeyFromTV() async {
        isFetchingKey = true
        statusBanner = nil
        do {
            let fetched = try await WebOSKeyFetcher.fetchPrivateKey(fromHost: trimmedHost, port: 9991)
            privateKeyPEM = fetched.pem
            keyFingerprint = fetched.fingerprint
            statusBanner = (true, "Fetched webos_rsa from TV (\(fetched.fingerprint)). Enter the 6-character Dev Mode passphrase shown on your TV.")
        } catch {
            statusBanner = (false, error.localizedDescription)
        }
        isFetchingKey = false
    }

    private func testConnection() async {
        isTesting = true
        statusBanner = nil
        let keyToUse = usesPasswordOnly ? nil : privateKeyPEM
        let creds = WebOSCredentials(
            host: trimmedHost,
            port: parsedPort,
            username: username.trimmingCharacters(in: .whitespaces),
            privateKeyPEM: keyToUse,
            passphrase: passphrase.isEmpty ? nil : passphrase
        )
        do {
            let info = try await InstallCoordinator.probeTV(credentials: creds)
            let osPart = info.osRelease.map { " · \($0)" } ?? ""
            let freePart = info.tempFreeSpace.map { " · Free: \($0)" } ?? ""
            statusBanner = (
                info.tempWritable,
                "Connected! Dev Mode: \(info.devModeEnabled ? "ON" : "Check TV") · Temp writable: \(info.tempWritable ? "Yes" : "No")\(freePart)\(osPart)"
            )
        } catch {
            statusBanner = (false, error.localizedDescription)
        }
        isTesting = false
    }

    private func saveAndDismiss() {
        let profile = TVProfile(
            id: existing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespaces),
            host: trimmedHost,
            port: parsedPort,
            username: username.trimmingCharacters(in: .whitespaces),
            authMode: authMode,
            usesPasswordOnly: usesPasswordOnly,
            hasStoredKey: !usesPasswordOnly && !privateKeyPEM.isEmpty,
            keyFingerprint: usesPasswordOnly ? nil : keyFingerprint,
            lastConnectedAt: existing?.lastConnectedAt,
            lastDevModeActive: existing?.lastDevModeActive,
            webOSVersionHint: existing?.webOSVersionHint,
            createdAt: existing?.createdAt ?? Date()
        )
        do {
            try store.saveProfile(
                profile,
                privateKeyPEM: usesPasswordOnly ? "" : privateKeyPEM,
                passphrase: passphrase
            )
            dismiss()
        } catch {
            statusBanner = (false, "Keychain save failed: \(error.localizedDescription)")
        }
    }
}
