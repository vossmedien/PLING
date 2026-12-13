import Foundation
import CryptoKit

/// The assistant's switches live in the signed document, not in an unsigned JSON next to it (§2). All default off.
public struct AssistantSwitches: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var cloudEnabled: Bool
    public var voiceInAnswers: Bool
    /// N17: use Amazon Bedrock (EU) when a key is stored. Off by default; the key alone does not turn it on.
    public var externalAI: Bool

    public init(enabled: Bool = false, cloudEnabled: Bool = false, voiceInAnswers: Bool = false,
                externalAI: Bool = false) {
        self.enabled = enabled
        self.cloudEnabled = cloudEnabled
        self.voiceInAnswers = voiceInAnswers
        self.externalAI = externalAI
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, cloudEnabled, voiceInAnswers, externalAI
    }

    /// An older signed file has no `externalAI`; it must keep loading with the safe default (off), not reset every
    /// switch because one key is missing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        cloudEnabled = try container.decodeIfPresent(Bool.self, forKey: .cloudEnabled) ?? false
        voiceInAnswers = try container.decodeIfPresent(Bool.self, forKey: .voiceInAnswers) ?? false
        externalAI = try container.decodeIfPresent(Bool.self, forKey: .externalAI) ?? false
    }
}

/// Everything the app stores about MCP. The file is signed with an HMAC key from the keychain; a version counter in
/// the keychain catches an older copy of the file, because otherwise a revoked grant could be replayed.
public struct GrantDocument: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var grants: [Grant]
    /// Rooms the user excluded once and for all. Wins over every grant.
    public var neverRoomIDs: Set<String>
    /// User-assigned category per room. Missing means `.unknown`, and unknown is locked.
    public var roomCategories: [String: RoomCategory]
    /// When the room categories and blocks last changed, for the encrypted account-data sync (N11). Optional so an
    /// older signed file keeps loading.
    public var roomSettingsUpdatedAt: Date?
    /// N13 and the assistant's own switches. Signed, so a file edited on disk cannot silently turn PCC on.
    public var assistantSwitches: AssistantSwitches
    /// N16: chats the user took out of the assistant. Empty means every chat is in.
    public var assistantExcludedRoomIDs: Set<String>
    /// When the exclusions last changed. Only this stamp decides the sync; the switches are not shared, and an
    /// untouched migration must never replace another device's exclusions with an empty list.
    public var assistantExclusionsUpdatedAt: Date?
    /// N16: the version of the assistant's defaults that was already applied. `0` means an older file whose switches
    /// still had to be turned on by hand; the one-time change sets them on and never touches them again.
    public var assistantDefaults: Int

    public init(enabled: Bool = false, grants: [Grant] = [], neverRoomIDs: Set<String> = [],
                roomCategories: [String: RoomCategory] = [:], roomSettingsUpdatedAt: Date? = nil,
                assistantSwitches: AssistantSwitches = AssistantSwitches(),
                assistantExcludedRoomIDs: Set<String> = [], assistantExclusionsUpdatedAt: Date? = nil,
                assistantDefaults: Int = 0) {
        self.enabled = enabled
        self.grants = grants
        self.neverRoomIDs = neverRoomIDs
        self.roomCategories = roomCategories
        self.roomSettingsUpdatedAt = roomSettingsUpdatedAt
        self.assistantSwitches = assistantSwitches
        self.assistantExcludedRoomIDs = assistantExcludedRoomIDs
        self.assistantExclusionsUpdatedAt = assistantExclusionsUpdatedAt
        self.assistantDefaults = assistantDefaults
    }

    public func category(of roomID: String) -> RoomCategory { roomCategories[roomID] ?? .unknown }

    /// A signed file outlives a build: fields added later are read with a fail-closed default instead of turning the
    /// whole store into `.locked` ("Datei nicht lesbar"). That was the reason no assistant switch could be turned on
    /// in build 427 — the file from an older build had no `assistantSwitches`. The signature still decides whether
    /// the file may be used at all; this only tolerates the older payload shape.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        grants = try container.decodeIfPresent([Grant].self, forKey: .grants) ?? []
        neverRoomIDs = try container.decodeIfPresent(Set<String>.self, forKey: .neverRoomIDs) ?? []
        roomCategories = try container.decodeIfPresent([String: RoomCategory].self, forKey: .roomCategories) ?? [:]
        roomSettingsUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .roomSettingsUpdatedAt)
        assistantSwitches = try container.decodeIfPresent(AssistantSwitches.self, forKey: .assistantSwitches)
            ?? AssistantSwitches()
        assistantExcludedRoomIDs = try container.decodeIfPresent(Set<String>.self,
                                                                 forKey: .assistantExcludedRoomIDs) ?? []
        assistantExclusionsUpdatedAt = try container.decodeIfPresent(Date.self,
                                                                     forKey: .assistantExclusionsUpdatedAt)
        assistantDefaults = try container.decodeIfPresent(Int.self, forKey: .assistantDefaults) ?? 0
    }
}

public enum GrantStoreError: Error, Equatable, LocalizedError {
    case locked(String)
    case writeFailed
    public var errorDescription: String? {
        switch self {
        case .locked(let reason): "MCP-Freigaben gesperrt: \(reason)"
        case .writeFailed: "MCP-Freigaben konnten nicht geschrieben werden."
        }
    }
}

/// The signed `grants.json`. It lives outside `matrix/`, because a sign-in empties that folder.
public actor GrantStore {
    public enum LoadState: Equatable, Sendable {
        /// No file and no key: MCP was never set up. Not an error, and the switch stays off.
        case missing
        case ready(GrantDocument)
        /// File and key disagree, a signature is wrong or a counter went backwards. Nothing may be read.
        case locked(String)
    }

    public static let fileName = "grants.json"
    private static let keyAccount = "grants.hmac"
    private static let counterAccount = "grants.counter"
    private static let schema = 1

    private let directory: URL
    private let secrets: any SecretStorage
    private let now: @Sendable () -> Date
    private var cached: LoadState?

    public init(directory: URL, secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(), now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.secrets = secrets
        self.now = now
    }

    public nonisolated var fileURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    public func state() -> LoadState {
        if let cached { return cached }
        let loaded = loadFromDisk()
        cached = loaded
        return loaded
    }

    /// Returns the document or throws when the store is locked. Callers must not fall back to an empty document:
    /// an empty document is "everything off", a locked one is an alarm.
    public func document() throws -> GrantDocument {
        switch state() {
        case .ready(let document): return document
        case .missing: return GrantDocument()
        case .locked(let reason): throw GrantStoreError.locked(reason)
        }
    }

    public func save(_ document: GrantDocument) throws {
        if case .locked(let reason) = state() { throw GrantStoreError.locked(reason) }
        let key = try signingKey(createIfMissing: true)
        let payload = try Self.canonical(document)
        let counter = currentCounter() + 1
        let mac = HMAC<SHA256>.authenticationCode(
            for: Self.macData(schema: Self.schema, counter: counter, payload: payload),
            using: SymmetricKey(data: key))
        let envelope = Envelope(schema: Self.schema, counter: counter, payload: payload, hmac: Data(mac))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(envelope)
        let temporary = fileURL.appendingPathExtension("tmp")
        try data.write(to: temporary, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: fileURL)
        }
        // The file is authoritative. If this write fails, the next load repairs the counter instead of locking the
        // store, while a replayed older file (lower counter) still fails.
        try? secrets.write(Data("\(counter)".utf8), account: Self.counterAccount)
        cached = .ready(document)
    }

    /// Drops the in-memory copy. Sign-out uses it after the file and the keychain items are gone, so a later
    /// `setEnabled` cannot write the old grants back.
    public func invalidate() {
        cached = nil
    }

    /// Read-modify-write inside the actor. A revocation that lands while a caller waits for the network is kept:
    /// the closure always sees the current file, never a snapshot from before the wait.
    public func mutate<T: Sendable>(_ change: @Sendable (inout GrantDocument) throws -> T) throws -> T {
        var document = try document()
        let result = try change(&document)
        try save(document)
        return result
    }

    public func setEnabled(_ enabled: Bool) throws {
        var document = try document()
        document.enabled = enabled
        try save(document)
    }

    /// Creates a client and returns the one-time token. Only the hash is stored.
    @discardableResult
    public func createGrant(name: String, clientClass: ClientClass = .local, capabilities: Set<Capability>,
                            roomIDs: Set<String> = [], maxAgeDays: Int? = 30, expiresAt: Date? = nil,
                            readWhileLocked: Bool = false,
                            noOtherToolsConfirmed: Bool = false) throws -> (grant: Grant, token: String) {
        var document = try document()
        let token = Grant.randomToken()
        let grant = Grant(name: name, clientClass: clientClass, capabilities: capabilities, roomIDs: roomIDs,
                          maxAgeDays: maxAgeDays, createdAt: now(), expiresAt: expiresAt,
                          readWhileLocked: readWhileLocked, noOtherToolsConfirmed: noOtherToolsConfirmed,
                          tokenHash: Grant.hash(token: token))
        document.grants.append(grant)
        try save(document)
        return (grant, token)
    }

    public func revoke(_ id: UUID) throws {
        var document = try document()
        document.grants.removeAll { $0.id == id }
        try save(document)
    }

    /// First-contact confirmation. It is part of the signed document, so a restored older file cannot silently
    /// confirm a client again.
    public func confirmContact(_ id: UUID, at date: Date = Date(), parentPath: String? = nil) throws -> Grant? {
        var document = try document()
        guard let index = document.grants.firstIndex(where: { $0.id == id }) else { return nil }
        document.grants[index].confirmedAt = date
        document.grants[index].confirmedParentPath = parentPath
        try save(document)
        return document.grants[index]
    }

    public func update(_ grant: Grant) throws {
        var document = try document()
        guard let index = document.grants.firstIndex(where: { $0.id == grant.id }) else { return }
        document.grants[index] = grant
        try save(document)
    }

    public func setCategory(_ category: RoomCategory, for roomID: String) throws {
        var document = try document()
        document.roomCategories[roomID] = category
        document.roomSettingsUpdatedAt = now()
        try save(document)
    }

    public func setNever(_ never: Bool, for roomID: String) throws {
        var document = try document()
        if never { document.neverRoomIDs.insert(roomID) } else { document.neverRoomIDs.remove(roomID) }
        document.roomSettingsUpdatedAt = now()
        try save(document)
    }

    /// Deliberate, explicit recovery after a broken or rolled-back file. Deletes the file, the key and the counter.
    public func reset() throws {
        try? FileManager.default.removeItem(at: fileURL)
        secrets.delete(Self.keyAccount)
        secrets.delete(Self.counterAccount)
        cached = .missing
    }

    /// Verifies the helper's token against a live grant. The token itself is never stored.
    public func authenticate(token: String) throws -> Grant? {
        let document = try document()
        guard document.enabled else { return nil }
        let hash = Grant.hash(token: token)
        return document.grants.first { timingSafeEqual($0.tokenHash, hash) && !$0.isExpired(at: now()) }
    }

    private func loadFromDisk() -> LoadState {
        let fileExists = FileManager.default.fileExists(atPath: fileURL.path)
        let key = secrets.read(Self.keyAccount)
        let counterData = secrets.read(Self.counterAccount)
        guard fileExists else {
            if key != nil || counterData != nil { return .locked("Datei fehlt, Schlüssel oder Zähler vorhanden") }
            return .missing
        }
        guard let key else { return .locked("Signaturschlüssel fehlt") }
        guard let counterData, let counterText = String(data: counterData, encoding: .utf8),
              let counter = Int(counterText) else { return .locked("Versionszähler fehlt") }
        do {
            let data = try Data(contentsOf: fileURL)
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.schema == Self.schema else { return .locked("unbekanntes Format") }
            guard envelope.counter >= counter else { return .locked("Datei älter als der Zähler") }
            let mac = HMAC<SHA256>.authenticationCode(
                for: Self.macData(schema: envelope.schema, counter: envelope.counter, payload: envelope.payload),
                using: SymmetricKey(data: key))
            guard timingSafeEqual(Data(mac), envelope.hmac) else { return .locked("Signatur stimmt nicht") }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let document = try decoder.decode(GrantDocument.self, from: envelope.payload)
            if envelope.counter > counter {
                // A previous save wrote the file but could not update the keychain counter. Repair it now; a
                // replayed older file still has a lower counter and is rejected above.
                try? secrets.write(Data("\(envelope.counter)".utf8), account: Self.counterAccount)
            }
            return .ready(document)
        } catch {
            return .locked("Datei nicht lesbar")
        }
    }

    private func signingKey(createIfMissing: Bool) throws -> Data {
        if let key = secrets.read(Self.keyAccount) { return key }
        guard createIfMissing else { throw GrantStoreError.locked("Signaturschlüssel fehlt") }
        let key = Grant.randomKey()
        try secrets.write(key, account: Self.keyAccount)
        if secrets.read(Self.counterAccount) == nil {
            try secrets.write(Data("0".utf8), account: Self.counterAccount)
        }
        return key
    }

    private func currentCounter() -> Int {
        secrets.read(Self.counterAccount).flatMap { String(data: $0, encoding: .utf8) }.flatMap(Int.init) ?? 0
    }

    static func canonical(_ document: GrantDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(document)
    }

    private static func macData(schema: Int, counter: Int, payload: Data) -> Data {
        var data = Data("\(schema):\(counter):".utf8)
        data.append(payload)
        return data
    }

    private struct Envelope: Codable {
        var schema: Int
        var counter: Int
        var payload: Data
        var hmac: Data
    }
}
