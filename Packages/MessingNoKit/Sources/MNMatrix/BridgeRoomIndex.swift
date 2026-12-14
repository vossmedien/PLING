import Foundation
import os

/// Path segment for a user, a room or a type in a Matrix URL. Shared by the two reads below.
private let bridgePathSegment = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

/// The service-side mute the bridge writes as room account data `com.beeper.mute` after the service answered.
/// `muted_until` is `-1` for forever, `0` for not muted, otherwise the end in Unix milliseconds.
public struct BridgeMuteState: Codable, Equatable, Sendable {
    public var mutedUntil: Int64

    public init(mutedUntil: Int64) { self.mutedUntil = mutedUntil }

    public func isMuted(at now: Date = Date()) -> Bool {
        if mutedUntil < 0 { return true }
        if mutedUntil == 0 { return false }
        return Double(mutedUntil) / 1000 > now.timeIntervalSince1970
    }
}

/// `network.id` and `channel.id` from a room's `m.bridge`: the Slack team and channel, for example.
public struct BridgeRoomRef: Codable, Equatable, Sendable {
    public var networkID: String?
    public var channelID: String?

    public init(networkID: String? = nil, channelID: String? = nil) {
        self.networkID = networkID
        self.channelID = channelID
    }
}

/// What `m.bridge` says about one room: the chat type, the bridge's own IDs and the action flags it advertises.
/// Nil means the bridge did not say: unknown is not the same as "cannot".
public struct BridgeRoomInfo: Codable, Equatable, Sendable {
    public var type: BridgeRoomType
    public var ref: BridgeRoomRef?
    /// `channel.com.beeper.user_blocked` in `m.bridge`, written after the service confirmed the block.
    public var userBlocked: Bool
    /// `channel.com.beeper.message_request`: a message request the user has not accepted yet.
    public var messageRequest: Bool
    public var features: BridgeRoomFeatures?
    /// `protocol.id` of the same event: the bridge's network id ("whatsapp", "slack"), not the room's network from
    /// its ghosts. Only a personal filtering space needs it, to name the service before the room list is read.
    public var protocolID: String?
    /// `channel.receiver` of a personal filtering space: the bridge's own login ID (`user_login.id`). Nil for every
    /// other room, where the same key names the chat partner.
    public var loginID: String?
    /// State keys of the space's `m.space.child` events: the rooms this login owns. Empty for a normal room.
    public var children: [String]

    public init(type: BridgeRoomType = .unspecified, ref: BridgeRoomRef? = nil, userBlocked: Bool = false,
                messageRequest: Bool = false, features: BridgeRoomFeatures? = nil,
                protocolID: String? = nil, loginID: String? = nil, children: [String] = []) {
        self.type = type
        self.ref = ref
        self.userBlocked = userBlocked
        self.messageRequest = messageRequest
        self.features = features
        self.protocolID = protocolID
        self.loginID = loginID
        self.children = children
    }

    private enum CodingKeys: String, CodingKey {
        case type, ref, userBlocked, messageRequest, features, protocolID, loginID, children
    }

    /// A stored index from before the action flags, the ref or the login facts has fewer keys; the missing ones must
    /// not lose the room.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(BridgeRoomType.self, forKey: .type) ?? .unspecified
        ref = try container.decodeIfPresent(BridgeRoomRef.self, forKey: .ref)
        userBlocked = try container.decodeIfPresent(Bool.self, forKey: .userBlocked) ?? false
        messageRequest = try container.decodeIfPresent(Bool.self, forKey: .messageRequest) ?? false
        features = try container.decodeIfPresent(BridgeRoomFeatures.self, forKey: .features)
        protocolID = try container.decodeIfPresent(String.self, forKey: .protocolID)
        loginID = try container.decodeIfPresent(String.self, forKey: .loginID)
        children = try container.decodeIfPresent([String].self, forKey: .children) ?? []
    }
}

/// The `m.bridge` facts of each room, kept in the account's settings. Room IDs, types, the bridge's own
/// network/channel IDs and action flags only, no names.
///
/// A room without `m.bridge` is remembered too. Otherwise every such room would call for a full fetch each minute.
struct BridgeRoomIndex: Codable, Equatable, Sendable {
    private(set) var infos: [String: BridgeRoomInfo] = [:]
    private(set) var unbridged: Set<String> = []
    /// Room account data `com.beeper.mute`, read only. No entry: not read yet or no mute.
    private(set) var mutes: [String: BridgeMuteState] = [:]
    /// Room ID → login ID of the personal filtering space that owns it. Derived from the spaces' `m.space.child`
    /// events, so the rooms themselves need no extra state (bridgev2 writes `m.space.parent` only for parent portals).
    private(set) var loginByRoom: [String: String] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey { case infos, unbridged, types, mutes, loginByRoom }

    /// Older accounts stored only `types`/`unbridged`; the missing keys must not throw the whole index away.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let infos = try container.decodeIfPresent([String: BridgeRoomInfo].self, forKey: .infos) {
            self.infos = infos
        } else if let old = try container.decodeIfPresent([String: BridgeRoomType].self, forKey: .types) {
            infos = old.mapValues { BridgeRoomInfo(type: $0) }
        }
        unbridged = try container.decodeIfPresent(Set<String>.self, forKey: .unbridged) ?? []
        mutes = try container.decodeIfPresent([String: BridgeMuteState].self, forKey: .mutes) ?? [:]
        loginByRoom = try container.decodeIfPresent([String: String].self, forKey: .loginByRoom) ?? [:]
        if loginByRoom.isEmpty { rebuildLoginRooms() }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(infos, forKey: .infos)
        try container.encode(unbridged, forKey: .unbridged)
        try container.encode(mutes, forKey: .mutes)
        try container.encode(loginByRoom, forKey: .loginByRoom)
    }

    /// Nil: the room has no `m.bridge`, or nobody has looked yet.
    func type(of roomID: String) -> BridgeRoomType? { infos[roomID]?.type }

    func ref(of roomID: String) -> BridgeRoomRef? { infos[roomID]?.ref }

    /// What the bridge said about the room. Nil: no `m.bridge`, or nobody has looked yet.
    func info(of roomID: String) -> BridgeRoomInfo? { infos[roomID] }

    /// The service-side mute. Nil: no account data, or nobody has read it.
    func serviceMute(of roomID: String) -> BridgeMuteState? { mutes[roomID] }

    /// The login a room belongs to, when the bridge created a personal filtering space for it. Nil for a room the
    /// bridge has not put into a login's space: the old single entry keeps it (docs/MEHRFACHKONTEN.md).
    func loginID(of roomID: String) -> String? {
        if infos[roomID]?.type == .personalFilteringSpace { return nil }
        return loginByRoom[roomID]
    }

    /// True for the per-login space itself, which never appears as a chat.
    func isLoginSpace(_ roomID: String) -> Bool {
        infos[roomID]?.type == .personalFilteringSpace
    }

    /// Every personal filtering space the index has seen: room ID, login ID and the bridge's network id.
    var loginSpaces: [(roomID: String, loginID: String, protocolID: String?)] {
        infos.compactMap { roomID, info in
            guard info.type == .personalFilteringSpace, let loginID = info.loginID else { return nil }
            return (roomID, loginID, info.protocolID)
        }
    }

    /// Every personal filtering space of any service in the index.
    var allLoginSpaceRoomIDs: Set<String> {
        Set(infos.compactMap { $0.value.type == .personalFilteringSpace ? $0.key : nil })
    }

    /// Rebuilds the room → login map from the spaces' child lists. A room reachable from two spaces keeps the login
    /// of the space whose ID sorts first, so repeated reads stay stable.
    private mutating func rebuildLoginRooms() {
        var map: [String: String] = [:]
        for (roomID, loginID, _) in loginSpaces.sorted(by: { $0.roomID < $1.roomID }) {
            for child in infos[roomID]?.children ?? [] where map[child] == nil {
                map[child] = loginID
            }
        }
        // A space is not a chat and never points at itself.
        for (roomID, info) in infos where info.type == .personalFilteringSpace { map[roomID] = nil }
        loginByRoom = map
    }

    /// Takes a whole fetch at once: rebuilding the map after every room is quadratic on a large account.
    mutating func setAll(_ entries: [(roomID: String, info: BridgeRoomInfo?)]) {
        for entry in entries {
            if let info = entry.info {
                unbridged.remove(entry.roomID)
                infos[entry.roomID] = info
            } else {
                infos[entry.roomID] = nil
                unbridged.insert(entry.roomID)
            }
        }
        rebuildLoginRooms()
    }

    /// A login is gone from the bridge (logged out): its rooms fall back to the service entry. The space fact stays
    /// but no longer names children or the login, so neither a later fetch nor a failed `whoami` can resurrect the
    /// logged-out login from its own space.
    mutating func forgetLogins(_ loginIDs: Set<String>) {
        guard !loginIDs.isEmpty else { return }
        loginByRoom = loginByRoom.filter { !loginIDs.contains($0.value) }
        for (roomID, info) in infos where info.type == .personalFilteringSpace {
            if let loginID = info.loginID, loginIDs.contains(loginID) {
                infos[roomID]?.children = []
                infos[roomID]?.loginID = nil
            }
        }
    }

    func knows(_ roomID: String) -> Bool { infos[roomID] != nil || unbridged.contains(roomID) }

    mutating func set(_ type: BridgeRoomType?, ref: BridgeRoomRef? = nil, for roomID: String) {
        if let type {
            var info = infos[roomID] ?? BridgeRoomInfo()
            info.type = type
            if let ref, ref.networkID != nil || ref.channelID != nil { info.ref = ref }
            infos[roomID] = info
            unbridged.remove(roomID)
        } else if let ref, ref.networkID != nil || ref.channelID != nil {
            var info = infos[roomID] ?? BridgeRoomInfo()
            info.ref = ref
            infos[roomID] = info
            unbridged.remove(roomID)
        } else {
            infos[roomID] = nil
            unbridged.insert(roomID)
        }
        rebuildLoginRooms()
    }

    /// Takes what one read of a single room found, for the confirmation of an action.
    mutating func set(_ info: BridgeRoomInfo, for roomID: String) {
        unbridged.remove(roomID)
        infos[roomID] = info
        rebuildLoginRooms()
    }

    /// Nil forgets a state the app just superseded with its own order; the next read brings the truth.
    mutating func setServiceMute(_ mute: BridgeMuteState?, for roomID: String) {
        mutes[roomID] = mute
    }

    /// Takes over a fetch. A room the answer left out keeps every fact known about it, or is settled as looked at
    /// when nothing is; a room the answer describes follows the server. Rooms nobody asks for any more go.
    /// The service-side mute is not part of this fetch and survives as long as its room does.
    mutating func merge(_ fetched: BridgeRoomIndex, asked: Set<String>) {
        var next = fetched
        for roomID in asked where !next.knows(roomID) {
            if let info = infos[roomID] {
                next.infos[roomID] = info
            } else {
                next.unbridged.insert(roomID)
            }
        }
        for (roomID, mute) in mutes where next.knows(roomID) { next.mutes[roomID] = mute }
        let previousLoginRooms = loginByRoom
        let previousSpaceByLogin = Dictionary(loginSpaces.map { ($0.loginID, $0.roomID) }, uniquingKeysWith: { first, _ in first })
        let fetchedSpaces = Set(next.loginSpaces.map(\.roomID))
        self = next
        rebuildLoginRooms()
        // A room the answer left out keeps the login it had, unless its space came in the same answer: then that
        // child list is the truth, and a room it no longer names has left the login (moved or removed).
        for (roomID, loginID) in previousLoginRooms
        where loginByRoom[roomID] == nil && infos[roomID] != nil && !isLoginSpace(roomID) {
            guard let space = previousSpaceByLogin[loginID], !fetchedSpaces.contains(space) else { continue }
            loginByRoom[roomID] = loginID
        }
    }
}

/// One read of `m.bridge` and `com.beeper.room_features` for all rooms: a sliding sync request on a connection of its
/// own, next to the SDK's.
///
/// It only reads. No event is written, so it cannot cause an implicit read receipt (docs/BRIDGE-WEG.md, finding E).
/// `set_presence` stays at the server's default on purpose: the SDK's sync asks for the same on this device, and
/// anything else would change the presence that sync keeps up. Without extensions, no to-device message or device
/// list change is taken away from the SDK's connection.
enum BridgeRoomFetch {
    static let connectionID = "messingno-bridge-info"
    static let roomLimit = 1000

    enum Failure: Error, Equatable {
        case badHomeserver
        case status(Int)
        case malformed
    }

    struct Result: Equatable, Sendable {
        var rooms: BridgeRoomIndex
        /// All rooms the server has, also past `roomLimit`.
        var total: Int
        /// Every room ID the answer named, joined or invited, whatever its `m.bridge` says.
        var roomIDs: Set<String> = []
        /// The answer names every room the server has: a count is there, nothing was skipped, and the entries match
        /// it up to the limit. Only such an answer can prove that a room is gone.
        var complete = false
    }

    static func request(homeserver: String, accessToken: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0") else {
            throw Failure.badHomeserver
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The state key holds the bridge's identity, so only `*` can name the event.
        let list: [String: Any] = ["ranges": [[0, roomLimit - 1]], "timeline_limit": 1,
                                   "required_state": [["m.bridge", "*"], ["com.beeper.room_features", "*"],
                                                      ["m.space.child", "*"]]]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["conn_id": connectionID, "lists": ["bridge": list]])
        return request
    }

    /// Read by hand, one odd room must not lose the others. Whatever else the answer carries is dropped right here.
    static func decode(_ data: Data) throws -> Result {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], json["pos"] is String else {
            throw Failure.malformed
        }
        var index = BridgeRoomIndex()
        var entries: [(roomID: String, info: BridgeRoomInfo?)] = []
        let raeume = json["rooms"] as? [String: Any]
        entries.reserveCapacity(raeume?.count ?? 0)
        var heil = raeume != nil
        for (roomID, eintrag) in raeume ?? [:] {
            guard let room = eintrag as? [String: Any] else {
                heil = false
                continue
            }
            if isJoined(room) { entries.append((roomID, bridgeInfo(in: room))) }
        }
        index.setAll(entries)
        let list = (json["lists"] as? [String: Any])?["bridge"] as? [String: Any]
        let count = list?["count"] as? Int
        let ids = Set(raeume.map { Array($0.keys) } ?? [])
        // Complete only within the one range: past the limit the newest rooms come first and a quiet login space sorts
        // out of it, so its absence proves nothing.
        let complete = heil && count.map { $0 <= roomLimit && ids.count == $0 } == true
        return Result(rooms: index, total: count ?? 0, roomIDs: ids, complete: complete)
    }

    /// An invite carries no state, so saying nothing about `m.bridge` means nothing yet.
    private static func isJoined(_ room: [String: Any]) -> Bool {
        room["invite_state"] == nil && room["stripped_state"] == nil && (room["membership"] as? String ?? "join") == "join"
    }

    /// A room can hold one event per bridge. The order of the state keys keeps the choice the same on every fetch.
    /// Type, `network.id`/`channel.id` and the action flags come from the same pair of events.
    static func bridgeInfo(in room: [String: Any]) -> BridgeRoomInfo? {
        let state = room["required_state"] as? [[String: Any]] ?? []
        let events = state
            .filter { $0["type"] as? String == "m.bridge" }
            .sorted { $0["state_key"] as? String ?? "" < $1["state_key"] as? String ?? "" }
        guard !events.isEmpty else { return nil }
        let chosen = events.first {
            BridgeRoomType(value: content(of: $0)?["com.beeper.room_type.v2"]) != .unspecified
        } ?? events[0]
        let bridgeContent = content(of: chosen)
        let type = BridgeRoomType(value: bridgeContent?["com.beeper.room_type.v2"])
        let networkID = (bridgeContent?["network"] as? [String: Any])?["id"] as? String
        let channelID = (bridgeContent?["channel"] as? [String: Any])?["id"] as? String
        let ref = networkID == nil && channelID == nil ? nil : BridgeRoomRef(networkID: networkID, channelID: channelID)
        let channel = bridgeContent?["channel"] as? [String: Any] ?? [:]
        let key = chosen["state_key"] as? String ?? ""
        // `channel.receiver` names the chat partner in a normal portal and the login in a personal filtering space.
        let receiver = channel["receiver"] as? String
        let protocolID = (bridgeContent?["protocol"] as? [String: Any])?["id"] as? String
        // An empty `m.space.child` content (`{}`) is how the bridge removes a chat from the space; only a child that
        // still names a server to join by counts.
        let children = state
            .filter { $0["type"] as? String == "m.space.child" }
            .filter { event in
                guard let content = content(of: event),
                      let via = content["via"] as? [String], !via.isEmpty else { return false }
                return true
            }
            .compactMap { $0["state_key"] as? String }
            .filter { !$0.isEmpty }
            .sorted()

        let featureEvents = state
            .filter { $0["type"] as? String == "com.beeper.room_features" }
            .sorted { $0["state_key"] as? String ?? "" < $1["state_key"] as? String ?? "" }
        let features = (featureEvents.first { ($0["state_key"] as? String ?? "") == key } ?? featureEvents.first)
            .flatMap { features(in: content(of: $0) ?? [:]) }

        return BridgeRoomInfo(type: type, ref: ref,
                              userBlocked: channel["com.beeper.user_blocked"] as? Bool ?? false,
                              messageRequest: channel["com.beeper.message_request"] as? Bool ?? false,
                              features: features,
                              protocolID: protocolID,
                              loginID: type == .personalFilteringSpace ? receiver : nil,
                              children: children)
    }

    private static func content(of event: [String: Any]) -> [String: Any]? {
        event["content"] as? [String: Any]
    }

    /// The flags this app acts on. A missing flag stays nil: unknown is not "cannot".
    static func features(in content: [String: Any]) -> BridgeRoomFeatures {
        let actions = content["member_actions"] as? [String: Any] ?? [:]
        return BridgeRoomFeatures(
            readReceipts: content["read_receipts"] as? Bool,
            deleteChat: content["delete_chat"] as? Bool,
            deleteChatForEveryone: content["delete_chat_for_everyone"] as? Bool,
            blockUser: content["block_user"] as? Bool,
            noUnblock: content["no_unblock"] as? Bool,
            canLeave: supportLevel(actions["leave"]),
            reaction: supportLevel(content["reaction"]),
            reactionCount: content["reaction_count"] as? Int,
            allowedReactions: content["allowed_reactions"] as? [String],
            customEmojiReactions: content["custom_emoji_reactions"] as? Bool,
            locationMessage: supportLevel(content["location_message"]),
            poll: supportLevel(content["poll"]),
            pollEnd: supportLevel(content["poll_end"]),
            // 0 means "the bridge did not say" (`omitzero` writes no field): unknown, not "zero answers".
            pollMaxOptions: (content["poll_max_options"] as? Int).flatMap { $0 > 0 ? $0 : nil },
            pollHiddenVotes: supportLevel(content["poll_hidden_votes"]),
            // `omitzero`: the Slack bridge (threads only) and WhatsApp announcement groups write no `reply`.
            reply: supportLevel(content["reply"]) ?? false,
            // `omitzero` again: a bridge without edits (Reddit, Nextcloud Talk) writes no `edit`.
            edit: supportLevel(content["edit"]) ?? false,
            // `jsontime.Seconds` is a number of seconds; 0 or a missing key means no limit.
            editMaxAge: (content["edit_max_age"] as? NSNumber).flatMap { $0.doubleValue > 0 ? $0.doubleValue : nil },
            editMaxCount: (content["edit_max_count"] as? Int).flatMap { $0 > 0 ? $0 : nil })
    }

    /// `fully_supported` and `partial` both mean the action exists; the bridges write either the name or the number.
    private static func supportLevel(_ value: Any?) -> Bool? {
        switch value {
        case let text as String:
            switch text {
            case "fully_supported", "partial": true
            case "unsupported", "dropped", "rejected": false
            default: nil
            }
        case let number as Int: number >= 1
        case let number as NSNumber: number.intValue >= 1
        default: nil
        }
    }

    static func fetch(homeserver: String, accessToken: String,
                      with transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> Result {
        let (data, response) = try await transport(try request(homeserver: homeserver, accessToken: accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return try decode(data)
    }
}


/// One room's `m.bridge` state, read for the answer of a block or a delete. The bridge writes it right after the
/// service confirmed the action, so it is the confirmation the user sees.
enum BridgeStateFetch {
    enum Failure: Error, Equatable {
        case badHomeserver
        case badRoomID
        case status(Int)
        case malformed
    }

    struct Answer: Equatable, Sendable {
        /// Nil: the room has no `m.bridge`.
        var info: BridgeRoomInfo?
        /// True when the server answered with the room's state; false when the user is no longer in it.
        var isMember: Bool
    }

    static func request(homeserver: String, roomID: String, accessToken: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let room = roomID.addingPercentEncoding(withAllowedCharacters: bridgePathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(room)/state") else { throw Failure.badRoomID }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func decode(_ data: Data) throws -> BridgeRoomInfo? {
        guard let events = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw Failure.malformed
        }
        return BridgeRoomFetch.bridgeInfo(in: ["required_state": events])
    }

    /// 403/404 mean the user has left the room, which is what a delete looks like from here.
    static func fetch(homeserver: String, roomID: String, accessToken: String,
                      with transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> Answer {
        let (data, response) = try await transport(try request(homeserver: homeserver, roomID: roomID, accessToken: accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 404 { return Answer(info: nil, isMember: false) }
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return Answer(info: try decode(data), isMember: true)
    }
}

/// One room's `com.beeper.mute` room account data, the state the bridge writes after the service acknowledged a mute.
///
/// It only reads: no PDU, no account-data write, so a read cannot start a mute back to the bridge (docs/CHAT-
/// AKTIONEN.md). A 404 means the room has no mute account data, which is "not muted at the service".
enum BridgeMuteFetch {
    enum Failure: Error, Equatable {
        case badHomeserver
        case badRoomID
        case status(Int)
        case malformed
    }

    static let eventType = "com.beeper.mute"

    static func request(homeserver: String, userID: String, roomID: String, accessToken: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let user = userID.addingPercentEncoding(withAllowedCharacters: bridgePathSegment),
              let room = roomID.addingPercentEncoding(withAllowedCharacters: bridgePathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/user/\(user)/rooms/\(room)/account_data/\(eventType)") else {
            throw Failure.badRoomID
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The content itself, as the client-server API answers an account-data read. A body without `muted_until` says
    /// nothing about a mute, which is not the same as "not muted": nil keeps whatever is known.
    static func decode(_ data: Data) throws -> BridgeMuteState? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure.malformed
        }
        guard let number = json["muted_until"] as? Int64 else { return nil }
        return BridgeMuteState(mutedUntil: number)
    }

    /// Nil: no account data for this room. 403/404 also cover a room the user has left.
    static func fetch(homeserver: String, userID: String, roomID: String, accessToken: String,
                      with transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> BridgeMuteState? {
        let (data, response) = try await transport(try request(homeserver: homeserver, userID: userID, roomID: roomID,
                                                               accessToken: accessToken))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 404 { return nil }
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return try decode(data)
    }
}

/// How often a room's `com.beeper.mute` is read: once at the start and then at most every few minutes, a few rooms at
/// a time. Held in memory; a new start reads again.
struct BridgeMuteSchedule {
    static let spacing = Duration.seconds(300)
    /// Rooms per pass, so a large account does not turn one refresh into hundreds of requests.
    static let batch = 20

    private var lastRead: [String: ContinuousClock.Instant] = [:]

    /// The rooms to read now, oldest first, at most one batch.
    func due(_ roomIDs: [String], at now: ContinuousClock.Instant = .now) -> [String] {
        let due = roomIDs.filter { roomID in
            guard let last = lastRead[roomID] else { return true }
            return last + Self.spacing <= now
        }
        return Array(due.prefix(Self.batch))
    }

    mutating func read(_ roomID: String, at now: ContinuousClock.Instant = .now) { lastRead[roomID] = now }

    mutating func reset() { lastRead = [:] }
}

/// When the next fetch may run: once at the start, and for a joined room the index has not seen, at most once a
/// minute. A server that keeps failing waits longer each time. Held in memory, a new start fetches anyway.
struct BridgeRoomSchedule {
    static let spacing = Duration.seconds(60)
    static let longestWait = Duration.seconds(3600)

    private var lastFetch: ContinuousClock.Instant?
    private var failures = 0
    private var hasFetched = false

    /// How long to wait for the next fetch, nil when none is due.
    func wait(roomsUnknown: Bool, at now: ContinuousClock.Instant = .now) -> Duration? {
        guard roomsUnknown || !hasFetched else { return nil }
        guard let lastFetch else { return .zero }
        let due = lastFetch + min(Self.longestWait, Self.spacing * (1 << min(failures, 6)))
        return max(.zero, due - now)
    }

    mutating func started(at now: ContinuousClock.Instant = .now) { lastFetch = now }

    mutating func finished(succeeded: Bool) {
        hasFetched = hasFetched || succeeded
        failures = succeeded ? 0 : failures + 1
    }
}

/// Rooms per service for the comparison with the bridges' portals (docs/BRIDGE-WEG.md). Numbers only: no room, no
/// name, no person. A followed chat is also a group, so it counts in both.
struct BridgeRoomCounts: Equatable {
    struct Row: Equatable {
        var direct = 0
        var group = 0
        var followed = 0
        var withoutBridgeType = 0
    }

    private(set) var rows: [Network: Row] = [:]

    init(rooms: [RoomSummary], index: BridgeRoomIndex) {
        for room in rooms {
            var row = rows[room.network, default: Row()]
            if room.isDirect { row.direct += 1 }
            if room.isGroup { row.group += 1 }
            if room.isFollowedByDetection { row.followed += 1 }
            if index.type(of: room.id) == nil { row.withoutBridgeType += 1 }
            rows[room.network] = row
        }
    }

    func log(to logger: Logger) {
        for network in Network.allCases {
            guard let row = rows[network] else { continue }
            logger.notice("rooms \(network.rawValue, privacy: .public) direct \(row.direct, privacy: .public) group \(row.group, privacy: .public) followed \(row.followed, privacy: .public) without m.bridge \(row.withoutBridgeType, privacy: .public)")
        }
    }
}