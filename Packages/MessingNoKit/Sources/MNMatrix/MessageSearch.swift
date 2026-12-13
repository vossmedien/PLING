import Foundation

/// One message found by server-side full-text search.
public struct SearchHit: Identifiable, Hashable, Sendable {
    public let id: String        // event id
    public let roomID: String
    public let senderID: String
    /// Display name from the search response's profile info (falls back to the user id's localpart).
    public let senderName: String
    public let body: String
    public let timestamp: Date
}

/// Full-text search over all (unencrypted) bridged rooms via the Matrix `/search` API.
public struct MessageSearch: Sendable {
    public let homeserver: URL
    public let accessToken: String
    public var session: URLSession = .shared

    public init(homeserver: URL, accessToken: String) {
        self.homeserver = homeserver
        self.accessToken = accessToken
    }

    public func search(_ term: String, limit: Int = 30, roomIDs: [String]? = nil) async throws -> [SearchHit] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }
        var request = URLRequest(url: homeserver.appendingPathComponent("_matrix/client/v3/search"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var filter: [String: Any] = ["limit": limit]
        if let roomIDs { filter["rooms"] = roomIDs }
        let body: [String: Any] = ["search_categories": ["room_events": [
            "search_term": query, "order_by": "recent", "keys": ["content.body"], "filter": filter,
            "event_context": ["before_limit": 0, "after_limit": 0, "include_profile": true],
        ]]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [SearchHit] {
        struct Response: Decodable {
            struct Categories: Decodable { let room_events: RoomEvents }
            struct RoomEvents: Decodable { let results: [Result]? }
            struct Result: Decodable { let result: Event; let context: Context? }
            struct Context: Decodable {
                struct Profile: Decodable { let displayname: String? }
                let profile_info: [String: Profile]?
            }
            struct Event: Decodable {
                struct Content: Decodable { let body: String? }
                let event_id: String
                let room_id: String
                let sender: String
                let origin_server_ts: Double
                let content: Content
            }
            let search_categories: Categories
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return (decoded.search_categories.room_events.results ?? []).compactMap { item in
            let e = item.result
            guard let body = e.content.body, !body.isEmpty else { return nil }
            let localpart = e.sender.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? e.sender
            let name = item.context?.profile_info?[e.sender]?.displayname ?? localpart
            return SearchHit(id: e.event_id, roomID: e.room_id, senderID: e.sender, senderName: name, body: body,
                             timestamp: Anzeigezeit.neueste(Date(timeIntervalSince1970: e.origin_server_ts / 1000)))
        }
    }
}
