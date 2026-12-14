import Foundation
import MNCore
import os

/// `com.beeper.room_type.v2` from a room's `m.bridge`. Bridges leave the key out for groups, so a missing or unknown
/// value is `.unspecified` and counts as a group.
public nonisolated enum BridgeRoomType: String, Codable, Sendable {
    case dm
    case groupDM = "group_dm"
    case space
    /// The space bridgev2 creates per login (`personal_filtering_spaces`). It carries the login ID and is the only
    /// client-readable fact that tells two logins of the same network apart.
    case personalFilteringSpace = "personal_filtering_space"
    case unspecified

    init(value: Any?) {
        self = (value as? String).flatMap(Self.init(rawValue:)) ?? .unspecified
    }
}

/// `other`: no bridged room, fewer than three members and no `m.direct`.
public enum ChatKind: String, Sendable {
    case direct, group, other
}

/// The kind switch inside one service: a direct chat, a channel of the workspace, or a group. Slack tells its
/// channels from group DMs through `m.bridge` (`group_dm` for a group DM, nothing for a channel), so the switch
/// follows the bridge and not the member count.
public enum RoomKind: String, CaseIterable, Sendable, Hashable {
    case direct, channel, group

    /// The service's own word for the kind. Only Slack has channels; every other bridge gets direct chats and groups.
    public func label(_ network: Network) -> String {
        switch self {
        case .direct: network == .slack ? "Direktnachrichten" : "Direkt"
        case .channel: "Kanäle"
        case .group: "Gruppen"
        }
    }

    /// What one room is, from the bridge's own type. A missing type is a channel on Slack (m.bridge leaves it out
    /// for channels) and a group everywhere else. A room that is neither direct nor a group (`.other`) is never
    /// counted as a direct chat: the kind switch must not move an unknown room into "Direktnachrichten".
    public static func of(network: Network, bridgeType: BridgeRoomType?, isDirect: Bool, isGroup: Bool) -> RoomKind {
        if isDirect || bridgeType == .dm { return .direct }
        if bridgeType == .groupDM { return .group }
        if network == .slack { return .channel }
        return .group
    }
}

/// Why a room has its time. Only `.message` sorts: invites, joins and state events say nothing about a conversation.
public enum RoomActivity: Sendable, Hashable {
    case message(Date)
    case noMessage
}

/// What a room says about itself, as plain values, so that the rules below run without the SDK.
nonisolated struct RoomFacts: Sendable {
    var homeserver: String
    var name: String
    var topic: String?
    var isInvite: Bool
    /// `m.direct`.
    var isDirectFlag: Bool
    var inviter: String?
    var heroes: [String]
    /// `io.element.functional_members`: the bridge bot, often the user's own ghost as well.
    var serviceMembers: [String]
    var joinedMembers: Int
    /// The larger of joined and active members.
    var memberEstimate: Int
    /// Nil while the power levels are not known.
    var canSend: Bool?
    /// Nil while `m.bridge` is unknown, or when the room has none.
    var bridgeType: BridgeRoomType?
    /// What the room list names as newest, or the message a look-up found behind it.
    var latest: LatestFact = .none
}

struct RoomClassification: Equatable, Sendable {
    var network: Network
    var kind: ChatKind
    /// The kind switch's value inside the service.
    var roomKind: RoomKind
    var isStatusFeed: Bool
    var isFollowedByDetection: Bool
    var activity: RoomActivity
    var preview: String
    var lastSender: String?
    var isOwnLast: Bool
    /// The newest message is a voice message.
    var isVoiceLast: Bool
    /// Its length when known, for the microphone/duration fallback.
    var voiceSeconds: TimeInterval?
    /// The newest message cannot be decrypted here; nil otherwise.
    var keyFailure: KeyFailure?
    /// The newest message's sender id, see `RoomSummary.lastSenderID`.
    var lastSenderID: String? = nil
}

/// The one place that decides what kind of chat a room is. Mac and iPhone only show the result.
nonisolated enum RoomClassifier {
    /// Everything but `m.bridge` is a stand-in for it: bridges mark rooms differently, and the member count cannot
    /// tell a chat from a small group. Direct chats on WhatsApp have two ghosts, 10 of the 52 groups have at most one.
    static func classify(_ facts: RoomFacts) -> RoomClassification {
        let members = facts.heroes + facts.serviceMembers + [facts.inviter].compactMap { $0 }
        let network = Network.detect(userIDs: members, homeserver: facts.homeserver)
        let kind = kind(of: facts, network: network)
        let isStatusFeed = StatusFeedRule.isStatusFeed(name: facts.name, topic: facts.topic)
        let followed = FollowedChat.detect(isDirect: kind == .direct, isInvite: facts.isInvite, isStatusFeed: isStatusFeed,
                                           canSend: facts.canSend, members: facts.memberEstimate)
        var classification = RoomClassification(network: network, kind: kind,
                                                roomKind: RoomKind.of(network: network, bridgeType: facts.bridgeType,
                                                                      isDirect: kind == .direct, isGroup: kind == .group),
                                                isStatusFeed: isStatusFeed, isFollowedByDetection: followed,
                                                activity: .noMessage, preview: "", lastSender: nil, isOwnLast: false,
                                                isVoiceLast: false, voiceSeconds: nil, keyFailure: nil)
        if case .message(let message) = facts.latest {
            classification.activity = .message(message.date)
            classification.preview = message.preview
            classification.lastSender = message.sender
            classification.isOwnLast = message.isOwn
            classification.isVoiceLast = message.isVoice
            classification.voiceSeconds = message.voiceSeconds
            classification.keyFailure = message.keyFailure
            classification.lastSenderID = message.senderID
        }
        return classification
    }

    private static func kind(of facts: RoomFacts, network: Network) -> ChatKind {
        if let type = facts.bridgeType { return type == .dm ? .direct : .group }
        if facts.isDirectFlag { return .direct }
        // Slack leaves the type out for its channels. A room with few known members is still a channel there, never
        // a direct chat; its DMs always carry `dm`.
        if network == .slack { return .group }
        if network != .matrix, looksDirect(facts) { return .direct }
        return facts.memberEstimate >= 3 ? .group : .other
    }

    /// Until `m.bridge` is known. A count of zero means the room's members are not known yet.
    private static func looksDirect(_ facts: RoomFacts) -> Bool {
        if facts.topic?.lowercased().contains("private chat") == true { return true }
        return facts.joinedMembers > 0 && facts.joinedMembers - facts.serviceMembers.count <= 2
    }
}

extension RoomSummary {
    /// The only place these fields are filled. Filter, `previewLine`, `notificationSource` and `PersonIndex` read them.
    mutating func apply(_ classification: RoomClassification) {
        network = classification.network
        isDirect = classification.kind == .direct
        isGroup = classification.kind == .group
        roomKind = classification.roomKind
        isStatusFeed = classification.isStatusFeed
        isFollowedByDetection = classification.isFollowedByDetection
        if case .message(let date) = classification.activity { timestamp = date } else { timestamp = nil }
        preview = classification.preview
        lastSender = classification.lastSender
        isOwnLast = classification.isOwnLast
        // The row needs these two to offer the local voice preview at all; without them `isVoiceLast` stayed false
        // in the real room-list path and the feature never ran.
        isVoiceLast = classification.isVoiceLast
        voiceSeconds = classification.voiceSeconds
        keyFailure = classification.keyFailure
        lastSenderID = classification.lastSenderID
        // Status rooms are a passive feed, they never raise a badge. The newest message being the user's own is not
        // incoming mail.
        if isStatusFeed || isOwnLast {
            unread = 0
            mentions = 0
        }
    }
}

/// Rooms per service for finding A and D of docs/BRIDGE-WEG.md. Numbers only: no room, no name, no person.
struct RoomActivityCounts: Equatable {
    struct Row: Equatable {
        var invited = 0
        /// A `.remoteInvite` left behind in a joined room.
        var leftoverInvite = 0
        var neither = 0
        /// `m.direct`.
        var directFlag = 0
        var message = 0
        var noMessage = 0
        var history = 0
    }

    private(set) var rows: [Network: Row] = [:]

    init(rooms: [RoomSummary]) {
        for room in rooms {
            var row = rows[room.network, default: Row()]
            if room.isInvite {
                row.invited += 1
            } else if room.hasLeftoverInvite {
                row.leftoverInvite += 1
            } else {
                row.neither += 1
            }
            if room.isDirectOnServer { row.directFlag += 1 }
            if room.isImported {
                row.history += 1
            } else if room.timestamp != nil {
                row.message += 1
            } else {
                row.noMessage += 1
            }
            rows[room.network] = row
        }
    }

    func log(to logger: Logger) {
        for network in Network.allCases {
            guard let row = rows[network] else { continue }
            logger.notice("activity \(network.rawValue, privacy: .public) invited \(row.invited, privacy: .public) leftover invite \(row.leftoverInvite, privacy: .public) neither \(row.neither, privacy: .public) m.direct \(row.directFlag, privacy: .public) message \(row.message, privacy: .public) no message \(row.noMessage, privacy: .public) history \(row.history, privacy: .public)")
        }
    }
}
