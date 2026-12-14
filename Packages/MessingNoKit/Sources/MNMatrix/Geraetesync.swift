import Foundation
import MNCore

/// Device-to-device settings that have no Matrix state of their own.
///
/// One account-data document carries all of them. Every entry is its own value with its own stamp, so a change on one
/// device only replaces that entry and never the whole document: last change wins per entry. Values are JSON and hold
/// no message text — bookmarks and scheduled messages travel as room/event IDs plus times, never as content.
///
/// Account data is stored on the homeserver and is private to the account, but the server operator can read it. So the
/// document names rooms and IDs only; anything that is a message stays on the device.
public enum Geraetesync {
    public static let eventType = "org.example.pling.settings"
    /// The highest format this build reads. 2 carries labels (#23).
    public static let version = 2
    /// Builds before labels read format 1 and would write a tombstone for every entry they do not know, deleting the
    /// labels on every device. A document that carries labels is therefore written as format 2, which those builds
    /// leave alone and say so; a document without labels stays format 1 and keeps them in sync as before.
    public static func format(fuer entries: [String: SyncedEntry]) -> Int {
        entries.keys.contains { $0.hasPrefix("label.") || $0.hasPrefix("labelRaum.") } ? 2 : 1
    }
    /// Gap between two reads of the document while the app is open. The Matrix SDK exposes no listener for custom
    /// account-data types, so the other device's change arrives on this beat; a local change is written at once.
    /// Deliberately slow: a settings document does not need a two-second beat, and every read costs a request.
    public static let pollInterval = Duration.seconds(10)
    /// Every nth poll also reads the notification setting, which has its own document.
    static let policyEvery = 3
    /// Every nth poll re-reads the account's room mutes, which are push rules and not part of the room list.
    static let muteEvery = 1
    /// Room data is capped so the document stays far below the server's 64 KiB limit for account data.
    public static let maxBytes = 48_000
    /// A deletion only needs to outlive the other device's next start.
    static let tombstoneRetention: TimeInterval = 14 * 24 * 3600
    /// Read marks beyond this many rooms are dropped; the newest stay.
    public static let maxReadMarks = 300
}

/// A JSON value in the synced document. Deliberately small: strings, whole numbers (times in milliseconds, counts),
/// booleans, lists and maps.
public enum SyncValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int64)
    case bool(Bool)
    case list([SyncValue])
    case map([String: SyncValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int64.self) { self = .int(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([SyncValue].self) { self = .list(value); return }
        if let value = try? container.decode([String: SyncValue].self) { self = .map(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "unbekannter Wert")
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .list(let value): try container.encode(value)
        case .map(let value): try container.encode(value)
        }
    }

    public var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    public var intValue: Int64? { if case .int(let value) = self { return value }; return nil }
    public var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var listValue: [SyncValue]? { if case .list(let value) = self { return value }; return nil }
    public var mapValue: [String: SyncValue]? { if case .map(let value) = self { return value }; return nil }
}

/// One entry: when it last changed and its value. `nil` is a tombstone: the user removed it on some device, and that
/// removal must reach the others instead of being undone by an older copy.
public struct SyncedEntry: Codable, Equatable, Sendable {
    public var t: Int64
    public var v: SyncValue?

    public init(t: Int64, v: SyncValue?) {
        self.t = t
        self.v = v
    }
}

/// The account-data document. Keys are `family.identifier`; the family never contains a dot, the identifier may.
public struct SyncedDocument: Codable, Equatable, Sendable {
    public var v: Int
    public var entries: [String: SyncedEntry]

    public init(entries: [String: SyncedEntry] = [:]) {
        self.v = Geraetesync.version
        self.entries = entries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        v = try container.decodeIfPresent(Int.self, forKey: .v) ?? 0
        entries = try container.decodeIfPresent([String: SyncedEntry].self, forKey: .entries) ?? [:]
    }

    /// Values whose entry is not a tombstone.
    public var live: [String: SyncValue] {
        entries.compactMapValues(\.v)
    }

    public var newestStamp: Int64 { entries.values.map(\.t).max() ?? 0 }

    /// Per entry the newer stamp wins. Equal stamps keep this document's value, so a device never overwrites what it
    /// just wrote with an answer to an older read. Returns whether anything changed.
    @discardableResult
    public mutating func merge(_ remote: SyncedDocument) -> Bool {
        var changed = false
        for (key, entry) in remote.entries where entry.t > (entries[key]?.t ?? .min) {
            entries[key] = entry
            changed = true
        }
        return changed
    }

    /// A stamp that is newer than everything this device has seen, also when its clock is behind the other device's.
    public func nextStamp(now: Date = Date()) -> Int64 {
        max(Int64(now.timeIntervalSince1970 * 1000), newestStamp + 1)
    }

    /// Sets a live value (`nil` writes a tombstone) and reports whether the entry actually changed.
    @discardableResult
    public mutating func set(_ key: String, _ value: SyncValue?, at stamp: Int64) -> Bool {
        let next = SyncedEntry(t: stamp, v: value)
        guard entries[key] != next else { return false }
        entries[key] = next
        return true
    }

    public func value(_ key: String) -> SyncValue? { entries[key]?.v }

    /// Drops what no longer needs to travel: old tombstones, long-past snoozes and read marks beyond the newest
    /// `Geraetesync.maxReadMarks`. Callers prune their own read marks as well, so a pruned mark is not re-added.
    public mutating func prune(now: Date = Date()) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let tombstoneMs = Int64(Geraetesync.tombstoneRetention * 1000)
        for (key, entry) in entries {
            if entry.v == nil, nowMs - entry.t > tombstoneMs {
                entries[key] = nil
                continue
            }
            if key.hasPrefix("snooze."), let until = entry.v?.intValue, until < nowMs - 86_400_000 {
                entries[key] = nil
            }
        }
        let reads = entries.filter { $0.key.hasPrefix("reading.") }.sorted { $0.value.t > $1.value.t }
        if reads.count > Geraetesync.maxReadMarks {
            for (key, _) in reads.dropFirst(Geraetesync.maxReadMarks) { entries[key] = nil }
        }
    }

    /// Shrinks the document to the account-data budget: first old read marks, then old tombstones, then the oldest
    /// optional entries. The layout keys, the focus profiles and the labels with their chats always stay. Returns the keys it dropped, so the
    /// caller can stop waiting for them to be written.
    @discardableResult
    public mutating func trim(toBytes limit: Int = Geraetesync.maxBytes) -> Set<String> {
        prune()
        var dropped = Set<String>()
        func size() -> Int { (try? JSONEncoder().encode(self))?.count ?? 0 }
        func drop(_ key: String) { entries[key] = nil; dropped.insert(key) }

        let protected: (String) -> Bool = { key in
            key == "filterOrder" || key == "railOrder" || key == "railFolders" || key == "profileActive"
                || key.hasPrefix("profile.") || key.hasPrefix("label.") || key.hasPrefix("labelRaum.")
        }
        // A story that has expired is worth less than a bookmark or a scheduled message. Status entries go first.
        while size() > limit,
              let next = entries.filter({ $0.key.hasPrefix("statusSeen.") })
                .min(by: { $0.value.t < $1.value.t })?.key {
            drop(next)
        }
        while size() > limit,
              let next = entries.filter({ $0.key.hasPrefix("reading.") && $0.value.v != nil })
                .min(by: { $0.value.t < $1.value.t })?.key {
            drop(next)
        }
        while size() > limit,
              let next = entries.filter({ $0.value.v == nil }).min(by: { $0.value.t < $1.value.t })?.key {
            drop(next)
        }
        while size() > limit,
              let next = entries.filter({ !protected($0.key) }).min(by: { $0.value.t < $1.value.t })?.key {
            drop(next)
        }
        return dropped
    }

    /// Room-keyed families as a map, e.g. every snooze. Tombstones are already gone.
    public func entries(in family: String) -> [(id: String, value: SyncValue)] {
        let prefix = family + "."
        return live.compactMap { key, value in
            guard key.hasPrefix(prefix) else { return nil }
            return (String(key.dropFirst(prefix.count)), value)
        }
    }
}

/// What the user changed compared with the last document, without knowing which setter ran. Pure, so the test can name
/// the exact entries.
public enum SyncDiff {
    public static func changed(from old: [String: SyncValue], to new: [String: SyncValue]) -> [String: SyncValue?] {
        var result: [String: SyncValue?] = [:]
        for (key, value) in new where old[key] != value {
            result.updateValue(value, forKey: key)
        }
        for key in old.keys where new[key] == nil {
            // A plain `result[key] = nil` would remove the key instead of storing the tombstone.
            result.updateValue(nil, forKey: key)
        }
        return result
    }
}
