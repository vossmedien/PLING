import XCTest

/// The wiring of the anchor rule (`Leseankerstand`): which row holds the read position once SwiftUI reported a layout
/// pass. The order of those reports is SwiftUI's choice; here it is fixed to the one that moved the read text (#107).
nonisolated final class LeseankerstandTests: XCTestCase {
    /// After a jump a row below the visible area reports first and stays laid out. The anchor must still be the
    /// topmost visible row, so a reaction between the two moves nothing.
    @MainActor func testNachEinemSprungHaeltDieObersteSichtbareZeile() async {
        let stand = Leseankerstand()
        let sonde = UUID()
        var verschoben: CGFloat = 0
        stand.haelt = true
        stand.sichtOben = { 200 + verschoben }
        stand.verschiebe = { verschoben += $0 }
        func melde(_ nummer: Int, oben: CGFloat, hoehe: CGFloat = 50) {
            stand.melde("zeile-\(nummer)", CGRect(x: 0, y: oben, width: 300, height: hoehe), von: sonde)
        }

        for nummer in [9, 3, 4, 5, 6, 7, 8] { melde(nummer, oben: CGFloat(nummer) * 50) }
        // The stand chooses in its own main-actor turn; a later one sees the result.
        await Task { @MainActor in }.value

        // A reaction makes row 6 taller: it and every row below report their new frames.
        melde(6, oben: 300, hoehe: 94)
        for nummer in 7...9 { melde(nummer, oben: CGFloat(nummer) * 50 + 44) }
        XCTAssertEqual(verschoben, 0, "Die Reaktion unter dem gelesenen Text verschob ihn")
    }
}
