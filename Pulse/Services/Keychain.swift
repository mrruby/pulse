import Foundation
import Security

/// Small string store, so secrets can live in the Keychain in the app and in memory in tests.
protocol SecretStore: AnyObject {
    func string(for key: String) -> String?
    func set(_ value: String?, for key: String)
}

/// Generic-password items for one service name.
final class Keychain: SecretStore {
    let service: String

    init(service: String) {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func string(for key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String?, for key: String) {
        guard let value, !value.isEmpty else {
            SecItemDelete(query(key) as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        // After first unlock, so a queued upload can still read the token if the app wakes in the background.
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query(key).merging(attributes) { $1 } as CFDictionary, nil)
        }
    }
}

final class MemorySecretStore: SecretStore {
    private var values: [String: String] = [:]

    func string(for key: String) -> String? { values[key] }

    func set(_ value: String?, for key: String) {
        values[key] = value?.isEmpty == false ? value : nil
    }
}
