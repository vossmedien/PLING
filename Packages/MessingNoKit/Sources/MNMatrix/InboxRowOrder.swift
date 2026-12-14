import Foundation

/// Keeps the rows of the inbox where they are while the user is away from the top of the list, and keeps the one open
/// chat at its place without freezing the rest.
///
/// Every message moves its chat to the top. For someone in the middle of the list that shifts the rows under their
/// eyes. So while `held` (away from the top) the rows stay in the order and the section they were shown in. An open
/// chat is held alone: it keeps its place while its own unread count falls, but every other chat
/// still follows the current order — a different chat that receives a message appears in "Neu" at once, also when the
/// user switches straight from one chat to the next. A new message in the open chat itself moves it to its current
/// place like any other chat (report 8.11.2026: the open chat stood at the bottom with the newest message of the list),
/// also while the rest of the list is held (report 16.11.2026).
/// It does not keep "Neu" once it is read: an open, read chat is not new, also while the list is held (issue #26:
/// the open chat left "Neu" only on a switch). One holder for every section, never a second rule beside it.
public final class InboxRowOrder {
    private var shown: [String] = []
    private var buckets: [String: Int] = [:]
    /// The last activity each row was shown with; a later one in the open chat releases its place.
    private var activities: [String: Date] = [:]
    private var context: String?
    /// The open chat of the last call: a chat opened while held counts from its activity at that moment.
    private var offen: String?

    public init() {}

    /// `rows` come in their current order; `bucket` is the section a row belongs to right now (0 = new, then the
    /// caller's sections). While `held`, each row keeps the bucket it was shown in. `pinned` is the open chat: it
    /// keeps its place and bucket even when the list is not held, while all other rows take the current order —
    /// except "Neu" (bucket 0), which it leaves as soon as it is no longer new.
    /// `activity` is the time a row sorts by: once the open chat's is later than the one it was shown with, the chat
    /// takes its current place and section, also when the first message replaces an empty chat.
    /// Returns the rows with the bucket that applies, so the caller groups without losing the held order.
    public func arranged<Row>(_ rows: [Row], id: (Row) -> String, held: Bool, context: String,
                              bucket: (Row) -> Int, pinned: String? = nil,
                              activity: (Row) -> Date? = { _ in nil }) -> [(row: Row, bucket: Int)] {
        if held, context == self.context {
            let current = Dictionary(rows.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
            let known = Set(shown)
            let kept = shown.compactMap { current[$0] }.map { row in
                (row: row, bucket: Self.gehalten(buckets[id(row)], jetzt: bucket(row), offen: id(row) == pinned))
            }
            let added = rows.filter { !known.contains(id($0)) }.map { (row: $0, bucket: bucket($0)) }
            var all = kept + added
            // A chat just opened stays under the pointer: only a message after the click moves it.
            if let pinned, pinned != offen, let zeit = rows.first(where: { id($0) == pinned }).flatMap(activity) {
                activities[pinned] = zeit
            }
            // The open chat is where the user writes and reads: a newer message there takes its current place at once,
            // also while the rest of the list is held (report 16.11.2026: the chat with the message just sent stayed
            // among Friday's rows while the list was scrolled). Every other row keeps its place.
            if let pinned, let neu = neuerePlatzierung(of: pinned, in: rows, all, id: id, bucket: bucket, activity: activity) {
                all = neu
            }
            // Otherwise no place is given out while held, so the activity a row was last placed with stays the comparison.
            merken(all, id: id, context: context, activity: activity, aktivitaetNeu: false)
            if let pinned, let zeit = rows.first(where: { id($0) == pinned }).flatMap(activity) { activities[pinned] = zeit }
            offen = pinned
            return all
        }

        var fresh = rows.map { (row: $0, bucket: bucket($0)) }
        if let pinned, context == self.context, let alt = shown.firstIndex(of: pinned), let rang = buckets[pinned],
           let jetzt = fresh.firstIndex(where: { id($0.row) == pinned }) {
            if !istNeuer(activity(fresh[jetzt].row), als: pinned) {
                let row = fresh.remove(at: jetzt)
                fresh.insert((row: row.row, bucket: Self.gehalten(rang, jetzt: row.bucket, offen: true)),
                             at: min(alt, fresh.count))
            }
        }
        merken(fresh, id: id, context: context, activity: activity, aktivitaetNeu: true)
        offen = pinned
        return fresh
    }

    private func istNeuer(_ zeit: Date?, als id: String) -> Bool {
        guard let zeit else { return false }
        return zeit > (activities[id] ?? .distantPast)
    }

    /// The held rows with the open chat moved to its current place, nil while its activity is not newer than the one it
    /// was last placed with. Its place: before the first held row that follows it in the current order, in its bucket;
    /// alone in its bucket it stays where it is.
    private func neuerePlatzierung<Row>(of pinned: String, in rows: [Row], _ held: [(row: Row, bucket: Int)],
                                        id: (Row) -> String, bucket: (Row) -> Int,
                                        activity: (Row) -> Date?) -> [(row: Row, bucket: Int)]? {
        guard let jetzt = rows.firstIndex(where: { id($0) == pinned }), istNeuer(activity(rows[jetzt]), als: pinned),
              let stelle = held.firstIndex(where: { id($0.row) == pinned })
        else { return nil }
        var neu = held
        var eintrag = neu.remove(at: stelle)
        eintrag.bucket = bucket(eintrag.row)
        let danach = Set(rows[(jetzt + 1)...].map(id))
        let ziel = neu.firstIndex { danach.contains(id($0.row)) && $0.bucket == eintrag.bucket }
            ?? neu.lastIndex { $0.bucket == eintrag.bucket }.map { $0 + 1 } ?? stelle
        neu.insert(eintrag, at: ziel)
        return neu
    }

    /// The bucket a held row keeps; the open chat leaves "Neu" (0) once it is read, wherever it was shown.
    private static func gehalten(_ alt: Int?, jetzt: Int, offen: Bool) -> Int {
        guard let alt else { return jetzt }
        return offen && alt == 0 && jetzt != 0 ? jetzt : alt
    }

    /// The older two-section call: `isLower` marks the rows below the main section.
    public func arranged<Row>(_ rows: [Row], id: (Row) -> String, held: Bool, context: String,
                              isLower: (Row) -> Bool = { _ in false }) -> (upper: [Row], lower: [Row]) {
        let geordnet = arranged(rows, id: id, held: held, context: context, bucket: { isLower($0) ? 1 : 0 })
        return (geordnet.filter { $0.bucket == 0 }.map(\.row), geordnet.filter { $0.bucket == 1 }.map(\.row))
    }

    /// `aktivitaetNeu` false keeps the activities of the last placement.
    private func merken<Row>(_ rows: [(row: Row, bucket: Int)], id: (Row) -> String, context: String,
                             activity: (Row) -> Date?, aktivitaetNeu: Bool) {
        shown = rows.map { id($0.row) }
        buckets = Dictionary(rows.map { (id($0.row), $0.bucket) }, uniquingKeysWith: { first, _ in first })
        if aktivitaetNeu {
            activities = Dictionary(rows.compactMap { eintrag in activity(eintrag.row).map { (id(eintrag.row), $0) } },
                                    uniquingKeysWith: { first, _ in first })
        }
        self.context = context
    }
}
