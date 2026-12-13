import CoreGraphics
import Foundation
import MNCore

/// Which messages just arrived while the chat was open.
///
/// A row arrived only when the SDK delivered it after the previous newest delivery. That keeps history apart: a page
/// of older messages is inserted at the start of the delivery order, and a reload that rebuilds the same rows
/// introduces nothing. Within the delivery, the arrival window still separates a live message from an old backfill.
/// Own messages never count: the reader watched them being written.
///
/// `jetzt` is the delivery order (`Zeilenbild.geliefert`), not the display order: the display may sort a live message
/// above the last row when its network time is a moment older, and it may put a backfilled page in the middle. Only
/// the delivery order tells "arrived now" from "older page".
public enum NeueNachrichtenRegel {
    /// A message the network stamped this shortly before the newest row still arrived now; anything older is a
    /// backfilled piece of history. Bridges forward the platform's original time, so a live message can be a few
    /// seconds older than the last row while a backfill is hours or days old.
    public static let ankunftFenster: TimeInterval = 5 * 60

    public static func eingetroffen(vorher: [String], jetzt: [TimelineRow]) -> [String] {
        // The first snapshot is the state a chat opens with, not an arrival.
        guard let letzte = vorher.last, let index = jetzt.firstIndex(where: { $0.id == letzte }) else { return [] }
        let alt = Set(vorher)
        let neueste = jetzt.lazy.filter { alt.contains($0.id) }.compactMap { zeit($0) }.max()
        // Everything before the previous newest delivery is history: a page is inserted at the start of the delivery
        // order, wherever the display later puts it. Only rows delivered afterwards can be an arrival.
        return jetzt[(index + 1)...].compactMap { row in
            guard case .message(let message) = row, !message.angezeigtEigen, !alt.contains(row.id) else { return nil }
            guard let neueste, neueste.timeIntervalSince(message.timestamp) <= ankunftFenster else { return nil }
            return row.id
        }
    }

    private static func zeit(_ row: TimelineRow) -> Date? {
        guard case .message(let message) = row else { return nil }
        return message.timestamp
    }
}

/// The end of an open chat, the one rule Mac and iPhone share: whether the chat follows its newest message, when the
/// jump button shows, what it counts and when it goes away again.
///
/// - At the end (`ChatSichtbarkeit.toleranz`) arriving messages come into view and the chat stays there (`ChatFolgen`).
/// - Away from the end nothing moves; the button counts the messages of others after the newest one the reader saw.
/// - The button, the reader's own way back to the end and an own message bring the chat to its end and follow again.
///
/// Before 3.11.2026 each view kept its own mark, and the iPhone wrote it from two rules (half a screen and the
/// visibility): the count reset while the button still showed, and a mark set after an arrival counted nothing.
public struct ChatEnde: Equatable, Sendable {
    public private(set) var folgen = ChatFolgen(folgt: false)
    /// Newest row in sight at the last measurement that showed the end.
    private var gesehen: String?
    /// Set while the end is out of sight: the newest row the reader saw. The button counts what came after it.
    public private(set) var marke: String?
    /// Row ids of this device's own local echoes. The SDK keeps the id when it confirms an echo, so a confirmed own
    /// message with such an id was sent here; an own row without one comes from another device.
    private var eigeneEchos: Set<String> = []

    public init() {}

    public var folgt: Bool { folgen.folgt }
    /// The reader holds the position; the views keep the topmost visible row in place (`Leseanker`).
    public var haelt: Bool { folgen.haelt }

    /// Takes one scroll geometry and the newest row at that moment; true when the chat must be brought to its end now.
    public mutating func lage(_ lage: ChatFolgen.Lage, neueste: String?) -> Bool {
        if ChatSichtbarkeit.neuesteSichtbar(unten: lage.unten) {
            gesehen = neueste
            marke = nil
        } else if marke == nil {
            // A chat that opened above its end never showed it: count from what it opened with.
            marke = gesehen ?? neueste
        }
        return folgen.lage(lage)
    }

    /// The rows changed. A message sent on this device that just arrived at the end brings the chat there (true: jump
    /// now). An own message from another device (double puppeting, a bridge, the iPhone) does not: a reader who
    /// scrolled up keeps their position. A direct HTTP send (a reused file, „Erneut zustellen“) creates no local echo;
    /// its event id was remembered by the conversation and counts as sent here.
    /// Only rows that follow the previous newest one arrived: a swap into the detached window replaces every row, and
    /// its newest own message is old.
    public mutating func zeilen(neuesteVorher: String?, jetzt rows: [TimelineRow],
                                eigeneEreignisse: Set<String> = []) -> Bool {
        // This device's own echoes are recognisable by their transaction id when they first appear; the SDK keeps
        // their id when it confirms them, so the id is remembered for the later state without one.
        for row in rows {
            guard case .message(let message) = row, message.isOwn, message.transactionID != nil else { continue }
            eigeneEchos.insert(row.id)
        }
        // An echo that left the chat cannot pull it to the end later.
        eigeneEchos.formIntersection(rows.map(\.id))
        guard let letzte = rows.last, letzte.id != neuesteVorher, let neuesteVorher,
              rows.contains(where: { $0.id == neuesteVorher }),
              case .message(let message) = letzte, message.isOwn,
              message.transactionID != nil || eigeneEchos.contains(letzte.id)
              || (message.eventID.map(eigeneEreignisse.contains) ?? false) else { return false }
        ansEnde()
        return true
    }

    /// What the jump button counts, from the chat's own count of incoming messages after a row.
    public func neue(_ zaehlen: (String?) -> Int) -> Int { marke == nil ? 0 : zaehlen(marke) }

    /// The jump button shows only well away from the end and never while the chat is about to follow.
    public func knopfZeigen(unten: CGFloat, nutzerRollt: Bool) -> Bool {
        ChatSichtbarkeit.sprungKnopfZeigen(unten: unten, folgt: folgt, nutzerRollt: nutzerRollt)
    }

    /// Opens at the end, the jump button or an own message: follow from here.
    public mutating func ansEnde() { folgen.ansEnde() }
    /// Opens at the read marker or a found message: the reader decides.
    public mutating func loslassen() { folgen.loslassen() }
    /// An older page is about to load at the top.
    public mutating func aeltereSeite(unten: CGFloat) { folgen.aeltereSeite(unten: unten) }
}
