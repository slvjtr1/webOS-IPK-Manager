import Foundation
import Observation

/// Local-only app store managing saved TV profiles (metadata only; secrets live in Keychain),
/// imported `.ipk` packages inside `Documents/Packages/`, and installation history.
@MainActor
@Observable
final class AppStore {
    var profiles: [TVProfile] = []
    var packages: [IPKPackage] = []
    var history: [InstallRecord] = []
    var tvStatuses: [UUID: TVConnectionStatus] = [:]

    let packagesDir: URL
    private let stateDir: URL
    private let profilesURL: URL
    private let packagesURL: URL
    private let historyURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.packagesDir = docs.appendingPathComponent("Packages", isDirectory: true)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.stateDir = support.appendingPathComponent("webOSIPKManager", isDirectory: true)
        self.profilesURL = stateDir.appendingPathComponent("tv_profiles.json")
        self.packagesURL = stateDir.appendingPathComponent("packages.json")
        self.historyURL = stateDir.appendingPathComponent("history.json")

        try? FileManager.default.createDirectory(at: packagesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        loadAll()
    }

    // MARK: - TV Profiles

    func saveProfile(_ profile: TVProfile, privateKeyPEM: String?, passphrase: String?) throws {
        if let privateKeyPEM {
            try KeychainStore.save(privateKeyPEM, for: profile.id, kind: .privateKey)
        }
        if let passphrase {
            try KeychainStore.save(passphrase, for: profile.id, kind: .passphrase)
        }

        var updated = profile
        updated.hasStoredKey = (KeychainStore.load(for: profile.id, kind: .privateKey) != nil)
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = updated
        } else {
            profiles.append(updated)
        }
        saveJSON(profiles, to: profilesURL)
    }

    func deleteProfile(_ profile: TVProfile) {
        KeychainStore.deleteAll(for: profile.id)
        profiles.removeAll { $0.id == profile.id }
        tvStatuses.removeValue(forKey: profile.id)
        saveJSON(profiles, to: profilesURL)
    }

    func markProfileConnected(_ profileId: UUID, devModeActive: Bool, detail: String, osVersion: String?) {
        tvStatuses[profileId] = .connected(devModeActive: devModeActive, detail: detail)
        if let idx = profiles.firstIndex(where: { $0.id == profileId }) {
            profiles[idx].lastConnectedAt = Date()
            profiles[idx].lastDevModeActive = devModeActive
            if let osVersion, !osVersion.isEmpty { profiles[idx].webOSVersionHint = osVersion }
            saveJSON(profiles, to: profilesURL)
        }
    }

    func credentials(for profile: TVProfile) throws -> WebOSCredentials {
        let key = KeychainStore.load(for: profile.id, kind: .privateKey)
        let pass = KeychainStore.load(for: profile.id, kind: .passphrase)
        if profile.usesPasswordOnly {
            guard let pass, !pass.isEmpty else { throw WebOSIPKError.missingCredentials }
            return WebOSCredentials(host: profile.host, port: profile.port, username: profile.username, privateKeyPEM: nil, passphrase: pass)
        }
        guard let key, !key.isEmpty else { throw WebOSIPKError.missingCredentials }
        return WebOSCredentials(host: profile.host, port: profile.port, username: profile.username, privateKeyPEM: key, passphrase: pass)
    }

    // MARK: - IPK Packages

    func importIPK(from securityScopedURL: URL) throws -> IPKPackage {
        let scoped = securityScopedURL.startAccessingSecurityScopedResource()
        defer { if scoped { securityScopedURL.stopAccessingSecurityScopedResource() } }

        let origName = securityScopedURL.lastPathComponent
        guard origName.lowercased().hasSuffix(".ipk") else {
            throw WebOSIPKError.invalidIPK("File must have the .ipk extension.")
        }

        let safeBase = origName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let localName = "\(Int(Date().timeIntervalSince1970))_\(safeBase)"
        let dest = packagesDir.appendingPathComponent(localName)

        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: securityScopedURL, to: dest)

        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        let parsed = IPKParser.inspect(fileURL: dest)
        let pkg = IPKPackage(
            localFilename: localName,
            originalFilename: origName,
            packageId: parsed.packageId,
            displayName: parsed.displayName ?? (origName as NSString).deletingPathExtension,
            version: parsed.version,
            architecture: parsed.architecture,
            descriptionText: parsed.descriptionText,
            vendor: parsed.vendor,
            fileSizeBytes: fileSize,
            parseWarning: parsed.warning
        )
        packages.insert(pkg, at: 0)
        saveJSON(packages, to: packagesURL)
        return pkg
    }

    func fileURL(for pkg: IPKPackage) -> URL {
        packagesDir.appendingPathComponent(pkg.localFilename)
    }

    func deletePackage(_ pkg: IPKPackage) {
        try? FileManager.default.removeItem(at: fileURL(for: pkg))
        packages.removeAll { $0.id == pkg.id }
        saveJSON(packages, to: packagesURL)
    }

    func updatePackageStatus(id: UUID, badge: PackageInstallBadge, tvName: String?) {
        guard let idx = packages.firstIndex(where: { $0.id == id }) else { return }
        packages[idx].lastStatus = badge
        if let tvName { packages[idx].lastInstalledTVName = tvName }
        saveJSON(packages, to: packagesURL)
    }

    // MARK: - Installation History

    func recordInstall(_ record: InstallRecord) {
        history.insert(record, at: 0)
        if history.count > 100 { history = Array(history.prefix(100)) }
        saveJSON(history, to: historyURL)
    }

    func clearHistory() {
        history.removeAll()
        saveJSON(history, to: historyURL)
    }

    // MARK: - Persistence

    private func loadAll() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: profilesURL),
           let list = try? dec.decode([TVProfile].self, from: data) {
            self.profiles = list.map { p in
                var copy = p
                copy.hasStoredKey = KeychainStore.load(for: p.id, kind: .privateKey) != nil
                return copy
            }
        }
        if let data = try? Data(contentsOf: packagesURL),
           let list = try? dec.decode([IPKPackage].self, from: data) {
            self.packages = list.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
        }
        if let data = try? Data(contentsOf: historyURL),
           let list = try? dec.decode([InstallRecord].self, from: data) {
            self.history = list
        }
    }

    private func saveJSON<T: Encodable>(_ value: T, to url: URL) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
