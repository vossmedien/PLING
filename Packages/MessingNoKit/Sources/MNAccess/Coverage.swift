import Foundation

public enum StoreKind: String, Codable, CaseIterable, Sendable {
    case crypto
    case state
    case eventCache
    case media
    case searchIndex
}

/// Stage 0: sizes and counts only, no timeline and no name. Built by the adapter from `getStoreSizes()` and the
/// existing room summaries, so it works with the data the app already holds.
public struct PortStatus: Codable, Equatable, Sendable {
    public var appVersion: String
    public var startedAt: Date
    public var stores: [StoreKind: UInt64]
    public var roomsByNetwork: [String: Int]
    public var roomsTotal: Int
    /// Rooms whose keys this device does not have. A number, never a room.
    public var unreadableRooms: Int

    public init(appVersion: String, startedAt: Date, stores: [StoreKind: UInt64],
                roomsByNetwork: [String: Int], roomsTotal: Int, unreadableRooms: Int) {
        self.appVersion = appVersion
        self.startedAt = startedAt
        self.stores = stores
        self.roomsByNetwork = roomsByNetwork
        self.roomsTotal = roomsTotal
        self.unreadableRooms = unreadableRooms
    }
}

/// Says what an answer really covers. An empty answer without this would read as "nothing exists".
public struct Coverage: Codable, Equatable, Sendable {
    public var scope: String
    public var indexSince: Date
    public var grantedRooms: Int
    public var messagesSeen: Int
    public var unreadable: Int
    public var truncated: Bool
    public var olderThanDropped: Int
    public var note: String?

    public init(scope: String, indexSince: Date, grantedRooms: Int, messagesSeen: Int,
                unreadable: Int = 0, truncated: Bool = false, olderThanDropped: Int = 0, note: String? = nil) {
        self.scope = scope
        self.indexSince = indexSince
        self.grantedRooms = grantedRooms
        self.messagesSeen = messagesSeen
        self.unreadable = unreadable
        self.truncated = truncated
        self.olderThanDropped = olderThanDropped
        self.note = note
    }
}
