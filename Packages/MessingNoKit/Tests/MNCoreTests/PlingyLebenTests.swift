import Foundation
import Testing
@testable import MNCore

/// Die Lebensregel des Durchlaufs (#25): drei Startleben, ein Bonusleben für eine perfekte Runde, Herz-Splitter für
/// Runden mit Verlust, nie mehr als fünf Leben, und über der Grenze Punkte statt eines Lebens.
@Suite struct PlingyLebenTests {
    private func gestartet(sterne: PlingySterne = PlingySterne()) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 31, sterne: sterne)
        lauf.starten()
        _ = lauf.nimmEreignisse()
        return lauf
    }

    /// Schließt alle übrigen Modi der Runde als geschafft ab und läuft durch die Wechsel bis in die nächste Runde.
    /// Die Rundenbilanz (Konzept D.2) schließt ohne Rundengabe: hier geht es allein um die Lebensregel.
    private func rundeAbschliessen(_ lauf: inout PlingyDurchlauf) {
        let ziel = lauf.runde + 1
        var schritte = 0
        while lauf.runde < ziel, schritte < 5_000 {
            schritte += 1
            if lauf.zustand == .laeuft, lauf.wechsel == nil {
                lauf.laborModusAbschliessen()
            } else if lauf.zustand == .bilanz {
                lauf.laborBilanzSchliessen()
            } else {
                lauf.schritt(dt: 1.0 / 60)
            }
        }
        // Der Wechsel in die neue Runde läuft noch aus; erst danach spielt der erste Modus.
        while lauf.wechsel != nil, schritte < 6_000 {
            schritte += 1
            lauf.schritt(dt: 1.0 / 60)
        }
    }

    /// Ein echter Fehler im Durchbruch: der Ball geht am Schläger vorbei.
    private func verliereEinLeben(_ lauf: inout PlingyDurchlauf) {
        lauf.laborSpringe(zu: .durchbruch)
        lauf.laborSpiel {
            $0.durchbruch.x = 10
            $0.durchbruch.ballX = 80
            $0.durchbruch.ballY = PlingySpiel.feldHoehe - 2
            $0.durchbruch.ballVX = 0
            $0.durchbruch.ballVY = 62
        }
        // Eine Trefferpause vom vorigen Verlust hält das Bild noch ein paar Schritte an.
        let vorher = lauf.leben
        var schritte = 0
        while lauf.leben == vorher, schritte < 30 {
            schritte += 1
            lauf.schritt(dt: 1.0 / 30)
        }
    }

    @Test func einDurchlaufStartetMitDreiLeben() {
        let lauf = gestartet()
        #expect(PlingyDurchlauf.lebenStart == 3 && PlingyDurchlauf.lebenGrenze == 5)
        #expect(lauf.leben == 3)
        #expect(lauf.herzSplitter == 0 && lauf.rundeOhneVerlust)
    }

    @Test(arguments: [(0, 3), (1, 4), (2, 5), (3, 5)])
    func gekaufteStartlebenHebenDenStartNieUeberDieGrenze(_ stufe: Int, _ erwartet: Int) {
        let stufen: [PlingySterne.Vorteil: Int] = stufe > 0 ? [.startLeben: stufe] : [:]
        let sterne = PlingySterne(verdient: 100, ausgegeben: PlingySterne.summe(stufen), stufen: stufen)
        let lauf = gestartet(sterne: sterne)
        #expect(lauf.leben == erwartet)
        #expect(lauf.spielstand(geraet: .mac).istPlausibel)
    }

    @Test func startlebenLassenSichNurBisZurGrenzeKaufen() {
        var sterne = PlingySterne(verdient: 100)
        let ersteStufe = sterne.kaufe(.startLeben)
        let zweiteStufe = sterne.kaufe(.startLeben)
        #expect(ersteStufe && zweiteStufe)
        #expect(sterne.naechsteKosten(.startLeben) == nil, "Eine dritte Stufe brächte kein Leben mehr")
        let dritteStufe = sterne.kaufe(.startLeben)
        #expect(!dritteStufe)
        #expect(sterne.startLeben == 2 && sterne.istPlausibel)
        // Eine früher gekaufte dritte Stufe (anderes Gerät, ältere Fassung) bleibt ein gültiger Stand.
        #expect(PlingySterne(verdient: 100, ausgegeben: 30, stufen: [.startLeben: 3]).istPlausibel)
    }

    @Test func einePerfekteRundeGibtEinLeben() {
        var lauf = gestartet()
        rundeAbschliessen(&lauf)
        #expect(lauf.runde == 2)
        #expect(lauf.leben == 4)
        #expect(lauf.herzSplitter == 0)
        let gemeldet = lauf.nimmEreignisse()
        #expect(gemeldet.contains(.bonusLeben))
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.perfekt",
                "Der Rundenbonus bleibt über den Modusstart hinaus stehen")
    }

    @Test func dieLebenSteigenNieUeberFuenfUndDerUeberschussWirdZuPunkten() {
        var lauf = gestartet()
        rundeAbschliessen(&lauf)
        rundeAbschliessen(&lauf)
        #expect(lauf.leben == 5)
        _ = lauf.nimmEreignisse()
        let punkteVorher = lauf.punkte
        let faktor = lauf.kurve.punkteFaktor
        rundeAbschliessen(&lauf)
        #expect(lauf.leben == 5, "Nie mehr als fünf Leben")
        let ereignisse = lauf.nimmEreignisse()
        #expect(ereignisse.contains(.bonusPunkte) && !ereignisse.contains(.bonusLeben))
        let bonus = Int((Double(PlingyDurchlauf.ueberschussPunkte) * faktor).rounded())
        #expect(lauf.punkte >= punkteVorher + bonus)
        for _ in 0 ..< 4 { rundeAbschliessen(&lauf) }
        #expect(lauf.leben == 5)
        #expect(lauf.spielstand(geraet: .mac).istPlausibel)
    }

    @Test func eineRundeMitVerlustGibtEinenSplitterUndKeinLeben() {
        var lauf = gestartet()
        verliereEinLeben(&lauf)
        #expect(lauf.leben == 2 && !lauf.rundeOhneVerlust)
        _ = lauf.nimmEreignisse()
        rundeAbschliessen(&lauf)
        #expect(lauf.leben == 2)
        #expect(lauf.herzSplitter == 1)
        #expect(lauf.rundeOhneVerlust, "Die neue Runde beginnt ohne Verlust")
        let ereignisse = lauf.nimmEreignisse()
        #expect(ereignisse.contains(.herzSplitter) && !ereignisse.contains(.bonusLeben))
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.splitter")
    }

    @Test func dreiSplitterErgebenEinLeben() {
        var lauf = gestartet()
        for erwartet in 1 ... 2 {
            verliereEinLeben(&lauf)
            rundeAbschliessen(&lauf)
            #expect(lauf.herzSplitter == erwartet)
        }
        #expect(lauf.leben == 1)
        // Die dritte Runde mit Verlust: erst die laufende Runde abschließen, ohne das letzte Leben zu verlieren.
        lauf.rundeOhneVerlust = false
        _ = lauf.nimmEreignisse()
        rundeAbschliessen(&lauf)
        #expect(lauf.herzSplitter == 0)
        #expect(lauf.leben == 2)
        let gemeldet = lauf.nimmEreignisse()
        #expect(gemeldet.contains(.bonusLeben))
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.herzvoll")
    }

    @Test func einVollerSplitterAnDerGrenzeWirdZuPunkten() {
        var lauf = gestartet()
        lauf.leben = PlingyDurchlauf.lebenGrenze
        lauf.herzSplitter = PlingyDurchlauf.splitterJeLeben - 1
        lauf.rundeOhneVerlust = false
        lauf.laborSpringe(zu: .flug)
        let punkteVorher = lauf.punkte
        rundeAbschliessen(&lauf)
        #expect(lauf.leben == PlingyDurchlauf.lebenGrenze && lauf.herzSplitter == 0)
        #expect(lauf.punkte > punkteVorher)
        let gemeldet = lauf.nimmEreignisse()
        #expect(gemeldet.contains(.bonusPunkte))
    }

    @Test func einGeheilterVerlustBleibtEinVerlustDerRunde() {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .gewoelbe)
        lauf.laborGewoelbe { $0.leben -= 1 }
        lauf.schritt(dt: 1.0 / 60)
        #expect(!lauf.rundeOhneVerlust)
        // Die Lebensstärkung hebt seit X1 nur das Höchstleben (Konzept B.2); geheilt wird wie in einem Ruheraum.
        lauf.laborGewoelbeStaerkung(.leben)
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == 2, "Die Lebensstärkung heilt nicht")
        lauf.laborGewoelbe { $0.leben = min($0.maxLeben, $0.leben + 1) }
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == 3)
        #expect(!lauf.rundeOhneVerlust)
    }

    @Test func modusHeilungenBleibenUnterDerGrenze() {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .gewoelbe)
        for _ in 0 ..< PlingyGewoelbe.staerkeMax { lauf.laborGewoelbeStaerkung(.leben) }
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.gewoelbe?.maxLeben == PlingyDurchlauf.lebenGrenze)
        // Seit X1 heben die Lebensstärkungen nur das Höchstleben (Konzept B.2): die Leben des Durchlaufs bleiben.
        #expect(lauf.leben == PlingyDurchlauf.lebenStart)
        #expect(lauf.rundeOhneVerlust)
    }

    @Test func splitterUndRundenzustandUeberstehenPauseUndFortsetzen() throws {
        var lauf = gestartet()
        verliereEinLeben(&lauf)
        rundeAbschliessen(&lauf)
        verliereEinLeben(&lauf)
        let stand = lauf.pausieren(geraet: .mac)
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        var neu = PlingyDurchlauf(saat: 99)
        let fortgesetzt = neu.fortsetzen(geladen)
        #expect(fortgesetzt)
        #expect(neu.leben == 1 && neu.herzSplitter == 1 && !neu.rundeOhneVerlust)
    }

    @Test func einAeltererStandMitMehrLebenWirdGedeckeltStattVerworfen() {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .flug)
        var stand = lauf.spielstand(geraet: .mac)
        stand.durchlaufLeben = 9
        stand.spiel?.leben = 9
        stand.herzSplitter = nil
        stand.rundeOhneVerlust = nil
        #expect(stand.istPlausibel, "Ein pausierter Lauf der alten Regel darf das Update überstehen")
        var neu = PlingyDurchlauf(saat: 99)
        let fortgesetzt = neu.fortsetzen(stand)
        #expect(fortgesetzt)
        #expect(neu.leben == PlingyDurchlauf.lebenGrenze)
        #expect(neu.spiel?.leben == PlingyDurchlauf.lebenGrenze)
        #expect(neu.herzSplitter == 0 && !neu.rundeOhneVerlust, "Ohne Angabe gilt die Runde nicht als perfekt")

        stand.herzSplitter = PlingyDurchlauf.splitterJeLeben
        #expect(!stand.istPlausibel)
    }

    @Test(arguments: ["de", "en"])
    func dieTexteDesRundenbonusSindUebersetzt(_ kennung: String) {
        let sprache = Locale(identifier: kennung)
        for schluessel in PlingyDurchlauf.rundenEinblendungen.sorted() + ["plingy.ansage.splitter"] {
            let text = PlingyText.wert(schluessel, sprache: sprache)
            #expect(!text.isEmpty && text != schluessel, "\(schluessel) fehlt in \(kennung)")
        }
        let perfekt = PlingyText.wert("plingy.einblendung.perfekt", sprache: sprache)
        #expect(perfekt == (kennung == "de" ? "PERFEKTE RUNDE · +1 LEBEN" : "PERFECT ROUND · +1 LIFE"))
        var effekte = PlingyEffekte()
        effekte.einblenden("plingy.einblendung.splitter", .wert("1"), .wert("3"), art: .info)
        #expect(effekte.einblendung?.text(sprache: sprache)
            == (kennung == "de" ? "HERZ-SPLITTER 1 / 3" : "HEART SHARD 1 / 3"))
    }
}
