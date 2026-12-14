import Foundation
import Testing
@testable import MNCore

/// Die fünf Items der Abwehr (Konzept C.2) und die Mechaniken Trefferserie und Sturmwelle (D.1).
@Suite struct PlingyAbwehrItemTests {
    typealias Gegner = PlingySpiel.Gegner
    typealias Item = PlingySpiel.Abwehr.Item

    /// Eine Abwehr ohne Nachschub und ohne Automatikfeuer; Plingy steht links.
    private func abwehr(stufe: Int = 5) -> PlingySpiel {
        var spiel = PlingySpiel(saat: 71)
        spiel.starten()
        spiel.springe(zu: .abwehr, stufe: stufe)
        spiel.abwehr.spawnBis = 1000
        spiel.abwehr.schussBis = 1000
        spiel.abwehr.gegner = []
        return spiel
    }

    /// Steps the mode and keeps every event, because each step of the game drops the events of the one before.
    private func laufen(_ spiel: inout PlingySpiel, sekunden: Double, zielX: Double = 0) -> [PlingyEreignis] {
        var gesammelt: [PlingyEreignis] = []
        for _ in 0 ..< Int((sekunden * 120).rounded()) {
            spiel.abwehr.schussBis = 1000
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: zielX))
            gesammelt += spiel.nimmEreignisse()
        }
        return gesammelt
    }

    private func beschiessen(_ spiel: inout PlingySpiel, x: Double = 50, y: Double = 100) {
        spiel.abwehr.schussBis = 1000
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: x, y: y, vy: 0, feindlich: false)]
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
    }

    @Test func doppelschussFeuertZweiSchuesseVersetzt() {
        var spiel = abwehr()
        spiel.abwehr.hilfen.doppelschuss = Item.doppelschuss.dauer
        spiel.abwehr.x = 50
        spiel.abwehr.schussBis = 0
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        let schuesse = spiel.abwehr.geschosse.filter { !$0.feindlich }
        #expect(schuesse.count == 2)
        #expect(schuesse.map(\.x).sorted() == [47, 53])
        _ = laufen(&spiel, sekunden: 8.1, zielX: 50)
        #expect(spiel.abwehr.hilfen.doppelschuss == 0)
    }

    @Test func schnellfeuerVerkuerztDenTaktAufSechzigProzent() {
        var spiel = abwehr()
        spiel.abwehr.x = 50
        spiel.abwehr.schussBis = 0
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        let normal = spiel.abwehr.schussBis
        #expect(abs(normal - 0.34) < 1e-9, "Stufe 5: 0,5 − 0,04·4 = 0,34; gemessen \(normal)")
        var schnell = abwehr()
        schnell.abwehr.hilfen.schnellfeuer = Item.schnellfeuer.dauer
        schnell.abwehr.x = 50
        schnell.abwehr.schussBis = 0
        schnell.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        #expect(abs(schnell.abwehr.schussBis - normal * 0.6) < 1e-9)
    }

    @Test func dasSchildFaengtGenauEinenTrefferAb() {
        var spiel = abwehr()
        spiel.abwehr.hilfen.schild = true
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 160, vy: 0, feindlich: true)]
        let leben = spiel.leben
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == leben, "Das Schild hält den Treffer ab")
        #expect(!spiel.abwehr.hilfen.schild)
        #expect(spiel.ereignisse.contains(.schildGebrochen))
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 160, vy: 0, feindlich: true)]
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == leben - 1, "Der nächste Treffer kostet ein Leben")
    }

    @Test func rauschloescherRaeumtDasFeldUndZiehtDemBossDreiTrefferAb() throws {
        var spiel = abwehr()
        spiel.abwehr.gegner = [Gegner(art: .spam, x: 40, y: 60)]
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 40, y: 60, vy: 0, feindlich: false)]
        spiel.labBoss()
        let treffer = try #require(spiel.abwehr.boss).treffer
        var bericht = PlingySpiel.Abwehr.Bericht()
        spiel.abwehr.itemNehmen(.rauschloescher, stufe: 1, bericht: &bericht)
        #expect(spiel.abwehr.gegner.isEmpty)
        #expect(!spiel.abwehr.geschosse.contains { !$0.feindlich })
        #expect(spiel.abwehr.boss?.treffer == treffer - 3)
    }

    @Test func durchschussTrifftBisZuDreiZiele() {
        var spiel = abwehr()
        spiel.abwehr.hilfen.durchschuss = Item.durchschuss.dauer
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 150, vy: -95, feindlich: false,
                                                       durchschlag: PlingySpiel.Abwehr.durchschussZiele)]
        spiel.abwehr.gegner = [Gegner(art: .spam, x: 50, y: 120),
                               Gegner(art: .spam, x: 50, y: 96),
                               Gegner(art: .spam, x: 50, y: 72),
                               Gegner(art: .spam, x: 50, y: 48)]
        for _ in 0 ..< 120 {
            spiel.abwehr.schussBis = 1000
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        }
        #expect(spiel.punkte == 3, "Drei Ziele, dann ist der Schuss verbraucht; Punkte \(spiel.punkte)")
        #expect(spiel.abwehr.gegner.count == 1)
    }

    @Test func einFundSinktMitTempoZwanzigUndWirdAufgenommen() {
        var spiel = abwehr()
        spiel.abwehr.x = 50
        spiel.abwehr.hilfen.funde = [PlingySpiel.Abwehr.Fund(x: 50, y: 120, item: .schild)]
        laufen(&spiel, sekunden: 1, zielX: 50)
        #expect(abs((spiel.abwehr.hilfen.funde.first?.y ?? 0) - 140) < 0.5, "20 Einheiten je Sekunde")
        #expect(!spiel.abwehr.hilfen.schild)
        // Der Fund wird beim Berühren aufgenommen; die Ereignisse gelten je Schritt, deshalb hier Schritt für Schritt.
        var genommen = false
        for _ in 0 ..< 120 {
            spiel.abwehr.schussBis = 1000
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
            if spiel.ereignisse.contains(.itemGenommen) { genommen = true }
            if genommen { break }
        }
        #expect(spiel.abwehr.hilfen.funde.isEmpty, "Bei 148 nimmt Plingy den Fund auf")
        #expect(spiel.abwehr.hilfen.schild)
        #expect(genommen, "Die Aufnahme meldet sich als Ereignis")
    }

    /// Zwölf Prozent Chance: über 4000 Würfe liegt der Anteil nahe 0,12.
    @Test func itemChanceIstZwoelfProzent() {
        var spiel = abwehr()
        var zufall = PlingyZufall(saat: 9)
        let treffer = (0 ..< 4000).count { _ in spiel.abwehr.itemWurf(stufe: 5, zufall: &zufall) != nil }
        #expect(abs(Double(treffer) / 4000 - 0.12) < 0.02)
    }

    @Test func fuenfTrefferVerdoppelnDiePunkte() {
        var spiel = abwehr()
        var punkte = spiel.punkte
        for nummer in 1 ... 4 {
            spiel.abwehr.gegner = [Gegner(art: .spam, x: 50, y: 100)]
            beschiessen(&spiel)
            #expect(spiel.punkte == punkte + 1, "Treffer \(nummer) zählt einfach")
            punkte = spiel.punkte
        }
        spiel.abwehr.gegner = [Gegner(art: .spam, x: 50, y: 100)]
        beschiessen(&spiel)
        #expect(spiel.abwehr.hilfen.serieAktiv, "Der fünfte Treffer aktiviert die Serie")
        #expect(spiel.punkte == punkte + 2, "Ab jetzt zählt jeder Treffer doppelt")
        // Ein Schuss, der oben aus dem Feld geht, reißt die Serie.
        spiel.abwehr.gegner = []
        spiel.abwehr.schussBis = 1000
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: -4, vy: -95, feindlich: false)]
        for _ in 0 ..< 10 {
            spiel.abwehr.schussBis = 1000
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        }
        #expect(!spiel.abwehr.hilfen.serieAktiv && spiel.abwehr.hilfen.serie == 0)
    }

    @Test func einLebensverlustReisstDieSerie() {
        var spiel = abwehr()
        spiel.abwehr.hilfen.serie = 6
        spiel.abwehr.hilfen.serieAktiv = true
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 160, vy: 0, feindlich: true)]
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 50))
        #expect(!spiel.abwehr.hilfen.serieAktiv)
        #expect(spiel.abwehr.hilfen.serie == 0)
    }

    @Test func dieSturmwelleKommtNachDemAchtenPixelMitSechsPixelnInVForm() {
        var spiel = abwehr()
        spiel.abwehr.erschienen = PlingySpiel.Abwehr.welleAbPixel - 1
        spiel.abwehr.spawnBis = 0
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        #expect(spiel.ereignisse.contains(.horde), "Die Welle wird angesagt")
        #expect(spiel.abwehr.hilfen.welleBis > 0)
        #expect(spiel.abwehr.gegner.filter(\.welle).isEmpty, "Erst kommt die Ansage")
        for _ in 0 ..< Int(PlingySpiel.Abwehr.welleAnsage * 120) + 4 {
            spiel.abwehr.schussBis = 1000
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        }
        let welle = spiel.abwehr.gegner.filter(\.welle)
        #expect(welle.count == PlingySpiel.Abwehr.wellePixel)
        #expect(welle.map(\.x).sorted() == [35, 41, 47, 53, 59, 65], "V-Form um die Mitte")
        for pixel in welle {
            beschiessen(&spiel, x: pixel.x, y: pixel.y)
        }
        #expect(spiel.abwehr.gegner.filter(\.welle).isEmpty)
        #expect(!spiel.abwehr.hilfen.funde.isEmpty, "Alle sechs Treffer bringen ein Item")
    }
}
