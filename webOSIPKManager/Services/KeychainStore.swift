import Foundation
import Security

/// Stores SSH private keys and Dev Mode passphrases strictly inside the iOS Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Never writes secrets to JSON or UserDefaults.
enum KeychainStore {
    private static let service = "app.webosipk.manager.credentials"

    enum Kind: String {
        case privateKey = "key"
        case passphrase = "pass"
    }

    static func save(_ secret: String, for profileId: UUID, kind: Kind) throws {
        guard let data = secret.data(using: .utf8) else { return }
        let account = accountKey(profileId: profileId, kind: kind)

        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        if secret.isEmpty { return }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func load(for profileId: UUID, kind: Kind) -> String? {
        let account = accountKey(profileId: profileId, kind: kind)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func deleteAll(for profileId: UUID) {
        for kind in [Kind.privateKey, Kind.passphrase] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: accountKey(profileId: profileId, kind: kind)
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    private static func accountKey(profileId: UUID, kind: Kind) -> String {
        "\(profileId.uuidString).\(kind.rawValue)"
    }
}
