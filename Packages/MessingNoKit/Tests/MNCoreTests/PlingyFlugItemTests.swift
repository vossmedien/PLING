import Foundation
import Testing
@testable import MNCore

/// F2: die vier Items, die Funkenkette und der Knappflug (KONZEPT C.1 und D.1).
@Suite struct PlingyFlugItemTests {
    private func lauf(_ saat: UInt64 = 7) -> PlingySpiel {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        return spiel
    }

    private func saeule(x: Double = 18, mitte: Double = 90, luecke: Double = 40, funke: Bool = false,
                        item: FlugItem? = nil) -> PlingySpiel.Saeule {
        PlingySpiel.Saeule(x: x, lueckeMitte: mitte, luecke: luecke, breite: PlingySpiel.saeulenBreite,
                           funke: funke, funkeGenommen: false, passiert: false, item: item)
    }

    // MARK: Items

    @Test func derSchildfunkeFaengtEinenTrefferAbOhneZurueckzusetzen() {
        var spiel = lauf(3)
        spiel.flug.schild = true
        spiel.flug.saeulen = [saeule()]
        spiel.flug.hoehe = 40
        spiel.flug.fall = 0
        let fortschritt = spiel.flug.fortschritt

        spiel.schritt(dt: 1.0 / 60)

        #expect(spiel.leben == PlingySpiel.lebenStart, "Der Schild fängt den Treffer ab")
        #expect(!spiel.flug.schild, "Der Schildfunke ist verbraucht")
        #expect(spiel.flug.schildVerbraucht == 1)
        #expect(spiel.flug.fortschritt == fortschritt, "Kein Rücksetzen auf einen Sicherungspunkt")
        #expect(spiel.flug.saeulen.contains { $0.x < PlingySpiel.feldBreite },
                "Der Flug wird nicht neu gestartet")
        #expect(spiel.flug.unverwundbar > 0, "Kurz geschützt, damit er nicht im selben Körper erneut trifft")
    }

    @Test func derMagnetZiehtFunkenAusDerFerneAn() {
        // Der Funke liegt 32 Einheiten vor Plingy: ohne Magnet zu weit, mit Magnet in Reichweite.
        var ohne = lauf(5)
        ohne.flug.saeulen = [saeule(x: 50, funke: true)]
        ohne.flug.hoehe = 90
        ohne.schritt(dt: 1.0 / 60)
        #expect(ohne.flug.saeulen.first?.funkeGenommen == false)

        var mit = lauf(5)
        mit.flug.magnet = FlugItem.magnetDauer
        mit.flug.saeulen = [saeule(x: 50, funke: true)]
        mit.flug.hoehe = 90
        mit.schritt(dt: 1.0 / 60)
        #expect(mit.flug.saeulen.first?.funkeGenommen == true, "Der Magnet zieht den Funken an")
        #expect(mit.flug.magnet < FlugItem.magnetDauer, "Die Wirkzeit läuft")
    }

    @Test func dieDoppelfunkeZaehltDieNaechstenFuenfFunkenDoppelt() {
        var spiel = lauf(9)
        spiel.flug.doppelfunken = FlugItem.doppelfunkeFunken
        spiel.flug.saeulen = [saeule(funke: true)]
        spiel.flug.hoehe = 90
        let vorher = spiel.punkte

        spiel.schritt(dt: 1.0 / 60)

        #expect(spiel.punkte == vorher + 2, "Der Funke zählt doppelt")
        #expect(spiel.flug.fortschritt == 1, "Das Signal zählt nur einmal")
        #expect(spiel.flug.doppelfunken == FlugItem.doppelfunkeFunken - 1, "Eine der fünf Doppelungen ist verbraucht")
    }

    @Test func dieRuhepulsBremstDieSaeulenUndKommtErstAbStufeDrei() {
        #expect(FlugItem.ruhepuls.abStufe == 3)
        var normal = lauf(11)
        normal.flug.saeulen = [saeule(x: 60)]
        let start = normal.flug.saeulen[0].x
        normal.schritt(dt: 1.0 / 60)
        let ohne = start - normal.flug.saeulen[0].x

        var gebremst = lauf(11)
        gebremst.flug.ruhepuls = FlugItem.ruhepulsDauer
        gebremst.flug.saeulen = [saeule(x: 60)]
        gebremst.schritt(dt: 1.0 / 60)
        let mit = start - gebremst.flug.saeulen[0].x

        #expect(mit < ohne * 0.8, "Der Ruhepuls bremst: \(mit) gegen \(ohne)")
        #expect(gebremst.flug.ruhepuls < FlugItem.ruhepulsDauer, "Die Wirkzeit läuft")
    }

    // MARK: Funkenkette und Knappflug

    @Test func dieFunkenketteZahltAbDemDrittenFunkenUndBrichtBeiEinemAusgelassenen() {
        var spiel = lauf(13)
        spiel.flug.hoehe = 90
        var punkte = spiel.punkte

        for erwartet in [1, 1, 2] {
            spiel.flug.saeulen = [saeule(funke: true)]
            spiel.schritt(dt: 1.0 / 60)
            #expect(spiel.punkte == punkte + erwartet, "Funke \(spiel.flug.funkenkette): +\(erwartet)")
            punkte = spiel.punkte
        }
        #expect(spiel.flug.funkenkette == 3)

        // Ein ausgelassener Funke (Säule zieht vorbei) beendet die Kette.
        spiel.flug.saeulen = [saeule(x: 2, funke: true)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.flug.funkenkette == 0, "Der ausgelassene Funke bricht die Kette")
    }

    @Test func derKnappflugGibtEinenPunktAmLueckenrand() {
        // Oberkante der Lücke 70, Plingys Körper 71 … 77: eine Einheit Abstand, also knapp.
        var knapp = lauf(17)
        knapp.flug.hoehe = 74
        knapp.flug.fall = 0
        knapp.flug.saeulen = [saeule(x: 2)]
        let vorher = knapp.punkte
        knapp.schritt(dt: 1.0 / 60)
        #expect(knapp.flug.saeulen[0].passiert)
        #expect(knapp.punkte == vorher + 2, "Ein Punkt für das Signal, einer für KNAPP")
        #expect(knapp.flug.knapp == 1)

        // In der Lückenmitte ist der Abstand groß: kein Knappflug.
        var weit = lauf(17)
        weit.flug.hoehe = 90
        weit.flug.fall = 0
        weit.flug.saeulen = [saeule(x: 2)]
        weit.schritt(dt: 1.0 / 60)
        #expect(weit.punkte == vorher + 1)
        #expect(weit.flug.knapp == 0)
    }

    // MARK: HUD und Verteilung

    @Test func dasHudZeigtWirkzeitenUndGehalteneItems() {
        var spiel = lauf(19)
        spiel.flug.magnet = 5
        spiel.flug.ruhepuls = 3
        spiel.flug.schild = true
        spiel.flug.doppelfunken = 4
        spiel.flug.funkenkette = 4

        let inhalt = PlingyFlugRegeln.hudInhalt(spiel)
        #expect(inhalt.wirkzeiten.map(\.kurz) == ["MAG", "RUH"])
        #expect(inhalt.wirkzeiten.first?.anteil == 5.0 / FlugItem.magnetDauer)
        #expect(inhalt.gaben.contains { $0.kurz == "SCH" })
        #expect(inhalt.gaben.contains { $0.kurz == "DF" && $0.stapel == 4 })
        #expect(inhalt.gaben.contains { $0.kurz == "×2" && $0.stapel == 4 })
    }

    @Test func eineSaeuleTraegtHoechstensFunkeOderItem() {
        var spiel = lauf(21)
        spiel.springe(zu: .flug, punkte: 0, stufe: 6)
        for _ in 0 ..< 60 * 30 where spiel.modus == .flug && spiel.wechsel == nil {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.flugEingabe(spiel))
            #expect(spiel.flug.saeulen.allSatisfy { !($0.funke && $0.item != nil) })
        }
    }
}
