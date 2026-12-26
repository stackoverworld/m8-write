import Foundation
import Security

/// One API key per server address, so a key is never sent to a different server.
nonisolated enum Keychain {
    /// The debug app has its own, so that tests never touch real keys.
    private static let service = "\(Bundle.main.bundleIdentifier ?? "dev.m8write.app").api"

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    static func key(for baseURL: String) -> String? {
        var q = query(baseURL)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ key: String, for baseURL: String) throws {
        let q = query(baseURL) as CFDictionary
        var status: OSStatus
        if key.isEmpty {
            status = SecItemDelete(q)
            if status == errSecItemNotFound { status = errSecSuccess }
        } else {
            let data: [CFString: Any] = [kSecValueData: Data(key.utf8)]
            status = SecItemUpdate(q, data as CFDictionary)
            if status == errSecItemNotFound {
                var item = query(baseURL).merging(data) { $1 }
                item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else {
            throw EngineError("The key could not be saved: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)").")
        }
    }
}
