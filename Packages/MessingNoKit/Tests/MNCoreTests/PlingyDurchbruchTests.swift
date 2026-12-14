import Foundation
import Testing
@testable import MNCore

/// Die Regeln des Durchbruchs: Ziegel, harte Ziegel und fallende Funken.
@Suite struct PlingyDurchbruchRegelTests {
    @Test func ziegelTrefferUndAbprall() {
        var spiel = PlingySpiel(saat: 24)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 1)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 1)
        let ziegel = spiel.durchbruch.ziegel.first { $0.art == .normal }!
        spiel.durchbruch.ziegel = [ziegel]
        spiel.durchbruch.ballX = ziegel.x + ziegel.breite / 2
        spiel.durchbruch.ballY = ziegel.y + ziegel.hoehe / 2
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -40
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.ziegel.isEmpty)
        #expect(spiel.durchbruch.ballVY > 0, "Der Ball prallt ab")
    }

    @Test func einHarterZiegelBrauchtZweiTreffer() {
        var spiel = PlingySpiel(saat: 25)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 2)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 1)
        var ziegel = spiel.durchbruch.ziegel.first!
        ziegel.treffer = 2
        ziegel.art = .hart
        spiel.durchbruch.ziegel = [ziegel]
        spiel.durchbruch.ballX = ziegel.x + ziegel.breite / 2
        spiel.durchbruch.ballY = ziegel.y + ziegel.hoehe / 2
        spiel.durchbruch.ballVY = -40
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.ziegel.count == 1)
        #expect(spiel.durchbruch.ziegel.first?.treffer == 1)

        spiel.durchbruch.ballY = ziegel.y + ziegel.hoehe / 2
        spiel.durchbruch.ballVY = -40
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.ziegel.isEmpty)
    }

    @Test func funkeFaelltUndWirdGefangenOderVerpasst() {
        var spiel = PlingySpiel(saat: 26)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 3)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 1)
        // Only the spark: a standing wall would score on its own during the long fall.
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.bereit = false
        spiel.durchbruch.x = 50
        spiel.durchbruch.funken = [PlingySpiel.Funke(x: 50, y: 165)]
        let vorher = spiel.punkte
        for _ in 0 ..< 12 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50)) }
        #expect(spiel.punkte == vorher + 1, "Gefangener Funke gibt +1")
        #expect(spiel.durchbruch.funken.isEmpty)

        spiel.durchbruch.funken = [PlingySpiel.Funke(x: 5, y: 165)]
        for _ in 0 ..< 40 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50)) }
        #expect(spiel.durchbruch.funken.isEmpty, "Der verpasste Funke fällt weg")
        #expect(spiel.punkte == vorher + 1)
    }

    @Test func einVorbeigerutschterBallWirdNichtZurueckgeschaufelt() {
        var spiel = PlingySpiel(saat: 27)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 4)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 1)
        spiel.durchbruch.aufschlag = 0
        spiel.durchbruch.x = 20
        spiel.durchbruch.ballX = 60
        spiel.durchbruch.ballY = 163
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 100
        // The paddle jumps onto a packet that is already past its face: the packet keeps falling.
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 60))
        #expect(spiel.durchbruch.ballVY > 0)
        #expect(spiel.durchbruch.ballY > 163)

        // A packet still above the face is returned as before.
        spiel.durchbruch.ballX = 60
        spiel.durchbruch.ballY = 154
        spiel.durchbruch.ballVY = 100
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 60))
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 60))
        #expect(spiel.durchbruch.ballVY < 0)
    }

    @Test func nachLeerenRueckgabenZieltDerBallAufEinenZiegel() {
        var spiel = PlingyDurchbruchArtenTests.spiel(stufe: 1)
        spiel.durchbruch.aufschlag = 0
        spiel.durchbruch.ziegel = (0 ..< 6).map {
            PlingyDurchbruchArtenTests.ziegel($0, x: 84, y: 10 + Double($0) * 6)
        }
        spiel.durchbruch.leerlauf = PlingySpiel.Durchbruch.rettungAb - 1
        spiel.durchbruch.x = 15
        spiel.durchbruch.ballX = 15
        spiel.durchbruch.ballY = 150
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 100
        let vorher = spiel.durchbruch.trefferGesamt
        var gedreht = false
        for _ in 0 ..< 240 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 15))
            if spiel.durchbruch.ballVY < 0 { gedreht = true }
            if gedreht, spiel.durchbruch.ballVY > 0 { break }
        }
        #expect(spiel.durchbruch.trefferGesamt == vorher + 1, "Der Rettungswurf trifft den Ziegel direkt")
        #expect(spiel.durchbruch.leerlauf == 0, "Ein Treffer setzt den Leerlauf zurück")
    }

    @Test func schildziegelHaltenAbStufeFuenfZweiTreffer() {
        #expect(PlingySpiel.Ziegelart.kernschild.startTreffer(stufe: 4) == 1)
        #expect(PlingySpiel.Ziegelart.kernschild.startTreffer(stufe: 5) == 2)
        #expect(PlingySpiel.Ziegelart.kernschild.startTreffer(stufe: 6) == 2)
    }
}

/// B1: die gesäte Wand und ihre vier Ziegelarten (Konzept C.3).
@Suite struct PlingyDurchbruchArtenTests {
    typealias Ziegel = PlingySpiel.Ziegel

    static func spiel(stufe: Int, saat: UInt64 = 7) -> PlingySpiel {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        spiel.springe(zu: .durchbruch, stufe: stufe)
        return spiel
    }

    /// The packet straight under the brick, flying up, until it has turned.
    static func schiessen(_ spiel: inout PlingySpiel, auf ziegel: Ziegel) {
        spiel.durchbruch.ballX = ziegel.x + ziegel.breite / 2
        spiel.durchbruch.ballY = ziegel.y + ziegel.hoehe + 3
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        for _ in 0 ..< 30 where spiel.durchbruch.ballVY < 0 { spiel.schritt(dt: 1.0 / 60) }
    }

    static func ziegel(_ id: Int, x: Double, y: Double, art: PlingySpiel.Ziegelart = .normal,
                       treffer: Int = 1) -> Ziegel {
        Ziegel(id: id, x: x, y: y, breite: 10.6, hoehe: 5.4, treffer: treffer, art: art)
    }

    static func anzahl(_ ziegel: [Ziegel], _ art: PlingySpiel.Ziegelart) -> Int {
        ziegel.filter { $0.art == art }.count
    }

    @Test func gesaeteWandMischtJeSaatBeiGleicherAnzahl() {
        let arten: [PlingySpiel.Ziegelart] = [.normal, .hart, .glitch, .spreng, .laeufer, .sperr, .werfer]
        let a = Self.spiel(stufe: 5, saat: 1).durchbruch.ziegel
        let b = Self.spiel(stufe: 5, saat: 2).durchbruch.ziegel
        for art in arten { #expect(Self.anzahl(a, art) == Self.anzahl(b, art), "gleiche Anzahl: \(art)") }
        #expect(a.map(\.art) != b.map(\.art), "Die Saat verteilt die Arten")
        #expect(Self.anzahl(a, .spreng) == 2 && Self.anzahl(a, .sperr) == 2)
        #expect(Self.anzahl(a, .werfer) == 1 && Self.anzahl(a, .laeufer) == 1)
        #expect(a.count == 25, "24 Wandziegel und der Läufer in seiner Spur")

        let leicht = Self.spiel(stufe: 1).durchbruch.ziegel
        #expect(leicht.count == 24)
        #expect(Self.anzahl(leicht, .spreng) == 1)
        #expect(Self.anzahl(leicht, .laeufer) + Self.anzahl(leicht, .sperr) + Self.anzahl(leicht, .werfer) == 0)

        // Two Sperrziegel never shelter each other.
        for saat in UInt64(1) ... 40 {
            let wand = Self.spiel(stufe: 6, saat: saat).durchbruch
            for index in wand.ziegel.indices where wand.ziegel[index].art == .sperr {
                #expect(!wand.nachbarn(von: index).contains { wand.ziegel[$0].art == .sperr })
            }
        }
    }

    @Test func sprengziegelBeschaedigtSeineNachbarn() {
        var spiel = Self.spiel(stufe: 1)
        spiel.durchbruch.ziegel = [
            Self.ziegel(1, x: 28, y: 46.6), Self.ziegel(2, x: 40, y: 46.6, art: .spreng),
            Self.ziegel(3, x: 52, y: 46.6), Self.ziegel(4, x: 40, y: 40, art: .hart, treffer: 2),
            Self.ziegel(5, x: 80, y: 40), Self.ziegel(6, x: 6, y: 40),
            Self.ziegel(7, x: 6, y: 60), Self.ziegel(8, x: 80, y: 60), Self.ziegel(9, x: 80, y: 30),
        ]
        Self.schiessen(&spiel, auf: spiel.durchbruch.ziegel[1])
        let ids = Set(spiel.durchbruch.ziegel.map(\.id))
        #expect(!ids.contains(2) && !ids.contains(1) && !ids.contains(3), "Spreng und Nachbarn brechen")
        #expect(spiel.durchbruch.ziegel.first { $0.id == 4 }?.treffer == 1, "Der harte Nachbar nimmt 1 Schaden")
        #expect(ids.isSuperset(of: [5, 6, 7, 8, 9]), "Ferne Ziegel bleiben")
    }

    @Test func laeuferWandertUndWendetAmRand() {
        var spiel = Self.spiel(stufe: 3)
        guard let index = spiel.durchbruch.ziegel.firstIndex(where: { $0.art == .laeufer }) else {
            Issue.record("Ab Stufe 3 gibt es einen Läufer")
            return
        }
        #expect(spiel.durchbruch.ziegel[index].treffer == 2)
        #expect(spiel.durchbruch.ziegel[index].y == PlingySpiel.Durchbruch.laeuferY)
        spiel.durchbruch.ziegel[index].x = 40
        spiel.durchbruch.laeuferRichtung = 1
        spiel.durchbruch.laeuferBewegen(dt: 0.5)
        #expect(abs(spiel.durchbruch.ziegel[index].x - 46) < 1e-9, "Tempo 12")
        spiel.durchbruch.ziegel[index].x = 4
        spiel.durchbruch.laeuferRichtung = -1
        spiel.durchbruch.laeuferBewegen(dt: 0.5)
        #expect(spiel.durchbruch.ziegel[index].x == 3)
        #expect(spiel.durchbruch.laeuferRichtung == 1, "Am Rand wendet er")
        #expect(Self.anzahl(Self.spiel(stufe: 2).durchbruch.ziegel, .laeufer) == 0)
    }

    @Test func sperrziegelHaeltSolangeNachbarnStehen() {
        var spiel = Self.spiel(stufe: 4)
        spiel.durchbruch.ziegel = [
            Self.ziegel(1, x: 40, y: 46.6, art: .sperr), Self.ziegel(2, x: 52, y: 40),
            Self.ziegel(3, x: 6, y: 30), Self.ziegel(4, x: 80, y: 30), Self.ziegel(5, x: 6, y: 70),
            Self.ziegel(6, x: 80, y: 70),
        ]
        Self.schiessen(&spiel, auf: spiel.durchbruch.ziegel[0])
        #expect(spiel.durchbruch.ziegel.contains { $0.id == 1 }, "Ein Nachbar steht: unzerstörbar")
        #expect(spiel.durchbruch.ballVY > 0, "Der Ball prallt ab")
        spiel.durchbruch.ziegel.removeAll { $0.id == 2 }
        Self.schiessen(&spiel, auf: spiel.durchbruch.ziegel[0])
        #expect(!spiel.durchbruch.ziegel.contains { $0.id == 1 }, "Frei bricht er mit 1 Treffer")
    }

    @Test func werferWirftUndSeinPaketMachtDenSchlaegerSchmal() {
        var spiel = Self.spiel(stufe: 5)
        #expect(spiel.durchbruch.werferIn > 0 && spiel.durchbruch.werferIn <= PlingySpiel.Durchbruch.werferTakt * 1.4)
        spiel.durchbruch.werferIn = PlingySpiel.Durchbruch.werferWarnung / 2
        #expect(spiel.durchbruch.werferWarnt, "Der Wurf ist angekündigt")
        spiel.durchbruch.ballY = 100
        spiel.durchbruch.ballVY = -60
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX)) }
        #expect(spiel.durchbruch.pakete.count == 1, "Der Werfer hat geworfen")

        spiel.durchbruch.ziegel.removeAll { $0.art == .werfer }
        let leben = spiel.leben
        let breite = spiel.durchbruch.breite
        spiel.durchbruch.pakete = [PlingySpiel.Paket(x: spiel.durchbruch.x, y: 146)]
        spiel.durchbruch.ballY = 100
        spiel.durchbruch.ballVY = -60
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX)) }
        #expect(spiel.durchbruch.schmalRest > 3 && spiel.durchbruch.schmalRest <= PlingySpiel.Durchbruch.schmalDauer)
        #expect(abs(spiel.durchbruch.wirkBreite - breite * 0.7) < 1e-9, "4 s auf 70 %")
        #expect(spiel.leben == leben, "Ein Paket kostet kein Leben")
        #expect(PlingyDurchbruchRegeln.hudInhalt(spiel).wirkzeiten.contains { $0.kurz == "SM" })
    }

    @Test func aufschlagWartetAufDenTipp() {
        var spiel = Self.spiel(stufe: 1)
        PlingyDurchbruchRegeln.nachLebensverlust(&spiel)
        let y = spiel.durchbruch.ballY
        for _ in 0 ..< 20 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 30)) }
        #expect(spiel.durchbruch.ballY == y, "Das Paket liegt auf dem Schläger")
        #expect(spiel.durchbruch.ballX == spiel.durchbruch.x)
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true, zielX: 30))
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 30))
        #expect(spiel.durchbruch.ballY < y, "Der Tipp schlägt auf")

        // Without a tap the packet leaves after its time.
        PlingyDurchbruchRegeln.nachLebensverlust(&spiel)
        for _ in 0 ..< 64 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 30)) }
        #expect(spiel.durchbruch.ballY < y)
    }

    @Test func alterStandOhneNeueFelderWirdGelesen() throws {
        let spiel = Self.spiel(stufe: 1)
        let daten = try JSONEncoder().encode(spiel.durchbruch)
        var objekt = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        for neu in ["kern", "kernBesiegt", "pakete", "werferIn", "laeuferRichtung", "schmalRest", "aufschlag",
                    "leerlauf"] {
            objekt.removeValue(forKey: neu)
        }
        let alt = try JSONSerialization.data(withJSONObject: objekt)
        let gelesen = try JSONDecoder().decode(PlingySpiel.Durchbruch.self, from: alt)
        var erwartet = spiel.durchbruch
        erwartet.aufschlag = 0  // an old stand had no serve: its packet flies at once
        erwartet.werferIn = PlingySpiel.Durchbruch.werferTakt
        #expect(gelesen == erwartet)
    }
}

/// B1: der Kernziegel als Finale (Konzept C.3, D.1).
@Suite struct PlingyKernziegelTests {
    @Test func kernErscheintBeiVierStehendenZiegeln() {
        var spiel = PlingyDurchbruchArtenTests.spiel(stufe: 1)
        spiel.durchbruch.ziegel = (0 ..< 5).map {
            PlingyDurchbruchArtenTests.ziegel($0, x: 6 + Double($0) * 18, y: 51.2)
        }
        #expect(spiel.durchbruch.kern == nil)
        PlingyDurchbruchArtenTests.schiessen(&spiel, auf: spiel.durchbruch.ziegel[2])
        #expect(spiel.durchbruch.kern?.maxTreffer == 8)
        #expect(spiel.durchbruch.stehend == 4, "Die Restziegel bleiben als Schild stehen")
        #expect(spiel.wechsel == nil)

        #expect(PlingySpiel.Kern.treffer(stufe: 1) == 8 && PlingySpiel.Kern.treffer(stufe: 2) == 8)
        #expect(PlingySpiel.Kern.treffer(stufe: 3) == 12 && PlingySpiel.Kern.treffer(stufe: 4) == 12)
        // Stufe 6 hält seit X1 20 Treffer aus (vorher 16): der Durchgang lag dort an der unteren Kante von B.1.
        #expect(PlingySpiel.Kern.treffer(stufe: 5) == 16 && PlingySpiel.Kern.treffer(stufe: 6) == 20)
    }

    @Test func kernPendeltUndBautAlleFuenfSekundenSchilde() {
        for (stufe, plaetze) in [(3, 4), (4, 6)] {
            var spiel = PlingySpiel(saat: 3)
            spiel.starten()
            spiel.labKernziegel(stufe: stufe)
            let schilde = { (s: PlingySpiel) in s.durchbruch.ziegel.filter { $0.art == .kernschild }.count }
            #expect(schilde(spiel) == plaetze)
            var d = spiel.durchbruch
            d.ziegel.removeAll { $0.art == .kernschild }
            let x = d.kern!.x
            var ereignisse: [PlingyEreignis] = []
            d.kernBewegen(dt: 1, stufe: stufe, ereignisse: &ereignisse)
            #expect(abs(abs(d.kern!.x - x) - PlingySpiel.Kern.tempo) < 1e-9, "Tempo 14")
            #expect(d.ziegel.filter { $0.art == .kernschild }.isEmpty, "Vor dem Takt baut er nicht")
            d.kernBewegen(dt: PlingySpiel.Kern.schildTakt - 1, stufe: stufe, ereignisse: &ereignisse)
            #expect(d.ziegel.filter { $0.art == .kernschild }.count == plaetze, "Nach 5 s eine neue Reihe")
            let kern = d.kern!
            for schild in d.ziegel where schild.art == .kernschild {
                #expect(schild.x >= kern.x && schild.x + schild.breite <= kern.x + PlingySpiel.Kern.breite)
            }
        }
    }

    @Test func jederVierteTrefferLaesstEinPowerUpFallen() {
        var spiel = PlingySpiel(saat: 4)
        spiel.starten()
        spiel.labKernziegel(stufe: 1)
        var d = spiel.durchbruch
        d.kern?.treffer = 8
        d.powerUps = []
        var zufall = PlingyZufall(saat: 1)
        var effekte = PlingyEffekte()
        var ereignisse: [PlingyEreignis] = []
        var gewonnen = 0
        for treffer in 1 ... 7 {
            d.trefferKern(stufe: 1, zufall: &zufall, effekte: &effekte, ereignisse: &ereignisse,
                          gewonnen: &gewonnen, ruhig: true)
            #expect(d.powerUps.count == treffer / 4, "nach \(treffer) Treffern")
        }
        #expect(ereignisse.filter { $0 == .bossTreffer }.count == 7)
        #expect(!d.kernBesiegt)
        d.trefferKern(stufe: 1, zufall: &zufall, effekte: &effekte, ereignisse: &ereignisse,
                      gewonnen: &gewonnen, ruhig: true)
        #expect(d.kernBesiegt && d.kern == nil)
        #expect(d.ziegel.isEmpty, "Schildreihe und Restwand zerbrechen mit")
        #expect(ereignisse.last == .bossBesiegt)
    }

    @Test func derLetzteTrefferBeendetDenModus() {
        var spiel = PlingySpiel(saat: 5)
        spiel.starten()
        spiel.labLetzterZiegel()
        #expect(spiel.durchbruch.kern?.treffer == 1)
        var gesehen = false
        for _ in 0 ..< 180 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX))
            if spiel.wechsel?.ziel == .flug { gesehen = true; break }
        }
        #expect(gesehen, "Der besiegte Kern schließt den Durchbruch ab")
        #expect(spiel.durchbruch.kernBesiegt)
    }
}

/// Contacts that are no hits: a packet under „Durchschlag“ and a packet a moving body catches up with keep their
/// place and count nothing they did not hit.
@Suite struct PlingyDurchbruchKontaktTests {
    typealias Ziegel = PlingySpiel.Ziegel

    /// The state 11.4 s into seed 20554112 on Modusstufe 10, where the Durchgang never ended: the second row of the
    /// real wall from column 3 to the edge, the edge brick a sheltered Sperrziegel. Without a swept rest of the step
    /// the packet landed inside the neighbour and was set down on each brick's far side in turn, until it stood in
    /// the gap between the Sperrziegel and the side wall for good.
    @Test func durchschlagTraegtDenBallNichtDurchDieReihe() {
        var spiel = PlingyDurchbruchItemTests.leeresSpiel(stufe: 6)
        let breite = 9.775
        var wand = (3 ... 7).map { spalte in
            Ziegel(id: spalte, x: 6 + Double(spalte) * (breite + 1.4), y: 44.6, breite: breite, hoehe: 5.4,
                   treffer: 1, art: spalte == 7 ? .sperr : .normal)
        }
        // The brick above the Sperrziegel shelters it.
        wand.append(Ziegel(id: 8, x: 6 + 7 * (breite + 1.4), y: 38, breite: breite, hoehe: 5.4, treffer: 3, art: .hart))
        spiel.durchbruch.ziegel = wand
        spiel.durchbruch.ziegelGesamt = PlingySpiel.Durchbruch.kernAb
        spiel.durchbruch.durchschlagBis = 1000
        spiel.durchbruch.ballX = 52.3
        spiel.durchbruch.ballY = 53.4
        spiel.durchbruch.ballVX = -90
        spiel.durchbruch.ballVY = -84
        var vorher = spiel.durchbruch.ballX
        for bild in 0 ..< 20 {
            spiel.schritt(dt: 1.0 / 60)
            let x = spiel.durchbruch.ballX
            #expect(abs(x - vorher) < 4, "Bild \(bild): der Ball springt von \(vorher) nach \(x)")
            #expect(x <= 95, "Bild \(bild): der Ball steht im Spalt an der Seitenwand")
            vorher = x
        }
    }

    /// The whole Durchgang of that seed, played as the measurement plays it, comes to its end. A guard only: the
    /// path changes with every balance value, the state above is what pins the fault.
    @Test func derDurchgangMitSaat20554112Endet() {
        var lauf = PlingyDurchlauf(saat: 20_554_112)
        lauf.starten(ab: (1 ... 40).first { PlingyKurve.parameter($0).modusStufe == 10 } ?? 1)
        lauf.laborSpringe(zu: .durchbruch)
        let start = lauf.verlauf.count
        var dauer = 0.0
        while lauf.verlauf.count == start, lauf.zustand == .laeuft, dauer < 240 {
            PlingyRundeBot.schritt(&lauf)
            dauer += 1.0 / 60
        }
        #expect(lauf.verlauf.count > start, "Nach \(Int(dauer)) s nicht zu Ende")
    }

    /// The core pendulums into a packet that rises beside it: it shoves the packet along. Read as a contact, every
    /// step counted a hit and set the packet down on the core's far side.
    @Test func derPendelndeKernSchiebtDenBallStattIhnZuTreffen() {
        var spiel = PlingySpiel(saat: 3)
        spiel.starten()
        spiel.labKernziegel(stufe: 1)
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.aufschlag = 0
        spiel.durchbruch.kern?.x = 30
        spiel.durchbruch.kern?.richtung = 1
        let kern = spiel.durchbruch.kern!
        spiel.durchbruch.ballX = kern.x + PlingySpiel.Kern.breite + 2.03
        spiel.durchbruch.ballY = kern.y + PlingySpiel.Kern.hoehe
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        for bild in 0 ..< 8 {
            spiel.schritt(dt: 1.0 / 60)
            let flanke = spiel.durchbruch.kern!.x + PlingySpiel.Kern.breite + 2
            #expect(abs(spiel.durchbruch.ballX - flanke) < 0.1, "Bild \(bild): der Ball bleibt an der Flanke")
        }
        #expect(spiel.durchbruch.kern?.treffer == kern.treffer, "Kein Treffer ohne Aufprall")
        #expect(spiel.durchbruch.ballVY < 0, "Der Ball steigt weiter")
    }

    /// The Kernziegel with a full shield row and no wall left: the packet comes down at `x` after the given number of
    /// returns without a hit on the core.
    static func kernkampf(ballX: Double, leerlauf: Int) -> PlingySpiel {
        var spiel = PlingySpiel(saat: 3)
        spiel.starten()
        spiel.labKernziegel(stufe: 1)
        spiel.durchbruch.ziegel.removeAll { $0.art != .kernschild }
        spiel.durchbruch.aufschlag = 0
        spiel.durchbruch.leerlauf = leerlauf
        spiel.durchbruch.x = ballX
        spiel.durchbruch.ballX = ballX
        spiel.durchbruch.ballY = 150
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 100
        return spiel
    }

    /// One return and its flight, until the packet comes down again or the core is hit.
    static func rueckgabe(_ spiel: inout PlingySpiel) {
        let treffer = spiel.durchbruch.kern?.treffer
        var gedreht = false
        for _ in 0 ..< 240 where spiel.durchbruch.kern?.treffer == treffer {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.x))
            if spiel.durchbruch.ballVY < 0 { gedreht = true }
            if gedreht, spiel.durchbruch.ballVY > 0 { break }
        }
    }

    /// The shield row covers the core from below and grows back. After `kernRettungAb` returns without a hit on the
    /// core a packet that comes down beside the core heads for the flank on its side.
    @Test(arguments: [12.0, 90.0])
    func derRettungswurfTrifftDieFlankeDesKerns(ballX: Double) {
        var spiel = Self.kernkampf(ballX: ballX, leerlauf: PlingySpiel.Durchbruch.kernRettungAb - 1)
        let kern = spiel.durchbruch.kern!
        let schilde = spiel.durchbruch.ziegel.count
        Self.rueckgabe(&spiel)
        #expect(spiel.durchbruch.kern?.treffer == kern.treffer - 1, "Der Rettungswurf trifft den Kern")
        #expect(spiel.durchbruch.ziegel.count == schilde, "Die Schildreihe bleibt unberührt")
        #expect(spiel.durchbruch.leerlauf == 0, "Ein Treffer am Kern setzt den Leerlauf zurück")
    }

    /// A hit on the shield row is no progress in the core fight: the row grows back, so the count of empty returns
    /// stays and the rescue still comes.
    @Test func einTrefferAnDerSchildreiheZaehltImKernkampfNichtAlsFortschritt() {
        var spiel = Self.kernkampf(ballX: 42, leerlauf: 1)
        let kern = spiel.durchbruch.kern!
        let schilde = spiel.durchbruch.ziegel.count
        PlingyDurchbruchArtenTests.schiessen(&spiel, auf: spiel.durchbruch.ziegel[1])
        #expect(spiel.durchbruch.ziegel.count == schilde - 1, "Der Schuss bricht einen Schildziegel")
        #expect(spiel.durchbruch.kern?.treffer == kern.treffer)
        #expect(spiel.durchbruch.leerlauf == 1, "Der Leerlauf zählt weiter")
    }

    /// The shield row grows back every 5 s, but not while the core has gone `schildPauseAb` returns without a hit: a
    /// fight the packet does not win from below must not stall.
    @Test func dieSchildreiheWaechstNichtNachSolangeDerKernUngetroffenBleibt() {
        var d = Self.kernkampf(ballX: 42, leerlauf: PlingySpiel.Durchbruch.schildPauseAb).durchbruch
        d.ziegel = []
        var ereignisse: [PlingyEreignis] = []
        d.kernBewegen(dt: PlingySpiel.Kern.schildTakt, stufe: 1, ereignisse: &ereignisse)
        #expect(d.ziegel.isEmpty, "Ohne Kerntreffer bleibt die Reihe aus")
        d.leerlauf = PlingySpiel.Durchbruch.schildPauseAb - 1
        d.kernBewegen(dt: PlingySpiel.Kern.schildTakt, stufe: 1, ereignisse: &ereignisse)
        #expect(d.ziegel.count == PlingySpiel.Kern.schildPlaetze(stufe: 1), "Mit einem Kerntreffer baut er wieder")
    }
}

/// B.1: the bot's Durchbruch on stage 1 lasts about 40 s and differs from seed to seed (moved here from the
/// collision tests, which asked 25–50 s of each of three seeds; the seeded wall spreads too far for that).
@Suite struct PlingyDurchbruchDauerTests {
    static func botDauer(saat: UInt64) -> Double {
        var spiel = PlingyDurchbruchArtenTests.spiel(stufe: 1, saat: saat)
        var dauer = 0.0
        while !spiel.durchbruch.istGeschafft, dauer < 240 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.durchbruchEingabe(spiel))
            dauer += 1.0 / 60
        }
        return dauer
    }

    @Test func derBotBrauchtImMittelVierzigSekundenMitStreuung() {
        let dauern = (1 ... 24 as ClosedRange<UInt64>).map { Self.botDauer(saat: $0 &* 7919 &+ 11) }
        let mittel = dauern.reduce(0, +) / Double(dauern.count)
        let streuung = (dauern.map { ($0 - mittel) * ($0 - mittel) }.reduce(0, +) / Double(dauern.count)).squareRoot()
        print(String(format: "plingy.durchbruch.dauer mittel=%.1f streuung=%.1f max=%.1f", mittel, streuung,
                     dauern.max() ?? 0))
        #expect(mittel >= 30 && mittel <= 50, "Mittel \(mittel) s, Soll 40 s ± ein Viertel")
        #expect(streuung >= 5, "Streuung \(streuung) s")
        // Remaining gap (B2): the shield row covers the core's underside and grows back, so a rare core fight runs
        // long. At most one of 24 seeds may pass 90 s, none 120 s.
        #expect(dauern.filter { $0 > 90 }.count <= 1, "Höchstens ein Durchgang über 90 s: \(dauern.map { Int($0) })")
        #expect(dauern.allSatisfy { $0 <= 120 }, "Kein Durchgang über 120 s: \(dauern.map { Int($0) })")
    }
}
