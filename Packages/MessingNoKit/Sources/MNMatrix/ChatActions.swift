import Foundation

/// What happens to a chat action once it has left the app. The app offers only what the bridge really hands to
/// the service, and says so when a change stays in Pling (docs/CHAT-AKTIONEN.md).
public enum ChatActionReach: String, Codable, Sendable {
    /// The bridge passes it to the service.
    case network
    /// It changes this Matrix account only; the service never hears of it.
    case matrixOnly
    /// Neither the bridge nor the service can do it. The app does not offer it.
    case missing
}

/// One action on a chat, the same set on Mac and iPhone.
public enum ChatAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case markRead
    case markUnread
    case pin
    case unpin
    case mute
    case unmute
    case archive
    case unarchive
    case leave
    /// A broadcast feed that is followed instead of joined: leaving it is unfollowing it.
    case unfollow
    case block
    case unblock
    case deleteChat
    /// Leave and forget in Pling, without deleting anything at the service. For leftovers whose bridge never
    /// reported a deletion (docs/GELOESCHTE-CHATS.md).
    case removeChat

    public var id: String { rawValue }

    /// Shown in the menu. Set actions carry the word for the state they lead to.
    public var title: String {
        switch self {
        case .markRead: "Als gelesen markieren"
        case .markUnread: "Als ungelesen markieren"
        case .pin: "Anheften"
        case .unpin: "Lösen"
        case .mute: "Stummschalten"
        case .unmute: "Stummschaltung aufheben"
        case .archive: "Archivieren"
        case .unarchive: "Aus dem Archiv holen"
        case .leave: "Gruppe verlassen"
        case .unfollow: "Broadcast entfolgen"
        case .block: "Kontakt blockieren"
        case .unblock: "Kontakt entblocken"
        case .deleteChat: "Chat löschen"
        case .removeChat: "Chat entfernen"
        }
    }

    public var symbol: String {
        switch self {
        case .markRead: "envelope.open"
        case .markUnread: "envelope.badge"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .mute: "bell.slash"
        case .unmute: "bell"
        case .archive: "archivebox"
        case .unarchive: "archivebox.fill"
        case .leave: "rectangle.portrait.and.arrow.right"
        case .unfollow: "dot.radiowaves.left.and.right"
        case .block: "hand.raised"
        case .unblock: "hand.raised.slash"
        case .deleteChat: "trash"
        case .removeChat: "rectangle.portrait.and.arrow.right"
        }
    }

    /// Leaves the app and reaches other people or the service. Every one of these asks first, naming service and chat.
    public var isDestructive: Bool {
        switch self {
        case .leave, .unfollow, .block, .unblock, .deleteChat, .removeChat: true
        default: false
        }
    }

    /// The action that undoes this one, for the menu's state.
    public var opposite: ChatAction {
        switch self {
        case .pin: .unpin
        case .unpin: .pin
        case .mute: .unmute
        case .unmute: .mute
        case .archive: .unarchive
        case .unarchive: .archive
        case .block: .unblock
        case .unblock: .block
        default: self
        }
    }
}

/// The action flags of `com.beeper.room_features`. Every field is optional, because a bridge that does not send the
/// event says nothing about its abilities, and a missing flag must not read as "no".
public struct BridgeRoomFeatures: Codable, Equatable, Sendable {
    public var readReceipts: Bool?
    public var deleteChat: Bool?
    public var deleteChatForEveryone: Bool?
    public var blockUser: Bool?
    public var noUnblock: Bool?
    /// `member_actions.leave` is at least partially supported.
    public var canLeave: Bool?
    /// `reaction` from the bridge's capabilities: at least partially supported.
    public var reaction: Bool?
    /// `reaction_count`: how many reactions one message may carry.
    public var reactionCount: Int?
    /// `allowed_reactions`: the only emoji this room accepts. Empty or nil means every emoji.
    public var allowedReactions: [String]?
    /// `custom_emoji_reactions`: the bridge forwards its own emoji packs.
    public var customEmojiReactions: Bool?
    /// `location_message`: the service takes an `m.location` in this chat.
    public var locationMessage: Bool?
    /// `poll`: the service takes an `m.poll.start` in this chat.
    public var poll: Bool?
    /// `poll_end`: the service understands `m.poll.end`.
    public var pollEnd: Bool?
    /// `poll_max_options`: how many answers the service takes (0 or nil: the bridge did not say).
    public var pollMaxOptions: Int?
    /// `poll_hidden_votes`: the service can keep results hidden until the vote or the end.
    public var pollHiddenVotes: Bool?
    /// `reply`: the bridge turns `m.in_reply_to` into the service's own reply. mautrix writes the field with
    /// `omitzero`, so inside a present features event a missing key is level 0 (unsupported), not unknown.
    public var reply: Bool?
    /// `edit`: the bridge turns an `m.replace` into the service's own edit. `omitzero` like `reply`: inside a present
    /// features event a missing key is level 0 (unsupported).
    public var edit: Bool?
    /// `edit_max_age` in seconds: the bridge refuses an edit of an older message (`ErrEditTargetTooOld`). Nil: no limit.
    public var editMaxAge: TimeInterval?
    /// `edit_max_count`: how often one message may be edited (`ErrEditTargetTooManyEdits`). Nil: no limit.
    public var editMaxCount: Int?

    public init(readReceipts: Bool? = nil, deleteChat: Bool? = nil, deleteChatForEveryone: Bool? = nil,
                blockUser: Bool? = nil, noUnblock: Bool? = nil, canLeave: Bool? = nil,
                reaction: Bool? = nil, reactionCount: Int? = nil, allowedReactions: [String]? = nil,
                customEmojiReactions: Bool? = nil, locationMessage: Bool? = nil, poll: Bool? = nil,
                pollEnd: Bool? = nil, pollMaxOptions: Int? = nil, pollHiddenVotes: Bool? = nil,
                reply: Bool? = nil, edit: Bool? = nil, editMaxAge: TimeInterval? = nil, editMaxCount: Int? = nil) {
        self.readReceipts = readReceipts
        self.deleteChat = deleteChat
        self.deleteChatForEveryone = deleteChatForEveryone
        self.blockUser = blockUser
        self.noUnblock = noUnblock
        self.canLeave = canLeave
        self.reaction = reaction
        self.reactionCount = reactionCount
        self.allowedReactions = allowedReactions
        self.customEmojiReactions = customEmojiReactions
        self.locationMessage = locationMessage
        self.poll = poll
        self.pollEnd = pollEnd
        self.pollMaxOptions = pollMaxOptions
        self.pollHiddenVotes = pollHiddenVotes
        self.reply = reply
        self.edit = edit
        self.editMaxAge = editMaxAge
        self.editMaxCount = editMaxCount
    }
}

/// Everything the capability rules read about a room. Plain values, so the rules run without a server.
public struct ChatActionFacts: Equatable, Sendable {
    public var network: Network
    public var isDirect: Bool
    public var isGroup: Bool
    public var isStatusFeed: Bool
    public var isFollowed: Bool
    public var isInvite: Bool
    public var isFavourite: Bool
    public var isMuted: Bool
    public var isArchived: Bool
    public var bridge: BridgeRoomInfo?

    public init(network: Network, isDirect: Bool, isGroup: Bool, isStatusFeed: Bool, isFollowed: Bool,
                isInvite: Bool = false, isFavourite: Bool = false, isMuted: Bool = false, isArchived: Bool = false,
                bridge: BridgeRoomInfo? = nil) {
        self.network = network
        self.isDirect = isDirect
        self.isGroup = isGroup
        self.isStatusFeed = isStatusFeed
        self.isFollowed = isFollowed
        self.isInvite = isInvite
        self.isFavourite = isFavourite
        self.isMuted = isMuted
        self.isArchived = isArchived
        self.bridge = bridge
    }
}

public struct ChatActionCapability: Equatable, Sendable {
    public let action: ChatAction
    public let reach: ChatActionReach
    /// Why, in one sentence, for the menu and VoiceOver.
    public let note: String

    public init(action: ChatAction, reach: ChatActionReach, note: String) {
        self.action = action
        self.reach = reach
        self.note = note
    }

    public var isAvailable: Bool { reach != .missing }

    /// Shown next to the title: a local change says so before the user picks it.
    /// The menu and the "Neu" section share this: a visible Neu row always offers "Als gelesen markieren".
    public static func showsMarkRead(hasUnread: Bool, inNew: Bool) -> Bool { hasUnread || inNew }

    public var reachLabel: String? {
        reach == .matrixOnly ? "nur Pling" : nil
    }
}

/// The one place that decides what an action really does, from the bridges' source evidence and, where a bridge
/// advertises it, from the room's own `com.beeper.room_features`.
public enum ChatActionCatalog {
    /// The wording when a bridge cannot do something; also the reason it is not in the menu.
    enum Missing {
        static let direct = "Direktchats lassen sich beim Dienst nicht verlassen. Nutze „Chat löschen“."
        static let invite = "Eine Einladung hat noch keinen Chat zum Bearbeiten."
        static let groupLeave = "Der Dienst erlaubt das Verlassen dieses Chats nicht."
        static let notFollowed = "Nur ein Broadcast (Status-Feed) lässt sich entfolgen."
        static let leaveUnknownType = "Der Chat-Typ ist unbekannt; Verlassen wird nicht angeboten."
        /// `bridge_matrix_leave: false` drops the leave (`bridgev2/portal.go:2208-2213`) and the next participant
        /// sync brings the chat back: offering "auch in <Dienst>" would promise a leave that never happens.
        static let leaveNotForwarded = "Die Bridge gibt das Verlassen nicht an den Dienst weiter. „Chat entfernen“ entfernt den Chat nur in Pling."
        static let directOnlyBlock = "Blockieren gibt es nur für Direktchats."
        static let matrixBlock = "Matrix blockiert Kontakte nicht auf dem Server."
        static let slackBlock = "Die Slack-Bridge kann Kontakte nicht blockieren."
        static let slackDelete = "Die Slack-Bridge kann Chats nicht löschen."
        static let noBlockFlag = "Der Dienst meldet für diesen Chat kein Blockieren."
        static let noUnblockFlag = "Der Dienst kann nur blockieren, nicht wieder entblocken."
        static let noDeleteFlag = "Der Dienst meldet für diesen Chat kein Löschen."
    }

    /// What a bridge proves about its service without a per-room event: only the actions whose Matrix event is a
    /// regular room event (a receipt, a membership or an explicit command) work on this deployment. Mutes also work
    /// for WhatsApp, Telegram and Instagram through the bridge's mute PDU (ChatMuteCommand); tags stay room account
    /// data and are not synced back (docs/CHAT-AKTIONEN.md, "Stumm / Stumm aus").
    public static func capability(_ action: ChatAction, in facts: ChatActionFacts) -> ChatActionCapability {
        // An invite has no chat yet: no message to read and nothing to leave, block or delete.
        guard !facts.isInvite else {
            return .init(action: action, reach: .missing, note: Missing.invite)
        }
        let features = facts.bridge?.features

        switch action {
        case .markUnread:
            // A per-account flag, not a receipt: the contact learns nothing, the other devices show the chat unread.
            return .init(action: action, reach: .matrixOnly,
                         note: "Nur in Pling: Der Chat gilt auf deinen Geräten wieder als ungelesen.")

        case .markRead:
            if features?.readReceipts == false {
                return .init(action: action, reach: .matrixOnly, note: "Der Dienst erhält keine Lesebestätigung.")
            }
            return .init(action: action, reach: .network,
                         note: facts.network == .slack ? "Slack zeigt den Lesestatus im Chat." : "Der Dienst erhält die Lesebestätigung.")

        case .pin, .unpin:
            return .init(action: action, reach: .matrixOnly,
                         note: "Nur in Pling: Die Bridge gibt Anheften nicht an den Dienst weiter.")

        case .mute, .unmute:
            // The bridged services take the silence over the mute PDU (`ChatMuteCommand`), the Matrix push rule keeps
            // Pling quiet either way. Signal, Messenger and Slack have no mute handler and stay local.
            guard supportsMute(facts.network) else {
                return .init(action: action, reach: .matrixOnly,
                             note: "Nur in Pling: \(facts.network.displayName) bekommt die Stummschaltung nicht.")
            }
            return .init(action: action, reach: .network,
                         note: "\(facts.network.displayName) \(action == .mute ? "erhält die Stummschaltung" : "hebt die Stummschaltung auf"); die Matrix-Pushregel gilt zusätzlich.")

        case .archive, .unarchive:
            return .init(action: action, reach: .matrixOnly,
                         note: "Nur in Pling: Die Bridge gibt das Archiv nicht an den Dienst weiter.")

        case .leave:
            if facts.isDirect { return .init(action: action, reach: .missing, note: Missing.direct) }
            // A chat whose kind nobody knows is no group yet: leaving it would guess.
            guard facts.isGroup else { return .init(action: action, reach: .missing, note: Missing.leaveUnknownType) }
            if features?.canLeave == false { return .init(action: action, reach: .missing, note: Missing.groupLeave) }
            if facts.network == .matrix {
                return .init(action: action, reach: .network,
                             note: "Du verlässt den Raum in Matrix; danach wird er in Pling vergessen.")
            }
            guard supportsMatrixLeave(facts.network) else {
                return .init(action: action, reach: .missing, note: Missing.leaveNotForwarded)
            }
            return .init(action: action, reach: .network,
                         note: "Du verlässt die Gruppe auch in \(facts.network.displayName). Die Bridge gibt das Verlassen an den Dienst weiter; danach wird der Chat in Pling vergessen.")

        case .unfollow:
            // Only a broadcast feed is followed instead of joined. A group the user merely marked stays a group;
            // calling it "entfolgen" would promise something else than the leave that happens.
            guard facts.isStatusFeed else {
                return .init(action: action, reach: .missing, note: Missing.notFollowed)
            }
            if facts.network != .matrix, !supportsMatrixLeave(facts.network) {
                return .init(action: action, reach: .missing, note: Missing.leaveNotForwarded)
            }
            return .init(action: action, reach: .network,
                         note: facts.network == .matrix ? "Du entfolgst dem Broadcast in Matrix."
                             : "Du entfolgst dem Broadcast auch in \(facts.network.displayName). Die Bridge gibt das Abbestellen an den Dienst weiter.")

        case .block:
            guard facts.isDirect else { return .init(action: action, reach: .missing, note: Missing.directOnlyBlock) }
            if facts.network == .matrix { return .init(action: action, reach: .missing, note: Missing.matrixBlock) }
            if facts.network == .slack { return .init(action: action, reach: .missing, note: Missing.slackBlock) }
            if features?.blockUser == false { return .init(action: action, reach: .missing, note: Missing.noBlockFlag) }
            guard supportsBlock(facts.network) else {
                return .init(action: action, reach: .missing, note: Missing.noBlockFlag)
            }
            return .init(action: action, reach: .network,
                         note: "Der Dienst blockiert den Kontakt; die Bridge bestätigt es im Chat.")

        case .unblock:
            guard facts.isDirect else { return .init(action: action, reach: .missing, note: Missing.directOnlyBlock) }
            if facts.network == .matrix { return .init(action: action, reach: .missing, note: Missing.matrixBlock) }
            if facts.network == .slack { return .init(action: action, reach: .missing, note: Missing.slackBlock) }
            if features?.noUnblock == true { return .init(action: action, reach: .missing, note: Missing.noUnblockFlag) }
            if features?.blockUser == false { return .init(action: action, reach: .missing, note: Missing.noBlockFlag) }
            guard supportsBlock(facts.network) else {
                return .init(action: action, reach: .missing, note: Missing.noBlockFlag)
            }
            return .init(action: action, reach: .network,
                         note: "Der Dienst hebt die Blockierung auf; die Bridge bestätigt es im Chat.")

        case .deleteChat:
            if facts.network == .matrix {
                return .init(action: action, reach: .network,
                             note: "Der Chat wird in Matrix verlassen und vergessen.")
            }
            if features?.deleteChat == false { return .init(action: action, reach: .missing, note: Missing.noDeleteFlag) }
            guard supportsDelete(facts.network) else {
                return .init(action: action, reach: .missing, note: Missing.slackDelete)
            }
            return .init(action: action, reach: .network,
                         note: "Der Dienst löscht den Chat; die Bridge bestätigt es, indem der Raum verschwindet.")

        case .removeChat:
            if facts.network == .matrix {
                return .init(action: action, reach: .network, note: "Der Raum wird in Matrix verlassen und vergessen.")
            }
            if facts.isDirect {
                return .init(action: action, reach: .matrixOnly,
                             note: "Der Chat wird in Pling verlassen und vergessen. Ein Direktchat bleibt beim Dienst bestehen.")
            }
            if !supportsMatrixLeave(facts.network) {
                return .init(action: action, reach: .matrixOnly, note: ChatActionPrompt.staysAtService(facts.network))
            }
            return .init(action: action, reach: .network,
                         note: "Du verlässt die Gruppe auch in \(facts.network.displayName); die Bridge gibt das Verlassen weiter. Danach wird der Chat in Pling vergessen.")
        }
    }

    /// Everything the menu offers for a room, in a fixed order. Set actions appear as the one that undoes them.
    public static func capabilities(for facts: ChatActionFacts) -> [ChatActionCapability] {
        var actions: [ChatAction] = [.markRead, .markUnread]
        if facts.bridge?.userBlocked == true { actions.append(.unblock) } else if facts.isDirect { actions.append(.block) }
        actions.append(facts.isFavourite ? .unpin : .pin)
        actions.append(facts.isMuted ? .unmute : .mute)
        actions.append(facts.isArchived ? .unarchive : .archive)
        if facts.isDirect {
            actions.append(.deleteChat)
        } else if facts.isStatusFeed {
            actions.append(.unfollow)
        } else if facts.isGroup {
            // A group the user only marked as followed is still a group: leaving it is not unfollowing a channel.
            actions.append(.leave)
        }
        // No leave for a chat whose kind is unknown: the catalog has no honest word for it.
        // "Chat entfernen" is the deliberate way out for every joined chat, including services whose bridge never
        // reports a deletion (docs/GELOESCHTE-CHATS.md).
        actions.append(.removeChat)
        return actions.map { capability($0, in: facts) }.filter(\.isAvailable)
    }

    /// WhatsApp, Signal, Telegram, Messenger and Instagram implement `com.beeper.block_user` in their bridge
    /// (`HandleMatrixBlockUser`, docs/CHAT-AKTIONEN.md). Slack has no such handler.
    static func supportsBlock(_ network: Network) -> Bool {
        switch network {
        case .whatsapp, .signal, .telegram, .messenger, .instagram, .x, .reddit, .discord: true
        case .slack, .linkedin, .nextcloudtalk, .matrix: false
        }
    }

    /// The same set implements `com.beeper.delete_chat` (`HandleMatrixDeleteChat`); Slack and this
    /// Discord branch do not.
    static func supportsDelete(_ network: Network) -> Bool {
        switch network {
        case .whatsapp, .signal, .telegram, .messenger, .instagram, .x, .reddit: true
        case .slack, .discord, .linkedin, .nextcloudtalk, .matrix: false
        }
    }

    /// The bridges with a mute handler (`HandleMute`): WhatsApp, Telegram, Instagram, X and Discord.
    /// The others have none, and their silence stays in Pling. The app reaches them over
    /// `ChatMuteCommand`, because the bridge reads account data only from a PDU
    /// (docs/CHAT-AKTIONEN.md, "Anheften, Stumm, Archiv").
    static func supportsMute(_ network: Network) -> Bool {
        switch network {
        case .whatsapp, .telegram, .instagram, .x, .discord: true
        case .signal, .messenger, .slack, .reddit, .linkedin, .nextcloudtalk, .matrix: false
        }
    }

    /// The bridges whose `bridge_matrix_leave: true` forwards a Matrix leave to the service (WhatsApp, Instagram,
    /// Messenger, Signal, Telegram, Slack). Discord, X and Reddit do not; their leave stays in Pling.
    static func supportsMatrixLeave(_ network: Network) -> Bool {
        switch network {
        case .whatsapp, .instagram, .messenger, .signal, .telegram, .slack: true
        case .x, .reddit, .discord, .linkedin, .nextcloudtalk, .matrix: false
        }
    }

    /// Bridges with `ImplicitReadReceipts` report everything up to an event the user sends as read to the contact
    /// (docs/BRIDGE-WEG.md, finding E). The confirmation names it, because no action can avoid it.
    public static func sendsImplicitReadReceipt(_ network: Network) -> Bool {
        switch network {
        case .whatsapp, .signal, .messenger, .instagram: true
        case .telegram, .slack, .x, .reddit, .discord, .linkedin, .nextcloudtalk, .matrix: false
        }
    }
}

/// The one room event that carries a mute to the patched bridge: `org.example.pling.mute` with
/// `{"muted_until": <int64>}`. `-1` is forever, `0` lifts it, any other value is Unix milliseconds.
///
/// The bridge hands it to the service's existing `HandleMute`; account data would never arrive (Tuwunel sends an
/// appservice only PDUs, docs/CHAT-AKTIONEN.md). The event is transport only and must not show up as a message.
public enum ChatMuteCommand {
    public static let eventType = "org.example.pling.mute"

    /// Forever (`-1`) or no longer muted (`0`).
    public static func mutedUntil(_ on: Bool) -> Int64 { on ? -1 : 0 }

    /// A mute until `date`, in Unix milliseconds.
    public static func mutedUntil(until date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    public static func content(mutedUntil value: Int64) -> String {
        #"{"muted_until":\#(value)}"#
    }

    /// What the app sends: forever when no end is given.
    public static func content(muted: Bool, until date: Date? = nil) -> String {
        guard muted else { return content(mutedUntil: 0) }
        return content(mutedUntil: date.map { mutedUntil(until: $0) } ?? -1)
    }
}

/// A destructive action waiting for its confirmation. Carries the room's name and service so the dialog can name
/// both, never only an ID.
public struct PendingChatAction: Identifiable, Equatable, Sendable {
    public let roomID: String
    public let action: ChatAction
    public let roomName: String
    public let network: Network

    public var id: String { roomID + "#" + action.rawValue }
}

/// What happened, in the words the user sees. "Confirmed" means the server or the bridge showed the result;
/// "handed over" means the event is with the bridge and the service side cannot be observed from here.
public enum ChatActionOutcome: Equatable, Sendable {
    case confirmed(String)
    case handedOver(String)
    case failed(String)
}

public struct ChatActionNotice: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let text: String
    public let isError: Bool

    public init(title: String, text: String, isError: Bool) {
        self.title = title
        self.text = text
        self.isError = isError
    }
}

/// The sentence the confirmation shows before a destructive action, naming service and chat. Nil in tests means
/// the rule did not decide; the dialog always uses this one source.
public enum ChatActionPrompt {
    public static func title(_ action: ChatAction, roomName: String, network: Network) -> String {
        "\(action.title): \(Fremdtext.saeubere(roomName, grenze: 80))?"
    }

    public static func message(_ action: ChatAction, roomName: String, network: Network, facts: ChatActionFacts) -> String {
        let name = Fremdtext.saeubere(roomName, grenze: 80)
        let head = "\(network.displayName) · \(name)"
        let kind = facts.isStatusFeed ? "Broadcast" : facts.isGroup ? "Gruppe" : "Direktchat"
        var lines = ["\(head) (\(kind))"]
        switch action {
        case .leave:
            if network == .matrix {
                lines.append("Du verlässt den Raum. Der Verlauf bleibt bei den anderen Teilnehmern.")
            } else {
                lines.append("Du verlässt die Gruppe auch in \(network.displayName). Der Verlauf bleibt bei den anderen Teilnehmern.")
                lines.append("Die Bridge führt das Verlassen beim Dienst aus.")
            }
            lines.append(Self.forgottenText)
        case .unfollow:
            if network == .matrix {
                lines.append("Du entfolgst dem Broadcast. Neue Beiträge kommen nicht mehr an.")
            } else {
                lines.append("Du entfolgst dem Broadcast auch in \(network.displayName). Neue Beiträge kommen nicht mehr an.")
                lines.append("Die Bridge führt das Abbestellen beim Dienst aus.")
            }
            lines.append(Self.forgottenText)
        case .block:
            lines.append("Der Dienst blockiert den Kontakt. Neue Nachrichten erreichen dich nicht mehr.")
        case .unblock:
            lines.append("Der Dienst hebt die Blockierung auf. Neue Nachrichten erreichen dich wieder.")
        case .deleteChat:
            lines.append(facts.network == .matrix
                         ? "Der Chat wird verlassen und aus Pling vergessen."
                         : "Der Chat wird beim Dienst gelöscht. Der Verlauf ist danach weg.")
        case .removeChat:
            if facts.network == .matrix {
                lines.append("Der Raum wird verlassen und aus Pling vergessen. Der Verlauf auf diesem Konto ist danach nicht mehr abrufbar; bei den anderen Teilnehmern bleibt er.")
            } else if facts.isDirect {
                lines.append("Der Chat wird in Pling verlassen und vergessen. Der Verlauf auf diesem Konto ist danach nicht mehr abrufbar; beim Dienst bleibt der Chat bestehen.")
            } else if !ChatActionCatalog.supportsMatrixLeave(facts.network) {
                lines.append("Der Chat wird in Pling verlassen und vergessen. Der Verlauf auf diesem Konto ist danach nicht mehr abrufbar.")
                lines.append(Self.staysAtService(facts.network))
            } else {
                lines.append("Du verlässt die Gruppe auch in \(network.displayName); die Bridge führt das Verlassen beim Dienst aus.")
                lines.append("Danach wird der Chat in Pling vergessen. Der Verlauf auf diesem Konto ist dann nicht mehr abrufbar.")
            }
        case .mute, .unmute:
            // The same sentence for the dialog and for the notice after the action.
            lines.append(Self.muteText(action, network: network))
        default:
            break
        }
        if ChatActionCatalog.sendsImplicitReadReceipt(network) {
            lines.append("Dabei meldet die Bridge alles bis jetzt beim Dienst als gelesen.")
        }
        lines.append("Pling führt keine Sammelaktionen aus.")
        return lines.joined(separator: "\n\n")
    }

    /// Leave and unfollow also forget the room, so it is gone on every device and stays gone after a restart.
    static let forgottenText = "Danach wird der Chat in Pling vergessen und verschwindet auf allen deinen Geräten. Der Verlauf auf diesem Konto ist dann nicht mehr abrufbar."

    /// A bridge without `bridge_matrix_leave` keeps the user in the group at the service; its next message there
    /// brings the chat back (`bridgev2` clears its in-portal cache on the dropped leave and re-adds the user).
    static func staysAtService(_ network: Network) -> String {
        "Bei \(network.displayName) bleibst du Mitglied der Gruppe; die nächste Nachricht dort kann den Chat zurückbringen."
    }

    /// Stumm says where it acts: at the service with an additional Matrix push rule, or only in Pling. The
    /// post-action notice uses the same sentence (`InboxModel.performChatAction`).
    static func muteText(_ action: ChatAction, network: Network) -> String {
        let on = action == .mute
        guard ChatActionCatalog.supportsMute(network) else {
            return on
                ? "Der Chat wird nur in Pling stummgeschaltet; \(network.displayName) erfährt nichts davon."
                : "Die Stummschaltung wird nur in Pling aufgehoben; \(network.displayName) erfährt nichts davon."
        }
        return on
            ? "\(network.displayName) schaltet den Chat stumm. In Pling schaltet die Matrix-Pushregel zusätzlich still."
            : "\(network.displayName) hebt die Stummschaltung auf. In Pling wird die Matrix-Pushregel ebenfalls zurückgenommen."
    }
}
