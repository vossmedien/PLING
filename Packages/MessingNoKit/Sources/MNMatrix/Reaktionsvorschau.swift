import Foundation
import MNCore

/// A reaction that is newer than the newest message of a room. The chat list shows it in the row until a newer message
/// arrives or the reaction is taken back; it is no message, so it changes neither the room's time nor its count.
public nonisolated struct LetzteReaktion: Hashable, Sendable {
    public var emoji: String
    /// The reacting person's name, cleaned and cut. The row leaves it out in a direct chat and for an own reaction.
    public var person: String
    /// Only it tells a bridge ghost of the user's own login apart.
    public var senderID: String
    public var isOwn: Bool
    /// The reacted-to message as the chat list words it, cleaned and cut. Nil when it could not be read here, and
    /// when the chat's preview choice withholds message text (`wendeReaktionsregelAn`).
    public var zitat: String?
    public var date: Date
    /// Event id of the `m.reaction` event, when known from a look-up or live sync; used to clear server
    /// `notification_count` via `m.read.private` once the chat is read.
    public var eventID: String?

    public init(emoji: String, person: String, senderID: String, isOwn: Bool, zitat: String?, date: Date,
                eventID: String? = nil) {
        self.emoji = emoji
        self.person = person
        self.senderID = senderID
        self.isOwn = isOwn
        self.zitat = zitat
        self.date = date
        self.eventID = eventID
    }
}

extension LetzteReaktion {
    /// What a look-up read: the reaction event, the sender's name from the page and the reacted-to message. A target
    /// without key, or one that could not be read, leaves no quote.
    init(_ ereignis: Reaktionsereignis, name: String?, ownUserID: String, ziel: LastMessage?) {
        let lesbar = ziel.flatMap { $0.keyFailure == nil ? $0.preview : nil }
        self.init(emoji: ereignis.emoji,
                  person: Reaktionsvorschau.person(LastMessageLookUp.displayName(ereignis.sender, known: name)),
                  senderID: ereignis.sender, isOwn: ereignis.sender == ownUserID,
                  zitat: lesbar.flatMap(Reaktionsvorschau.auszug), date: ereignis.timestamp,
                  eventID: ereignis.eventID)
    }
}

/// The wording of a reaction in the chat list. One place for Mac and iPhone; the row views only show the line.
public nonisolated enum Reaktionsvorschau {
    /// The quote is a pointer to the message, not the message: whitespace is folded, control and bidi characters go,
    /// long text is cut. Nil for a text that leaves nothing to quote.
    public static func auszug(_ text: String) -> String? {
        let grenze = Fremdtext.reaktionBezugGrenze
        let sauber = Fremdtext.saeubere(text, grenze: grenze + 1)
        guard !sauber.isEmpty else { return nil }
        return sauber.count > grenze ? String(sauber.prefix(grenze)) + "…" : sauber
    }

    /// The reacting person's name without the service suffix a bridge appends; empty when nothing is left.
    public static func person(_ name: String) -> String {
        Fremdtext.saeubere(SDKMapping.cleanServiceSuffix(name), grenze: Fremdtext.reaktionNameGrenze)
    }

    /// The row has one line, and the Mac's is narrow: a long name gives way so the reaction after it stays visible.
    static let nameInZeile = 14

    /// The first name of a long name, or its cut beginning where even that is too long.
    static func kurz(_ name: String) -> String {
        guard name.count > nameInZeile else { return name }
        let erstes = name.split(separator: " ").first.map(String.init) ?? name
        return erstes.count <= nameInZeile ? erstes : String(erstes.prefix(nameInZeile)) + "…"
    }

    /// „Anna hat mit 👍 reagiert: „Bis morgen““. An own reaction says „Du hast …“, a direct chat needs no name: the
    /// row already carries it. Without a quote the sentence ends after the reaction.
    public static func zeile(_ reaktion: LetzteReaktion, direkt: Bool, sprache: Locale? = nil) -> String {
        let satz: String = if reaktion.isOwn {
            ChatlisteText.format("chatliste.reaktion.du", sprache: sprache, reaktion.emoji)
        } else if direkt || reaktion.person.isEmpty {
            ChatlisteText.format("chatliste.reaktion.direkt", sprache: sprache, reaktion.emoji)
        } else {
            ChatlisteText.format("chatliste.reaktion.person", sprache: sprache, kurz(reaktion.person), reaktion.emoji)
        }
        guard let zitat = reaktion.zitat, !zitat.isEmpty else { return satz }
        return ChatlisteText.format("chatliste.reaktion.zitat", sprache: sprache, satz, zitat)
    }
}

extension RoomSummary {
    /// The reaction line of this row, nil while the newest interaction is a message. An invite and a status feed
    /// never show one, and a key notice stays: it is what the user has to act on.
    public var reaktionszeile: String? {
        guard let reaktion, !isInvite, !isStatusFeed, keyFailure == nil else { return nil }
        return Reaktionsvorschau.zeile(reaktion, direkt: isDirect)
    }

    /// What the account's choices change about the reaction: only „Text zeigen“ leaves message text in the quote
    /// („Nachrichtentext in Mitteilungen“ of the chat's service), and a reaction sent under the user's own bridge
    /// ghost is the user's own.
    mutating func wendeReaktionsregelAn(zeigtText: Bool, eigeneGhosts: Set<String>) {
        guard var neu = reaktion else { return }
        if !zeigtText { neu.zitat = nil }
        if eigeneGhosts.contains(neu.senderID) { neu.isOwn = true }
        reaktion = neu
    }

    /// The newest time that matters for the local read watermark: the message's time, or a newer reaction's time
    /// when one came after it. Nil without a message time (`RoomUnread.countsAsRead`). `timestamp` and `anzeigezeit`
    /// stay the message's, so a reaction never changes the list's sort order.
    public var lesestandZeit: Date? {
        guard let timestamp else { return nil }
        return max(timestamp, reaktion?.date ?? timestamp)
    }

    /// A displaced SDK timestamp can reject a stale mark. Never persist it as the cutoff:
    /// the next incoming message can be newer than the reply but still below that clock.
    var lesestandPruefzeit: Date? {
        guard let basis = lesestandZeit else { return nil }
        return max(basis, lookUpMarker?.message ?? basis)
    }
}

extension RoomUnread {
    /// The local read watermark hides a chat the moment it is read, before the server's count catches up.
    /// Only a room with a message time can be compared: an event without one (a group whose newest events are
    /// thread replies, reactions or state changes) is never declared read by time alone.
    public static func countsAsRead(_ room: RoomSummary, watermark: Date?, neuesteAktivitaet: Date? = nil,
                                     gelesenesEreignis: String? = nil) -> Bool {
        guard let watermark else { return false }
        let genauDiese = gelesenesEreignis != nil && room.lastEventID == gelesenesEreignis
        guard let basis = genauDiese ? room.lesestandZeit : room.lesestandPruefzeit else { return false }
        let zeit = neuesteAktivitaet.map { max(basis, $0) } ?? basis
        return zeit <= watermark
    }

    /// Applies the watermark to a room the server still reports as unread: every source `hasUnread` reads is
    /// cleared together, so a sync that still carries `notificationCount` or an explicit unread flag cannot put a
    /// chat the user just read back into "Ungelesen".
    @discardableResult
    public static func applyWatermark(to room: inout RoomSummary, watermark: Date?,
                                      neuesteAktivitaet: Date? = nil,
                                     gelesenesEreignis: String? = nil) -> Bool {
        guard countsAsRead(room, watermark: watermark, neuesteAktivitaet: neuesteAktivitaet,
                           gelesenesEreignis: gelesenesEreignis) else { return false }
        room.unread = 0
        room.unreadMessages = 0
        room.mentions = 0
        room.unreadOnServer = 0
        room.isMarkedUnread = false
        return true
    }
}
