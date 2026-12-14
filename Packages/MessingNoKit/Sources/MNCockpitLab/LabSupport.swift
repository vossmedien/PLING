import Foundation
import MNAccess
import MNCockpit

/// In-memory key store for tests and the lab. The product uses `KeychainSecretStorage`.
public final class MemorySecretStorage: SecretStorage, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func read(_ account: String) -> Data? { lock.withLock { values[account] } }
    public func write(_ data: Data, account: String) throws { lock.withLock { values[account] = data } }
    public func delete(_ account: String) { lock.withLock { values[account] = nil } }
}

/// Records what the lab view sends; the product app uses its Matrix client.
@MainActor
public final class CockpitRecordingSender: CockpitSender {
    public private(set) var sent: [(type: String, body: String, relatesTo: String?)] = []
    /// Lets the lab pass the sent event on to a service, like the room would.
    public var onSend: (@MainActor (String, String, String?) async -> Void)?

    public init() {}

    public func send(eventType: String, body: String, relatesTo: String?) async throws {
        sent.append((eventType, body, relatesTo))
        await onSend?(eventType, body, relatesTo)
    }
}
