import Foundation
import CryptoKit

public enum AuditOutcome: String, Codable, Equatable, Sendable {
    case allowed
    case denied
    case limit
    case error
}

/// One access. Never a message text, a search term, a room name or a raw room ID: only a handle, counts and lengths.
public struct AuditEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var clientID: UUID
    public var clientName: String
    public var tool: String
    public var outcome: AuditOutcome
    public var roomHandle: String?
    public var messageCount: Int
    public var byteCount: Int
    public var searchTermLength: Int?

    public init(id: UUID = UUID(), date: Date = Date(), clientID: UUID, clientName: String, tool: String,
                outcome: AuditOutcome, roomHandle: String? = nil, messageCount: Int = 0, byteCount: Int = 0,
                searchTermLength: Int? = nil) {
        self.id = id
        self.date = date
        self.clientID = clientID
        self.clientName = clientName
        self.tool = tool
        self.outcome = outcome
        self.roomHandle = roomHandle
        self.messageCount = messageCount
        self.byteCount = byteCount
        self.searchTermLength = searchTermLength
    }
}

/// Encrypted audit file under `MessingNo/mcp/`. The key is in the keychain, the retention is N10 (30 days, 7 to 90).
public actor AuditLog {
    public static let fileName = "audit.log"
    private static let keyAccount = "audit.key"
    public static let defaultRetentionDays = 30

    private let directory: URL
    private let secrets: any SecretStorage
    private let now: @Sendable () -> Date
    public var retentionDays: Int
    private var cached: [AuditEntry]?
    /// Sign-out closes the log before the key and file are removed. An in-flight read that finishes afterwards must
    /// not create a new key and write the old account's entry back.
    private var closed = false

    public init(directory: URL, secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(),
                retentionDays: Int = defaultRetentionDays, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.secrets = secrets
        self.retentionDays = min(90, max(7, retentionDays))
        self.now = now
    }

    private var fileURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    public func append(_ entry: AuditEntry) throws {
        guard !closed else { throw AuditLogError.closed }
        var entries = try load()
        entries.append(entry)
        try write(entries)
    }

    public func entries() throws -> [AuditEntry] { try load() }

    public func setRetention(days: Int) throws {
        retentionDays = min(90, max(7, days))
        guard !closed else { return }
        try write(try load())
    }

    /// Stops every later write until `reopen()`. The sign-out path owns this state.
    public func close() {
        closed = true
        cached = []
    }

    /// The next sign-in starts a new log; the old key and file are gone by then.
    public func reopen() {
        closed = false
        cached = nil
    }

    public func clear() throws {
        cached = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Drops the in-memory entries. Sign-out calls it after the file and key are removed, so a later retention
    /// change cannot write the old log back.
    public func invalidate() {
        cached = nil
    }

    /// Sign-out: the log and its key go, so a later account cannot read an older file.
    public func reset() throws {
        cached = []
        secrets.delete(Self.keyAccount)
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func load() throws -> [AuditEntry] {
        if closed { return [] }
        if var cached {
            let before = cached.count
            let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86_400)
            cached.removeAll { $0.date < cutoff }
            if cached.count != before { try? write(cached) }
            return cached
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cached = []
            return []
        }
        guard let key = secrets.read(Self.keyAccount) else { throw AuditLogError.keyMissing }
        let sealed = try Data(contentsOf: fileURL)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let decoded = try decoder.decode([AuditEntry].self, from: plain)
            let cutoff = now().addingTimeInterval(-Double(retentionDays) * 86_400)
            var entries = decoded
            entries.removeAll { $0.date < cutoff }
            if entries.count != decoded.count {
                // Prune at rest, not only in memory. The caller still gets the same, already pruned answer.
                try? write(entries)
            } else {
                cached = entries
            }
            return entries
        } catch {
            throw AuditLogError.unreadable
        }
    }

    private func write(_ entries: [AuditEntry]) throws {
        let key: Data
        if let existing = secrets.read(Self.keyAccount) {
            key = existing
        } else {
            key = Grant.randomKey()
            try secrets.write(key, account: Self.keyAccount)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let plain = try encoder.encode(entries)
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let sealed else { throw AuditLogError.unreadable }
        try sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        cached = entries
    }
}

public enum AuditLogError: Error, LocalizedError {
    case keyMissing
    case unreadable
    case closed
    public var errorDescription: String? {
        switch self {
        case .keyMissing: "Protokollschlüssel fehlt."
        case .unreadable: "Protokoll nicht lesbar."
        case .closed: "Protokoll nach dem Abmelden geschlossen."
        }
    }
}
