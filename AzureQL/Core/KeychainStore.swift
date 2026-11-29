import Foundation
import Security

/// Minimal Keychain wrapper for secrets (panel password, client secret,
/// .p12 password, WebDAV/S3 credentials).
enum KeychainStore {
    private static let service = "com.corenano.azureql"

    static func set(_ value: String, for key: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // Convenience keys
    static func passwordKey(_ profileID: String) -> String { "pwd.\(profileID)" }
    static func secretKey(_ profileID: String) -> String { "secret.\(profileID)" }
    static func certPasswordKey(_ profileID: String) -> String { "certpwd.\(profileID)" }
    static func tokenKey(_ profileID: String) -> String { "token.\(profileID)" }
    static func tokenExpiryKey(_ profileID: String) -> String { "tokenexp.\(profileID)" }
    static func webdavPasswordKey() -> String { "webdav.password" }
    static func s3SecretKey() -> String { "s3.secret" }
}
