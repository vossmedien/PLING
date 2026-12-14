import Foundation
import Testing
@testable import MNMatrix
import MNAccess
import MNTestSupport

/// The single-event MCP path itself: the server check must refuse a deleted event before the focused timeline is
/// asked for its cached copy. Parser-only tests are not enough because the old text lives in that cache.
@MainActor @Suite struct MCPEventTests {
    private func inbox() throws -> (InboxModel, URL, UserDefaults, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-event-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = Testsuite.name("mcp-event")
        let defaults = Testsuite.defaults(name: suite)
        let store = MemorySessionStore()
        try store.save(StoredSession(homeserverURL: "https://mn.test", userID: "@x:mn.test",
                                     deviceID: "DEVICE", accessToken: "token", refreshToken: nil))
        let model = InboxModel(store: store, dataDirectory: dir, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        return (model, dir, defaults, suite)
    }

    private nonisolated static func reply(_ body: [String: Any], status: Int,
                              for request: URLRequest) throws -> (Data, URLResponse) {
        let data = try JSONSerialization.data(withJSONObject: body)
        let response = try #require(HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil))
        return (data, response)
    }

    private func cleanUp(_ dir: URL, _ defaults: UserDefaults, _ suite: String) {
        Testsuite.entferne(suite)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func aRedactedEventIsRefusedAtTheEventPath() async throws {
        let (model, dir, defaults, suite) = try inbox()
        defer { cleanUp(dir, defaults, suite) }
        let eventID = "$gone", roomID = "!a:mn.test"
        model.mcpEventTransport = { request in
            try Self.reply(["event_id": eventID, "unsigned": ["redacted_because": ["type": "m.room.redaction"]]],
                           status: 200, for: request)
        }
        await #expect(throws: ReadPortError.eventUnavailable) {
            _ = try await model.mcpEvent(roomID: roomID, eventID: eventID)
        }
    }

    @Test func aDeletedEventIsRefusedAtTheEventPath() async throws {
        let (model, dir, defaults, suite) = try inbox()
        defer { cleanUp(dir, defaults, suite) }
        let eventID = "$gone", roomID = "!a:mn.test"
        model.mcpEventTransport = { request in try Self.reply([:], status: 404, for: request) }
        await #expect(throws: ReadPortError.eventUnavailable) {
            _ = try await model.mcpEvent(roomID: roomID, eventID: eventID)
        }
    }

    @Test func anAvailableEventReachesTheRoomLookup() async throws {
        let (model, dir, defaults, suite) = try inbox()
        defer { cleanUp(dir, defaults, suite) }
        let eventID = "$gone", roomID = "!a:mn.test"
        model.mcpEventTransport = { request in
            try Self.reply(["event_id": eventID, "content": ["body": "noch da"]], status: 200, for: request)
        }
        await #expect(throws: ReadPortError.roomUnavailable) {
            _ = try await model.mcpEvent(roomID: roomID, eventID: eventID)
        }
    }
}
