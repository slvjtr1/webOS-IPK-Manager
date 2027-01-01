import Foundation
import Observation

/// Coordinates real LG webOS Developer Mode operations over SSH/SFTP:
/// - Connection & Developer Mode status checks
/// - Listing, launching, and removing dev apps
/// - Full IPK install pipeline: upload -> `luna-send-pub -i dev/install` JSON stream -> `listApps` verify -> temp cleanup!
@MainActor
@Observable
final class InstallCoordinator {
    var stage: InstallStage = .idle
    var logLines: [String] = []
    private var cancelToken: SSHCancelToken?

    func cancel() {
        cancelToken?.cancel()
    }

    func reset() {
        stage = .idle
        logLines = []
        cancelToken = nil
    }

    // MARK: - Connection & Dev Mode Diagnostics

    static func probeTV(credentials: WebOSCredentials) async throws -> DevModeInfo {
        try await Task.detached(priority: .userInitiated) {
            let ssh = WebOSSSHClient()
            try ssh.connect(credentials: credentials)
            defer { ssh.disconnect() }

            let devOut = (try? ssh.exec(command: "cat /var/luna/preferences/devmode_enabled 2>/dev/null || echo missing").output) ?? ""
            let isDev = devOut.contains("1") || credentials.username == "prisoner"

            let writableRes = try ssh.exec(command: "mkdir -p /media/developer/temp && test -w /media/developer/temp && echo OK || echo NO")
            let isWritable = writableRes.output.contains("OK")

            let dfRes = (try? ssh.exec(command: "df -h /media/developer 2>/dev/null | tail -1").output)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let freeCols = dfRes?.split(whereSeparator: \.isWhitespace) ?? []
            let freeStr = freeCols.count >= 4 ? String(freeCols[3]) : nil

            let osRes = (try? ssh.exec(command: "cat /etc/starfish-release 2>/dev/null || uname -sr").output)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            return DevModeInfo(
                devModeEnabled: isDev,
                tempWritable: isWritable,
                tempFreeSpace: freeStr,
                osRelease: osRes?.isEmpty == false ? osRes : nil
            )
        }.value
    }

    // MARK: - Installed Dev Apps (list / launch / uninstall)

    static func listInstalledApps(credentials: WebOSCredentials) async throws -> [RemoteAppInfo] {
        try await Task.detached(priority: .userInitiated) {
            let ssh = WebOSSSHClient()
            try ssh.connect(credentials: credentials)
            defer { ssh.disconnect() }

            let res = try ssh.exec(command: "luna-send-pub -n 1 'luna://com.webos.applicationManager/dev/listApps' '{}'", timeoutSeconds: 15)
            return Self.parseAppsJSON(res.output)
        }.value
    }

    static func launchApp(appId: String, credentials: WebOSCredentials) async throws {
        try await Task.detached(priority: .userInitiated) {
            let ssh = WebOSSSHClient()
            try ssh.connect(credentials: credentials)
            defer { ssh.disconnect() }

            let safeId = appId.replacingOccurrences(of: "\"", with: "")
            let cmd = "luna-send-pub -n 1 'luna://com.webos.applicationManager/launch' '{\"id\":\"\(safeId)\"}'"
            let res = try ssh.exec(command: cmd, timeoutSeconds: 12)
            if res.output.contains("\"returnValue\":false") || res.output.contains("\"returnValue\": false") {
                throw WebOSIPKError.commandFailed(res.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }.value
    }

    static func uninstallApp(appId: String, credentials: WebOSCredentials) async throws {
        try await Task.detached(priority: .userInitiated) {
            let ssh = WebOSSSHClient()
            try ssh.connect(credentials: credentials)
            defer { ssh.disconnect() }

            let safeId = appId.replacingOccurrences(of: "\"", with: "")
            let cmd = "luna-send-pub -i 'luna://com.webos.appInstallService/dev/remove' '{\"id\":\"\(safeId)\",\"subscribe\":true}'"
            var failedMsg: String?
            _ = try ssh.exec(
                command: cmd,
                timeoutSeconds: 30,
                stopWhenLineMatches: { line in
                    let low = line.lowercased()
                    if low.contains("\"removed\"") { return true }
                    if low.contains("\"remove failed\"") || low.contains("\"returnvalue\":false") || low.contains("\"returnvalue\": false") {
                        failedMsg = line
                        return true
                    }
                    return false
                }
            )
            if let failedMsg {
                throw WebOSIPKError.commandFailed(failedMsg)
            }
        }.value
    }

    // MARK: - Full End-to-End IPK Installation Pipeline

    func install(
        package: IPKPackage,
        fileURL: URL,
        tv: TVProfile,
        credentials: WebOSCredentials,
        store: AppStore
    ) async {
        reset()
        let token = SSHCancelToken()
        cancelToken = token
        let remoteName = sanitizedRemoteName(package.originalFilename)
        let remotePath = "/media/developer/temp/\(remoteName)"
        let appIdForInstall = (package.packageId?.isEmpty == false) ? package.packageId! : "com.webos.app.temp"

        appendLog("Target: \(tv.name) (\(credentials.username)@\(credentials.host):\(credentials.port))")
        appendLog("Package: \(package.displayName) (\(package.formattedSize))")
        stage = .connecting

        do {
            let verifiedVersion = try await Task.detached(priority: .userInitiated) { [weak self] () -> String? in
                let ssh = WebOSSSHClient()
                try ssh.connect(credentials: credentials)
                defer { ssh.disconnect() }

                if token.isCancelled { throw WebOSIPKError.cancelled }

                // 1. Verify Developer Mode & writable /media/developer/temp
                await MainActor.run {
                    self?.stage = .checkingTV
                    self?.appendLog("Connected via SSH. Checking Developer Mode & temp storage…")
                }

                let checkRes = try ssh.exec(command: "mkdir -p /media/developer/temp && test -w /media/developer/temp && echo WRITABLE || echo DENIED")
                if !checkRes.output.contains("WRITABLE") {
                    throw WebOSIPKError.tempDirNotWritable
                }

                // 2. Upload IPK (SFTP primary, SSH exec cat fallback)
                try ssh.uploadFile(localURL: fileURL, remotePath: remotePath, cancelToken: token) { sent, total, method in
                    let frac = total > 0 ? Double(sent) / Double(total) : 0
                    Task { @MainActor in
                        self?.stage = .uploading(progress: frac, bytesSent: sent, totalBytes: total, method: method)
                    }
                }
                await MainActor.run {
                    self?.appendLog("Uploaded to \(remotePath).")
                    self?.stage = .installing(percent: nil, stateText: "Starting install service…")
                }

                // Always attempt temp file cleanup afterward
                defer {
                    let escaped = remotePath.replacingOccurrences(of: "'", with: "'\\''")
                    _ = try? ssh.exec(command: "rm -f '\(escaped)'", timeoutSeconds: 8)
                }

                if token.isCancelled { throw WebOSIPKError.cancelled }

                // 3. Execute official webOS Developer Mode installation service with live JSON streaming
                let safeId = appIdForInstall.replacingOccurrences(of: "\"", with: "")
                let safePath = remotePath.replacingOccurrences(of: "\"", with: "")
                let installCmd = "luna-send-pub -i 'luna://com.webos.appInstallService/dev/install' '{\"id\":\"\(safeId)\",\"ipkUrl\":\"\(safePath)\",\"subscribe\":true}'"
                await MainActor.run { self?.appendLog("Running: com.webos.appInstallService/dev/install") }

                var installSucceeded = false
                var installFailure: (Int?, String)?

                _ = try ssh.exec(
                    command: installCmd,
                    timeoutSeconds: 180,
                    cancelToken: token,
                    stopWhenLineMatches: { line in
                        if let parsed = Self.parseInstallStatusLine(line) {
                            Task { @MainActor in
                                self?.appendLog(parsed.summary)
                                if let state = parsed.stateText {
                                    self?.stage = .installing(percent: parsed.progress, stateText: state)
                                }
                            }
                            if parsed.isInstalled {
                                installSucceeded = true
                                return true
                            }
                            if let failMsg = parsed.errorMessage {
                                installFailure = (parsed.errorCode, failMsg)
                                return true
                            }
                        } else if !line.isEmpty {
                            Task { @MainActor in self?.appendLog(line) }
                        }
                        return false
                    }
                )

                if let (code, msg) = installFailure {
                    throw WebOSIPKError.installFailed(code: code, message: msg)
                }
                if !installSucceeded {
                    throw WebOSIPKError.installFailed(code: nil, message: "Install service closed without confirming completion.")
                }

                // 4. Verify installation via dev/listApps
                await MainActor.run {
                    self?.stage = .verifying
                    self?.appendLog("Verifying app registration via dev/listApps…")
                }

                let listRes = try ssh.exec(command: "luna-send-pub -n 1 'luna://com.webos.applicationManager/dev/listApps' '{}'", timeoutSeconds: 15)
                let apps = Self.parseAppsJSON(listRes.output)
                let matchedApp = package.packageId.flatMap { id in apps.first(where: { $0.id == id }) }

                if let pkgId = package.packageId, matchedApp == nil {
                    throw WebOSIPKError.verificationFailed("'\(pkgId)' was not returned by dev/listApps after install.")
                }

                await MainActor.run {
                    self?.stage = .cleaningUp
                    self?.appendLog("Verified \(matchedApp?.id ?? package.displayName) v\(matchedApp?.version ?? package.version ?? "?"). Cleaning temp file…")
                }
                return matchedApp?.version
            }.value

            stage = .succeeded(verifiedVersion: verifiedVersion)
            appendLog("Done — installed & verified successfully!")
            store.updatePackageStatus(id: package.id, badge: .installed, tvName: tv.name)
            store.recordInstall(InstallRecord(
                packageName: package.displayName,
                packageId: package.packageId,
                version: verifiedVersion ?? package.version,
                fileSizeBytes: package.fileSizeBytes,
                tvName: tv.name,
                tvHost: tv.host,
                outcome: .succeeded,
                detail: "Verified on TV"
            ))
        } catch let err as WebOSIPKError {
            if case .cancelled = err {
                stage = .cancelled
                appendLog("Cancelled by user.")
                store.recordInstall(InstallRecord(
                    packageName: package.displayName,
                    packageId: package.packageId,
                    version: package.version,
                    fileSizeBytes: package.fileSizeBytes,
                    tvName: tv.name,
                    tvHost: tv.host,
                    outcome: .cancelled,
                    detail: "Cancelled by user"
                ))
            } else {
                let msg = err.localizedDescription
                stage = .failed(title: "Installation Failed", message: msg, technical: String(describing: err))
                appendLog("ERROR: \(msg)")
                store.updatePackageStatus(id: package.id, badge: .failed, tvName: tv.name)
                store.recordInstall(InstallRecord(
                    packageName: package.displayName,
                    packageId: package.packageId,
                    version: package.version,
                    fileSizeBytes: package.fileSizeBytes,
                    tvName: tv.name,
                    tvHost: tv.host,
                    outcome: .failed,
                    detail: msg
                ))
            }
        } catch {
            let msg = error.localizedDescription
            stage = .failed(title: "Installation Failed", message: msg, technical: String(describing: error))
            appendLog("ERROR: \(msg)")
            store.updatePackageStatus(id: package.id, badge: .failed, tvName: tv.name)
            store.recordInstall(InstallRecord(
                packageName: package.displayName,
                packageId: package.packageId,
                version: package.version,
                fileSizeBytes: package.fileSizeBytes,
                tvName: tv.name,
                tvHost: tv.host,
                outcome: .failed,
                detail: msg
            ))
        }
    }

    private func appendLog(_ line: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        logLines.append("[\(df.string(from: Date()))] \(line)")
    }

    private func sanitizedRemoteName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.lowercased().hasSuffix(".ipk") ? cleaned : "\(cleaned).ipk"
    }

    // MARK: - JSON Response Parsers

    private struct ParsedInstallStatus {
        let summary: String
        let stateText: String?
        let progress: Int?
        let isInstalled: Bool
        let errorCode: Int?
        let errorMessage: String?
    }

    private nonisolated static func parseInstallStatusLine(_ line: String) -> ParsedInstallStatus? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let details = json["details"] as? [String: Any]
        let state = (details?["state"] as? String) ?? (json["statusValue"] as? Int).map { "Status \($0)" }
        let progress = details?["progress"] as? Int
        let errorCode = (details?["errorCode"] as? Int) ?? (json["errorCode"] as? Int)
        let errorText = (details?["reason"] as? String) ?? (json["errorText"] as? String)
        let retVal = json["returnValue"] as? Bool

        let lowState = (state ?? "").lowercased()
        let isInstalled = lowState == "installed" || lowState.contains("install complete")
        let isFailed = (retVal == false) || lowState.contains("failed") || (errorCode != nil && errorCode != 0)

        let summary = [state, progress.map { "\($0)%" }, errorText].compactMap { $0 }.joined(separator: " · ")
        return ParsedInstallStatus(
            summary: summary.isEmpty ? line : summary,
            stateText: state,
            progress: progress,
            isInstalled: isInstalled,
            errorCode: isFailed ? errorCode : nil,
            errorMessage: isFailed ? (errorText ?? state ?? "Unknown install failure") : nil
        )
    }

    private nonisolated static func parseAppsJSON(_ output: String) -> [RemoteAppInfo] {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"),
              let data = String(output[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = json["apps"] as? [[String: Any]] else {
            return []
        }
        return apps.compactMap { dict in
            guard let id = dict["id"] as? String else { return nil }
            return RemoteAppInfo(
                id: id,
                title: (dict["title"] as? String) ?? id,
                version: dict["version"] as? String,
                vendor: dict["vendor"] as? String,
                removable: dict["removable"] as? Bool
            )
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}
