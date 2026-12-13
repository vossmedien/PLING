import Foundation

/// The time a message is shown and sorted by, in the chat, the chat list, Siri, MCP and search alike.
///
/// A bridge stamps its events with the time the service names (`origin_server_ts` through the appservice `ts`); on
/// WhatsApp that is the sender's device clock. A device a few minutes ahead put messages at 12:54 and 12:57 into a chat
/// at 12:49, above the reply that really came last (report 8.11.2026). The rule (decision 8.11.2026, review W3-C M3) is
/// deterministic: every device derives the same times from the same events, and nothing about the moment the app first
/// saw an event is kept.
///
/// - The chat keeps the server's delivery order. A message is shown at `min(its own time, the shown time of the next
///   message)`; the last one at `min(its own time, now)`. Order and time can no longer contradict each other.
/// - An event more than `nachreichFenster` older than the live message before it is a bridge backfill (chat-feed audit
///   4.11.2026, S1): it is sorted in by its own time and is no "next message" for the rule.
///
/// - The chat list, search and a single event show `min(own time, now)` (`RoomSummary.anzeigezeit`).
///
/// Only what is shown and sorted is capped. A capped time moves with the clock while its message lies in the future,
/// so it is never a version, an identity or a deadline: `ChatMessage.timestamp`, `RoomSummary.timestamp` and the read
/// watermark stay the raw network time (review 8.11.2026, M1/M2).
///
/// Ceilings:
/// - A sender clock more than `nachreichFenster` ahead makes every real message after it look like a backfill until
///   the real time has caught up with that clock (`letzteLive` stays at the early time): they are sorted in by time
///   above the message from the future, which stands last and shows "now", as before this rule. The chat list names
///   the message delivered last, so list and chat can name different newest messages in that time and after a
///   backfill delivered last (as on master).
/// - A backfill younger than the window stands where it was delivered and caps its predecessors by at most the window.
/// - A raw future watermark still hides a later message with an earlier network time while the server counts it
///   unread.
/// Upgrade path: order and watermark over the event ID instead of a time.
public enum Anzeigezeit {
    /// Clock skew of a sender's device is minutes; a bridge backfill is hours or days old.
    public static let nachreichFenster: TimeInterval = 3600

    /// Shown time of a message that is (or is seen as) the newest one: never later than now.
    public static func neueste(_ roh: Date, jetzt: Date = Date()) -> Date { min(roh, jetzt) }

    public struct Eintrag: Equatable, Sendable {
        public let zeit: Date?
        public let nachgereicht: Bool
    }

    /// `roh` in delivery order, oldest first; nil for an entry without a time (it keeps its place and takes no part).
    /// Returns the shown time per entry and whether it is a backfill.
    public static func regel(_ roh: [Date?], jetzt: Date = Date()) -> [Eintrag] {
        var nachgereicht = [Bool](repeating: false, count: roh.count)
        var letzteLive: Date?
        for (index, zeit) in roh.enumerated() {
            guard let zeit else { continue }
            if let letzteLive, zeit < letzteLive.addingTimeInterval(-nachreichFenster) {
                nachgereicht[index] = true
            } else {
                letzteLive = zeit
            }
        }
        var gezeigt = [Date?](repeating: nil, count: roh.count)
        var folgende = jetzt
        for index in stride(from: roh.count - 1, through: 0, by: -1) {
            guard let zeit = roh[index] else { continue }
            if nachgereicht[index] {
                gezeigt[index] = neueste(zeit, jetzt: jetzt)
            } else {
                folgende = min(zeit, folgende)
                gezeigt[index] = folgende
            }
        }
        return roh.indices.map { Eintrag(zeit: gezeigt[$0], nachgereicht: nachgereicht[$0]) }
    }

    /// The rule over one page that comes newest first, as Siri and MCP read it; returns the shown times in that order.
    /// The newest message of an older page is judged against now: its next message lies on the newer page.
    /// Ceiling: the page's oldest message is judged without the live message before it, which lies on the older page.
    /// One the chat sees as a backfill (more than the window older than that one) is capped here by the page's next
    /// message instead. Upgrade path: hand the rule the last live time of the older page.
    public static func seite(_ neuesteZuerst: [Date], jetzt: Date = Date()) -> [Date] {
        let regel = regel(neuesteZuerst.reversed().map { Optional($0) }, jetzt: jetzt)
        return neuesteZuerst.indices.map { regel[neuesteZuerst.count - 1 - $0].zeit ?? neuesteZuerst[$0] }
    }
}
