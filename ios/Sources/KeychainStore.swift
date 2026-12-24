import Foundation
import Security

struct SecretKey {
    let account: String

    static let stashAPIKey = SecretKey(account: "stashAPIKey")

    /// The first server keeps the name its password was saved under before there could be several.
    static func smbPassword(serverID: String) -> SecretKey {
        SecretKey(account: serverID == NASServer.firstID ? "smbPassword" : "smbPassword." + serverID)
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? ""
        return "Keychain 오류 \(status) \(text)"
    }
}

/// Passwords and API keys live only here: this device, while unlocked, never synced to iCloud.
enum KeychainStore {
    private static func baseQuery(_ key: SecretKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppConfig.keychainService,
            kSecAttrAccount as String: key.account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func load(_ key: SecretKey) throws -> String {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ value: String, for key: SecretKey) throws {
        let query = baseQuery(key)
        let removed = SecItemDelete(query as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw KeychainError(status: removed) }
        if value.isEmpty { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
