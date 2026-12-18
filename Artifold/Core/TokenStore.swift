import Foundation
import Security

protocol TokenStore: AnyObject {
    var token: String? { get set }
}

/// Session token in the Keychain, readable only on this device after first unlock.
final class KeychainTokenStore: TokenStore {
    private let query: [String: Any]
    private let group: String?

    init(service: String = "app.artifold",
         group: String? = Bundle.main.object(forInfoDictionaryKey: "ArtifoldKeychainGroup") as? String) {
        query = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session",
        ]
        self.group = group?.isEmpty == false ? group : nil
    }

    func moveToSharedGroup() {
        guard group != nil, let current = token else { return }
        token = current
    }

    var token: String? {
        get {
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: AnyObject?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            var q = query
            q[kSecValueData as String] = Data(newValue.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if let group { q[kSecAttrAccessGroup as String] = group }
            let status = SecItemAdd(q as CFDictionary, nil)
            assert(status == errSecSuccess, "Keychain write failed: \(status)")
        }
    }
}

final class MemoryTokenStore: TokenStore {
    var token: String?
    init(token: String? = nil) { self.token = token }
}
