import Foundation

/// The order of the filter chips, shared by Mac and iPhone and kept per device.
/// Deliberately not `InboxFilter.allCases`: that order picks a default selection elsewhere (`allCases.first`) and stays
/// as it is. Here "Alle" stands first, and the row scrolls to the active choice.
public struct InboxFilterOrder: Equatable, Sendable {
    /// Alle, Ungelesen, Direkt, Gruppen, Erwähnungen, Gefolgt, Archiv.
    public static let standardReihenfolge: [InboxFilter] = [.all, .unread, .direct, .groups, .mentions, .followed, .archived]
    /// The row before 1.11.2026. Only used to recognise a default that an earlier build may have stored: such a value
    /// means "never sorted", so the new default applies instead of keeping the old one forever.
    public static let alteStandardReihenfolge: [InboxFilter] = [.direct, .groups, .all, .unread, .followed, .mentions, .archived]
    /// The chips of the "Nachrichten" tile, in the same order as the full row.
    public static let nachrichtenFilter: [InboxFilter] = [.all, .direct, .groups]
    /// The untouched row, for defaults and the reset.
    public static let standard = InboxFilterOrder()

    public private(set) var reihenfolge: [InboxFilter]

    public init(_ reihenfolge: [InboxFilter] = standardReihenfolge) {
        self.reihenfolge = Self.vervollstaendigt(reihenfolge)
    }

    /// Reads a stored row. The previous default was never a choice of the user, so a file that still carries it is
    /// treated like an empty one and gets the new default.
    public static func ausGespeicherter(_ gespeichert: [InboxFilter]) -> InboxFilterOrder {
        InboxFilterOrder(gespeichert == alteStandardReihenfolge ? [] : gespeichert)
    }

    /// Every given case once, then the still missing ones in the standard order: a state from an older build and a
    /// filter that was added later both end up in the row instead of disappearing from it.
    public static func vervollstaendigt(_ gewaehlt: [InboxFilter]) -> [InboxFilter] {
        var gesehen: [InboxFilter] = []
        for filter in gewaehlt where !gesehen.contains(filter) { gesehen.append(filter) }
        return gesehen + standardReihenfolge.filter { !gesehen.contains($0) }
    }

    public var istStandard: Bool { reihenfolge == Self.standardReihenfolge }

    /// The given filters in this order. Anything the order does not know keeps its own sequence at the end.
    public func sortiert(_ kandidaten: [InboxFilter]) -> [InboxFilter] {
        let rang = Dictionary(uniqueKeysWithValues: reihenfolge.enumerated().map { ($1, $0) })
        return kandidaten.enumerated()
            .sorted { (rang[$0.element] ?? Int.max, $0.offset) < (rang[$1.element] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// The chip the row scrolls to: the first chosen one in display order, else "Alle".
    public func ersteWahl(_ auswahl: InboxFilterSelection) -> InboxFilter {
        sortiert(InboxFilter.allCases.filter { $0 != .all }).first { auswahl.contains($0) } ?? .all
    }

    public func position(_ filter: InboxFilter) -> Int? { reihenfolge.firstIndex(of: filter) }

    /// Puts `filter` where `ziel` stands: the target moves toward the dragged chip's old place. Dropping a chip on
    /// its right neighbour therefore moves it one place to the right, and a drop on the last chip reaches the last
    /// place — the earlier `before` rule stopped one short of both.
    public mutating func verschieben(_ filter: InboxFilter, auf ziel: InboxFilter) {
        guard filter != ziel,
              let von = reihenfolge.firstIndex(of: filter),
              let nach = reihenfolge.firstIndex(of: ziel) else { return }
        reihenfolge.remove(at: von)
        // After the removal the target index already accounts for the chip that left.
        reihenfolge.insert(filter, at: nach)
    }

    /// One step for VoiceOver and keyboard; stops at both ends.
    public mutating func verschieben(_ filter: InboxFilter, um richtung: Int) {
        guard let index = reihenfolge.firstIndex(of: filter) else { return }
        let ziel = min(max(0, index + richtung), reihenfolge.count - 1)
        guard ziel != index else { return }
        let filter = reihenfolge.remove(at: index)
        reihenfolge.insert(filter, at: ziel)
    }

    /// One step within the chips actually on screen. A step over a hidden chip (the "Nachrichten" tile shows only
    /// three of them) would change the order without anything moving, so the visible neighbour decides the target.
    public mutating func verschieben(_ filter: InboxFilter, innerhalb sichtbare: [InboxFilter], um richtung: Int) {
        let anzeige = sortiert(sichtbare)
        guard let index = anzeige.firstIndex(of: filter), anzeige.indices.contains(index + richtung) else { return }
        let nachbar = anzeige[index + richtung]
        if richtung > 0 { verschieben(filter, auf: nachbar) } else { verschieben(nachbar, auf: filter) }
    }

    public mutating func zuruecksetzen() { reihenfolge = Self.standardReihenfolge }
}
