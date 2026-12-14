import Foundation
import Testing
@testable import MNCore

@Suite struct PlingySternenladenTests {
    @Test func derLadenBietetNurWasImSpielflussWirkt() {
        let laden = PlingySterne.Vorteil.imLaden
        for vorteil in PlingySterne.Vorteil.allCases {
            let wirkt = vorteil.nurIn.map(PlingyModus.spielbar.contains) ?? true
            #expect(laden.contains(vorteil) == wirkt, "\(vorteil)")
        }
        #expect(!laden.contains(.kartenAuswahl) && !laden.contains(.startkarte), "Das Duell ist nicht im Spielfluss")
        #expect(laden.contains(.perkNeuwurf) && laden.contains(.startLeben))
    }
}

/// Befunde des Reviews vom 30.11.2026 zu Turmwacht, Kartenzug und der Zusammenführung mit Schwarm 2.0.
@Suite struct PlingyKurzspielReviewTests {
    @Test func einStandMitAltenGabenstapelnBleibtLesbar() {
        var lauf = PlingyDurchlauf(saat: 5)
        lauf.starten()
        lauf.perks = [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 4)]
        #expect(lauf.spielstand(geraet: .mac).istPlausibel, "Alte Stapel verfallen, der Lauf bleibt")
        lauf.perks = [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 99)]
        #expect(!lauf.spielstand(geraet: .mac).istPlausibel)
    }

    @Test func unsinnigeKartenzugwerteWerdenVerworfen() {
        let gut = PlingyKartenzug(saat: 9, stufe: 1, runde: 1, deck: [])
        #expect(gut.istPlausibel)
        let aenderungen: [(inout PlingyKartenzug) -> Void] = [
            { $0.gift = .max }, { $0.aufgeladen = .max }, { $0.konter = .min }, { $0.gegnerBlock = .max },
            { $0.energieRest = .max }, { $0.absichten[0] = .angriff(.max) },
        ]
        for aendern in aenderungen {
            var k = gut
            aendern(&k)
            #expect(!k.istPlausibel)
        }
    }

    @Test func unsinnigeTurmwachtwerteWerdenVerworfen() {
        var gut = PlingyTurmwacht(saat: 9, stufe: 1, runde: 1)
        gut.los()
        for _ in 0 ..< 120 { gut.schritt(dt: 1.0 / 60) }
        #expect(gut.istPlausibel && !gut.pixel.isEmpty)
        let aenderungen: [(inout PlingyTurmwacht) -> Void] = [
            { $0.gespawnt = .min }, { $0.naechsteID = .max }, { $0.pixel[0].leben = .min }, { $0.aufbauRest = -1e300 },
            { $0.pixel[0].x = 1e300 }, { $0.pfad[0].x = 1e300 },
        ]
        for aendern in aenderungen {
            var t = gut
            aendern(&t)
            #expect(!t.istPlausibel)
        }
    }

    @Test(arguments: 1 ... 12) func jederSchrittEinerEchtenTurmwachtBleibtPlausibel(_ stufe: Int) {
        var t = PlingyTurmwacht(saat: UInt64(stufe), stufe: stufe, runde: stufe)
        while let wahl = PlingyTurmwacht.Bot.setzen(t) { t.setze(platz: wahl.platz, art: wahl.art) }
        t.los()
        var schritte = 0
        while !t.istVorbei, schritte < 20_000 {
            t.schritt(dt: 1.0 / 60)
            schritte += 1
            if !t.istPlausibel { break }
        }
        #expect(t.istVorbei && t.istPlausibel)
    }

    @Test func einBesiegterHeldGewinntNichtImSelbenZug() {
        var k = PlingyKartenzug(saat: 9, stufe: 1, runde: 1, deck: [])
        k.absichten[0] = .angriff(99)
        k.heldLeben = 1
        k.gegnerLeben = 1
        k.gift = 5
        k.konter = 5
        k.zugBeenden()
        #expect(k.heldBesiegt && !k.gewonnen)
    }

    @Test func dieReserveFaengtDenKoenigAb() {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborSpringe(zu: .turmwacht)
        lauf.rundengaben = [.reserve]
        lauf.herzSplitter = 1
        lauf.leben = 1
        lauf.laborTurmwacht { t in
            t.los()
            t.gespawnt = PlingyTurmwacht.pixelAnzahl
            t.koenigGespawnt = true
            t.zeit = 20
            let ziel = t.postfach
            t.pixel = [PlingyTurmwacht.Pixel(id: 1, x: ziel.x, y: ziel.y, ziel: t.pfad.count, weg: 1, leben: 5,
                                             maxLeben: 5, gepanzert: true, koenig: true, gebremst: false, treffer: 0)]
        }
        var zufall = PlingyZufall(saat: 1)
        lauf.turmwachtSchritt(dt: 1.0 / 60, zufall: &zufall)
        #expect(lauf.leben == 1 && lauf.herzSplitter == 0 && lauf.reserveBenutzt)
        #expect(lauf.zustand != .vorbei)
    }

    @Test func derLebensverlustImKartenzugMeldetSich() {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborSpringe(zu: .kartenzug)
        lauf.laborKartenzug { $0.absichten[0] = .angriff(99); $0.heldLeben = 1 }
        let vorher = lauf.leben
        _ = lauf.nimmEreignisse()
        lauf.kartenzugZugBeenden()
        #expect(lauf.leben == vorher - 1)
        #expect(lauf.nimmEreignisse().filter { $0 == .leben }.count == 1)
    }

    @Test func einStandMitAndererReihenfolgeSpieltKeinenModusDoppelt() {
        for saat in UInt64(1) ... 30 {
            var lauf = PlingyDurchlauf(saat: saat)
            lauf.starten()
            let reihe = lauf.reihenfolge
            var stand = lauf.spielstand(geraet: .mac)
            // So hätte eine andere Fassung gereiht: der letzte Modus lief zuerst, jetzt läuft der vorletzte.
            stand.modus = reihe[reihe.count - 2]
            stand.spiel = nil
            stand.schwarm = nil
            stand.turmwacht = nil
            stand.kartenzug = nil
            stand.rundenverlauf = [Modusergebnis(runde: 1, modus: reihe[reihe.count - 1], gewonnen: true, punkte: 1)]
            var weiter = PlingyDurchlauf(saat: 1)
            let fortgesetzt = weiter.fortsetzen(stand)
            #expect(fortgesetzt)
            #expect(weiter.modus == stand.modus && weiter.index == 1)
            #expect(weiter.reihenfolge.first == reihe[reihe.count - 1])
            #expect(Set(weiter.reihenfolge) == Set(reihe) && weiter.reihenfolge.count == reihe.count)
        }
    }

    @Test func einNeuerDurchlaufBeginntOhneAltesKartenzugDeck() {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborKartenzugDeck([.ziehen, .ziehen])
        lauf.starten()
        #expect(lauf.kartenzugDeck.isEmpty)
    }

    @Test func derBotZiehtNichtEndlosNach() {
        var k = PlingyKartenzug(saat: 9, stufe: 1, runde: 1, deck: Array(repeating: .ziehen, count: 4))
        var schritte = 0
        while k.phase == .zug, schritte < 200, let karte = PlingyKartenzug.Bot.karte(k) {
            k.spielen(karte)
            schritte += 1
        }
        #expect(schritte < 200)
    }
}
