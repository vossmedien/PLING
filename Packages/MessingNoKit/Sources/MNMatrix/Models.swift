import Foundation
import MNCore
import MNSummary
import os

/// The network a bridged room comes from, derived from the bridge's ghost user IDs (e.g. `@slack_U123:server`).
public enum Network: String, CaseIterable, Sendable, Codable {
    case whatsapp, telegram, slack, messenger, instagram, signal, x, reddit, discord, linkedin, nextcloudtalk, matrix

    public var displayName: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .telegram: "Telegram"
        case .slack: "Slack"
        case .messenger: "Messenger"
        case .instagram: "Instagram"
        case .signal: "Signal"
        case .x: "X"
        case .reddit: "Reddit"
        case .discord: "Discord"
        case .linkedin: "LinkedIn"
        case .nextcloudtalk: "Nextcloud Talk"
        case .matrix: "Matrix"
        }
    }

    /// Matching entry in `ServiceCatalog` (for glyph and tint).
    public var serviceID: String {
        switch self {
        case .matrix: "custom"
        case .nextcloudtalk: "nextcloud"
        default: rawValue
        }
    }

    /// The network of a web account. A catalog service names it directly (`nextcloud` is Talk); a self-chosen
    /// address is recognised by its host, so an Instagram page added as "Eigene Webseite" is still Instagram and
    /// shares its tile with the native login. Nil for a service this build has no network for (Teams, ChatGPT …).
    public init?(serviceID: String, host: String? = nil) {
        switch serviceID {
        case "nextcloud":
            self = .nextcloudtalk
        case "custom":
            guard let host, let treffer = ServiceCatalog.all.first(where: { dienst in
                dienst.hostHints.contains { hint in
                    let h = host.lowercased()
                    return h == hint || h.hasSuffix("." + hint)
                }
            }), let network = Network(rawValue: treffer.id) else { return nil }
            self = network
        default:
            guard let network = Network(rawValue: serviceID) else { return nil }
            self = network
        }
    }

    /// `m.bridge` carries the bridge's own network id (`protocol.id`), which is not the app's network name for
    /// Messenger: the meta bridge calls it "meta". Nil for an id this build does not know.
    public init?(bridgeID: String?) {
        let id = (bridgeID ?? "").lowercased()
        guard !id.isEmpty else { return nil }
        switch id {
        case "whatsapp": self = .whatsapp
        case "telegram": self = .telegram
        case "slack": self = .slack
        case "meta", "facebook", "messenger", "instagram": self = id == "instagram" ? .instagram : .messenger
        case "signal": self = .signal
        case "twitter", "x": self = .x
        case "reddit": self = .reddit
        case "discord": self = .discord
        case "linkedin": self = .linkedin
        case "nextcloudtalk": self = .nextcloudtalk
        default: return nil
        }
    }

    /// Localpart prefixes the mautrix bridges use for ghosts and bots.
    static let prefixes: [(String, Network)] = [        ("whatsapp_", .whatsapp), ("whatsappbot", .whatsapp),
        ("telegram_", .telegram), ("telegrambot", .telegram),
        ("slack_", .slack), ("slackbot", .slack),
        ("instagram_", .instagram), ("instagrambot", .instagram),
        ("facebook_", .messenger), ("facebookbot", .messenger), ("messenger_", .messenger), ("metabot", .messenger), ("meta_", .messenger),
        ("signal_", .signal), ("signalbot", .signal),
        ("twitter_", .x), ("twitterbot", .x),
        ("reddit_", .reddit), ("redditbot", .reddit),
        ("discord_", .discord), ("discordbot", .discord),
        ("linkedin_", .linkedin), ("linkedinbot", .linkedin),
        ("nextcloudtalk_", .nextcloudtalk), ("nextcloudtalkbot", .nextcloudtalk),
    ]

    /// Name a join carries as marker, so the bridge sends no read receipt for it (`BridgeJoin`). It has to match the
    /// bridge exactly and comes from `Name` in the bridge's `main.go`. Only names read there are listed: a service
    /// without one is not joined, and a guess would look fine and still send the receipt.
    public var bridgeName: String? {
        switch self {
        case .whatsapp: "mautrix-whatsapp"
        case .telegram: "mautrix-telegram"
        case .slack: "mautrix-slack"
        case .messenger: "mautrix-facebook" // the binary is called mautrix-meta, its bridge name is this one
        case .instagram: "mautrix-instagram"
        case .signal: "mautrix-signal"
        case .x: "mautrix-twitter"
        case .reddit: "reddit"
        case .discord: "mautrix-discord"
        case .linkedin: "mautrix-linkedin"
        case .nextcloudtalk: "mautrix-nextcloudtalk"
        case .matrix: nil
        }
    }

    /// Whether a joined room of this service without a loaded message still gets a row. Talk's bridge starts every
    /// conversation's poll at its last message and imports no history (`chatsync.go`, `startPoller`), so every portal
    /// is empty until someone writes after the login; the list would stay blank for a quiet account. Other services
    /// import history or have hundreds of empty rooms, which `InboxSection.noMessages` keeps out of the list.
    var listsRoomsWithoutMessage: Bool { self == .nextcloudtalk }

    /// Localpart prefix of this service's ghosts on the homeserver, from the bridges' `username_template`.
    public var ghostPrefix: String? {
        switch self {
        case .messenger: "facebook_"
        case .x: "twitter_"
        case .matrix: nil
        default: rawValue + "_"
        }
    }

    /// Localpart of this service's own bridge bot, from the same table the app uses for network detection.
    /// Nil for a service without a bridge bot (Matrix).
    public var bridgeBotLocalpart: String? {
        Network.prefixes.first { $0.1 == self && $0.0.hasSuffix("bot") }?.0
    }

    /// Whether `userID` is one of the bridges' bots. A bot relays other people's messages and announces service
    /// events, so a preview may not name it as the author. The exact localparts come from `prefixes`, where the
    /// bridges' `username_template` puts them; a bridge bot this build does not know is still recognised by the
    /// bridges' own name ("WhatsApp bridge bot"), which is more robust than a prefix alone. A person called `robot`
    /// with a normal display name stays a person.
    public static func isBridgeBot(_ userID: String, displayName: String? = nil) -> Bool {
        let localpart = userID.drop { $0 == "@" }.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
        if prefixes.contains(where: { $0.0.hasSuffix("bot") && $0.0 == localpart }) { return true }
        return localpart.hasSuffix("bot") && (displayName ?? "").lowercased().contains("bridge bot")
    }

    /// Detects the network from user IDs of room members/heroes; `.matrix` if none is a bridge ghost.
    /// Ghosts live on the bridge's homeserver: elsewhere `@signal_fan` is a person, and a wrong network here
    /// sends public read receipts (`ReadReceiptRule`).
    public static func detect(userIDs: [String], homeserver: String? = nil) -> Network {
        for id in userIDs {
            if let homeserver, !id.hasSuffix(":" + homeserver) { continue }
            let localpart = id.drop { $0 == "@" }.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
            if let hit = prefixes.first(where: { localpart.hasPrefix($0.0) }) { return hit.1 }
        }
        return .matrix
    }
}

/// The action behind an `m.read`. A chat the user never opened must not show up under any of these.
public enum ReadReceiptTrigger: String, CaseIterable, Sendable {
    /// The conversation loaded while the user was looking at it.
    case chatOpened
    /// The open chat is on screen, for example when a message arrives or the app comes back.
    case chatVisible
    /// "Als gelesen markieren" on one chat.
    case markedRead
    /// "Alle gelesen", for all chats or one service.
    case markedAllRead
}

/// Counts `m.read` per trigger (docs/BRIDGE-WEG.md, finding E). Numbers only: no room, no content, no person.
/// It counts calls the SDK accepted. The SDK does not say whether one went out, it skips a receipt it already sent,
/// so `chatVisible` runs high. A trigger at zero is what proves something.
@MainActor public final class ReadReceiptCounter {
    public static let shared = ReadReceiptCounter()
    public private(set) var counts: [ReadReceiptTrigger: Int] = [:]
    private let log = Logger(subsystem: "org.example.pling", category: "receipts")

    public func record(_ trigger: ReadReceiptTrigger) {
        let count = counts[trigger, default: 0] + 1
        counts[trigger] = count
        log.info("m.read \(trigger.rawValue, privacy: .public) \(count, privacy: .public)")
    }
}

/// How loudly a room is set to notify. The server's `notification_count` is only a shared read source in
/// `.all`; a mentions-only or muted room can have unread messages with `notification_count == 0`.
public enum RoomUnreadMode: String, Sendable, Hashable {
    case all, mentions, mute
}

/// What a room reports as unread, decided in one place from the SDK's three counts.
///
/// `numUnreadMessages` counts interesting messages only. A group whose newest unread events are thread replies,
/// reactions or system events reports them in `notificationCount` alone, and an explicit "mark unread" only in
/// `isMarkedUnread`. Keying badges, filters and the "Als gelesen markieren" actions on `numUnreadMessages` alone
/// therefore left exactly those rooms without a badge and without a way to read them from the list.
public enum RoomUnread {
    /// The badge and filter count. A message count wins so the badge names the number of messages; the other
    /// sources only make the room unread when no message count is left.
    ///
    /// A status/broadcast feed is never unread: its posts are read in passing, and the server counts the whole feed
    /// history as new. The rule sits here, not only in `RoomSummary.apply`, so the later recomputation of a row from
    /// the raw SDK counts cannot bring the count back. Its start position follows the same zero.
    public static func count(messages: Int, notifications: Int, mentions: Int, markedUnread: Bool,
                             isStatusFeed: Bool = false) -> Int {
        guard !isStatusFeed else { return 0 }
        let messages = max(0, messages), notifications = max(0, notifications), mentions = max(0, mentions)
        if messages > 0 { return messages }
        if notifications > 0 { return notifications }
        if mentions > 0 { return max(mentions, 1) }
        return markedUnread ? 1 : 0
    }

    /// The unread a row shows. For a non-muted room the server's notification count is the shared source: a receipt
    /// from another device lowers it to zero even while the SDK's message count still lags. A muted room keeps its
    /// message count for the quiet dot; an explicit unread flag always counts. A status/broadcast feed is never
    /// unread, see `count`.
    public static func effectiveUnread(messages: Int, notifications: Int, mentions: Int, markedUnread: Bool,
                                       muted: Bool, mode: RoomUnreadMode = .all,
                                       isStatusFeed: Bool = false) -> Int {
        guard !isStatusFeed else { return 0 }
        // Only an all-messages room has the server's notification count as the shared read source. A mentions-only
        // or muted room keeps its message count, or a receipt from another device could never clear it.
        if mode == .all, !muted, !markedUnread, notifications == 0 { return 0 }
        return count(messages: messages, notifications: notifications, mentions: mentions, markedUnread: markedUnread)
    }

    /// Rooms that were unread in the previous room list and are read in the new one. This is how a read on
    /// another device or in the network reaches this device: no local action, only the server's new count.
    /// An invite has no chat to read and never counts.
    public static func becameRead(previous: [String: RoomSummary], next: [RoomSummary]) -> [String] {
        next.filter { room in
            guard !room.isInvite, previous[room.id]?.isInvite != true else { return false }
            return previous[room.id]?.hasUnread == true && !room.hasUnread
        }.map(\.id)
    }
}

/// The app icon's unread count, decided by the same rule as the list: `hasUnread`, without status feeds, muted,
/// archived, snoozed or invite rooms. The server's `notification_count` never reaches the badge on its own.
///
/// The same rule serves every badge: the app icon, the service and login tiles of the rail and the iPhone service
/// row. A service tile counts exactly the chats its list shows, so a number never points at nothing.
public enum BadgeRule {
    /// Whether one room belongs in a badge. `profile` is the active focus profile's networks, or nil for all of them:
    /// a chat the list hides behind a profile must not keep a badge alive. A room without a loaded message has no row
    /// in the list (`InboxSection.appearsInList`), so it must not keep a number alive either. `silenced` are the
    /// services muted right now, `everythingSilenced` the whole app: their chats stay unread but leave the icon.
    public static func counts(_ room: RoomSummary, profile: Set<Network>? = nil, snoozed: (String) -> Bool,
                              silenced: Set<Network> = [], everythingSilenced: Bool = false) -> Bool {
        room.hasUnread && !room.isMuted && !room.isArchived && !room.isStatusFeed && !room.isInvite
            && room.section.appearsInList && !snoozed(room.id) && (profile?.contains(room.network) ?? true)
            && !everythingSilenced && !silenced.contains(room.network)
    }

    /// The number one counted room contributes: the derived message count, the server's notification count or one for
    /// an explicit unread flag. A constructed room may carry only the server count, as the list does after a sync.
    public static func count(for room: RoomSummary, profile: Set<Network>? = nil,
                             snoozed: (String) -> Bool, silenced: Set<Network> = [],
                             everythingSilenced: Bool = false) -> Int {
        guard counts(room, profile: profile, snoozed: snoozed, silenced: silenced,
                     everythingSilenced: everythingSilenced) else { return 0 }
        return room.badgeUnread
    }

    public static func state(_ rooms: [RoomSummary], profile: Set<Network>? = nil,
                             snoozed: (String) -> Bool, silenced: Set<Network> = [],
                             everythingSilenced: Bool = false,
                             silenceEnd: (Network) -> Date? = { _ in nil },
                             appSilenceEnd: Date? = nil) -> MitteilungsPush.BadgeState {
        let gezaehlt = rooms.filter {
            counts($0, profile: profile, snoozed: snoozed, silenced: silenced, everythingSilenced: everythingSilenced)
        }
        // Hidden only by the profile: the extension cannot recompute that, so it gets the room IDs explicitly.
        // Every room outside the profile, read or not: a push may arrive for a chat that was read on another
        // device, and its event would otherwise count as new and raise the badge above the app's own number.
        let ignored = profile.map { netze in
            Set(rooms.filter { !netze.contains($0.network) }.map(\.id))
        } ?? []
        // One end per room: two services can be silenced for different times. A room under both the app and its
        // service silence keeps the later end; an open end is the latest one. A missing date counts as ended.
        var stumm: Set<String> = []
        var enden: [String: Date] = [:]
        for room in rooms {
            var ende: Date?
            if everythingSilenced { ende = appSilenceEnd ?? .distantFuture }
            if silenced.contains(room.network) {
                let dienst = silenceEnd(room.network) ?? .distantFuture
                ende = ende.map { max($0, dienst) } ?? dienst
            }
            if let ende {
                stumm.insert(room.id)
                enden[room.id] = ende
            }
        }
        // A room the ghost rule lowered: the extension's count-only push reads the server's raw count and must not
        // show more than the app (review M1).
        let gesenkt = Dictionary(rooms.compactMap { room in
            room.ghostServerZahl.map { (room.id, MitteilungsPush.Senkung(zahl: room.badgeUnread, server: $0)) }
        }, uniquingKeysWith: { erste, _ in erste })
        return MitteilungsPush.BadgeState(count: gezaehlt.reduce(0) { $0 + count(for: $1, profile: profile, snoozed: snoozed, silenced: silenced, everythingSilenced: everythingSilenced) },
                                          rooms: Set(gezaehlt.map(\.id)),
                                          status: Set(rooms.filter(\.isStatusFeed).map(\.id)),
                                          muted: Set(rooms.filter(\.isMuted).map(\.id)),
                                          ignored: ignored,
                                          silenced: stumm,
                                          silencedUntil: enden,
                                          gesenkt: gesenkt)
    }

    /// One service or login entry: the rooms it opens in the list, counted. A whole-service entry holds every login
    /// (its list does too); a login entry holds its own chats.
    public static func count(_ rooms: [RoomSummary], entry: ServiceLoginRef, profile: Set<Network>? = nil,
                             snoozed: (String) -> Bool) -> Int {
        entryCounts(rooms, profile: profile, snoozed: snoozed)[entry] ?? 0
    }

    /// Every service and login entry's number in one pass over the rooms: the rail asks for all its tiles on each
    /// body pass, and one pass costs O(rooms) instead of O(rooms × entries). A whole-service key holds the whole
    /// network, a login key its own chats.
    public static func entryCounts(_ rooms: [RoomSummary], profile: Set<Network>? = nil,
                                   snoozed: (String) -> Bool) -> [ServiceLoginRef: Int] {
        var werte: [ServiceLoginRef: Int] = [:]
        for room in rooms {
            let wert = count(for: room, profile: profile, snoozed: snoozed)
            guard wert > 0 else { continue }
            werte[ServiceLoginRef(network: room.network), default: 0] += wert
            if let loginID = room.loginID {
                werte[ServiceLoginRef(network: room.network, loginID: loginID), default: 0] += wert
            }
        }
        return werte
    }

    /// Several entries (a folder): every room once, even when a service and its logins are both in the folder.
    /// Grouping the entries by network keeps a folder with many entries to its own services' entries.
    public static func count(_ rooms: [RoomSummary], entries: [ServiceLoginRef], profile: Set<Network>? = nil,
                             snoozed: (String) -> Bool) -> Int {
        guard !entries.isEmpty else { return 0 }
        let nachNetzwerk = Dictionary(grouping: entries, by: \.network)
        return rooms.reduce(0) { sum, room in
            guard let kandidaten = nachNetzwerk[room.network],
                  kandidaten.contains(where: { $0.matches(room) }) else { return sum }
            return sum + count(for: room, profile: profile, snoozed: snoozed)
        }
    }
}

/// One row of the unified inbox.
public nonisolated struct RoomSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var network: Network
    public var avatarURL: String?
    public var preview: String
    public var lastSender: String?
    /// The newest message's own network time, uncapped. It stays the same from one refresh to the next, so the read
    /// watermark, look-ups, previews and notifications compare it (review 8.11.2026, M2). Rows show and sort by
    /// `anzeigezeit`.
    public var timestamp: Date?
    /// The time the row shows and the list sorts by: never after now (`Anzeigezeit`). It moves with the clock while
    /// the newest message lies in the future, so it is never a version or an identity.
    public var anzeigezeit: Date? { anzeigezeit(jetzt: Date()) }

    /// A sort takes one `jetzt` for all rows: two rooms in the future then compare equal and the ID decides, instead
    /// of a new clock reading per comparison (review 8.11.2026, N-A).
    public func anzeigezeit(jetzt: Date) -> Date? { timestamp.map { Anzeigezeit.neueste($0, jetzt: jetzt) } }
    public var unread: Int
    /// The SDK's raw `numUnreadMessages`; kept so a later mode decision can recompute without losing it.
    public var unreadMessages = 0
    /// The server's `notification_count`, see `ReadMarker.unreadAtOpen`.
    public var unreadOnServer = 0
    /// The server's explicit unread marker (`isMarkedUnread`, set by this app for snoozes and by every client's
    /// "mark unread"). It survives a receipt, so it must reach the row even when no message count is left.
    public var isMarkedUnread = false
    public var mentions: Int
    public var isDirect: Bool
    public var isInvite: Bool
    /// The own membership as the room list reports it. A kicked Matrix room stays visible (see `removalNotice`).
    public var membership: RoomMembership = .joined
    /// Set when a Matrix admin removed the user: the chat stays with this line, never as a silent empty room.
    public var removalNotice: String?
    public var isEncrypted: Bool
    public var isFavourite: Bool
    public var isArchived: Bool
    public var isMuted: Bool
    /// The room's notification setting; `.all` is also the fallback when the server names no user-defined mode.
    public var unreadMode: RoomUnreadMode = .all
    /// Room whose newest message came from a one-off bridge history import (not real activity).
    public var isImported: Bool = false
    /// Group chat as `RoomClassifier` decides it; used by the group filter.
    public var isGroup: Bool = false
    /// The kind switch inside the service (direct chat, channel, group), set with the same classification.
    public var roomKind: RoomKind = .group
    /// The newest message was sent by the user (never notify for those).
    public var isOwnLast: Bool = false
    /// The newest message's sender id. Only it tells a bridge ghost of the user's own login apart (`GhostLesestand`).
    var lastSenderID: String?
    /// The server's count of this room before `GhostLesestand` lowered it; nil when the rule left it. The badge state
    /// hands both numbers to the notification extension (`MitteilungsPush.Senkung`).
    var ghostServerZahl: Int?
    /// Set while the room list names no message for this room, see `LastMessageResolver`.
    var lookUpMarker: LastMessageMarker?
    /// The event the preview was read from, when a look-up named it. The room list joins text and event nowhere else,
    /// so a notification cache may only be written with this id (or from the open timeline).
    public var lastEventID: String?
    /// A `.remoteInvite` left behind in a joined room, see `RoomActivityCounts`.
    var hasLeftoverInvite = false
    /// A message the room list lost is new and unread, whatever the SDK's count says. A status feed never shows a badge.
    mutating func countDisplacedMessage(listed: LatestFact, latest: LatestFact) {
        if unread == 0, unreadOnServer > 0, !isStatusFeed, listed.isDisplaced(by: latest) { unread = 1 }
    }

    /// `m.direct` as the server has it, see `RoomActivityCounts`.
    var isDirectOnServer = false
    /// Joined member count from the room summary (0 when unknown).
    public var memberCount: Int = 0
    /// WhatsApp status broadcast room: a read-only story feed, not a chat.
    public var isStatusFeed: Bool = false
    /// False while the server has not said enough about the room: encryption, power levels or members. A notification
    /// setting must not silence on a guess.
    public var isKnownWell: Bool = true
    /// The room's metadata says the user only reads along, see `FollowedChat`.
    public var isFollowedByDetection: Bool = false
    /// Shown and filtered as a followed chat: the detection, or the user's own choice where it differs.
    public var isFollowed: Bool = false
    /// Peer identifier from the bridge for a direct chat, when it is unambiguous (see `OriginalAppKatalog`).
    /// Nil for groups and for services whose identifier fills no documented link.
    public var appKennung: String?
    /// The newest message cannot be decrypted on this device; `preview` then carries the honest reason.
    /// Set in `RoomClassifier.apply`, so it arrives with every room list update.
    public var keyFailure: KeyFailure?
    /// The newest message is a voice message; only then may the row show a local short version.
    public var isVoiceLast: Bool = false
    /// The bridge login this room belongs to (`BridgeLogin.loginID`); nil for the old login-less entry.
    public var loginID: String?
    /// Its length when the event carries one, for the microphone/duration fallback.
    public var voiceSeconds: TimeInterval?
    /// Locally written short version of a voice message, per event ID from `SprachvorschauAblage`. It is shown in
    /// the row only, never in a notification, badge, Spotlight entry or Siri donation.
    public var sprachvorschau: String?
    /// The voice event the short version belongs to; nil until the look-up named it.
    var sprachvorschauEventID: String?
    /// A reaction newer than the newest message: the row shows it instead of the message (`Reaktionsvorschau`).
    /// `timestamp`, the counts and the section stay the message's, so the order of the list does not change.
    public var reaktion: LetzteReaktion?
    /// Who sent our own `m.room.member`; read only for a room the user has left or was removed from.
    var memberEventSender: String?
    /// The sender is this service's own bridge bot.
    var membershipSenderIsOwnBridgeBot = false
    /// The reason the bridge wrote on our own membership event, e.g. "Deleting portal".
    var membershipChangeReason: String?
    /// The room was replaced by a tombstone.
    var hasTombstone = false
    /// The tombstone's `replacement_room`, when the room names one.
    public var successorRoomID: String?

    public init(id: String, name: String, network: Network, avatarURL: String? = nil, preview: String, lastSender: String? = nil, timestamp: Date? = nil,
                unread: Int = 0, mentions: Int = 0, isDirect: Bool = false, isInvite: Bool = false, isEncrypted: Bool = false,
                isFavourite: Bool = false, isArchived: Bool = false, isMuted: Bool = false, keyFailure: KeyFailure? = nil) {
        self.id = id
        self.name = name
        self.network = network
        self.avatarURL = avatarURL
        self.preview = preview
        self.lastSender = lastSender
        self.timestamp = timestamp
        self.unread = unread
        self.mentions = mentions
        self.isDirect = isDirect
        self.isInvite = isInvite
        self.isEncrypted = isEncrypted
        self.isFavourite = isFavourite
        self.isArchived = isArchived
        self.isMuted = isMuted
        self.keyFailure = keyFailure
    }

    /// The service's own mute is the silence for a bridged chat without a local choice. A passed end or an explicit
    /// `0` lifts it; nil leaves the Matrix push rule alone (Signal, Messenger and Slack have no service mute).
    public mutating func applyServiceMute(_ mute: BridgeMuteState?, at now: Date = Date()) {
        guard let mute else { return }
        isMuted = mute.isMuted(at: now)
    }

    /// Where a message comes from, shown as a notification's subtitle: "WhatsApp · Gruppe · Familie".
    public var notificationSource: String {
        let kind = isStatusFeed ? "Broadcast" : isGroup ? "Gruppe" : "Direkt"
        return ([network.displayName, kind] + (isGroup && !isStatusFeed ? [name] : [])).joined(separator: " · ")
    }

    /// The line under the name, derived at read time: a key notice follows the clock instead of freezing at the moment
    /// the room list was built. `preview` stays the sender's line and is empty when there is no readable one.
    public var previewText: String {
        if let keyFailure {
            return SchluesselAnzeige.notice(keyFailure, receivedAt: timestamp).preview
        }
        return preview
    }

    /// Who the line names in front of the text: "Du" for the user's own newest message in every chat, from this
    /// device, another device or the user's own bridge ghost alike; the sender's name only in groups, where it is not
    /// the chat's title already. Nil: the text stands alone (a direct chat's other person, a relayed bot message).
    var zeilenAbsender: String? {
        if isOwnLast { return "Du" }
        guard !isDirect, let lastSender, !lastSender.isEmpty else { return nil }
        return lastSender
    }

    /// Text shown under the name: "Anna: Hallo" for groups, "Du: Hallo" for the user's own newest message, plain
    /// preview for the other person in a DM.
    public var previewLine: String {
        // A reaction after the newest message is the newest thing that happened in the chat.
        if let reaktionszeile { return reaktionszeile }
        // A key notice is a state of this device, not a line of the sender's message: no name in front.
        if keyFailure != nil { return previewText }
        guard let absender = zeilenAbsender, !preview.isEmpty else { return preview }
        return "\(absender): \(preview)"
    }

    /// The second line of an inbox row. "Einladung" only for a room the user has not joined.
    ///
    /// Only this line shows the local short version of a voice message. `previewLine` stays the real message text,
    /// because notifications, the menu bar and VoiceOver read it and must never carry text from a voice message.
    public var rowLine: String {
        if isInvite { return "Einladung" }
        // A room a Matrix admin took away keeps its place and says so; it never reads as an empty chat.
        if let removalNotice { return removalNotice }
        if let reaktionszeile { return reaktionszeile }
        if let sprachvorschau, keyFailure == nil, !sprachvorschau.isEmpty {
            // The short version stays recognisable as a voice message; the sender stays in front as on every line.
            let inhalt = "🎤 \(sprachvorschau)"
            guard let absender = zeilenAbsender else { return inhalt }
            return "\(absender): \(inhalt)"
        }
        // Until the short version is there, or if it fails: the microphone and the length, never invented words.
        if isVoiceLast, keyFailure == nil, previewText.hasPrefix("🎤") {
            let rueckfall = Sprachvorschau.rueckfall(voiceSeconds)
            guard let absender = zeilenAbsender else { return rueckfall }
            return "\(absender): \(rueckfall)"
        }
        return previewLine.isEmpty ? network.displayName : previewLine
    }

    /// The newest message came from a bridge ghost of the user's own login: written on the phone or in the service
    /// itself, it is the user's own as much as one this account sent. The row says "Du" and it never notifies; the
    /// counts stay with `GhostLesestand`.
    mutating func erkenneEigenenGhost(_ eigeneGhosts: Set<String>) {
        guard let lastSenderID, eigeneGhosts.contains(lastSenderID) else { return }
        isOwnLast = true
    }

    /// Only a real message gives a room its time.
    public var activity: RoomActivity { timestamp.map(RoomActivity.message) ?? .noMessage }

    /// Anything the user has not read yet: an interesting message, a server-side notification or an explicit
    /// unread flag. A status/broadcast feed is never unread, whatever the server counts. Bridged groups often
    /// report only `notificationCount` (reactions, thread replies, system events) while `numUnreadMessages` stays
    /// zero. A row keyed on `unread` alone then showed no badge and offered no "Als gelesen markieren".
    public var hasUnread: Bool {
        // Mentions are part of `unread` through `effectiveUnread`; listing them separately made the menu bar and
        // the Dock disagree. One rule, one number.
        !isStatusFeed && (unread > 0 || unreadOnServer > 0 || isMarkedUnread
                          || (mentions > 0 && unreadMode != .all))
    }

    /// The number every badge and the row show for this room: the derived message count, the server's notification
    /// count or one for an explicit unread flag. Zero without unread; a status feed never counts. One place, so a
    /// badge number never appears without its row showing it.
    public var badgeUnread: Int {
        guard hasUnread else { return 0 }
        return max(unread, unreadOnServer, mentions > 0 ? 1 : 0, isMarkedUnread ? 1 : 0, 1)
    }

    /// The number the row itself shows. A muted chat shows a quiet dot and an invitation is a request: neither
    /// carries a number. One place, so the test can compare the badge against what the list actually displays.
    public var rowUnread: Int { isMuted || isInvite ? 0 : badgeUnread }

    /// The name as the user may see it: foreign text is cleaned at this one place, so every row and label benefits.
    public var displayName: String { Fremdtext.saeubere(name, grenze: 200) }

    /// A chat muted on this or another device stays out of "Neu" and out of the badge. It keeps a quiet dot in the
    /// normal list instead of a number; a direct mention in a muted group may carry a highlight, never in a channel.
    /// An invitation is a request, not a readable chat, so it shows neither a dot nor a number: no badge counts it.
    public var showsUnreadDot: Bool { hasUnread && isMuted && !isInvite }
    public var showsMentionHighlight: Bool { isMuted && mentions > 0 && !isFollowed && !isStatusFeed && !isInvite }

    /// A chat that asks to be worked off: unread messages, but not muted, archived, an invite or a story feed, and
    /// not pinned: a pinned chat already stands in its own block above the list and stays there.
    public var isNew: Bool { unread > 0 && !isMuted && !isArchived && !isInvite && !isStatusFeed && !isFavourite }

    /// Pinned chats and status feeds stay up, whatever their last message.
    public var section: InboxSection {
        if isFavourite || isStatusFeed { return .active }
        if isImported { return .history }
        if timestamp == nil, !isInvite, network.listsRoomsWithoutMessage { return .active }
        return timestamp == nil ? .noMessages : .active
    }
}

/// The parts of the inbox, the same on Mac and iPhone, in the order they are shown.
public enum InboxSection: Int, Sendable, Comparable {
    case active, noMessages, history

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The inbox draws only sections that carry a conversation. A room without a loaded message is no row: it is
    /// reachable through search and "Neue Nachricht", where opening it loads its history. The case stays for the
    /// ordering and for tests, so an existing section can still be named.
    public var appearsInList: Bool { self != .noMessages }

    /// The section a row is drawn in. A search asks for rooms by name, so a room without a loaded message then
    /// belongs in the normal list instead of its hidden section; one rule for Mac and iPhone.
    public static func drawn(_ section: InboxSection, searching: Bool) -> InboxSection {
        searching && section == .noMessages ? .active : section
    }
}

/// What opening a room is allowed to do. The assistant's jump is silent: it sends no receipt, because the contact
/// must not see "read" (N15). Opening alone marks nothing locally; the visible end does (`onReadConfirmed`).
public struct RoomOpenPlan: Equatable, Sendable {
    public var focusEventID: String?
    public var silentOpen: Bool

    public init(focusEventID: String?, silentOpen: Bool) {
        self.focusEventID = focusEventID
        self.silentOpen = silentOpen
    }

    public var sendsReceipt: Bool { !silentOpen }
}

/// Group chats the user follows instead of takes part in, such as a creator's broadcast channel.
/// Decided from room metadata alone, message contents play no part. Bridges mark these rooms by taking the write
/// permission (WhatsApp channels and announcement groups, Telegram broadcasts). Where a bridge shows no such sign,
/// sheer size is the weak second hint, and the user can correct either way at the chat.
public enum FollowedChat {
    /// A group of this size is rarely a conversation. A bridge fills the member list of a channel only in part,
    /// so a channel can stay below it and needs the write permission or the user's choice.
    public static let largeGroupMembers = 200

    /// `canSend` is nil when the room's power levels are not known yet, which says nothing either way.
    public static func detect(isDirect: Bool, isInvite: Bool, isStatusFeed: Bool, canSend: Bool?, members: Int) -> Bool {
        guard !isDirect, !isInvite, !isStatusFeed else { return false }
        return canSend == false || members >= largeGroupMembers
    }

    /// The user's choice wins over the detection.
    public static func resolve(detected: Bool, choice: Bool?) -> Bool { choice ?? detected }
}

public enum InboxFilter: String, CaseIterable, Sendable {
    case all = "Alle"
    case groups = "Gruppen"
    case followed = "Gefolgt"
    case unread = "Ungelesen"
    case mentions = "Erwähnungen"
    case direct = "Direkt"
    case archived = "Archiv"

    /// Whether one room has this property. "Alle" names no property and matches every room.
    /// Archive is a bucket of its own, see `InboxFilterSelection`.
    public func matches(_ room: RoomSummary) -> Bool {
        switch self {
        case .all: true
        // A group whose unread events are thread replies, reactions or an explicit unread flag counts too.
        case .unread: room.hasUnread || room.isInvite
        case .mentions: room.mentions > 0
        case .direct: room.isDirect
        case .archived: room.isArchived
        case .groups: room.isGroup
        case .followed: room.isFollowed
        }
    }

    /// Filters and orders rooms: archived rooms only in "Archiv", pinned rooms first.
    public func apply(_ rooms: [RoomSummary], search: String = "") -> [RoomSummary] {
        InboxFilterSelection([self]).apply(rooms, search: search)
    }
}

/// The chosen filters of the inbox. Different properties combine with AND, group and direct with OR,
/// and archive is a bucket: without "Archiv" the list shows the inbox, with it the archive.
/// Label chips combine with OR among themselves (a chat with any chosen label) and with AND with everything else,
/// the service row included. "Alle" is the empty choice and lifts every filter, the labels too.
/// This is the one place of the rule; Mac and iPhone draw what `apply` returns.
public struct InboxFilterSelection: Hashable, Sendable {
    public private(set) var filters: Set<InboxFilter>
    /// Chosen label IDs. An ID whose label is gone restricts nothing (`apply` and `nurBekannteLabels`).
    public private(set) var labels: Set<String>

    public init(_ filters: Set<InboxFilter> = [], labels: Set<String> = []) {
        self.filters = filters.subtracting([.all])
        self.labels = labels
    }

    public static let all = InboxFilterSelection()
    public static let groups = InboxFilterSelection([.groups])
    public static let followed = InboxFilterSelection([.followed])
    public static let unread = InboxFilterSelection([.unread])
    public static let mentions = InboxFilterSelection([.mentions])
    public static let direct = InboxFilterSelection([.direct])
    public static let archived = InboxFilterSelection([.archived])

    public var isEmpty: Bool { filters.isEmpty && labels.isEmpty }

    /// The chosen properties as one value, for comparisons that must not depend on set order.
    public var key: String {
        (filters.map(\.rawValue).sorted() + labels.sorted().map { "label:" + $0 }).joined(separator: "+")
    }

    /// "Alle" is on exactly while nothing is chosen.
    public func contains(_ filter: InboxFilter) -> Bool {
        filter == .all ? isEmpty : filters.contains(filter)
    }

    public func containsLabel(_ id: String) -> Bool { labels.contains(id) }

    /// One tap per chip: a chosen chip takes its property away, "Alle" takes all of them.
    public mutating func choose(_ filter: InboxFilter) {
        guard filter != .all else { clear(); return }
        if filters.contains(filter) { filters.remove(filter) } else { filters.insert(filter) }
    }

    /// One tap on a label chip: on or off, the other chips stay.
    public mutating func chooseLabel(_ id: String) {
        if labels.contains(id) { labels.remove(id) } else { labels.insert(id) }
    }

    public mutating func clear() { filters = []; labels = [] }

    /// The same choice without labels the account no longer has, e.g. one deleted on the other device.
    public func nurBekannteLabels(_ bestand: LabelBestand) -> InboxFilterSelection {
        InboxFilterSelection(filters, labels: labels.intersection(bestand.ids))
    }

    /// Filters and orders rooms: the archive bucket chosen or not, every other property with AND,
    /// groups and direct with OR, chosen labels with OR among themselves, pinned rooms first.
    public func apply(_ rooms: [RoomSummary], search: String = "", labels bestand: LabelBestand = LabelBestand()) -> [RoomSummary] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let archived = filters.contains(.archived)
        let kinds = filters.intersection([.groups, .direct])
        let chosenLabels = labels.intersection(bestand.ids)
        let filtered = rooms.filter { room in
            guard room.isArchived == archived else { return false }
            guard kinds.isEmpty || (kinds.contains(.groups) && room.isGroup) || (kinds.contains(.direct) && room.isDirect) else { return false }
            guard chosenLabels.isEmpty || !(bestand.zuordnungen[room.id] ?? []).isDisjoint(with: chosenLabels) else { return false }
            for filter in filters where filter != .archived && filter != .groups && filter != .direct {
                guard filter.matches(room) else { return false }
            }
            return query.isEmpty || room.name.lowercased().contains(query) || room.previewText.lowercased().contains(query)
        }
        // Stable partition keeps the activity order within pinned and unpinned rooms.
        return filtered.filter(\.isFavourite) + filtered.filter { !$0.isFavourite }
    }
}

public enum MessageKind: Hashable, Sendable {
    public var isVideo: Bool { if case .video = self { return true }; return false }
    case text
    case notice
    case emote
    case image(String)
    case video(String)
    case audio(String)
    case file(String)
    case location
    case sticker
    case undecryptable
    case redacted
    case other(String)
}

public enum SendState: Hashable, Sendable {
    case sent
    case sending
    case failed
}

/// What the event already knows about a voice note before its file is loaded.
/// `waveform` keeps the event's raw amplitudes (MSC1767/MSC3245, 0…1024); bridges usually leave it out.
public struct VoiceNote: Hashable, Sendable {
    public let duration: TimeInterval?
    public let waveform: [UInt16]?

    public init(duration: TimeInterval?, waveform: [UInt16]?) {
        self.duration = duration
        self.waveform = waveform
    }
}

public struct ChatMessage: Identifiable, Hashable, Sendable {
    public let id: String
    /// Event id once known; replies and reactions need it.
    public let eventID: String?
    /// The SDK's transaction id while the message is only a local echo. `id` is an opaque timeline identity and does
    /// not address retry or abort; this one does.
    public let transactionID: String?
    public let senderID: String
    public let senderName: String
    public private(set) var body: String
    /// MSC2530 caption under an image/video/file. Nil when the event carries no caption; the file name is never
    /// copied here.
    public let caption: String?
    /// `formatted_body` of the caption when the event carries HTML for it. Rendering follows the app's normal text
    /// treatment (links, selection); the raw HTML is never shown.
    public let captionFormatted: String?
    /// The post a shared reel/photo comes from, when the caption was only its link: no caption is shown then, the
    /// link goes to the original instead.
    public let originalLink: LinkText.OriginalLink?
    public let kind: MessageKind
    /// The event's own network time. Deadlines, send matching and every comparison of messages use this one
    /// (review 8.11.2026, M1); the chat shows `anzeigezeit`.
    public let timestamp: Date
    /// The shown time the row build set (`Anzeigeordnung`), nil before it ran.
    var gezeigt: Date?
    /// The time the chat shows, groups and divides days by: never after the next message or now.
    public var anzeigezeit: Date { gezeigt ?? timestamp }
    /// Sent by the Matrix account itself (the SDK's `event.isOwn`). Rights follow this: editing, redaction rules,
    /// the read-status sheet. A bridge ghost of the user's own login does not count (`istGhostEigen`).
    public internal(set) var isOwn: Bool
    /// Sent by a bridge ghost of one of the user's own logins (`Eigenschaft`, set per build). The user wrote it in the
    /// original app, but another Matrix sender owns the event: it can be neither edited nor redacted as own.
    public internal(set) var istGhostEigen = false
    /// Whether the row stands on the user's side: side, sender name, grouping, read marker and receipts. Never a right.
    public var angezeigtEigen: Bool { isOwn || istGhostEigen }
    /// The original author of a forwarded message, nil for a normal one. The marker line lives in `Weiterleitung`;
    /// `body` no longer carries it.
    public let weitergeleitetVon: String?
    public private(set) var isEdited: Bool
    /// The quote line above the text: a reply's original, or the start of a thread (`Threadzitat`).
    public internal(set) var replyPreview: String?
    /// Event id of the thread this message answers in (`m.thread`); nil outside a thread and for its start itself.
    public let threadRoot: String?
    public let reactions: [Reaction]
    public let sendState: SendState
    /// Why the send queue gave up on this row; nil for a sent or still running message. Only the SDK's reason text,
    /// classified by `Sendefehler` before it reaches the user.
    public let sendFehler: String?
    /// Upload progress the SDK reports for a message that is still on its way (0…1); nil otherwise.
    public let sendFortschritt: Double?
    /// Other users whose read receipt covers this message (bridges forward them when the network supports it),
    /// each with the receipt's own time.
    public var readBy: [Lesequittung]
    /// Duration and waveform the event carries; nil for anything but audio and for old calls without them.
    public let voiceNote: VoiceNote?
    /// Declared size of the attachment from the event; nil when the sender or bridge did not name one.
    public let mediaSize: Int64?
    /// Declared MIME of the attachment; nil when the event carries none.
    public let mediaMime: String?
    /// The mxc URI the event points at; nil for text and for events without media. Lets a resend reuse the uploaded
    /// file instead of uploading it again.
    public let mediaURL: String?
    /// For a bridge failure notice (`m.notice` "Your message was not bridged"): the event it reports as undelivered.
    public let bridgeFehlerFuer: String?
    /// Why this row cannot be decrypted; nil for every normal message. Filled in `SDKMapping`.
    public let keyFailure: KeyFailure?
    /// When this app first showed the row: basis for the short "waiting" window, not the sender's time.
    public let keyReceivedAt: Date?
    /// Pixel size the sender announced for a picture or video. The row reserves that shape before the
    /// media arrives, so replacing the placeholder cannot move the reader by half a screen.
    public let bildGroesse: CGSize?
    /// Duration a video event announces; nil for other messages and when the sender named none.
    public let videoDuration: Double?
    /// The event mentions the signed-in user (a real Matrix mention, not a plain "du").
    public let mentionsOwnUser: Bool
    /// The event replies to one of the user's own messages.
    public let replyToOwn: Bool
    /// The event carries an animation: `m.image` with `image/gif`/`isAnimated`, or a bridge GIF sent as
    /// `m.video` (`fi.mau.gif`). The row may animate it while it is visible.
    public let animiert: Bool
    /// Geo URI of an `m.location` event, parsed by the view into a map; nil for every other kind.
    public let geoURI: String?
    /// The poll of an `m.poll.start` event with its votes; nil for every other kind.
    public let umfrage: Umfrage?
    /// The bot buttons the bridge attached (`BotKnoepfe`); nil for every other message.
    public let botTastatur: BotTastatur?
    /// The bubble's text when the `formatted_body` links somewhere `body` does not name (`LinkText.text(body:html:)`,
    /// #86); nil means `body`. Only the bubble reads it: copy, edit, reply and search keep `body`.
    public var linkText: String? = nil

    /// What the bubble of a text, notice or emote shows.
    public var blasenText: String { linkText ?? body }

    /// The same row after an edit: new text and the „bearbeitet“ mark. The lab uses it where the SDK diff is missing.
    public func bearbeitet(zu text: String) -> ChatMessage {
        var kopie = self
        kopie.body = text
        kopie.linkText = nil
        kopie.isEdited = true
        return kopie
    }

    /// An animated picture in an `m.image` event.
    public var istGifBild: Bool {
        guard animiert else { return false }
        if case .image = kind { return true }
        return false
    }

    /// A GIF that arrives as a video (WhatsApp uses this). It has no sound and loops.
    public var istGifVideo: Bool {
        guard animiert else { return false }
        if case .video = kind { return true }
        return false
    }

    public struct Reaction: Hashable, Sendable {
        public let key: String
        public let count: Int
        public let mine: Bool
        /// The Matrix ids of everyone who set it, for „wer hat reagiert“ (#106).
        public let senders: [String]

        public init(key: String, count: Int, mine: Bool, senders: [String] = []) {
            self.key = key
            self.count = count
            self.mine = mine
            self.senders = senders
        }
    }

    public init(id: String, eventID: String?, transactionID: String? = nil, senderID: String, senderName: String,
                body: String, kind: MessageKind, timestamp: Date, isOwn: Bool, isEdited: Bool = false, replyPreview: String? = nil,
                reactions: [Reaction] = [], sendState: SendState = .sent, sendFortschritt: Double? = nil,
                sendFehler: String? = nil,
                readBy: [Lesequittung] = [], voiceNote: VoiceNote? = nil, mediaSize: Int64? = nil, mediaMime: String? = nil,
                mediaURL: String? = nil, bridgeFehlerFuer: String? = nil,
                keyFailure: KeyFailure? = nil, keyReceivedAt: Date? = nil, bildGroesse: CGSize? = nil,
                videoDuration: Double? = nil,
                mentionsOwnUser: Bool = false, replyToOwn: Bool = false, animiert: Bool = false,
                caption: String? = nil, captionFormatted: String? = nil, originalLink: LinkText.OriginalLink? = nil,
                geoURI: String? = nil, umfrage: Umfrage? = nil, weitergeleitetVon: String? = nil,
                threadRoot: String? = nil, botTastatur: BotTastatur? = nil) {
        self.id = id
        self.eventID = eventID
        self.transactionID = transactionID
        self.senderID = senderID
        self.senderName = senderName
        self.body = body
        self.caption = caption
        self.captionFormatted = captionFormatted
        self.originalLink = originalLink
        self.kind = kind
        self.timestamp = timestamp
        self.isOwn = isOwn
        self.weitergeleitetVon = weitergeleitetVon
        self.isEdited = isEdited
        self.replyPreview = replyPreview
        self.threadRoot = threadRoot
        self.reactions = reactions
        self.sendState = sendState
        self.sendFortschritt = sendFortschritt
        self.sendFehler = sendFehler
        self.readBy = readBy
        self.bildGroesse = bildGroesse
        self.videoDuration = videoDuration
        self.voiceNote = voiceNote
        self.mediaSize = mediaSize
        self.mediaMime = mediaMime
        self.mediaURL = mediaURL
        self.bridgeFehlerFuer = bridgeFehlerFuer
        self.keyFailure = keyFailure
        self.keyReceivedAt = keyReceivedAt
        self.mentionsOwnUser = mentionsOwnUser
        self.replyToOwn = replyToOwn
        self.animiert = animiert
        self.geoURI = geoURI
        self.umfrage = umfrage
        self.botTastatur = botTastatur
    }

    /// The row's notice, built by the same rule the inbox and menu bar use. Nil for a normal message.
    public func keyNotice(now: Date = Date()) -> KeyNotice? {
        guard kind == .undecryptable else { return nil }
        return SchluesselAnzeige.notice(keyFailure, receivedAt: keyReceivedAt, now: now)
    }

    /// A file that is a contact card: `text/vcard` from WhatsApp and Signal.
    public var istKontaktkarte: Bool {
        guard case .file = kind else { return false }
        return SDKMapping.istVCard(mediaMime)
    }

    /// "Anna Beispiel" for a received card; nil for every other file.
    public var kontaktName: String? {
        guard case .file(let name) = kind, istKontaktkarte else { return nil }
        return SDKMapping.kontaktName(name)
    }

    /// The text under a received place: the bridge's coordinate and link lines are dropped, a venue name or
    /// address stays, the rest is cleaned and capped like every foreign text.
    public var standortBeschreibung: String {
        let zeilen = body.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        let behalten = zeilen.filter { zeile in
            let text = zeile.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { return false }
            let lower = text.lowercased()
            if lower.contains("http://") || lower.contains("https://") { return false }
            if lower.hasPrefix("live location") || lower.hasPrefix("live-standort") { return false }
            if (lower.hasPrefix("location") || lower.hasPrefix("standort")), text.contains("°") { return false }
            // A bare coordinate line such as "52.5163° N, 13.3777° O".
            if text.contains("°") {
                let rest = text.filter { !$0.isNumber && !"°.,;:+-–— NSEWONSLW".contains($0) }
                if rest.trimmingCharacters(in: .whitespaces).isEmpty { return false }
            }
            return true
        }
        let sauber = Fremdtext.saeubere(behalten.joined(separator: " · "), grenze: Fremdtext.standortGrenze)
        let lower = sauber.lowercased()
        return lower == "standort" || lower == "location" ? "" : sauber
    }
}

public enum TimelineRow: Identifiable, Hashable, Sendable {
    case message(ChatMessage)
    case day(Date)
    case readMarker

    public var id: String {
        switch self {
        case .message(let m): m.id
        case .day(let d): "day-\(Int(d.timeIntervalSince1970))"
        case .readMarker: "read-marker"
        }
    }
}

public enum InboxState: Equatable, Sendable {
    case signedOut
    case connecting
    case ready
    case offline(String)
}

/// A message queued for later sending (kept on this device; the Mac sends it when due).
public struct ScheduledMessage: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var roomID: String
    public var text: String
    public var sendAt: Date
    /// The device that sends it, so a synced plan is sent exactly once. `nil` for a plan from before the feature: the
    /// first build that sees it becomes its owner.
    public var ownerDeviceID: String?

    public init(id: UUID = UUID(), roomID: String, text: String, sendAt: Date, ownerDeviceID: String? = nil) {
        self.id = id
        self.roomID = roomID
        self.text = text
        self.sendAt = sendAt
        self.ownerDeviceID = ownerDeviceID
    }
}

/// Named set of networks shown in the inbox (e.g. "Arbeit": Slack, Teams).
public struct FocusProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var networks: Set<Network>

    public init(id: String, name: String, networks: Set<Network>) {
        self.id = id
        self.name = name
        self.networks = networks
    }

    public static let defaults: [FocusProfile] = [
        .init(id: "work", name: "Arbeit", networks: [.slack, .linkedin, .matrix]),
        .init(id: "private", name: "Privat", networks: [.whatsapp, .telegram, .signal, .messenger, .instagram, .discord]),
    ]
}

/// Chats with the same person on different networks (matched by display name, see `PersonIndex`).
public struct Person: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let name: String
    public let rooms: [RoomSummary]
    public var networks: [Network] { rooms.map(\.network) }
}

public enum PersonIndex {
    /// Normalised name key: lowercase, without diacritics, punctuation and "(you)"-style suffixes.
    public static func key(for name: String) -> String {
        let base = name.replacingOccurrences(of: #"\s*\(.*\)\s*$"#, with: "", options: .regularExpression)
        return base.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "de_DE"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Groups direct chats by person; manual links (`roomID -> personKey`) override the name match.
    public static func people(from rooms: [RoomSummary], links: [String: String] = [:]) -> [Person] {
        var groups: [String: [RoomSummary]] = [:]
        for room in rooms where room.isDirect && !room.isArchived {
            let key = links[room.id] ?? key(for: room.name)
            guard !key.isEmpty else { continue }
            groups[key, default: []].append(room)
        }
        let jetzt = Date()
        return groups.map { key, rooms in
            let sorted = rooms.sorted { ($0.anzeigezeit(jetzt: jetzt) ?? .distantPast) > ($1.anzeigezeit(jetzt: jetzt) ?? .distantPast) }
            return Person(key: key, name: sorted.first?.name ?? key, rooms: sorted)
        }
        .sorted { ($0.rooms.first?.anzeigezeit(jetzt: jetzt) ?? .distantPast)
            > ($1.rooms.first?.anzeigezeit(jetzt: jetzt) ?? .distantPast) }
    }
}
