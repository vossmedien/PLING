import CryptoKit
import Foundation
import MNAccess
import Security

/// N11: room categories, the „nie“ list and the assistant's room selection travel between the user's own devices as
/// encrypted account data. The key lives in the keychain only; a second device gets it once as a code. The server
/// stores ciphertext and learns neither the rooms nor their category.
public struct SharedRoomSettings: Codable, Equatable, Sendable {
    public var version: Int
    public var roomCategories: [String: RoomCategory]
    public var neverRoomIDs: [String]
    /// N16: the chats the user took out of the assistant. Every other chat is in.
    public var assistantExcludedRoomIDs: [String]
    /// When this list last changed. `nil` means: this device has no exclusion state to offer (fresh install, old
    /// build). It must never replace the list of another device with an empty one.
    public var assistantExclusionsUpdatedAt: Date?
    public var updatedAt: Date

    public init(roomCategories: [String: RoomCategory], neverRoomIDs: [String],
                assistantExcludedRoomIDs: [String], assistantExclusionsUpdatedAt: Date? = nil,
                updatedAt: Date = Date()) {
        self.version = 2
        self.roomCategories = roomCategories
        self.neverRoomIDs = neverRoomIDs
        self.assistantExcludedRoomIDs = assistantExcludedRoomIDs
        self.assistantExclusionsUpdatedAt = assistantExclusionsUpdatedAt
        self.updatedAt = updatedAt
    }

    /// Version 1 carried the assistant's positive list. It is read and ignored: N16 has no granting any more.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        roomCategories = try container.decodeIfPresent([String: RoomCategory].self, forKey: .roomCategories) ?? [:]
        neverRoomIDs = try container.decodeIfPresent([String].self, forKey: .neverRoomIDs) ?? []
        assistantExcludedRoomIDs = try container.decodeIfPresent([String].self,
                                                                  forKey: .assistantExcludedRoomIDs) ?? []
        assistantExclusionsUpdatedAt = try container.decodeIfPresent(Date.self,
                                                                     forKey: .assistantExclusionsUpdatedAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

/// The merge itself, without the network. A block is never undone by a merge; a revocation that landed during the
/// request stays because the caller applies this to the current document inside `GrantStore.mutate`.
public enum RoomSettingsMerge {
    public static func apply(_ remote: SharedRoomSettings, to document: inout GrantDocument) -> Bool {
        let stamp = document.roomSettingsUpdatedAt ?? .distantPast
        guard remote.updatedAt > stamp else { return false }
        document.neverRoomIDs.formUnion(remote.neverRoomIDs)
        for (room, category) in remote.roomCategories {
            document.roomCategories[room] = category
        }
        // N16: the assistant has no positive list. Only a device that really carries exclusion state may replace the
        // list, and only with a newer stamp: a fresh install or a migration must never wipe the other device's
        // exclusions with an empty set.
        if let remoteStamp = remote.assistantExclusionsUpdatedAt,
           remoteStamp > (document.assistantExclusionsUpdatedAt ?? .distantPast) {
            document.assistantExcludedRoomIDs = Set(remote.assistantExcludedRoomIDs)
            document.assistantExclusionsUpdatedAt = remoteStamp
        }
        document.roomSettingsUpdatedAt = remote.updatedAt
        return true
    }
}

public actor RoomSettingsSync {
    public static let eventType = "org.example.pling.source.roomsettings"
    public static let keyAccount = "roomsettings.key"

    private let secrets: any SecretStorage

    public init(secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant")) {
        self.secrets = secrets
    }

    /// The code for the other device. Only the user sees it; it is never logged or shown to a model.
    public func keyCode() -> String? {
        secrets.read(Self.keyAccount).map(Self.encode)
    }

    /// Creates the key once and returns its code. A second call keeps the first key.
    public func createKey() -> String? {
        if let existing = keyCode() { return existing }
        let key = Self.randomKey()
        do {
            try secrets.write(key, account: Self.keyAccount)
            return Self.encode(key)
        } catch {
            return nil
        }
    }

    /// Takes the code from the other device. A malformed code changes nothing.
    @discardableResult
    public func setKey(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Self.decode(trimmed), data.count == 32 else { return false }
        do {
            try secrets.write(data, account: Self.keyAccount)
            return true
        } catch {
            return false
        }
    }

    public func hasKey() -> Bool { secrets.read(Self.keyAccount) != nil }

    public func seal(_ settings: SharedRoomSettings) -> String? {
        guard let key = secrets.read(Self.keyAccount) else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let plain = try? encoder.encode(settings),
              let sealed = try? AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else { return nil }
        return sealed.base64EncodedString()
    }

    public func open(_ payload: String) -> SharedRoomSettings? {
        guard let key = secrets.read(Self.keyAccount),
              let sealed = Data(base64Encoded: payload),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(SharedRoomSettings.self, from: plain)
    }

    /// Sign-out: the key goes, so a later account cannot read an older ciphertext.
    public func reset() {
        secrets.delete(Self.keyAccount)
    }

    private static func randomKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess { fatalError("SecRandomCopyBytes failed: \(status)") }
        return Data(bytes)
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base += "=" }
        return Data(base64Encoded: base)
    }
}
