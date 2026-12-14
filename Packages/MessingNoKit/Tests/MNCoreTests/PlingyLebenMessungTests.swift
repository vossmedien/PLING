import Foundation
import Testing
@testable import MNCore

/// Lab measurement for the life rules (issue #25): a fallible player bot plays whole runs with fixed seeds and the
/// reached round is reported as a distribution. It only runs with `PLINGY_LEBEN_MESSUNG=1`, because 50 full runs take
/// minutes; `PLINGY_LAEUFE`, `PLINGY_FEHLER` and `PLINGY_RUNDEN` tune it.
@Suite struct PlingyLebenMessungTests {
    private static var umgebung: [String: String] { ProcessInfo.processInfo.environment }

    /// A player who misses now and then: with probability `fehler` per frame a lapse of a quarter second begins, in
    /// which the bot gives no input at all. Card turns and perk picks stay with the existing bots.
    struct Spieler {
        var zufall: PlingyZufall
        let fehler: Double
        var aussetzer = 0

        init(saat: UInt64, fehler: Double) {
            zufall = PlingyZufall(saat: saat ^ 0x5EED_5EED)
            self.fehler = fehler
        }

        mutating func eingabe(fuer lauf: PlingyDurchlauf) -> PlingyEingabe {
            if aussetzer > 0 {
                aussetzer -= 1
                return PlingyEingabe()
            }
            if Double(zufall.naechste() % 1_000_000) / 1_000_000 < fehler {
                aussetzer = 15
                return PlingyEingabe()
            }
            return PlingyRundeBot.eingabe(fuer: lauf)
        }
    }

    struct Ergebnis {
        var runde: Int
        var lebenHoechst: Int
        var lebenEnde: Int
    }

    static func spiele(saat: UInt64, fehler: Double, bisRunde: Int) -> Ergebnis {
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten()
        var spieler = Spieler(saat: saat, fehler: fehler)
        var lebenHoechst = lauf.leben
        var schritte = 0
        var letzterFortschritt = 0
        var ohneFortschritt = 0
        while lauf.runde < bisRunde, lauf.zustand != .vorbei, schritte < 4_000_000 {
            schritte += 1
            if lauf.verlauf.count != letzterFortschritt {
                letzterFortschritt = lauf.verlauf.count
                ohneFortschritt = 0
            } else {
                ohneFortschritt += 1
                if ohneFortschritt > 60_000 { break }
            }
            switch (lauf.zustand, lauf.modus) {
            case (.laeuft, .duell):
                lauf.duellBotZug()
            case (.laeuft, .schwarm) where lauf.schwarm?.zustand == .aufstieg:
                if let wahl = lauf.schwarm?.wahl, !wahl.isEmpty {
                    lauf.schwarmPerkWaehlen(PlingyRundeBot.bestePerkWahl(wahl))
                } else {
                    lauf.schwarmAufstiegUeberspringen()
                }
            case (.laeuft, _):
                lauf.schritt(dt: 1.0 / 60, eingabe: spieler.eingabe(fuer: lauf))
            case (.bilanz, _):
                PlingyRundeBot.bilanz(&lauf)
            default:
                lauf.schritt(dt: 1.0 / 60)
            }
            lebenHoechst = max(lebenHoechst, lauf.leben)
        }
        return Ergebnis(runde: lauf.runde, lebenHoechst: lebenHoechst, lebenEnde: lauf.leben)
    }

    static func perzentil(_ werte: [Int], _ anteil: Double) -> Int {
        let sortiert = werte.sorted()
        guard !sortiert.isEmpty else { return 0 }
        let index = Int((Double(sortiert.count - 1) * anteil).rounded())
        return sortiert[index]
    }

    @Test(.enabled(if: umgebung["PLINGY_LEBEN_MESSUNG"] == "1"), .timeLimit(.minutes(60)))
    func rundenverteilungDesFehlbarenBots() async {
        let laeufe = Int(Self.umgebung["PLINGY_LAEUFE"] ?? "") ?? 50
        let fehler = Double(Self.umgebung["PLINGY_FEHLER"] ?? "") ?? 0.004
        let bisRunde = Int(Self.umgebung["PLINGY_RUNDEN"] ?? "") ?? 30
        let ergebnisse = await withTaskGroup(of: (UInt64, Ergebnis).self) { gruppe in
            for saat in 1 ... UInt64(laeufe) {
                gruppe.addTask { (saat, Self.spiele(saat: saat * 7919, fehler: fehler, bisRunde: bisRunde)) }
            }
            var alle: [(UInt64, Ergebnis)] = []
            for await eintrag in gruppe { alle.append(eintrag) }
            return alle.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let runden = ergebnisse.map(\.runde)
        var haeufigkeit: [Int: Int] = [:]
        for runde in runden { haeufigkeit[runde, default: 0] += 1 }
        let verteilung = haeufigkeit.keys.sorted().map { "R\($0):\(haeufigkeit[$0]!)" }.joined(separator: " ")
        print("PLINGY-MESSUNG laeufe=\(laeufe) fehler=\(fehler) bisRunde=\(bisRunde)"
            + " lebenStart=\(PlingyDurchlauf.lebenStart) grenze=\(PlingyDurchlauf.lebenGrenze)")
        print("PLINGY-MESSUNG runden=\(runden)")
        print("PLINGY-MESSUNG verteilung \(verteilung)")
        print("PLINGY-MESSUNG median=\(Self.perzentil(runden, 0.5)) p90=\(Self.perzentil(runden, 0.9))"
            + " min=\(runden.min() ?? 0) max=\(runden.max() ?? 0)"
            + " amDeckel=\(runden.filter { $0 >= bisRunde }.count)"
            + " lebenHoechstMax=\(ergebnisse.map(\.lebenHoechst).max() ?? 0)"
            + " lebenHoechstMedian=\(Self.perzentil(ergebnisse.map(\.lebenHoechst), 0.5))")
        #expect(runden.count == laeufe)
    }
}
