import Foundation
import Testing
@testable import MNCore

/// The Gewölbe room on the game field: one square mapping for drawing, input and bot.
@Suite struct PlingyGewoelbeFeldTests {
    @Test func derRaumIstQuadratischUndLiegtZwischenHudUndBodenstreifen() {
        let feld = PlingyGewoelbe.Feld.self
        #expect(feld.breite == feld.hoehe, "Gleiche Skala auf beiden Achsen")
        #expect(feld.links >= 0 && feld.links + feld.breite <= PlingySpiel.feldBreite)
        #expect(feld.oben >= 46, "Der Raum beginnt unter der HUD-Zeile")
        #expect(feld.oben + feld.hoehe <= PlingySpiel.feldHoehe - 9, "Der Raum endet über dem Bodenstreifen")
    }

    @Test func feldUndRaumSindUmkehrbar() {
        let feld = PlingyGewoelbe.Feld.self
        for (x, y) in [(0.0, 0.0), (60.0, 60.0), (120.0, 120.0), (17.5, 93.25)] {
            let p = feld.feld(x: x, y: y)
            #expect(abs(feld.raumX(p.x) - x) < 1e-9)
            #expect(abs(feld.raumY(p.y) - y) < 1e-9)
        }
    }

    /// The drawing puts a room point at `feld(x:y:)`; aiming there in the running mode must bring Plingy to it.
    @Test func plingyGehtDorthinWoDasBildDenZielpunktZeigt() {
        var lauf = PlingyDurchlauf(saat: 4)
        lauf.starten()
        lauf.laborSpringe(zu: .gewoelbe)
        let ziel = (x: 30.0, y: 90.0)
        let punkt = PlingyGewoelbe.Feld.feld(x: ziel.x, y: ziel.y)
        for _ in 0 ..< 180 {
            lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: punkt.x, zielY: punkt.y))
        }
        let spieler = lauf.gewoelbe?.spieler
        #expect(abs((spieler?.x ?? 0) - ziel.x) < 1.5)
        #expect(abs((spieler?.y ?? 0) - ziel.y) < 1.5)
    }
}
