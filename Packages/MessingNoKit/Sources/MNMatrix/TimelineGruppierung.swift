import Foundation

/// How one message sits in its sender group. Presentation only; the timeline rows keep their data untouched.
public struct Nachrichtengruppe: Hashable, Sendable {
    /// First message of a sender run: the sender name (and an avatar, where one is shown) belongs here.
    public let beginnt: Bool
    /// Last message of the run. A separator or a change of sender starts the next run.
    public let endet: Bool
    /// A non-own message that should carry its sender name.
    public let zeigtAbsender: Bool
    /// A caller that draws avatars puts one on the first message of the run, never on the following ones.
    public let zeigtAvatar: Bool
    /// Notices and undecryptable/redacted rows stand alone and never carry a sender name.
    public let istSystem: Bool

    public init(beginnt: Bool, endet: Bool, zeigtAbsender: Bool, zeigtAvatar: Bool, istSystem: Bool) {
        self.beginnt = beginnt
        self.endet = endet
        self.zeigtAbsender = zeigtAbsender
        self.zeigtAvatar = zeigtAvatar
        self.istSystem = istSystem
    }
}

/// The grouping rule shared by the Mac and the iPhone. Consecutive messages of one sender stay together while
/// they are close in time and on the same day; a reply, a different sender, a day/read/„neu seit“ row or a large
/// gap starts a new group. The threshold is deliberately a plain value, not a UI setting.
public enum TimelineGruppierung {
    /// Five minutes: short enough that a new thought gets its own name and space, long enough for a burst of messages.
    public static let maxAbstand: TimeInterval = 5 * 60

    public static func info(fuer message: ChatMessage, vorherige: TimelineRow?, nachherige: TimelineRow?,
                            calendar: Calendar = .current) -> Nachrichtengruppe {
        let system = istSystem(message)
        let vorher = nachricht(vorherige)
        let nachher = nachricht(nachherige)
        let beginnt = system || vorher.map { !gleicheGruppe($0, message, calendar: calendar) } ?? true
        let endet = system || nachher.map { !gleicheGruppe(message, $0, calendar: calendar) } ?? true
        return Nachrichtengruppe(beginnt: beginnt, endet: endet,
                                 zeigtAbsender: beginnt && !system && !message.angezeigtEigen,
                                 zeigtAvatar: beginnt && !system && !message.angezeigtEigen,
                                 istSystem: system)
    }

    /// For a row view that has the previous row but no look-ahead.
    public static func info(fuer message: ChatMessage, vorherige: TimelineRow?,
                            calendar: Calendar = .current) -> Nachrichtengruppe {
        info(fuer: message, vorherige: vorherige, nachherige: nil, calendar: calendar)
    }

    public static func gleicheGruppe(_ a: ChatMessage, _ b: ChatMessage, calendar: Calendar = .current) -> Bool {
        guard !istSystem(a), !istSystem(b) else { return false }
        guard a.angezeigtEigen == b.angezeigtEigen else { return false }
        guard gleicherAbsender(a, b) else { return false }
        // Shown times: a group never spans a gap or a day divider the reader sees (`Anzeigezeit`).
        guard b.anzeigezeit >= a.anzeigezeit else { return false }
        guard b.anzeigezeit.timeIntervalSince(a.anzeigezeit) < maxAbstand else { return false }
        guard calendar.isDate(a.anzeigezeit, inSameDayAs: b.anzeigezeit) else { return false }
        // A reply quote belongs to its own message: it starts a group even in a burst of the same sender.
        guard b.replyPreview == nil else { return false }
        return true
    }

    /// Notices, redactions and undecryptable rows stand alone. A poll (`m.poll.start`) is `.other`, but it is a
    /// message from a person: it groups and carries its sender like any other row.
    public static func istSystem(_ message: ChatMessage) -> Bool {
        switch message.kind {
        case .notice, .redacted, .undecryptable: true
        default: false
        }
    }

    /// Bridges can leave the user id empty; then the displayed sender is the only stable identity.
    private static func gleicherAbsender(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        if !a.senderID.isEmpty || !b.senderID.isEmpty { return a.senderID == b.senderID }
        return !a.senderName.isEmpty && a.senderName == b.senderName
    }

    /// Any non-message row (day, read marker, „neu seit“ separator) sits between the messages and breaks the run.
    private static func nachricht(_ row: TimelineRow?) -> ChatMessage? {
        guard case .message(let message)? = row else { return nil }
        return message
    }
}
