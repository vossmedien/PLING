import Foundation
import MNAccess

/// The narrow seam `InboxModel` hands to the adapter. It contains closures only: no SDK handle, no room object, no
/// token. Every closure is implemented inside `InboxModel`, so the rest of the module cannot reach the SDK through it.
public struct SilentReadSource: Sendable {
    public var status: @Sendable () async throws -> PortStatus
    public var rooms: @Sendable () async throws -> [ReadRoom]
    public var messages: @Sendable (_ roomID: String, _ limit: Int, _ before: String?) async throws -> PortPage
    public var event: @Sendable (_ roomID: String, _ eventID: String) async throws -> ReadMessage?
    public var search: @Sendable (_ term: String, _ limit: Int, _ allowedRoomIDs: Set<String>) async throws -> PortPage

    public init(status: @escaping @Sendable () async throws -> PortStatus,
                rooms: @escaping @Sendable () async throws -> [ReadRoom],
                messages: @escaping @Sendable (_ roomID: String, _ limit: Int, _ before: String?) async throws -> PortPage,
                event: @escaping @Sendable (_ roomID: String, _ eventID: String) async throws -> ReadMessage?,
                search: @escaping @Sendable (_ term: String, _ limit: Int, _ allowedRoomIDs: Set<String>) async throws -> PortPage) {
        self.status = status
        self.rooms = rooms
        self.messages = messages
        self.event = event
        self.search = search
    }
}

/// Turns the seam into the port the rules use. It adds nothing and reaches nothing else.
public struct SilentReadAdapter: MessageReadPort {
    private let source: SilentReadSource

    public init(source: SilentReadSource) {
        self.source = source
    }

    public func status() async throws -> PortStatus { try await source.status() }
    public func rooms() async throws -> [ReadRoom] { try await source.rooms() }
    public func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage {
        try await source.messages(roomID, limit, before)
    }
    public func event(roomID: String, eventID: String) async throws -> ReadMessage? {
        try await source.event(roomID, eventID)
    }
    public func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage {
        try await source.search(term, limit, allowedRoomIDs)
    }
}
