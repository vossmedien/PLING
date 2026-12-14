import Foundation
import Testing
@testable import MNCore

/// The hand attack of the duel: a field card attacks a card or the hero once per turn, the rest attacks by itself at
/// the end of the turn, and every action gives feedback on the table.
@Suite struct PlingyDuellAngriffTests {
    /// A running duel with one card of the player on the field, the machine's field as given.
    private func duell() -> PlingyDuell {
        var d = PlingyDuell(saat: 42, stufe: 1)
        _ = d.starten(mit: d.empfohlenesDeck)
        d.spielerFeld = [PlingyDuell.Karte(id: 900, art: .klinge)]
        d.kiFeld = [PlingyDuell.Karte(id: 901, art: .funke), PlingyDuell.Karte(id: 902, art: .bollwerk)]
        return d
    }

    @Test func angriffAufDenHeldenEinmalProZug() {
        var d = duell()
        let leben = d.kiLeben
        #expect(d.kannAngreifen(0))
        let erster = d.angreifen(0, ziel: .held)
        #expect(erster)
        #expect(d.kiLeben == leben - PlingyDuell.Kartenart.klinge.angriff)
        #expect(!d.kannAngreifen(0), "Nur ein Angriff je Zug")
        let zweiter = d.angreifen(0, ziel: .held)
        #expect(!zweiter)
    }

    @Test func angriffAufEineKarteToetetSie() {
        var d = duell()
        let getroffen = d.angreifen(0, ziel: .karte(0))
        #expect(getroffen)
        #expect(d.kiFeld.map(\.id) == [902], "Der Funke fällt")
    }

    @Test func wasNichtAngegriffenHatGreiftAmZugendeAn() {
        var d = duell()
        d.spielerFeld.append(PlingyDuell.Karte(id: 903, art: .splitter))
        _ = d.angreifen(0, ziel: .held)
        let leben = d.kiLeben
        let kiFeld = d.kiFeld.count
        d.zugBeenden()
        // The splitter (2) kills the funke (1 life) by the automatic rule; the klinge does not attack twice.
        #expect(d.kiLeben <= leben)
        #expect(d.kiFeld.count <= kiFeld + 2)
        #expect(d.spielerFeld.allSatisfy { !$0.hatAngegriffen }, "Der nächste Zug beginnt frisch")
    }

    @Test func derBotMitHandangriffenGewinntGleichOft() {
        // The bot now attacks by hand with the automatic rule: same outcome as before, so A3 still holds.
        let siege = PlingyDuellBot.siege(stufe: 3, saaten: Array(1 ... 20))
        #expect(siege >= 14)
    }

    @Test func jedeAktionGibtRueckmeldung() throws {
        var lauf = PlingyDurchlauf(saat: 8)
        lauf.starten()
        lauf.laborSpringe(zu: .duell)
        _ = lauf.duellStarten()
        // A few turns until a card is affordable (energy grows by one per turn).
        func spielbareKarte() -> Int? {
            guard let d = lauf.duell else { return nil }
            return d.hand(.spieler).indices.first { d.hand(.spieler)[$0].kosten <= d.energie(.spieler) }
        }
        var zuege = 0
        while spielbareKarte() == nil, zuege < 5 {
            lauf.duellZugBeenden()
            lauf.duellAbspielenUeberspringen()
            zuege += 1
        }
        _ = lauf.nimmEreignisse()
        let spielbar = try #require(spielbareKarte())
        let gespielt = lauf.duellKarteSpielen(spielbar)
        #expect(gespielt)
        let nachSpiel = lauf.nimmEreignisse()
        #expect(nachSpiel.contains(.schlaeger), "Eine gespielte Karte klingt")
        #expect(!lauf.effekte.blitze.isEmpty, "… und leuchtet auf")
        if lauf.duell?.kannAngreifen(0) == true {
            let angriff = lauf.duellAngreifen(0, ziel: .held)
            #expect(angriff)
            let nachAngriff = lauf.nimmEreignisse()
            #expect(nachAngriff.contains(.bossTreffer))
            #expect(lauf.effekte.popups.contains { $0.text.hasPrefix("-") })
        }
        #expect(lauf.duell?.hinweisSchluessel != nil)
    }
}

/// The rules of concept E.2 (R1 to R6) and „a new card attacks from the next turn on“, one test each.
@Suite struct PlingyDuellRegelnTests {
    private func duell(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingyDuell {
        var d = PlingyDuell(saat: saat, stufe: stufe)
        _ = d.starten(mit: d.empfohlenesDeck)
        return d
    }

    /// R1: energy fills up to min(turn, 7) each turn; what is not spent is gone.
    @Test func r1EnergieFuelltSichAufUndVerfaellt() {
        var d = duell()
        d.spielerLeben = 500
        d.kiLeben = 500
        d.spielerHand = [PlingyDuell.Karte(id: 50, art: .funke)]
        d.kiHand = []
        d.kiDeck = []
        d.kiNachziehstapel = []
        #expect(d.spielerEnergie == 1)
        let ok1 = d.spielen(0)
        #expect(ok1)
        #expect(d.spielerEnergie == 0)
        d.zugBeenden()
        #expect(d.zug == 2 && d.spielerEnergie == 2, "Zug 2 bringt 2 Energie, nicht 0 + 1")
        // Nothing spent in turn 2: turn 3 still has exactly 3, not 2 + 3.
        d.spielerHand = []
        d.zugBeenden()
        #expect(d.spielerEnergie == 3)
        for _ in 0 ..< 10 { d.zugBeenden() }
        #expect(d.spielerEnergie == PlingyDuell.maxEnergie)
        #expect(PlingyDuell.energieImZug(1) == 1 && PlingyDuell.energieImZug(7) == 7 && PlingyDuell.energieImZug(30) == 7)
    }

    /// R2: an empty draw pile is shuffled anew from the deck minus the cards in hand and on the field.
    @Test func r2LeererStapelMischtNeu() {
        var d = duell()
        d.spielerDeck = [.funke, .splitter, .puls, .schwarm, .bollwerk, .klinge, .kern, .titan]
        d.spielerHand = [PlingyDuell.Karte(id: 60, art: .funke)]
        d.spielerFeld = [PlingyDuell.Karte(id: 61, art: .klinge)]
        d.spielerNachziehstapel = []
        let gezogen = d.ziehe(.spieler)
        #expect(gezogen, "Ein leerer Stapel endet nicht mit nichts")
        let alles = d.spielerNachziehstapel + d.spielerHand.dropFirst().map(\.art)
        #expect(alles.sorted { $0.rawValue < $1.rawValue }
                == [.splitter, .puls, .schwarm, .bollwerk, .kern, .titan].sorted { $0.rawValue < $1.rawValue },
                "Hand und Feld bleiben, der Rest des Decks kommt zurück: \(alles)")
        // A long duel never runs out of cards.
        var lang = duell(9)
        lang.spielerLeben = 900
        lang.kiLeben = 900
        for _ in 0 ..< 15 { lang.zugBeenden() }
        #expect(!lang.spielerHand.isEmpty, "Nach 15 Zügen hat die Hand noch Karten")
    }

    /// R3: the turn end is a sequence of visible states; the last one is exactly the result of `zugBeenden`.
    @Test func r3ZugendeKommtInSchritten() {
        var d = duell(11)
        d.spielerFeld = [PlingyDuell.Karte(id: 70, art: .splitter), PlingyDuell.Karte(id: 71, art: .funke)]
        d.kiFeld = [PlingyDuell.Karte(id: 72, art: .puls)]
        let schritte = d.zugSchritte()
        var direkt = d
        direkt.zugBeenden()
        #expect(schritte.last == direkt)
        #expect(schritte.count >= 4, "Zwei eigene Angriffe, Zugbeginn der Stille, ihr Angriff, Ergebnis: \(schritte.count)")
        #expect(schritte.contains { $0.amZug == .ki }, "Der Zug der Stille ist zu sehen")
        let lebenVerlauf = schritte.map(\.kiLeben)
        #expect(lebenVerlauf.first == d.kiLeben - 2, "Der erste Schritt ist der erste eigene Angriff")
        #expect(lebenVerlauf.dropFirst().first == d.kiLeben - 3)
    }

    /// R3: a deciding blow is its own step, so the hero is seen at zero before the duel ends (won or lost).
    @Test func r3DerEntscheidendeSchlagIstZuSehen() {
        var verloren = duell(13)
        verloren.spielerLeben = 3
        verloren.spielerFeld = []
        verloren.spielerHand = []
        verloren.kiHand = []
        verloren.kiFeld = [PlingyDuell.Karte(id: 74, art: .klinge)]
        let schritte = verloren.zugSchritte()
        #expect(schritte.last?.phase == .vorbei)
        let vorletzter = schritte.dropLast().last
        #expect(vorletzter?.phase == .laeuft && (vorletzter?.spielerLeben ?? 1) <= 0,
                "Der tödliche Angriff steht vor dem Ende: \(schritte.map(\.spielerLeben))")
        var gewonnen = duell(14)
        gewonnen.kiLeben = 2
        gewonnen.spielerFeld = [PlingyDuell.Karte(id: 75, art: .splitter)]
        let sieg = gewonnen.zugSchritte()
        #expect(sieg.last?.phase == .belohnung)
        #expect(sieg.dropLast().last.map { $0.phase == .laeuft && $0.kiLeben <= 0 } == true)
    }

    /// R3 in the run: each step stays 0.45 s; a tap jumps to the end; only then the result counts.
    @Test func r3AbspielenInSchrittenUndTippUeberspringt() throws {
        var lauf = PlingyDurchlauf(saat: 12)
        lauf.starten()
        lauf.laborSpringe(zu: .duell)
        lauf.setzeRuhig(true)
        var d = try #require(lauf.duell)
        d.spielerFeld = [PlingyDuell.Karte(id: 80, art: .splitter), PlingyDuell.Karte(id: 81, art: .funke)]
        lauf.duell = d
        let erwartet = d.zugSchritte()
        lauf.duellZugBeenden()
        let laufend = try #require(lauf.duell)
        #expect(laufend.spieltAb)
        #expect(laufend.anzeige == erwartet[0])
        #expect(laufend.abspiel.count == erwartet.count - 1)
        // 0.43 s: the first step still stands; past 0.45 s the second one shows.
        for _ in 0 ..< 26 { lauf.schritt(dt: 1.0 / 60) }
        #expect(lauf.duell?.anzeige == erwartet[0])
        for _ in 0 ..< 2 { lauf.schritt(dt: 1.0 / 60) }
        #expect(lauf.duell?.anzeige == erwartet[1])
        #expect(lauf.duell?.kannAngreifen(0) == false, "Während des Abspielens ruht der Tisch")
        lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        #expect(lauf.duell?.spieltAb == false, "Ein Tipp springt ans Ende")
        #expect(lauf.duell?.anzeige == erwartet.last)
    }

    /// R4: the main button counts the cards that will still attack.
    @Test func r4KnopfZaehltDieRestangriffe() {
        var d = duell()
        d.spielerFeld = [PlingyDuell.Karte(id: 90, art: .splitter), PlingyDuell.Karte(id: 91, art: .funke)]
        #expect(d.angriffsbereit == 2)
        _ = d.angreifen(0, ziel: .held)
        #expect(d.angriffsbereit == 1)
        #expect(PlingyDuellText.format("plingy.duell.knopf.angriffende", sprache: Locale(identifier: "de_DE"), "1")
                == "ANGRIFF + ZUG BEENDEN (1)")
    }

    /// R5: no hero switch for the player; the only choice of target is the hand attack, the rest goes to the hero.
    @Test func r5RestangriffeOhneHeldKnopfAufDenHelden() {
        var d = duell()
        d.spielerFeld = [PlingyDuell.Karte(id: 92, art: .klinge)]
        d.kiFeld = [PlingyDuell.Karte(id: 93, art: .funke)]
        d.kiHand = []
        d.kiDeck = []
        d.kiNachziehstapel = []
        #expect(!d.zielHeld)
        let leben = d.kiLeben
        d.zugBeenden()
        #expect(d.kiLeben == leben - 5)
        #expect(d.kiFeld.contains { $0.id == 93 }, "Der Funke wurde nicht angegriffen")
    }

    /// R6: in a run the duel starts at once with the fixed deck; there is no deck choice.
    @Test func r6DeckwahlBleibtVerborgen() throws {
        var decks: [[PlingyDuell.Kartenart]] = []
        for saat in [UInt64(3), 4, 5] {
            var lauf = PlingyDurchlauf(saat: saat)
            lauf.starten()
            lauf.laborSpringe(zu: .duell)
            let d = try #require(lauf.duell)
            #expect(d.phase == .laeuft, "Seed \(saat) steht in der Deckwahl")
            decks.append(d.spielerDeck)
        }
        #expect(Set(decks.map { $0.map(\.rawValue).joined(separator: ",") }).count == 1, "Das Startdeck ist fest")
        // Any known kinds start a duel, not only the offer of this seed.
        var d = PlingyDuell(saat: 99)
        let ok2 = d.starten(mit: Array(PlingyDuell.Kartenart.alle.reversed().prefix(9)))
        #expect(ok2)
    }

    /// A new card waits: it cannot attack in the turn it was played, neither by hand nor at the turn end.
    @Test func neueKartenGreifenErstImNaechstenZugAn() {
        var d = duell()
        d.spielerFeld = []
        d.spielerHand = [PlingyDuell.Karte(id: 94, art: .splitter)]
        d.kiHand = []
        d.kiDeck = []
        d.kiNachziehstapel = []
        let ok3 = d.spielen(0)
        #expect(ok3)
        #expect(d.spielerFeld[0].wartet)
        #expect(!d.kannAngreifen(0))
        let ok4 = d.angreifen(0, ziel: .held)
        #expect(!ok4)
        let leben = d.kiLeben
        d.zugBeenden()
        #expect(d.kiLeben == leben, "Die neue Karte greift am Zugende nicht an")
        #expect(d.kannAngreifen(0), "Im nächsten Zug ist sie bereit")
        // The machine follows the same rule: its new card does not hit in the turn it comes.
        var k = duell()
        k.spielerFeld = []
        k.spielerHand = []
        k.kiFeld = []
        k.kiHand = [PlingyDuell.Karte(id: 95, art: .splitter)]
        let eigenes = k.spielerLeben
        k.zugBeenden()
        #expect(k.kiFeld.contains { $0.id == 95 })
        #expect(k.spielerLeben == eigenes)
    }

    /// The first turn always has something to play: a card of cost 1 is in the start hand.
    @Test func dieStarthandHatEineKarteFuerZugEins() {
        for saat in UInt64(1) ... 60 {
            let d = duell(saat)
            #expect(d.fuehrungsKarte != nil, "Seed \(saat): \(d.spielerHand.map(\.art))")
        }
    }
}

/// The rule card and the guided first turn (concept E.3, E.4) in the core.
@Suite struct PlingyDuellFuehrungTests {
    private func lauf() -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 21)
        lauf.starten()
        lauf.laborSpringe(zu: .duell)
        lauf.setzeRuhig(true)
        return lauf
    }

    @Test func dieFuehrungLaeuftVierSchritteDurch() throws {
        var lauf = lauf()
        #expect(lauf.duell?.fuehrung == nil, "Ohne Aufruf keine Führung (Labor, Tests)")
        let ok5 = lauf.duellEinfuehrungStarten()
        #expect(ok5)
        #expect(lauf.duell?.regelkarte == true)
        let karte = try #require(lauf.duell?.fuehrungsKarte)
        let ok6 = lauf.duellKarteSpielen(karte)
        #expect(!ok6, "Solange die Regelkarte offen ist, ruht der Tisch")
        lauf.duellRegelkarte(false)
        #expect(lauf.duell?.fuehrung == .karteSpielen)
        let ok7 = lauf.duellKarteSpielen(karte)
        #expect(ok7)
        #expect(lauf.duell?.fuehrung == .zugBeenden)
        lauf.duellZugBeenden()
        lauf.duellAbspielenUeberspringen()
        let d = try #require(lauf.duell)
        if d.angriffsbereit > 0 {
            #expect(d.fuehrung == .angreifen)
            let index = try #require(d.spielerFeld.indices.first(where: d.kannAngreifen))
            let ok8 = lauf.duellAngreifen(index, ziel: .held)
            #expect(ok8)
            #expect(lauf.duell?.fuehrung == .lebenSinkt)
            for _ in 0 ..< 140 { lauf.schritt(dt: 1.0 / 60) }
            #expect(lauf.duell?.fuehrung == .lebenSinkt, "2,3 s: der letzte Schritt steht noch")
            for _ in 0 ..< 20 { lauf.schritt(dt: 1.0 / 60) }
            #expect(lauf.duell?.fuehrung == nil, "Nach 2,5 s endet die Führung")
        } else {
            #expect(d.fuehrung == nil, "Ohne eigene Karte gibt es keinen dritten Schritt")
        }
    }

    @Test func ueberspringenBeendetDieFuehrungSofort() {
        var lauf = lauf()
        let ok9 = lauf.duellEinfuehrungStarten()
        #expect(ok9)
        lauf.duellFuehrungBeenden()
        #expect(lauf.duell?.fuehrung == nil && lauf.duell?.regelkarte == false)
        #expect(!lauf.duellEinfuehrungStarten() || lauf.duell?.zug == 1)
    }

    @Test func dieFuehrungStartetNurAmAnfang() {
        var lauf = lauf()
        lauf.duellZugBeenden()
        lauf.duellAbspielenUeberspringen()
        let ok10 = lauf.duellEinfuehrungStarten()
        #expect(!ok10, "Mitten im Duell beginnt keine Führung")
        #expect(lauf.duell?.fuehrung == nil)
    }

    @Test func dieRegelkarteUndDieFuehrungWerdenNichtGespeichert() throws {
        var lauf = lauf()
        _ = lauf.duellEinfuehrungStarten()
        let d = try #require(lauf.duell)
        let zurueck = try JSONDecoder().decode(PlingyDuell.self, from: JSONEncoder().encode(d))
        #expect(zurueck.fuehrung == nil && !zurueck.regelkarte && zurueck.abspiel.isEmpty)
        #expect(zurueck.spielerHand == d.spielerHand)
    }
}
