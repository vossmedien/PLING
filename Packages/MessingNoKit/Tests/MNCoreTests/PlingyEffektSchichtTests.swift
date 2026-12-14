import Foundation
import Testing
@testable import MNCore

/// The shared effect layer: hits and kills become flashes, numbers and splinters; a boss is announced, arrives,
/// lands its hits with weight and falls with a pause and a banner; calm mode gets neither hit-stop nor shake.
@Suite struct PlingyEffektSchichtTests {
    private func schwarm() -> PlingySchwarm {
        var s = PlingySchwarm(saat: 11, stufe: 1)
        s.starten()
        return s
    }

    private func schicht(_ vorher: PlingySchwarm, _ nachher: PlingySchwarm, ruhig: Bool = false)
        -> (effekte: PlingyEffekte, ereignisse: [PlingyEreignis]) {
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 3)
        let ereignisse = PlingyEffektSchicht.schwarm(vorher: vorher, nachher: nachher, effekte: &effekte,
                                                    zufall: &zufall, ruhig: ruhig)
        return (effekte, ereignisse)
    }

    /// A Schwarm with at least one enemy on the field.
    private func mitGegnern() -> PlingySchwarm {
        var s = schwarm()
        var schritte = 0
        while s.gegner.isEmpty, schritte < 2000 {
            s.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        return s
    }

    @Test func trefferGibtBlitzUndSchadenszahl() throws {
        let vorher = mitGegnern()
        var nachher = vorher
        try #require(!nachher.gegner.isEmpty)
        nachher.gegner[0].leben -= 2
        let (effekte, ereignisse) = schicht(vorher, nachher)
        #expect(!effekte.blitze.isEmpty)
        #expect(effekte.popups.contains { $0.text == "2" })
        #expect(ereignisse == [.schlag])
    }

    @Test func gefallenerGegnerZerspringt() throws {
        let vorher = mitGegnern()
        var nachher = vorher
        try #require(!nachher.gegner.isEmpty)
        nachher.gegner.removeFirst()
        nachher.besiegt += 1
        let (effekte, ereignisse) = schicht(vorher, nachher)
        #expect(effekte.splitter.count >= 5)
        // One tone for the volley, the hit tone is not added on top.
        #expect(ereignisse == [.ziegelZerbricht])
    }

    @Test func bossWirdAngekuendigtUndTrittAuf() {
        var vorher = schwarm()
        vorher.zeit = PlingySchwarm.bossAb - PlingyEffektSchicht.warnungVorBoss - 0.01
        var nachher = vorher
        nachher.zeit += 0.02
        let warnung = schicht(vorher, nachher).effekte.einblendung
        #expect(warnung?.art == .warnung)
        #expect(warnung?.text.contains(PlingyText.wert("plingy.schwarm.boss")) == true)

        // The arrival: the boss materialises (arrival timer) with a shake, never in calm mode.
        var kurzDavor = schwarm()
        kurzDavor.zeit = PlingySchwarm.bossAb - 0.001
        var mitBoss = kurzDavor
        mitBoss.schritt(dt: 0.01)
        #expect(mitBoss.boss != nil)
        let auftritt = schicht(kurzDavor, mitBoss).effekte
        #expect(auftritt.bossAuftritt == PlingyEffekte.auftrittDauer)
        #expect(auftritt.bossAuftrittAnteil == 0)
        #expect(auftritt.wackeln != nil)
        #expect(schicht(kurzDavor, mitBoss, ruhig: true).effekte.wackeln == nil)
    }

    @Test func bossSiegHatPauseBannerUndFunkenregen() throws {
        var vorher = schwarm()
        vorher.zeit = PlingySchwarm.bossAb
        vorher.schritt(dt: 0.01)
        try #require(vorher.boss != nil)
        var nachher = vorher
        nachher.boss = nil
        nachher.ergebnis = .gewonnen
        nachher.zustand = .vorbei
        let (effekte, ereignisse) = schicht(vorher, nachher)
        #expect(effekte.trefferPause > 0.1 && effekte.trefferPause <= 0.15)
        #expect(effekte.einblendung?.art == .belohnung)
        #expect(effekte.funkenregen > 0)
        #expect(ereignisse.contains(.bossBesiegt))
        let ruhig = schicht(vorher, nachher, ruhig: true).effekte
        #expect(ruhig.trefferPause == 0 && ruhig.wackeln == nil)
        #expect(ruhig.einblendung?.art == .belohnung)
    }

    @Test func gewoelbeMeldetNeuenRaum() {
        var vorher = PlingyGewoelbe(saat: 5, stufe: 1)
        vorher.starten()
        var nachher = vorher
        nachher.raum = 1
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        let ereignisse = PlingyEffektSchicht.gewoelbe(vorher: vorher, nachher: nachher, effekte: &effekte,
                                                      zufall: &zufall, ruhig: false)
        #expect(effekte.einblendung?.art == .info)
        #expect(effekte.einblendung?.text.contains("2") == true)
        #expect(ereignisse == [.funke])
    }

    @Test func trefferPauseHaeltDieSimulationUndEinTippBeendetSie() throws {
        var lauf = PlingyDurchlauf(saat: 9)
        lauf.starten()
        lauf.laborSpringe(zu: .flug)
        lauf.schritt(dt: 0.02)
        lauf.laborEffekte { $0.pause(0.1) }
        let vorher = try #require(lauf.spiel).zeit
        lauf.schritt(dt: 0.04)
        #expect(try #require(lauf.spiel).zeit == vorher)
        // A tap is never swallowed: it ends the pause in the same step.
        lauf.schritt(dt: 0.02, eingabe: PlingyEingabe(tipp: true))
        #expect(try #require(lauf.spiel).zeit > vorher)
        #expect(lauf.effekte.trefferPause == 0)
    }

    @Test func einblendungBlendetWeichEinUndAus() {
        var effekte = PlingyEffekte()
        effekte.einblenden("TEST", art: .info, dauer: 1.4)
        #expect(effekte.einblendung?.deckung == 0)
        effekte.fortschreiben(dt: 0.11)
        let halb = effekte.einblendung?.deckung ?? 0
        #expect(halb > 0.4 && halb < 0.6)
        effekte.fortschreiben(dt: 0.5)
        #expect(effekte.einblendung?.deckung == 1)
        effekte.fortschreiben(dt: 0.8)
        #expect(effekte.einblendung == nil)
        // A long pause is capped and a loaded stand with an absurd one is not plausible.
        effekte.pause(3)
        #expect(effekte.trefferPause == 0.15)
        #expect(effekte.istPlausibel)
    }

    @Test func alleBannerTexteGibtEsAufDeutschUndEnglisch() {
        for schluessel in PlingyEffektSchicht.schluessel {
            let de = PlingyText.wert(schluessel, sprache: Locale(identifier: "de"))
            let en = PlingyText.wert(schluessel, sprache: Locale(identifier: "en"))
            #expect(de != schluessel && en != schluessel, "\(schluessel) fehlt")
            #expect(de.count <= 30 && en.count <= 30)
        }
    }
}
