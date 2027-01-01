import Foundation
import Darwin
import CSSH2

struct WebOSCredentials: Sendable {
    let host: String
    let port: UInt16
    let username: String
    let privateKeyPEM: String?
    let passphrase: String?
}

/// Thread-safe cancellation token checked inside blocking libssh2 upload & streaming loops.
final class SSHCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

/// Direct on-device libssh2 + OpenSSL SSH/SFTP client tailored for LG webOS Developer Mode.
/// Supports encrypted OpenSSL PEM (`webos_rsa`) with passphrase directly in memory,
/// SFTP uploads with automatic SSH `cat >` fallback, and streaming `luna-send-pub -i` exec.
final class WebOSSSHClient {
    private static let libInit: Int32 = {
        libssh2_init(0)
    }()

    private var socketFD: Int32 = -1
    private var session: OpaquePointer?

    deinit {
        disconnect()
    }

    func connect(credentials: WebOSCredentials, timeoutSeconds: Int = 10) throws {
        _ = Self.libInit
        disconnect()

        let fd = try openTCPConnection(
            host: credentials.host,
            port: credentials.port,
            timeoutSeconds: timeoutSeconds
        )
        socketFD = fd

        guard let sess = libssh2_session_init_ex(nil, nil, nil, nil) else {
            close(fd)
            socketFD = -1
            throw WebOSIPKError.sshInitFailed("libssh2_session_init_ex returned nil")
        }
        session = sess
        libssh2_session_set_timeout(sess, 20_000)
        libssh2_session_set_blocking(sess, 1)

        let hs = libssh2_session_handshake(sess, fd)
        if hs != 0 {
            let msg = lastErrorMessage()
            disconnect()
            throw WebOSIPKError.handshakeFailed("\(msg) (code \(hs))")
        }

        // Authenticate via in-memory private key (encrypted webos_rsa PEM + passphrase) or password
        let authRC: Int32 = credentials.username.withCString { userPtr in
            let userLen = UInt32(strlen(userPtr))
            if let keyPEM = credentials.privateKeyPEM, !keyPEM.isEmpty {
                return keyPEM.withCString { keyPtr in
                    let keyLen = strlen(keyPtr)
                    if let pass = credentials.passphrase, !pass.isEmpty {
                        return pass.withCString { passPtr in
                            libssh2_userauth_publickey_frommemory(
                                sess, userPtr, Int(userLen),
                                nil, 0,
                                keyPtr, keyLen,
                                passPtr
                            )
                        }
                    } else {
                        return libssh2_userauth_publickey_frommemory(
                            sess, userPtr, Int(userLen),
                            nil, 0,
                            keyPtr, keyLen,
                            nil
                        )
                    }
                }
            } else if let pass = credentials.passphrase, !pass.isEmpty {
                return pass.withCString { passPtr in
                    libssh2_userauth_password_ex(sess, userPtr, userLen, passPtr, UInt32(strlen(passPtr)), nil)
                }
            } else {
                return -1
            }
        }

        if authRC != 0 {
            let msg = lastErrorMessage()
            disconnect()
            throw WebOSIPKError.authFailed("\(msg) (code \(authRC))")
        }
    }

    func disconnect() {
        if let sess = session {
            libssh2_session_disconnect_ex(sess, Int32(SSH_DISCONNECT_BY_APPLICATION), "Bye", "")
            libssh2_session_free(sess)
            session = nil
        }
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }
    }

    // MARK: - Command Execution

    func exec(
        command: String,
        timeoutSeconds: Double = 30,
        cancelToken: SSHCancelToken? = nil,
        stopWhenLineMatches: ((String) -> Bool)? = nil,
        onLine: ((String) -> Void)? = nil
    ) throws -> (output: String, exitCode: Int32) {
        guard let sess = session else { throw WebOSIPKError.sshInitFailed("Not connected") }
        guard let channel = libssh2_channel_open_ex(
            sess,
            "session",
            7,
            UInt32(2 * 1024 * 1024), // LIBSSH2_CHANNEL_WINDOW_DEFAULT
            UInt32(LIBSSH2_CHANNEL_PACKET_DEFAULT),
            nil,
            0
        ) else {
            throw WebOSIPKError.commandFailed("Could not open SSH channel: \(lastErrorMessage())")
        }
        defer {
            libssh2_channel_close(channel)
            libssh2_channel_free(channel)
            libssh2_session_set_blocking(sess, 1)
        }

        libssh2_session_set_blocking(sess, 1)
        let execRC = command.withCString { cmdPtr in
            libssh2_channel_process_startup(channel, "exec", 4, cmdPtr, UInt32(strlen(cmdPtr)))
        }
        guard execRC == 0 else {
            throw WebOSIPKError.commandFailed("Exec failed: \(lastErrorMessage())")
        }

        // Switch to non-blocking during read loop so cancellation & timeouts work reliably
        libssh2_session_set_blocking(sess, 0)
        var collected = ""
        var lineBuffer = ""
        var buffer = [CChar](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var stoppedEarly = false

        while Date() < deadline {
            if cancelToken?.isCancelled == true {
                throw WebOSIPKError.cancelled
            }

            var didRead = false
            for streamId: Int32 in [0, Int32(SSH_EXTENDED_DATA_STDERR)] {
                let n = buffer.withUnsafeMutableBufferPointer { ptr in
                    libssh2_channel_read_ex(channel, streamId, ptr.baseAddress, ptr.count)
                }
                if n > 0 {
                    didRead = true
                    let chunk = buffer.prefix(Int(n)).withUnsafeBytes {
                        String(decoding: $0, as: UTF8.self)
                    }
                    collected.append(chunk)
                    lineBuffer.append(chunk)

                    while let nl = lineBuffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
                        let line = String(lineBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                        lineBuffer.removeSubrange(...nl)
                        if !line.isEmpty {
                            onLine?(line)
                            if stopWhenLineMatches?(line) == true {
                                stoppedEarly = true
                                break
                            }
                        }
                    }
                    if stoppedEarly { break }
                } else if n != Int(LIBSSH2_ERROR_EAGAIN) && n < 0 {
                    throw WebOSIPKError.commandFailed(lastErrorMessage())
                }
            }

            if stoppedEarly { break }
            if libssh2_channel_eof(channel) != 0 && !didRead { break }
            if !didRead {
                waitSocket(timeoutMs: 120)
            }
        }

        let rem = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty {
            onLine?(rem)
        }

        let exitCode = libssh2_channel_get_exit_status(channel)
        return (collected, exitCode)
    }

    // MARK: - IPK Upload (SFTP primary -> SSH exec `cat >` fallback)

    func uploadFile(
        localURL: URL,
        remotePath: String,
        cancelToken: SSHCancelToken?,
        onProgress: @escaping (_ sent: Int64, _ total: Int64, _ method: String) -> Void
    ) throws {
        do {
            try uploadViaSFTP(localURL: localURL, remotePath: remotePath, cancelToken: cancelToken) { sent, total in
                onProgress(sent, total, "SFTP")
            }
        } catch let err as WebOSIPKError {
            if case .cancelled = err { throw err }
            // Fallback for newer webOS versions where SFTP subsystem may fail on /media/developer/temp
            try uploadViaExecCat(localURL: localURL, remotePath: remotePath, cancelToken: cancelToken) { sent, total in
                onProgress(sent, total, "SSH Stream")
            }
        }
    }

    private func uploadViaSFTP(
        localURL: URL,
        remotePath: String,
        cancelToken: SSHCancelToken?,
        onProgress: @escaping (Int64, Int64) -> Void
    ) throws {
        guard let sess = session else { throw WebOSIPKError.sftpFailed("Not connected") }
        libssh2_session_set_blocking(sess, 1)

        guard let sftp = libssh2_sftp_init(sess) else {
            throw WebOSIPKError.sftpFailed(lastErrorMessage())
        }
        defer { libssh2_sftp_shutdown(sftp) }

        let flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC)
        let mode = Int(LIBSSH2_SFTP_S_IRUSR | LIBSSH2_SFTP_S_IWUSR | LIBSSH2_SFTP_S_IRGRP | LIBSSH2_SFTP_S_IROTH)

        let handleOpt: OpaquePointer? = remotePath.withCString { pathPtr in
            libssh2_sftp_open_ex(sftp, pathPtr, UInt32(strlen(pathPtr)), flags, mode, LIBSSH2_SFTP_OPENFILE)
        }
        guard let handle = handleOpt else {
            throw WebOSIPKError.sftpFailed("Cannot create \(remotePath): \(lastErrorMessage())")
        }
        defer { libssh2_sftp_close_handle(handle) }

        let fh = try FileHandle(forReadingFrom: localURL)
        defer { try? fh.close() }
        let total = (try FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        var sent: Int64 = 0

        while true {
            if cancelToken?.isCancelled == true { throw WebOSIPKError.cancelled }
            let chunk = try fh.read(upToCount: 32 * 1024) ?? Data()
            if chunk.isEmpty { break }

            try chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: CChar.self).baseAddress else { return }
                var offset = 0
                while offset < chunk.count {
                    if cancelToken?.isCancelled == true { throw WebOSIPKError.cancelled }
                    let written = libssh2_sftp_write(handle, base.advanced(by: offset), chunk.count - offset)
                    if written < 0 {
                        throw WebOSIPKError.uploadFailed("SFTP write error: \(lastErrorMessage())")
                    }
                    offset += Int(written)
                    sent += Int64(written)
                }
            }
            onProgress(sent, max(total, sent))
        }
    }

    private func uploadViaExecCat(
        localURL: URL,
        remotePath: String,
        cancelToken: SSHCancelToken?,
        onProgress: @escaping (Int64, Int64) -> Void
    ) throws {
        guard let sess = session else { throw WebOSIPKError.uploadFailed("Not connected") }
        libssh2_session_set_blocking(sess, 1)

        guard let channel = libssh2_channel_open_ex(
            sess,
            "session",
            7,
            UInt32(2 * 1024 * 1024), // LIBSSH2_CHANNEL_WINDOW_DEFAULT
            UInt32(LIBSSH2_CHANNEL_PACKET_DEFAULT),
            nil,
            0
        ) else {
            throw WebOSIPKError.uploadFailed("Could not open SSH channel for upload")
        }
        defer {
            libssh2_channel_close(channel)
            libssh2_channel_free(channel)
        }

        let escaped = remotePath.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "cat > '\(escaped)'"
        let rc = cmd.withCString { ptr in
            libssh2_channel_process_startup(channel, "exec", 4, ptr, UInt32(strlen(ptr)))
        }
        guard rc == 0 else {
            throw WebOSIPKError.uploadFailed("SSH cat start failed: \(lastErrorMessage())")
        }

        let fh = try FileHandle(forReadingFrom: localURL)
        defer { try? fh.close() }
        let total = (try FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        var sent: Int64 = 0

        while true {
            if cancelToken?.isCancelled == true { throw WebOSIPKError.cancelled }
            let chunk = try fh.read(upToCount: 32 * 1024) ?? Data()
            if chunk.isEmpty { break }

            try chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: CChar.self).baseAddress else { return }
                var offset = 0
                while offset < chunk.count {
                    if cancelToken?.isCancelled == true { throw WebOSIPKError.cancelled }
                    let w = libssh2_channel_write_ex(channel, 0, base.advanced(by: offset), chunk.count - offset)
                    if w < 0 {
                        throw WebOSIPKError.uploadFailed("SSH stream write failed: \(lastErrorMessage())")
                    }
                    offset += Int(w)
                    sent += Int64(w)
                }
            }
            onProgress(sent, max(total, sent))
        }

        libssh2_channel_send_eof(channel)
        libssh2_channel_wait_eof(channel)
        libssh2_channel_wait_closed(channel)
        let exitCode = libssh2_channel_get_exit_status(channel)
        if exitCode != 0 {
            throw WebOSIPKError.uploadFailed("Remote cat exited with code \(exitCode)")
        }
    }

    // MARK: - POSIX TCP Socket Helpers

    private func openTCPConnection(host: String, port: UInt16, timeoutSeconds: Int) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var res: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        let gai = getaddrinfo(host, portStr, &hints, &res)
        guard gai == 0, let first = res else {
            let msg = String(cString: gai_strerror(gai))
            throw WebOSIPKError.socketFailed(msg)
        }
        defer { freeaddrinfo(res) }

        var ptr: UnsafeMutablePointer<addrinfo>? = first
        var lastErrno: Int32 = ECONNREFUSED

        while let ai = ptr {
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd < 0 {
                lastErrno = errno
                ptr = ai.pointee.ai_next
                continue
            }

            // Set non-blocking for connect timeout
            let origFlags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

            let conn = Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            if conn == 0 {
                _ = fcntl(fd, F_SETFL, origFlags)
                applySocketTimeouts(fd: fd, seconds: 15)
                return fd
            }
            if errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pr = poll(&pfd, 1, Int32(timeoutSeconds * 1000))
                if pr > 0 {
                    var soErr: Int32 = 0
                    var soLen = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
                    if soErr == 0 {
                        _ = fcntl(fd, F_SETFL, origFlags)
                        applySocketTimeouts(fd: fd, seconds: 15)
                        return fd
                    }
                    lastErrno = soErr
                } else {
                    lastErrno = ETIMEDOUT
                }
            } else {
                lastErrno = errno
            }
            close(fd)
            ptr = ai.pointee.ai_next
        }

        throw WebOSIPKError.socketFailed(String(cString: strerror(lastErrno)))
    }

    private func applySocketTimeouts(fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func waitSocket(timeoutMs: Int32) {
        guard socketFD >= 0 else { return }
        var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
        _ = poll(&pfd, 1, timeoutMs)
    }

    private func lastErrorMessage() -> String {
        guard let sess = session else { return "Unknown SSH error" }
        var msgPtr: UnsafeMutablePointer<CChar>?
        var msgLen: Int32 = 0
        libssh2_session_last_error(sess, &msgPtr, &msgLen, 0)
        if let msgPtr, msgLen > 0 {
            return String(cString: msgPtr)
        }
        return "SSH operation failed"
    }
}
