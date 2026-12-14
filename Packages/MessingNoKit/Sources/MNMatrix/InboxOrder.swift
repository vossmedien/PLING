import Foundation

/// The order of the inbox: section, pinned ones first, newest message. Rows that are level keep their place in `rows`,
/// the room list's order, so nothing moves between refreshes.
///
/// Every key is read once per row, then only small keys are sorted. Comparing whole rows read the section, the pin and
/// the display time anew in every comparison and copied the rows around: on a busy start that sort ran on the main
/// thread for each refresh and again in the list's body (issue #87, start samples of build 1974).
public enum InboxOrder {
    /// `id` only breaks a tie between equal positions in `rows`, which two different rows never share; it is kept so
    /// every caller states the rows' identity, as before.
    public static func sorted<Row>(_ rows: [Row], section: (Row) -> InboxSection, isPinned: (Row) -> Bool = { _ in false },
                                   date: (Row) -> Date?, id: (Row) -> String) -> [Row] {
        var schluessel: [Schluessel] = []
        schluessel.reserveCapacity(rows.count)
        for (stelle, row) in rows.enumerated() {
            schluessel.append(Schluessel(teil: section(row).rawValue, angeheftet: isPinned(row),
                                         zeit: date(row) ?? .distantPast, stelle: stelle))
        }
        schluessel.sort(by: Schluessel.vor)
        return schluessel.map { rows[$0.stelle] }
    }

    private struct Schluessel {
        var teil: Int
        var angeheftet: Bool
        var zeit: Date
        var stelle: Int

        static func vor(_ links: Schluessel, _ rechts: Schluessel) -> Bool {
            if links.teil != rechts.teil { return links.teil < rechts.teil }
            if links.angeheftet != rechts.angeheftet { return links.angeheftet }
            if links.zeit != rechts.zeit { return links.zeit > rechts.zeit }
            return links.stelle < rechts.stelle
        }
    }
}
