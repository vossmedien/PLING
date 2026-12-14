import Foundation
import Testing
@testable import MNCore

/// How long each mode of a round takes for the round bot (perfect reactions, so a lower bound for a person).
/// Printed as `plingy.dauer`, so a balance change is measured instead of guessed.
@Suite struct PlingyModusDauerTests {
    /// Plays rounds 1…`runden` with the round bot and returns the seconds per mode (time steps of the run, duel turns
    /// counted as 2 s of thinking each).
    static func dauern(saat: UInt64, runden: Int) -> [PlingyModus: [Double]] {
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten()
        var ergebnis: [PlingyModus: [Double]] = [:]
        var laufend = 0.0
        var schritte = 0
        var bisher = 0
        while lauf.runde <= runden, schritte < 3_000_000 {
            let imModus = lauf.zustand == .laeuft
            let duell = lauf.modus == .duell
            PlingyRundeBot.schritt(&lauf)
            schritte += 1
            if imModus { laufend += duell ? 2.0 : 1.0 / 60 }
            if lauf.verlauf.count > bisher {
                ergebnis[lauf.verlauf[bisher].modus, default: []].append(laufend)
                bisher = lauf.verlauf.count
                laufend = 0
            }
        }
        return ergebnis
    }

    @Test func dauerJeModusWirdGemessen() {
        var alle: [PlingyModus: [Double]] = [:]
        for saat in [11 as UInt64, 12, 13, 20_261_103] {
            for (modus, werte) in Self.dauern(saat: saat, runden: 3) { alle[modus, default: []] += werte }
        }
        for modus in PlingyModus.spielbar {
            let werte = alle[modus] ?? []
            let mittel = werte.isEmpty ? 0 : werte.reduce(0, +) / Double(werte.count)
            print(String(format: "plingy.dauer modus=%@ anzahl=%d mittel_s=%.1f min_s=%.1f max_s=%.1f",
                         modus.rawValue, werte.count, mittel, werte.min() ?? 0, werte.max() ?? 0))
        }
        #expect(alle.values.allSatisfy { !$0.isEmpty })
        // Durchbruch was the longest short mode (bot 69.5 s against Abwehr's 31.8 s); it stays close to Abwehr now.
        func mittel(_ modus: PlingyModus) -> Double {
            let werte = alle[modus] ?? [1]
            return werte.reduce(0, +) / Double(werte.count)
        }
        #expect(mittel(.durchbruch) <= 1.4 * mittel(.abwehr),
                "Durchbruch \(mittel(.durchbruch)) s gegen Abwehr \(mittel(.abwehr)) s")
    }
}
