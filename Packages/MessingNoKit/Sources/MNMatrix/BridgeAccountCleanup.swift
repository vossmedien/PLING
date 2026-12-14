import Foundation

/// One room as the account cleanup sees it: plain values, so the rules run without an SDK or a server.
nonisolated struct BridgeCleanupRoom: Equatable, Sendable {
    var id: String
    var network: Network
    /// The login a personal filtering space attributed to the room, when one does.
    var loginID: String?
    /// The login of the personal filtering space this room is; nil for a normal chat.
    var spaceLoginID: String?
    var isLoginSpace: Bool
    /// The bridge wrote this room's `m.bridge`: the room is one of our bridges' portals.
    var hasBridgeFacts: Bool
}

/// Which rooms belong to one login, and which rooms a network left behind without a login.
///
/// A bridge writes the login only into its personal filtering space (`m.space.child`); a room from before the
/// spaces, a portal or admin space, or a room from the next sync carries no login fact. A service with exactly one
/// login therefore owns every room of that service. With several logins only the rooms the bridge attributed count,
/// so the chats of the other accounts stay (docs/MEHRFACHKONTEN.md).
nonisolated enum BridgeCleanupRule {
    static func rooms(of login: BridgeLogin, among rooms: [BridgeCleanupRoom],
                      loginsOfNetwork: [BridgeLogin]) -> Set<String> {
        let soleLogin = loginsOfNetwork.count == 1 && loginsOfNetwork[0].loginID == login.loginID
        var ids: Set<String> = []
        for room in rooms where room.network == login.network {
            if room.loginID == login.loginID || room.spaceLoginID == login.loginID {
                ids.insert(room.id)
            } else if soleLogin, room.loginID == nil, room.spaceLoginID == nil {
                // The sole login owns the rooms no bridge fact claims. A room or space that names another login
                // belongs to that account, even when the in-memory list has not caught up yet.
                ids.insert(room.id)
            }
        }
        return ids
    }

    /// A room of a network without any active login: its chats leave the inbox. A plain Matrix chat never does, and a
    /// login space counts for the network it names.
    static func isOrphan(_ room: BridgeCleanupRoom, networkHasLogin: Bool) -> Bool {
        guard !networkHasLogin else { return false }
        return room.isLoginSpace || room.network != .matrix
    }

    /// The proof rule for leaving an orphan: the bridge itself wrote the room's `m.bridge` (or it is a login space).
    /// A room classified for the network by its ghosts alone is hidden but kept; a foreign `m.bridge` or a plain
    /// Matrix chat never qualifies.
    static func mayLeave(_ room: BridgeCleanupRoom) -> Bool {
        room.network != .matrix && (room.hasBridgeFacts || room.isLoginSpace)
    }

    /// Whether a login the bridge's `whoami` no longer lists is really logged out. A missing login alone proves
    /// nothing: `bridgev2` skips a login its connector cannot load and still answers 200 (`loadUserLogin` with
    /// `ErrorOnUserLoginLoadFail = false`). Hiding a user's chats on that would lose them, so only positive proof
    /// counts:
    /// - this app ended exactly this login (or its whole service) itself (`BridgeStoerung.selbstBeendet`), or
    /// - the login's personal filtering space is gone. Every real logout deletes it (`UserLogin.Delete` →
    ///   `deleteSpace` → `DeleteRoom` kicks the user). The SDK's room list does not follow spaces (its membership
    ///   stayed `joined` after the leave in `Scripts/abmelden-labor.sh`), so the app's own complete bridge fetch
    ///   decides: a space it knew before the fetch and the complete answer no longer names is left.
    /// A login without a known space (Slack switches the spaces off) has no such signal: with
    /// `bridge_status_notices: errors` a `LOGGED_OUT` state sends no notice, and `cleanup_on_logout` is off, so
    /// nothing kicks the user from the portals. Unknown membership is not proof either.
    static func abmeldungBelegt(selbstBeendet: Bool, raumMitgliedschaften: [RoomMembership?]) -> Bool {
        if selbstBeendet { return true }
        return !raumMitgliedschaften.isEmpty && raumMitgliedschaften.allSatisfy { $0 == .left || $0 == .banned }
    }

    /// One room of a service whose bridge lists no login any more. `login` is the login the room's space or team
    /// names; `fremd` says a team names a login this account never saw. A room nothing names belongs to the service:
    /// it is proven only when every login this account has seen of it is proven gone, so a logout of workspace A
    /// never takes the chats of a workspace B that merely failed to load.
    static func waiseBelegt(login: String?, fremd: Bool, dienstBeendet: Bool, bekannteLogins: Set<String>,
                            belegt: (String) -> Bool) -> Bool {
        if dienstBeendet { return true }
        if let login { return belegt(login) }
        if fremd { return false }
        return !bekannteLogins.isEmpty && bekannteLogins.allSatisfy(belegt)
    }
}

/// The logout proof's memory, per account. Kept logins and marked services show their chats with "Verbindung gestört
/// – neu verbinden" until the bridge lists the login again or a proof arrives (`BridgeCleanupRule.abmeldungBelegt`).
struct BridgeStoerung: Codable, Equatable, Sendable {
    struct Login: Codable, Equatable, Sendable {
        var loginID: String
        var remoteName: String?
        var spaceRoomID: String?
        /// The active login of the same account that replaced this kept one (`InboxModel.nachfolger`). Optional: a
        /// state stored before it existed decodes without it.
        var nachfolgerID: String?
        var nachfolgerName: String?

        init(loginID: String, remoteName: String? = nil, spaceRoomID: String? = nil, nachfolgerID: String? = nil,
             nachfolgerName: String? = nil) {
            self.loginID = loginID
            self.remoteName = remoteName
            self.spaceRoomID = spaceRoomID
            self.nachfolgerID = nachfolgerID
            self.nachfolgerName = nachfolgerName
        }
    }

    /// Network raw value → logins kept despite the missing `whoami` entry.
    var logins: [String: [Login]] = [:]
    /// Networks `whoami` answers without any login while their rooms stay, with nothing that proves a logout.
    var dienste: Set<String> = []
    /// Logins (`network/loginID`) and whole services (`network/`) this app ended itself. Written by the logout and
    /// the disconnect, cleared when the bridge lists the login again. Never derived from hidden rooms: those also
    /// hold what an earlier, unproven pass hid.
    var selbstBeendet: Set<String> = []
    /// Every login (`network/loginID`) this account has seen at its bridge. A room nothing names is proven only when
    /// all of them are.
    var bekannteLogins: Set<String> = []
    /// Every personal filtering space this account has seen (room ID → `network/loginID`). The room index drops a
    /// space once the user left it, but the proof needs exactly that leave.
    var loginRaeume: [String: String] = [:]
    /// Login spaces a complete bridge fetch no longer named: the user is not in them any more.
    var verlasseneRaeume: Set<String> = []

    init() {}

    /// Every field may be missing: a state stored by an earlier version keeps what it has instead of being dropped.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        logins = try c.decodeIfPresent([String: [Login]].self, forKey: .logins) ?? [:]
        dienste = try c.decodeIfPresent(Set<String>.self, forKey: .dienste) ?? []
        selbstBeendet = try c.decodeIfPresent(Set<String>.self, forKey: .selbstBeendet) ?? []
        bekannteLogins = try c.decodeIfPresent(Set<String>.self, forKey: .bekannteLogins) ?? []
        loginRaeume = try c.decodeIfPresent([String: String].self, forKey: .loginRaeume) ?? [:]
        verlasseneRaeume = try c.decodeIfPresent(Set<String>.self, forKey: .verlasseneRaeume) ?? []
    }

    func betrifft(_ network: Network) -> Bool {
        dienste.contains(network.rawValue) || logins[network.rawValue]?.isEmpty == false
    }

    /// The proof for one login key. `raum` is a space the caller knows besides the recorded ones.
    func abmeldungBelegt(_ key: String, raum: String? = nil, mitgliedschaft: (String) -> RoomMembership?) -> Bool {
        let dienst = String(key.prefix { $0 != "/" }) + "/"
        var raeume = Set(loginRaeume.filter { $0.value == key }.keys)
        if let raum { raeume.insert(raum) }
        return BridgeCleanupRule.abmeldungBelegt(
            selbstBeendet: selbstBeendet.contains(key) || selbstBeendet.contains(dienst),
            raumMitgliedschaften: raeume.sorted().map(mitgliedschaft))
    }

    /// The logins this account has seen of one service.
    func bekannteLogins(of network: Network) -> Set<String> {
        bekannteLogins.filter { $0.hasPrefix(network.rawValue + "/") }
    }
}

/// What the app still owes after a logout. Kept in the account's defaults, so a restart or a later sync cannot bring
/// the chats back.
struct BridgeCleanupState: Codable, Equatable, Sendable {
    /// Room ID → login key (`network/loginID`, or `network/` for a whole service). The app has to leave and forget the
    /// room; it stays out of the inbox until the server confirmed that.
    var pendingRemovals: [String: String] = [:]
    /// Room ID → network. A room of a network without a login, hidden at once; left only when `mayLeave` proves it.
    var hiddenOrphans: [String: String] = [:]

    func hides(_ roomID: String) -> Bool {
        pendingRemovals[roomID] != nil || hiddenOrphans[roomID] != nil
    }
}
