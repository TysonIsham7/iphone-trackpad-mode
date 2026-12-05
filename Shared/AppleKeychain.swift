import Foundation
#if canImport(Security)
import Security

/// Long-term link keys and this device's pairing identity. Values are not logged.
final class AppleKeychain: LinkKeyStore {
    let service = "app.trackpadmode.link"
    private var cachedIdentity: String?

    func loadIdentity() -> String {
        if let cachedIdentity { return cachedIdentity }
        if let data = read(account: "self"), let text = String(data: data, encoding: .utf8), !text.isEmpty {
            cachedIdentity = text
            return text
        }
        let created = UUID().uuidString
        write(Data(created.utf8), account: "self")
        cachedIdentity = created
        return created
    }

    func loadKey(for peer: String) -> Data? {
        read(account: "k:" + peer)
    }

    func saveKey(_ key: Data, for peer: String) {
        write(key, account: "k:" + peer)
    }

    func deleteKey(for peer: String) {
        let query = base(account: "k:" + peer)
        SecItemDelete(query as CFDictionary)
    }

    private func write(_ data: Data, account: String) {
        let query = base(account: account)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private func read(account: String) -> Data? {
        var query = base(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private func base(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
#endif
