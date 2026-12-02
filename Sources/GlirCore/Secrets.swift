import Foundation
import Security

/// Where passwords and API keys live. The app uses the Keychain; tests use `InMemorySecretStore`.
public protocol SecretStore: AnyObject {
    func get(_ key: String) -> String?
    /// Empty or nil removes the secret.
    func set(_ value: String?, for key: String)
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func get(_ key: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[key] }
    public func set(_ value: String?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        if let value, !value.isEmpty { values[key] = value } else { values.removeValue(forKey: key) }
    }
}

/// macOS Keychain (generic passwords, service `local.user.glir`).
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public let service: String
    public init(service: String = "local.user.glir") { self.service = service }

    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    public func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func set(_ value: String?, for key: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard let value, !value.isEmpty, let d = value.data(using: .utf8) else { return }
        var q = query(key)
        q[kSecValueData] = d
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}

public enum SecretKeys {
    /// Sharing password; also the web remote's PIN.
    public static let sharePassword = "sharePassword"
    public static let acoustID = "acoustIDKey"
    public static let hardcover = "hardcoverKey"
    public static let all = [sharePassword, acoustID]   // legacy UserDefaults migration only; the Hardcover key never lived there
}

public enum SecretMigration {
    /// Moves secrets still sitting in UserDefaults into the store (the store wins if it already has one), then
    /// removes them from the defaults. Returns the keys that were moved.
    @discardableResult
    public static func migrate(defaults: UserDefaults, keys: [String] = SecretKeys.all, into store: SecretStore) -> [String] {
        var moved: [String] = []
        for k in keys {
            guard let v = defaults.string(forKey: k) else { continue }
            if !v.isEmpty, store.get(k) == nil { store.set(v, for: k); moved.append(k) }
            defaults.removeObject(forKey: k)
        }
        return moved
    }
}
