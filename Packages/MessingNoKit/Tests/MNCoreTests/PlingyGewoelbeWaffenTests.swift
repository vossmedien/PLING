import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Bahn G2: die vier neuen Waffen und drei neuen Stärkungen mit den Zahlen aus C.6, die Waffenwahl „NEHMEN /
/// BEHALTEN“ und die vier Raumtypen.
@Suite struct PlingyGewoelbeWaffenTests {
    private func lauf(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingyGewoelbe {
        var spiel = PlingyGewoelbe(saat: saat, stufe: stufe)
        spiel.starten()
        return spiel
    }

    private func gegner(_ x: Double, _ y: Double, leben: Int = 10, kennung: Int = 1) -> PlingyGewoelbe.Gegner {
        PlingyGewoelbe.Gegner(kennung: kennung, art: .krabbler, x: x, y: y, leben: leben, maxLeben: leben,
                              halbmesser: 4, tempo: 0, schussBis: 60, punkte: 1)
    }

    // MARK: Waffen

    @Test func funkenbogenSpringtMitAbnehmendemSchaden() {
        let regel = PlingyGewoelbe.regel(.funkenbogen)
        #expect(regel.sprung == 2 && regel.sprungAbstand == 16)
        #expect(regel.sprungAbfall == [0.7, 0.5])
        #expect(regel.takt == 0.45 && regel.schaden == 1)

        var spiel = lauf(31)
        spiel.raeume[0].gegner = [gegner(60, 60, kennung: 1), gegner(70, 60, kennung: 2),
                                  gegner(80, 60, kennung: 3)]
        spiel.angriffBis = 60
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 60, y: 60, vx: 0, vy: 0, schaden: 1, restTreffer: 1,
                                             waffe: .funkenbogen)]
        spiel.schritt(dt: 1.0 / 60)
        let nachher = spiel.raeume[0].gegner
        #expect(nachher[0].leben == 9, "Der erste Treffer zählt 1")
        #expect(abs(nachher[1].schadensRest - 0.7) < 0.0001, "Der erste Sprung zählt 0,7")
        #expect(abs(nachher[2].schadensRest - 0.5) < 0.0001, "Der zweite Sprung zählt 0,5")
    }

    @Test func saegeblattPralltDreimalVonDerWandAb() {
        let regel = PlingyGewoelbe.regel(.saegeblatt)
        #expect(regel.abpraller == 3 && regel.schaden == 1 && regel.takt == 0.7)

        var spiel = lauf(32)
        spiel.raeume[0].gegner = []
        spiel.angriffBis = 60
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 130, y: 60, vx: 120, vy: 0, schaden: 1, restTreffer: 1,
                                             waffe: .saegeblatt, abpraller: 3)]
        spiel.schritt(dt: 0.1)
        #expect(spiel.kugeln.count == 1, "Das Sägeblatt verschwindet nicht an der Wand")
        #expect(spiel.kugeln[0].vx < 0, "Es fliegt zurück")
        #expect(spiel.kugeln[0].abpraller == 2, "Ein Abpraller ist verbraucht")
    }

    @Test func moerserSchlaegtNachSiebzigSekundenImRadiusNeunEin() {
        let regel = PlingyGewoelbe.regel(.moerser)
        #expect(regel.bogen == 0.7 && regel.flaeche == 9 && regel.schaden == 2 && regel.takt == 0.9)

        var spiel = lauf(33)
        spiel.raeume[0].gegner = [gegner(63, 60, kennung: 1), gegner(75, 60, kennung: 2)]
        spiel.angriffBis = 60
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 60, y: 60, vx: 0, vy: 0, schaden: 2, restTreffer: 1,
                                             waffe: .moerser, bogenBis: 0.7, zielX: 60, zielY: 60)]
        for _ in 0 ..< 42 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.kugeln.isEmpty, "Der Mörser ist eingeschlagen")
        #expect(spiel.raeume[0].gegner[0].leben == 8, "Im Radius 9 kostet er 2")
        #expect(spiel.raeume[0].gegner[1].leben == 10, "Außerhalb bleibt der Gegner heil")
    }

    @Test func zielsucherLenktNach() {
        let regel = PlingyGewoelbe.regel(.zielsucher)
        #expect(regel.tempo == 45 && regel.wendet == 120 && regel.schaden == 1.5 && regel.takt == 0.6)

        var spiel = lauf(34)
        spiel.raeume[0].gegner = [gegner(60, 95, leben: 50, kennung: 1)]
        spiel.angriffBis = 60
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 60, y: 60, vx: 45, vy: 0, schaden: 1.5, restTreffer: 1,
                                             waffe: .zielsucher)]
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60) }
        let kugel = spiel.kugeln[0]
        #expect(kugel.vy > 10, "Das Geschoss dreht zum Ziel unter ihm (vy \(kugel.vy))")
        #expect(abs(hypot(kugel.vx, kugel.vy) - 45) < 0.5, "Das Tempo bleibt 45")
    }

    // MARK: Stärkungen

    @Test func fernrohrVerlaengertDieReichweiteUmFuenfzehnProzent() {
        var spiel = lauf(35)
        let basis = spiel.reichweite
        #expect(abs(basis - PlingyGewoelbe.angriffReichweite) < 0.0001)
        spiel.aufnehmen(.staerkung(.fernrohr))
        #expect(abs(spiel.reichweite - basis * 1.15) < 0.0001)
        spiel.aufnehmen(.staerkung(.fernrohr))
        #expect(abs(spiel.reichweite - basis * 1.30) < 0.0001)
    }

    @Test func taktgeberVerkuerztDenSchusstaktUmAchtProzent() {
        var spiel = lauf(36)
        let basis = PlingyGewoelbe.regel(.stakkato).takt
        #expect(abs(spiel.takt(.stakkato) - basis) < 0.0001)
        spiel.aufnehmen(.staerkung(.taktgeber))
        #expect(abs(spiel.takt(.stakkato) - basis * 0.92) < 0.0001)
    }

    @Test func schildFaengtEinenTrefferJeRaum() {
        var spiel = lauf(37)
        spiel.aufnehmen(.staerkung(.schild))
        spiel.aufnehmen(.staerkung(.schild))
        #expect(spiel.schilde == PlingyGewoelbe.staerkeMax || spiel.schilde == 2)
        let leben = spiel.leben
        spiel.verletzen()
        #expect(spiel.leben == leben && spiel.schilde == 1, "Der erste Treffer bleibt folgenlos")
        spiel.unverwundbarBis = 0
        spiel.verletzen()
        #expect(spiel.leben == leben && spiel.schilde == 0, "Der zweite auch")
        spiel.unverwundbarBis = 0
        spiel.verletzen()
        #expect(spiel.leben == leben - 1, "Danach kostet ein Treffer ein Leben")
        spiel.betrittNaechstenRaum()
        #expect(spiel.schilde == spiel.schildStaerke, "Im nächsten Raum stehen die Schilde wieder")
    }

    // MARK: Waffenwahl

    @Test func dieWaffenwahlHaeltDenLaufAnUndNimmtOderBehaelt() {
        var spiel = lauf(38)
        spiel.raeume[0].gegner = []
        let x = spiel.spieler.x
        let y = spiel.spieler.y
        spiel.raeume[0].funde = [PlingyGewoelbe.Gegenstand(fund: .waffe(.funkenbogen), x: x, y: y)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.waffenwahl == .funkenbogen)
        let zeit = spiel.zeit
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.waffe == .stakkato, "Ohne Antwort wird die Waffe nicht ausgerüstet")
        #expect(spiel.waffenwahl == .funkenbogen, "Die Wahl bleibt offen")
        #expect(spiel.zeit > zeit, "Das Spiel läuft während der Wahl weiter")

        spiel.waehleWaffe(nehmen: false)
        #expect(spiel.waffenwahl == nil && spiel.waffe == .stakkato, "„BEHALTEN“ lässt die getragene Waffe")

        spiel.aufnehmen(.waffe(.funkenbogen))
        spiel.waehleWaffe(nehmen: true)
        #expect(spiel.waffe == .funkenbogen && spiel.waffen.contains(.funkenbogen))
    }

    // MARK: Raumtypen

    @Test func dieVierRaumtypenKommenVorUndDieTruheKaempftNicht() {
        var gesehen = Set<PlingyGewoelbe.Raumtyp>()
        for saat in UInt64(1) ... 24 {
            let spiel = lauf(saat, stufe: 10)
            for raum in spiel.raeume where !raum.istBossraum {
                gesehen.insert(raum.typ)
                #expect(raum.typ != .truhe || raum.gegner.isEmpty,
                        "Seed \(saat): die Truhe wird nicht verteidigt")
                #expect(raum.typ != .ruhe || raum.gegner.isEmpty,
                        "Seed \(saat): die Ruhe wird nicht verteidigt")
                if raum.typ == .truhe {
                    #expect(raum.funde.contains { if case .waffe = $0.fund { true } else { false } },
                            "Seed \(saat): die Truhe trägt eine Waffe")
                }
                if raum.typ == .elite {
                    #expect(raum.gegner.contains { $0.maxLeben > $0.art.grundLeben },
                            "Seed \(saat): der Elite-Raum hat einen verstärkten Gegner")
                }
            }
        }
        #expect(gesehen == Set(PlingyGewoelbe.Raumtyp.allCases), "Über 24 Seeds kommen alle vier Typen vor: \(gesehen)")
    }
}
