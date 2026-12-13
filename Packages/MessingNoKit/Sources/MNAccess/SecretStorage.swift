import Foundation
import Security

/// The app's private key storage. A protocol so tests never touch the user's keychain.
public protocol SecretStorage: Sendable {
    func read(_ account: String) -> Data?
    func write(_ data: Data, account: String) throws
    func delete(_ account: String)
}

/// Keychain-backed storage. `WhenUnlockedThisDeviceOnly`: no sync, no backup, no access while the Mac sleeps.
///
/// The app runs without a sandbox (`App/MessingNo.entitlements`), so this item protects against other apps and
/// accidental reads, not against a process that is allowed to run code as the same user. The grant page says that.
public struct KeychainSecretStorage: SecretStorage {
    public let service: String
    /// On macOS the data-protection keychain is what makes `ThisDeviceOnly` and the protection class apply.
    public let dataProtectionKeychain: Bool

    public init(service: String = "org.example.pling.source.mcp", dataProtectionKeychain: Bool = false) {
        SchluesselSpeicher.verlangeSystemSchluesselbund("KeychainSecretStorage")
        self.service = service
        self.dataProtectionKeychain = dataProtectionKeychain
    }

    private func query(_ account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        #if os(macOS)
        if dataProtectionKeychain { query[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return query
    }

    public func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public func write(_ data: Data, account: String) throws {
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query(account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainSecretError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainSecretError(status: status)
        }
    }

    public func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

public struct KeychainSecretError: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? { "Schlüsselbund-Fehler \(status)" }
}

/// N17: the Bedrock key is one item for both devices. `kSecAttrSynchronizable` lets iCloud Keychain carry it after
/// the first entry; `accessGroup` must be the shared group both apps' entitlements name. `WhenUnlocked` (not
/// `ThisDeviceOnly`) is required for a synchronizable item — the key must travel, unlike the chat history.
public struct SynchronizableKeychainSecretStorage: SecretStorage {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "org.example.pling.source.assistant", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func base(_ account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        if let accessGroup, !accessGroup.isEmpty { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func read(_ account: String) -> Data? {
        var query = base(account)
        // Any: the item may still be local-only if iCloud Keychain has not synced it yet.
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public func write(_ data: Data, account: String) throws {
        var query = base(account)
        query[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainSecretError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainSecretError(status: status)
        }
    }

    public func delete(_ account: String) {
        var query = base(account)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
    }
}

/// Test and preview storage. Not for production.
public final class MemorySecretStorage: SecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func read(_ account: String) -> Data? { lock.withLock { items[account] } }
    public func write(_ data: Data, account: String) throws { lock.withLock { items[account] = data } }
    public func delete(_ account: String) { lock.withLock { items[account] = nil } }
    public var isEmpty: Bool { lock.withLock { items.isEmpty } }
}

/// Lab only: secrets in a JSON file inside the lab home, so a deliberate restart (`MN_LAB_HOME`) can read what the
/// previous start sealed — the keychain replacement for a persistence proof. Never chosen for the real app
/// (`SchluesselSpeicher.geheimerSpeicher` asks the keychain first); the file holds invented lab data in a temporary
/// folder, `0600` with complete file protection.
public final class DateiSecretStorage: SecretStorage, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var items: [String: Data]

    public init(pfad: String) {
        url = URL(fileURLWithPath: pfad)
        items = (try? JSONDecoder().decode([String: Data].self, from: Data(contentsOf: url))) ?? [:]
    }

    public func read(_ account: String) -> Data? { lock.withLock { items[account] } }

    public func write(_ data: Data, account: String) throws {
        lock.withLock {
            items[account] = data
            sichern()
        }
    }

    public func delete(_ account: String) {
        lock.withLock {
            items[account] = nil
            sichern()
        }
    }

    private func sichern() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let daten = (try? JSONEncoder().encode(items)) ?? Data()
        try? daten.write(to: url, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
