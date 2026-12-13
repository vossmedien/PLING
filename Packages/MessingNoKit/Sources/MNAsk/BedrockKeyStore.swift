import Foundation
import MNAccess

/// Each app uses its own keychain namespace.
/// The key is never written anywhere else, never logged and never part of an error text.
public final class BedrockKeyStore: @unchecked Sendable {
    public enum Mode: String, Sendable {
        case iCloud
        case deviceOnly

        public var text: String {
            switch self {
            case .iCloud: "iCloud-Schlüsselbund dieser App"
            case .deviceOnly: "nur auf diesem Gerät"
            }
        }
    }

    public static let account = "bedrock.apiKey"

    private let synced: any SecretStorage
    private let device: any SecretStorage
    private let lock = NSLock()
    private var currentMode: Mode

    public init(synced: any SecretStorage, device: any SecretStorage) {
        self.synced = synced
        self.device = device
        self.currentMode = .iCloud
    }

    /// This edition does not assume a shared keychain group.
    public static func keychain(service: String = "org.example.pling.source.assistant",
                                accessGroup: String? = nil) -> BedrockKeyStore {
        BedrockKeyStore(synced: SchluesselSpeicher.synchronisierbarerGeheimerSpeicher(
                            service: service, accessGroup: accessGroup),
                        device: SchluesselSpeicher.geheimerSpeicher(service: service))
    }

    /// For the lab and tests: no keychain, only memory.
    public static func memory() -> BedrockKeyStore {
        BedrockKeyStore(synced: MemorySecretStorage(), device: MemorySecretStorage())
    }

    public var mode: Mode { lock.withLock { currentMode } }

    public func read() -> String? {
        let data = synced.read(Self.account) ?? device.read(Self.account)
        guard let data, let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    public func save(_ key: String) throws -> Mode {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BedrockKeyError.empty }
        let data = Data(trimmed.utf8)
        do {
            try synced.write(data, account: Self.account)
            lock.withLock { currentMode = .iCloud }
        } catch {
            // An unsigned or ad-hoc build may lack the shared keychain group. The key still stays in the keychain,
            // just not synced; the settings name that state instead of failing the whole input.
            try device.write(data, account: Self.account)
            lock.withLock { currentMode = .deviceOnly }
        }
        return mode
    }

    public func delete() {
        synced.delete(Self.account)
        device.delete(Self.account)
    }
}

public enum BedrockKeyError: Error, LocalizedError, Equatable {
    case empty
    public var errorDescription: String? { "Der Schlüssel ist leer." }
}
