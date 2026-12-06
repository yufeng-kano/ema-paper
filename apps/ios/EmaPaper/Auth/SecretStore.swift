import Foundation
import Security

/// Where the client id and the tokens are kept. The app's is the Keychain; a test's is memory.
protocol SecretStore: Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ value: Data)
    func delete(_ key: String)
}

/// Generic passwords of this app, readable after the first unlock and never leaving the
/// device (docs/ios.md § Signing in).
struct KeychainStore: SecretStore {
    let service: String

    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    func read(_ key: String) -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            query(key).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary,
            &result
        )
        return status == errSecSuccess ? result as? Data : nil
    }

    func write(_ key: String, _ value: Data) {
        SecItemDelete(query(key) as CFDictionary)
        SecItemAdd(
            query(key).merging([
                kSecValueData: value,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 } as CFDictionary,
            nil
        )
    }

    func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}
