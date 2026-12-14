import Foundation
import MatrixRustSDK

/// The own membership of a room, as the room list reports it.
public enum RoomMembership: String, Codable, Sendable {
    case joined, invited, left, banned, knocked, unknown

    init(_ membership: Membership) {
        switch membership {
        case .joined: self = .joined
        case .invited: self = .invited
        case .left: self = .left
        case .banned: self = .banned
        case .knocked: self = .knocked
        }
    }
}

/// Why a chat leaves Pling. Only a proven service-side delete may remove a chat whose messages still exist; every
/// other leave or kick keeps the chat (see `ChatRemovalRule`).
public enum ChatRemovalReason: String, Codable, Sendable {
    /// The bridge reported that the thread no longer exists at the service.
    case deletedAtService
    /// The removal started in the app with the explicit "Chat entfernen" action.
    case removedByUser
}

/// Everything the removal rule reads, as plain values, so it runs without an SDK or a server.
nonisolated struct ChatRemovalFacts: Equatable, Sendable {
    /// The room's network is one of our own bridges (an own bot or ghost is in the room). A foreign `m.bridge`
    /// (IRC, Discord community, another operator) is never one of our bridges.
    var isOwnBridgeRoom: Bool
    var isMatrixRoom: Bool
    var membership: RoomMembership
    var ownUserID: String
    /// Who sent our own `m.room.member` event, when the room still knows it.
    var memberEventSender: String?
    /// The sender is this service's own bridge bot (`mautrix-instagram`, `mautrix-whatsapp`, ...).
    var senderIsOwnBridgeBot: Bool
    /// The reason on our own membership event, exactly as the bridge wrote it.
    var membershipChangeReason: String?
    /// An `m.room.tombstone` is in the room's state; the successor must be kept, never forgotten.
    var tombstone: Bool
    /// The app saw the room joined before. Old stock that was already left when this build first ran is not
    /// removed automatically.
    var wasJoined: Bool
    /// The removal started in the app with "Chat entfernen".
    var appInitiated: Bool

    init(isOwnBridgeRoom: Bool, isMatrixRoom: Bool = false, membership: RoomMembership, ownUserID: String,
         memberEventSender: String? = nil, senderIsOwnBridgeBot: Bool = false, membershipChangeReason: String? = nil,
         tombstone: Bool = false, wasJoined: Bool, appInitiated: Bool = false) {
        self.isOwnBridgeRoom = isOwnBridgeRoom
        self.isMatrixRoom = isMatrixRoom
        self.membership = membership
        self.ownUserID = ownUserID
        self.memberEventSender = memberEventSender
        self.senderIsOwnBridgeBot = senderIsOwnBridgeBot
        self.membershipChangeReason = membershipChangeReason
        self.tombstone = tombstone
        self.wasJoined = wasJoined
        self.appInitiated = appInitiated
    }
}

enum ChatRemovalDecision: Equatable, Sendable {
    case keep
    /// Leave and forget the room, clear its notifications and local state.
    case forget(ChatRemovalReason)
    /// Keep the row, but say that the user is no longer a member.
    case keepWithNotice(String)
}

/// The one place that decides whether a room disappears because the service deleted it, or stays because the user,
/// a Matrix admin or a bridge resync ended the membership (docs/GELOESCHTE-CHATS.md).
///
/// - Only the own bridge bot's `Deleting portal` (mautrix-go `bridgev2/matrix/intent.go`) proves a service delete;
///   only then is the room forgotten automatically.
/// - A ghost admin kick, a resync kick (`User is not in remote chat`) and the user's own leave keep the chat with a
///   note. Their history is not thrown away.
/// - A tombstone keeps the old room; the successor is entered or linked, never forgotten.
/// - Old stock (already left before this build saw it joined) is never removed automatically.
public nonisolated enum ChatRemovalRule {
    /// The note a kicked member sees.
    public static let removedNotice = "Du wurdest entfernt."
    /// The chat is gone at the service for another reason than a delete (resync, service-side removal by an admin).
    public static let notInRemoteNotice = "Nicht mehr im Chat beim Dienst."
    /// The user left the chat themselves (in Pling or on another device).
    public static let ownLeaveNotice = "Du hast den Chat verlassen."
    /// The room was replaced by a tombstone; the successor stands in the list.
    public static let replacedNotice = "Dieser Raum wurde ersetzt. Der neue Raum steht in der Liste."
    /// The bridge's exact reason for a service-side delete (`bridgev2/matrix/intent.go:747`).
    public static let deleteReason = "Deleting portal"
    /// The bridge's exact reason for a resync that found the user no longer in the remote chat
    /// (`bridgev2/portal.go:5085-5104`).
    public static let resyncKickReason = "User is not in remote chat"

    /// The sender is this service's own bridge bot: same homeserver as the user and exactly the bot localpart of
    /// the room's network. A ghost, another operator's bot or a same-named account elsewhere is not.
    public static func isOwnBridgeBot(sender: String, ownUserID: String, network: Network) -> Bool {
        guard let bot = network.bridgeBotLocalpart else { return false }
        let ownServer = ownUserID.split(separator: ":").dropFirst().joined(separator: ":")
        guard !ownServer.isEmpty, sender.hasSuffix(":" + ownServer) else { return false }
        let localpart = sender.dropFirst().split(separator: ":").first.map { $0.lowercased() }
        return localpart == bot
    }

    /// Listing and forgetting are separate: an own leave hides even old stock and tombstones, without deleting
    /// history. A kick/ban, an unknown sender or a failed removal must keep its row and notice.
    static func hidesFromRoomList(membership: RoomMembership, memberEventSender: String?, ownUserID: String?) -> Bool {
        guard let ownUserID, !ownUserID.isEmpty else { return false }
        return membership == .left && memberEventSender == ownUserID
    }

    static func decide(_ facts: ChatRemovalFacts) -> ChatRemovalDecision {
        // A tombstone replaces the room. Forgetting it would lose the history the successor still needs.
        if facts.tombstone { return .keep }
        if facts.membership == .invited || facts.membership == .knocked { return .keep }
        guard facts.membership == .left || facts.membership == .banned else { return .keep }
        if facts.appInitiated { return .forget(.removedByUser) }

        if facts.isOwnBridgeRoom {
            // Old stock: only the deliberate cleanup in the settings may remove it.
            guard facts.wasJoined else { return .keep }
            // Only our own bridge bot, and only for the exact delete reason, proves that the service deleted the chat.
            if facts.senderIsOwnBridgeBot, facts.membershipChangeReason == deleteReason {
                return .forget(.deletedAtService)
            }
            if facts.membershipChangeReason == resyncKickReason {
                return .keepWithNotice(notInRemoteNotice)
            }
            // Own leave (here or on another device) is no deletion.
            if facts.memberEventSender == facts.ownUserID {
                return .keepWithNotice(ownLeaveNotice)
            }
            // A ghost admin or another member removed the user: the chat stays.
            return .keepWithNotice(removedNotice)
        }

        if facts.isMatrixRoom {
            // Own leave is no deletion; a kick by anyone else keeps the chat too.
            if facts.memberEventSender == facts.ownUserID {
                return .keepWithNotice(ownLeaveNotice)
            }
            return .keepWithNotice(removedNotice)
        }

        // A room with neither an own bridge nor a Matrix identity is kept: guessing could lose a chat.
        return .keep
    }

    /// Whether the settings cleanup may offer this room. Only own bridge rooms that the user has already left and
    /// that the app saw joined before are candidates; a plain Matrix room or foreign `m.bridge` never is.
    static func isCleanupCandidate(isOwnBridgeRoom: Bool, membership: RoomMembership, wasJoined: Bool) -> Bool {
        isOwnBridgeRoom && wasJoined && (membership == .left || membership == .banned)
    }
}

/// Groups the user left in Pling, per account and persisted. A bridge passes the leave on to the service
/// (`bridgev2/portal.go:2208-2235`); when the service refuses it, the bridge only writes an error into the room the
/// user already left, and its next participant sync joins the user again (`syncParticipants`). Without this record
/// such a group would come back without a word.
nonisolated struct LeftByUser: Codable, Equatable, Sendable {
    /// Room ID → network raw value at the moment of the leave.
    private(set) var byRoom: [String: String] = [:]

    func network(of roomID: String) -> Network? { byRoom[roomID].flatMap(Network.init(rawValue:)) }

    mutating func record(_ roomID: String, network: Network) {
        guard !roomID.isEmpty else { return }
        byRoom[roomID] = network.rawValue
    }

    /// Records a group whose leave the bridge forwards: only there can the service refuse it. A direct chat or a
    /// bridge that drops the leave comes back by design, which the confirmation already said.
    mutating func recordLeave(_ roomID: String, network: Network, isGroup: Bool) {
        guard isGroup, network != .matrix, ChatActionCatalog.supportsMatrixLeave(network) else { return }
        record(roomID, network: network)
    }

    mutating func clear(_ roomID: String) { byRoom.removeValue(forKey: roomID) }

    /// Per account defaults; the sign-out removes the key with the other account keys.
    static let key = "messingno.leftByUser.v1"

    static func load(from defaults: UserDefaults) -> LeftByUser {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LeftByUser.self, from: $0) } ?? LeftByUser()
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

extension ChatRemovalRule {
    /// The one-time message when groups left in Pling are joined again. It is an alert, not a row notice: a row
    /// notice marks a removed chat and would hide the composer of a group the user is a member of again.
    public static func returnMessage(_ returned: [(name: String, note: String)]) -> ChatActionNotice? {
        guard !returned.isEmpty else { return nil }
        let lines = returned.map { "\(Fremdtext.saeubere($0.name, grenze: 80)): \($0.note)" }
        return ChatActionNotice(title: returned.count == 1 ? "Gruppe wieder da" : "Gruppen wieder da",
                                text: lines.joined(separator: "\n\n"), isError: true)
    }

    /// The record is cleared once said, so the message joins an open one instead of replacing it unread.
    public static func joining(_ message: ChatActionNotice, to open: ChatActionNotice?) -> ChatActionNotice {
        guard let open else { return message }
        return ChatActionNotice(title: open.title, text: open.text + "\n\n" + message.text,
                                isError: open.isError || message.isError)
    }

    /// The note on a group that is joined again after the user left it in Pling.
    public static func leaveNotTakenNotice(_ network: Network) -> String {
        "\(network.displayName) hat das Verlassen nicht übernommen oder dich wieder hinzugefügt; du bist dort Mitglied."
    }

    /// Only a bridge that forwards the leave can have refused it. A Matrix room is joined again only by the user's
    /// own join, and a bridge without a forwarded leave was never asked: neither gets the note.
    static func noticeAfterReturn(leftIn network: Network?, membership: RoomMembership) -> String? {
        guard let network, network != .matrix, membership == .joined,
              ChatActionCatalog.supportsMatrixLeave(network) else { return nil }
        return leaveNotTakenNotice(network)
    }
}

/// The successor of a tombstoned room. The hint at the old room may only jump to a room the app already lists;
/// a successor nobody joined stays a note, never a guess.
public enum TombstoneSuccessor {
    public static func destination(successorRoomID: String?, knownRoomIDs: Set<String>) -> String? {
        guard let id = successorRoomID, !id.isEmpty, knownRoomIDs.contains(id) else { return nil }
        return id
    }
}

/// The gates around the server call of an automatic removal.
enum RoomRemovalGate {
    /// Local drafts, schedule and snooze may only go after the server confirmed leave/forget. Without a server
    /// room nothing can be confirmed, so nothing local is dropped.
    static func mayClearLocal(hasServerRoom: Bool) -> Bool { hasServerRoom }

    /// Directly before an automatic leave: a room the user rejoined in the meantime must not be left again.
    static func abortsAutomatic(freshMembership: RoomMembership?) -> Bool { freshMembership == .joined }

    /// The removal exclusion only covers a room that is actually gone (left/banned). A joined or invited room is
    /// visible again at once: the user rejoined or was invited anew.
    static func keepsExclusion(membership: RoomMembership) -> Bool {
        membership == .left || membership == .banned
    }
}

/// What the server call of a removal reached. Only `.removed` lets the app drop local state.
enum RoomRemovalOutcome: Equatable {
    case removed
    case failed
    case abortedRejoin
    case noServerRoom
}


