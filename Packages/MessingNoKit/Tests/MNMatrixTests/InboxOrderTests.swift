import Foundation
import Testing
@testable import MNMatrix

/// Issue #87: `InboxOrder` reads every key once per row. The order must stay exactly the one of the comparison it
/// replaced, for invented rows with equal times, missing times, pinned rows and every section.
@Suite struct InboxOrderTests {
    private struct Zeile: Equatable {
        var id: String
        var teil: InboxSection
        var angeheftet: Bool
        var zeit: Date?
    }

    /// The comparison before issue #87, kept here as the reference.
    private static func bisher<Row>(_ rows: [Row], section: (Row) -> InboxSection, isPinned: (Row) -> Bool,
                                    date: (Row) -> Date?, id: (Row) -> String) -> [Row] {
        rows.enumerated().sorted { lhs, rhs in
            let (left, right) = (lhs.element, rhs.element)
            if section(left) != section(right) { return section(left) < section(right) }
            if isPinned(left) != isPinned(right) { return isPinned(left) }
            let (leftDate, rightDate) = (date(left) ?? .distantPast, date(right) ?? .distantPast)
            if leftDate != rightDate { return leftDate > rightDate }
            if lhs.offset != rhs.offset { return lhs.offset < rhs.offset }
            return id(left) < id(right)
        }.map(\.element)
    }

    /// A fixed generator, so a failure names the same rows every run.
    private struct Saat: RandomNumberGenerator {
        var stand: UInt64
        mutating func next() -> UInt64 {
            stand = stand &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return stand
        }
    }

    private static func zeilen(_ anzahl: Int, saat: UInt64) -> [Zeile] {
        var zufall = Saat(stand: saat)
        let basis = Date(timeIntervalSince1970: 1_800_000_000)
        let teile: [InboxSection] = [.active, .noMessages, .history]
        return (0..<anzahl).map { nummer in
            // Few distinct times, so many rows tie and the list's own order has to decide.
            let zeit: Date? = Int.random(in: 0..<6, using: &zufall) == 0
                ? nil : basis.addingTimeInterval(Double(Int.random(in: 0..<12, using: &zufall)) * 60)
            return Zeile(id: "!raum\(Int.random(in: 0..<40, using: &zufall)):hs.invalid",
                         teil: teile[Int.random(in: 0..<3, using: &zufall)],
                         angeheftet: Int.random(in: 0..<5, using: &zufall) == 0, zeit: zeit)
        }
    }

    @Test(arguments: [0, 1, 2, 7, 60, 400])
    func theOrderIsTheOneOfTheFormerComparison(_ anzahl: Int) {
        for saat in UInt64(1)...UInt64(25) {
            let rows = Self.zeilen(anzahl, saat: saat)
            let neu = InboxOrder.sorted(rows, section: \.teil, isPinned: \.angeheftet, date: \.zeit, id: \.id)
            let alt = Self.bisher(rows, section: \.teil, isPinned: \.angeheftet, date: \.zeit, id: \.id)
            #expect(neu == alt, "Saat \(saat), \(anzahl) Zeilen")
        }
    }

    @Test func eachKeyIsReadOncePerRow() {
        let rows = Self.zeilen(300, saat: 7)
        var gelesen = 0
        _ = InboxOrder.sorted(rows, section: \.teil, isPinned: \.angeheftet,
                              date: { gelesen += 1; return $0.zeit }, id: \.id)
        #expect(gelesen == rows.count)
    }
}
