import Foundation

// MARK: - TV Connection Profiles (secrets live strictly in KeychainStore!)

enum TVAuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case developerMode = "Developer Mode"
    case customSSH = "Custom / Root SSH"

    var id: String { rawValue }

    var defaultUsername: String {
        switch self {
        case .developerMode: return "prisoner"
        case .customSSH:     return "root"
        }
    }

    var defaultPort: UInt16 {
        switch self {
        case .developerMode: return 9922
        case .customSSH:     return 22
        }
    }
}

struct TVProfile: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var port: UInt16 = 9922
    var username: String = "prisoner"
    var authMode: TVAuthMode = .developerMode
    var usesPasswordOnly: Bool = false
    var hasStoredKey: Bool = false
    var keyFingerprint: String?
    var lastConnectedAt: Date?
    var lastDevModeActive: Bool?
    var webOSVersionHint: String?
    var createdAt: Date = Date()

    var endpointDisplay: String { "\(username)@\(host):\(port)" }
}

struct DiscoveredTV: Identifiable, Hashable, Sendable {
    var id: String { host }
    let name: String
    let host: String
    let model: String?
    let serverHeader: String?
}

enum TVConnectionStatus: Equatable, Sendable {
    case idle
    case connecting
    case connected(devModeActive: Bool, detail: String)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var shortLabel: String {
        switch self {
        case .idle:             return "Not Connected"
        case .connecting:       return "Connecting…"
        case .connected(let d, _): return d ? "Connected · Dev Mode ON" : "Connected"
        case .failed:           return "Connection Failed"
        }
    }
}

struct DevModeInfo: Equatable, Sendable {
    let devModeEnabled: Bool
    let tempWritable: Bool
    let tempFreeSpace: String?
    let osRelease: String?
}

struct RemoteAppInfo: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var version: String?
    var vendor: String?
    var removable: Bool?
}

// MARK: - IPK Package Model

enum PackageInstallBadge: String, Codable, Sendable {
    case ready = "Ready"
    case installed = "Installed"
    case failed = "Failed"
}

struct IPKPackage: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var localFilename: String
    var originalFilename: String
    var packageId: String?
    var displayName: String
    var version: String?
    var architecture: String?
    var descriptionText: String?
    var vendor: String?
    var fileSizeBytes: Int64
    var importedAt: Date = Date()
    var lastStatus: PackageInstallBadge = .ready
    var lastInstalledTVName: String?
    var parseWarning: String?

    var formattedSize: String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useMB, .useKB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: fileSizeBytes)
    }

    var canInstall: Bool {
        guard let packageId else { return true }
        return !packageId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Installation Workflow & History

enum InstallStage: Equatable, Sendable {
    case idle
    case connecting
    case checkingTV
    case uploading(progress: Double, bytesSent: Int64, totalBytes: Int64, method: String)
    case installing(percent: Int?, stateText: String)
    case verifying
    case cleaningUp
    case succeeded(verifiedVersion: String?)
    case cancelled
    case failed(title: String, message: String, technical: String?)

    var isRunning: Bool {
        switch self {
        case .connecting, .checkingTV, .uploading, .installing, .verifying, .cleaningUp:
            return true
        default:
            return false
        }
    }

    var overallProgress: Double {
        switch self {
        case .idle:                            return 0
        case .connecting:                      return 0.08
        case .checkingTV:                      return 0.14
        case .uploading(let p, _, _, _):       return 0.15 + (0.45 * min(max(p, 0), 1))
        case .installing(let pct, _):
            if let pct { return 0.60 + (0.30 * Double(min(max(pct, 0), 100)) / 100.0) }
            return 0.72
        case .verifying:                       return 0.93
        case .cleaningUp:                      return 0.97
        case .succeeded:                       return 1.0
        case .cancelled, .failed:              return 0
        }
    }

    var headline: String {
        switch self {
        case .idle:                   return "Ready to Install"
        case .connecting:             return "Connecting to TV…"
        case .checkingTV:             return "Checking Developer Mode…"
        case .uploading(_, _, _, let m): return "Uploading IPK (\(m))…"
        case .installing(_, let st):  return st.isEmpty ? "Installing on TV…" : "Installing · \(st)"
        case .verifying:              return "Verifying installation…"
        case .cleaningUp:             return "Cleaning temporary file…"
        case .succeeded:              return "Installed & Verified"
        case .cancelled:              return "Installation Cancelled"
        case .failed(let title, _, _): return title
        }
    }
}

enum InstallOutcome: String, Codable, Sendable {
    case succeeded = "Installed"
    case failed = "Failed"
    case cancelled = "Cancelled"
}

struct InstallRecord: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var packageName: String
    var packageId: String?
    var version: String?
    var fileSizeBytes: Int64
    var tvName: String
    var tvHost: String
    var outcome: InstallOutcome
    var detail: String
    var timestamp: Date = Date()
}

// MARK: - Domain Errors

enum WebOSIPKError: LocalizedError {
    case invalidHost
    case keyServerUnreachable(String)
    case keyFetchHTTP(Int)
    case emptyOrInvalidKey
    case missingCredentials
    case socketFailed(String)
    case sshInitFailed(String)
    case handshakeFailed(String)
    case authFailed(String)
    case sftpFailed(String)
    case uploadFailed(String)
    case commandFailed(String)
    case installFailed(code: Int?, message: String)
    case verificationFailed(String)
    case devModeInactive
    case tempDirNotWritable
    case invalidIPK(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Please enter a valid TV IP address or hostname."
        case .keyServerUnreachable(let detail):
            return "Could not reach the TV Key Server on port 9991. Make sure Developer Mode and 'Key Server' are turned ON on your LG TV. (\(detail))"
        case .keyFetchHTTP(let code):
            return "TV Key Server returned HTTP \(code). Toggle Key Server OFF and ON in Developer Mode on the TV."
        case .emptyOrInvalidKey:
            return "The fetched or pasted file does not look like a valid RSA/OpenSSH private key."
        case .missingCredentials:
            return "No SSH private key or password is saved for this TV profile."
        case .socketFailed(let detail):
            return "Could not open TCP connection to the TV. Verify the TV is on the same Wi-Fi, Developer Mode is active, and port is correct. (\(detail))"
        case .sshInitFailed(let detail):
            return "Failed to initialize SSH session: \(detail)"
        case .handshakeFailed(let detail):
            return "SSH handshake failed: \(detail)"
        case .authFailed(let detail):
            return "Authentication rejected by TV. Verify the 6-character Dev Mode passphrase and SSH key. (\(detail))"
        case .sftpFailed(let detail):
            return "SFTP session failed: \(detail)"
        case .uploadFailed(let detail):
            return "Failed to transfer IPK to TV: \(detail)"
        case .commandFailed(let detail):
            return "TV command failed: \(detail)"
        case .installFailed(let code, let message):
            if let code { return "Install failed (code \(code)): \(message)" }
            return "Install failed: \(message)"
        case .verificationFailed(let detail):
            return "Installation completed but app verification failed: \(detail)"
        case .devModeInactive:
            return "Developer Mode appears inactive or expired on this TV. Open the Developer Mode app on your LG TV to renew your session."
        case .tempDirNotWritable:
            return "The TV's /media/developer/temp directory is not writable. Check that Developer Mode is active and free space is available."
        case .invalidIPK(let detail):
            return "Invalid IPK package: \(detail)"
        case .cancelled:
            return "Operation was cancelled."
        }
    }
}
