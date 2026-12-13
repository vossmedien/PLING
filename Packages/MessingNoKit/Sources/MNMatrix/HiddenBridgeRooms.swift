import Foundation

/// Rooms an account hid by logging one of its bridge logins out. Hiding leaves the room on the server and in the
/// bridge's portal, so the same account finds its chats again after the next login; `logout`/`disconnect` therefore
/// never leave or forget a room. Only the explicit "Entfernen und Daten löschen" removes them.
///
/// The state is per Matrix account and persisted: a restart or a later sync must not bring the chats back. A login
/// that answers again releases its rooms, and a room of a login the bridge no longer knows stays hidden.
nonisolated struct HiddenBridgeRooms: Codable, Equatable, Sendable {
    /// Room ID → login key (`network/loginID`). The key tells a returning account whose rooms to release.
    private(set) var byRoom: [String: String] = [:]

    /// One login's storage key, the same shape `BridgeLogin.key` uses.
    static func key(network: Network, loginID: String) -> String { "\(network.rawValue)/\(loginID)" }

    func hides(_ roomID: String) -> Bool { byRoom[roomID] != nil }

    /// True when this room is hidden by exactly this login, used to release a returning account only.
    func hides(_ roomID: String, by key: String) -> Bool { byRoom[roomID] == key }

    var roomIDs: Set<String> { Set(byRoom.keys) }

    func loginKeys(of network: Network) -> Set<String> {
        Set(byRoom.values.filter { $0.hasPrefix(network.rawValue + "/") })
    }

    /// The rooms one login key hides, for the explicit removal of that login.
    func rooms(hiddenBy key: String) -> Set<String> { Set(byRoom.filter { $0.value == key }.keys) }

    /// Every room a login of this network hides, for the explicit removal of the whole service.
    func rooms(of network: Network) -> Set<String> {
        Set(byRoom.filter { $0.value.hasPrefix(network.rawValue + "/") }.keys)
    }

    mutating func hide(_ roomIDs: Set<String>, by key: String) {
        for id in roomIDs where !id.isEmpty { byRoom[id] = key }
    }

    /// A login that answers again gets its rooms back. A room another login hides stays hidden.
    @discardableResult
    mutating func reveal(loginKey key: String) -> Bool {
        let before = byRoom.count
        byRoom = byRoom.filter { $0.value != key }
        return byRoom.count != before
    }

    /// A room the user removed on purpose must not stay in the hidden list either.
    mutating func forget(_ roomIDs: Set<String>) {
        for id in roomIDs { byRoom.removeValue(forKey: id) }
    }

    mutating func forget(network: Network) {
        byRoom = byRoom.filter { !$0.value.hasPrefix(network.rawValue + "/") }
    }
}
