import Foundation
import CryptoKit

/// Fetches the LG webOS Developer Mode SSH private key (`webos_rsa`) from the TV's
/// local HTTP Key Server (`http://<TV-IP>:9991/webos_rsa`).
enum WebOSKeyFetcher {
    static func fetchPrivateKey(fromHost rawHost: String, port: UInt16 = 9991) async throws -> (pem: String, fingerprint: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains(" "), !host.contains("/") else {
            throw WebOSIPKError.invalidHost
        }
        guard let url = URL(string: "http://\(host):\(port)/webos_rsa") else {
            throw WebOSIPKError.invalidHost
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw WebOSIPKError.keyServerUnreachable(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebOSIPKError.keyFetchHTTP(http.statusCode)
        }

        guard let pem = String(data: data, encoding: .utf8), isValidPrivateKeyPEM(pem) else {
            throw WebOSIPKError.emptyOrInvalidKey
        }
        return (pem, shortFingerprint(of: pem))
    }

    static func isValidPrivateKeyPEM(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("BEGIN RSA PRIVATE KEY")
            || trimmed.contains("BEGIN OPENSSH PRIVATE KEY")
            || trimmed.contains("BEGIN PRIVATE KEY")
            || trimmed.contains("BEGIN EC PRIVATE KEY")
    }

    static func shortFingerprint(of pem: String) -> String {
        let digest = SHA256.hash(data: Data(pem.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}
