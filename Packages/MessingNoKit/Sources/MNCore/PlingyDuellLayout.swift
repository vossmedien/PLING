import Foundation

/// Where the duel's pieces sit on the 100 × 180 game field. The drawing, the touch targets and the effect layer use
/// this one layout, so a hit flash lands on the card that was hit and a tap lands on the card that is drawn.
public nonisolated enum PlingyDuellLayout {
    public static let kartenBreite = 16.0
    public static let kartenHoehe = 22.0
    public static let abstand = 2.0
    public static let kiReihe = 70.0
    public static let spielerReihe = 99.0
    /// The enemy hero's strip at the top of the table and Plingy's at the bottom.
    public static let kiHeld = (x: 4.0, y: 56.5, breite: 92.0, hoehe: 12.5)
    public static let spielerHeld = (x: 4.0, y: 124.0, breite: 92.0, hoehe: 15.0)

    /// The rectangle of card `index` of `anzahl` cards in one row.
    public static func karte(_ index: Int, von anzahl: Int, seite: PlingyDuell.Seite)
        -> (x: Double, y: Double, breite: Double, hoehe: Double) {
        let zahl = min(anzahl, PlingyDuell.feldGrenze)
        let gesamt = Double(zahl) * kartenBreite + Double(max(0, zahl - 1)) * abstand
        let x = 50 - gesamt / 2 + Double(index) * (kartenBreite + abstand)
        return (x, seite == .ki ? kiReihe : spielerReihe, kartenBreite, kartenHoehe)
    }
}
