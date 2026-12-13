import CryptoKit
import Foundation
import MNAccess

/// AES-GCM sealed JSON on disk with its key in the keychain. Used by the history and the transcript cache, so
/// both get the same file permissions, the same `completeFileProtection` and the same failure behaviour.
struct SealedJSONStore<Value: Codable & Sendable>: Sendable {
    let directory: URL
    let fileURL: URL
    let keyAccount: String
    let secrets: any SecretStorage

    func read() throws -> Value? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let key = secrets.read(keyAccount) else { throw AssistantStoreError.keyMissing }
        do {
            let sealed = try Data(contentsOf: fileURL)
            let box = try AES.GCM.SealedBox(combined: sealed)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(Value.self, from: plain)
        } catch let error as AssistantStoreError {
            throw error
        } catch {
            throw AssistantStoreError.unreadable
        }
    }

    func write(_ value: Value) throws {
        do {
            let key: Data
            if let existing = secrets.read(keyAccount) {
                key = existing
            } else {
                key = AssistantCrypto.randomKey()
                try secrets.write(key, account: keyAccount)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let plain = try encoder.encode(value)
            guard let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else {
                throw AssistantStoreError.writeFailed
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = directory
            try? target.setResourceValues(values)
            try sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch let error as AssistantStoreError {
            throw error
        } catch {
            throw AssistantStoreError.writeFailed
        }
    }

    func delete() {
        secrets.delete(keyAccount)
        try? FileManager.default.removeItem(at: fileURL)
    }
}

enum AssistantCrypto {
    static func randomKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess { fatalError("SecRandomCopyBytes failed: \(status)") }
        return Data(bytes)
    }
}
