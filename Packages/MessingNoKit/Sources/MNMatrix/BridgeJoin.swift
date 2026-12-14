import Foundation

/// The way into an invited room.
///
/// A plain join is a membership event, and while a login lives a bridge reports everything up to it as read to the
/// contact (docs/BRIDGE-WEG.md, finding E). A join that carries the bridge's own name as marker is dropped by the
/// bridge before that happens. An unknown or wrong name does not protect, so a bridge without a verified name gets
/// no join at all, and a failed marker join never falls back to the plain one.
enum BridgeJoin {
    static let markerKey = "fi.mau.double_puppet_source"

    enum Route: Equatable, Sendable {
        /// A bridged room: join over the REST API with this marker.
        case marker(String)
        /// A real Matrix room: the SDK's join.
        case matrix
        /// A bridge whose name is not verified, or an invite that cannot be told apart from one.
        case refused
    }

    enum Failure: Error, Equatable {
        case refused
        case notSignedIn
        case badRoomID
        case status(Int)
    }

    /// `network` comes from the invite's members and inviter, see `Network.detect`.
    static func route(network: Network, inviter: String?, homeserver: String) -> Route {
        guard let inviter, !homeserver.isEmpty else { return .refused }
        if network == .matrix { return looksBridged(inviter, on: homeserver) ? .refused : .matrix }
        // The members come from the invite, which any server can fill, and a marker route joins without being asked.
        // The inviter is the one part a foreign server cannot make up.
        guard inviter.hasSuffix(":" + homeserver) else { return .refused }
        return network.bridgeName.map(Route.marker) ?? .refused
    }

    /// Every bridge puts a `…bot` and its `prefix_id` ghosts on the user's own server, also one this app has never
    /// heard of. In doubt a real person's invite stays closed, a bridge's would confirm.
    private static func looksBridged(_ userID: String, on homeserver: String) -> Bool {
        guard userID.hasSuffix(":" + homeserver) else { return false }
        let localpart = (userID.drop { $0 == "@" }.split(separator: ":").first ?? "").lowercased()
        return localpart.hasSuffix("bot") || localpart.contains("_")
    }

    /// A failure stays a failure: `plain` is not an alternative to the marker, it is what the marker prevents.
    @MainActor static func perform(_ route: Route, withMarker: (String) async throws -> Void, plain: () async throws -> Void) async throws {
        switch route {
        case .marker(let name): try await withMarker(name)
        case .matrix: try await plain()
        case .refused: throw Failure.refused
        }
    }

    static func request(homeserver: String, roomID: String, accessToken: String, marker: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let room = roomID.addingPercentEncoding(withAllowedCharacters: pathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(room)/join") else { throw Failure.badRoomID }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [markerKey: marker])
        return request
    }

    private static let pathSegment = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Throws unless the server answered 2xx.
    @MainActor static func send(_ request: URLRequest, with transport: (URLRequest) async throws -> (Data, URLResponse)) async throws {
        let (_, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.status(status) }
    }
}

/// Rooms the automatic join passes over for now. The REST join bypasses the SDK, so a joined room stays invited
/// here until the next sync. The server would accept a second join, but it is pointless; a failed one waits a
/// moment instead of repeating with every room update.
struct PendingJoins {
    static let afterJoin = Duration.seconds(300)
    static let afterFailure = Duration.seconds(60)

    private var heldUntil: [String: ContinuousClock.Instant] = [:]

    func isHeld(_ id: String, at now: ContinuousClock.Instant = .now) -> Bool {
        heldUntil[id].map { now < $0 } ?? false
    }

    mutating func hold(_ id: String, for duration: Duration, from now: ContinuousClock.Instant = .now) {
        heldUntil[id] = now + duration
    }

    /// A room no longer invited changed its membership, which ends the wait.
    mutating func keep(invited: Set<String>) {
        heldUntil = heldUntil.filter { invited.contains($0.key) }
    }
}
