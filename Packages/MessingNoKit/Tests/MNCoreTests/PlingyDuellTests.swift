import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Die Deckwahl am Anfang: zwölf Karten im Angebot, acht davon werden das Deck.
@Suite struct PlingyDuellDeckwahlTests {
    @Test func angebotHatAlleBekanntenKarten() {
        let spiel = PlingyDuell(saat: 5)
        #expect(spiel.phase == .deckwahl)
        #expect(spiel.angebot.count == PlingyDuell.angebotsGroesse)
        #expect(Set(spiel.angebot).count == PlingyDuell.angebotsGroesse)
        #expect(spiel.angebot.count == PlingyDuell.Kartenart.alle.count)
        #expect(spiel.angebot.count >= 12, "Die zwölf klassischen Karten sind immer im Angebot")
    }

    @Test func achtAusZwoelfStartenDasDuell() {
        var spiel = PlingyDuell(saat: 5)
        let deck = Array(spiel.angebot.prefix(PlingyDuell.deckGroesse))
        let gestartet = spiel.starten(mit: deck)
        #expect(gestartet)
        #expect(spiel.phase == .laeuft)
        #expect(spiel.spielerHand.count == PlingyDuell.starthand)
        #expect(spiel.spielerNachziehstapel.count == PlingyDuell.deckGroesse - PlingyDuell.starthand)
        #expect(spiel.spielerEnergie == 1)
        #expect(spiel.spielerLeben == PlingyDuell.heldLebenSpieler)
        #expect(spiel.kiLeben == PlingyDuell.stufenWerte(stufe: 1).heldLeben)
        #expect(spiel.zug == 1)
        #expect(spiel.amZug == .spieler)
    }

    @Test func falschesDeckWirdAbgelehnt() {
        var spiel = PlingyDuell(saat: 5)
        let gestartet = spiel.starten(mit: Array(spiel.angebot.prefix(7)))
        #expect(!gestartet)
        #expect(spiel.phase == .deckwahl)
        #expect(spiel.spielerHand.isEmpty)
    }

    @Test func empfohlenesDeckHatEineSpielbareKurve() {
        let spiel = PlingyDuell(saat: 5)
        let deck = spiel.empfohlenesDeck
        #expect(deck.count == PlingyDuell.deckGroesse)
        #expect(deck.contains { $0.kosten == 1 }, "Ein Zug-1-Spiel muss möglich sein")
        #expect(deck.contains { $0.kosten >= 5 }, "Ein Abschluss oben herum gehört dazu")
        #expect(deck.allSatisfy { spiel.angebot.contains($0) })
    }
}

/// Die Regeln: Energie, Kosten, Rüstung, Angriffe und das Ende.
@Suite struct PlingyDuellRegelTests {
    private func lauf(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingyDuell {
        var spiel = PlingyDuell(saat: saat, stufe: stufe)
        _ = spiel.starten(mit: spiel.empfohlenesDeck)
        return spiel
    }

    @Test func energieSteigtJeZugUmEinsBisZurObergrenze() {
        var spiel = lauf()
        #expect(spiel.spielerEnergie == 1)
        // Ohne Karten und ohne Schaden läuft nur die Energie: Zug n hat min(n, 7), gedeckelt.
        spiel.spielerLeben = 500
        spiel.kiLeben = 500
        spiel.spielerHand = []
        spiel.kiHand = []
        spiel.spielerDeck = []
        spiel.kiDeck = []
        spiel.spielerNachziehstapel = []
        spiel.kiNachziehstapel = []
        for erwartet in 2 ... 12 {
            spiel.zugBeenden()
            #expect(spiel.spielerEnergie == min(erwartet, PlingyDuell.maxEnergie),
                    "Zug \(erwartet): Energie \(spiel.spielerEnergie)")
        }
        #expect(PlingyDuell.maxEnergie == 7)
    }

    @Test func karteKostetEnergieUndStehtDanachAufDemFeld() {
        var spiel = lauf()
        spiel.spielerHand = [PlingyDuell.Karte(id: 99, art: .funke)]
        spiel.spielerEnergie = 3
        let gespielt = spiel.spielen(0)
        #expect(gespielt)
        #expect(spiel.spielerEnergie == 2)
        #expect(spiel.spielerFeld.count == 1)
        #expect(spiel.spielerHand.isEmpty)
        let ohneKarte = spiel.spielen(0)
        #expect(!ohneKarte, "Ohne Karte auf der Hand gibt es nichts zu spielen")
    }

    @Test func unbezahlbareKarteBleibtAufDerHand() {
        var spiel = lauf()
        spiel.spielerHand = [PlingyDuell.Karte(id: 99, art: .kern)]
        spiel.spielerEnergie = 3
        let gespielt = spiel.spielen(0)
        #expect(!gespielt)
        #expect(spiel.spielerHand.count == 1)
        #expect(spiel.spielerEnergie == 3)
    }

    @Test func dasFeldNimmtNurFuenfKarten() {
        var spiel = lauf()
        spiel.spielerEnergie = 10
        spiel.spielerHand = (1 ... 6).map { PlingyDuell.Karte(id: $0, art: .funke) }
        for _ in 0 ..< 5 {
            let gespielt = spiel.spielen(0)
            #expect(gespielt)
        }
        #expect(spiel.spielerFeld.count == PlingyDuell.feldGrenze)
        let voll = spiel.spielen(0)
        #expect(!voll, "Das Feld ist voll")
        #expect(spiel.spielerHand.count == 1)
    }

    @Test func ruestungFaengtSchadenZuerstAb() {
        var karte = PlingyDuell.Karte(id: 1, art: .schild) // 4 Leben, 1 Rüstung
        karte.schaden(3)
        #expect(karte.ruestung == 0, "Die Rüstung nimmt den ersten Schaden")
        #expect(karte.leben == 2, "Der Rest geht ans Leben")
        karte.schaden(5)
        #expect(!karte.lebt)
        #expect(karte.leben <= 0)
    }

    /// R5: the automatic attack at the end of the player's turn always goes at the enemy hero.
    @Test func restangriffeDesSpielersGehenAufDenHelden() {
        var spiel = lauf()
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .klinge)] // 5 Angriff
        spiel.kiFeld = [PlingyDuell.Karte(id: 2, art: .funke)] // 1 Leben, tötbar
        spiel.spielerHand = []
        spiel.kiHand = []
        spiel.kiDeck = []
        spiel.kiNachziehstapel = []
        let kiLeben = spiel.kiLeben
        spiel.zugBeenden()
        #expect(spiel.kiLeben == kiLeben - 5, "Der Restangriff geht an den Helden, nicht an den Funken")
    }

    @Test func ohneGegnerkartenGehtDerAngriffAnDenHelden() {
        var spiel = lauf()
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .klinge)]
        spiel.kiFeld = []
        spiel.spielerHand = []
        spiel.kiHand = []
        spiel.kiNachziehstapel = []
        let kiLeben = spiel.kiLeben
        spiel.zugBeenden()
        #expect(spiel.kiLeben == kiLeben - 5)
    }

    @Test func heldAufNullGewinntUndGibtEinenStern() {
        var spiel = lauf()
        spiel.kiLeben = 4
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .klinge)]
        spiel.kiFeld = []
        spiel.spielerHand = []
        spiel.zugBeenden()
        #expect(spiel.ergebnis == .sieg)
        #expect(spiel.phase == .belohnung)
        #expect(spiel.sterne == 1)
        #expect(spiel.belohnung.count == PlingyDuell.belohnungsGroesse)
    }

    @Test func eigenerHeldAufNullVerliert() {
        var spiel = lauf()
        spiel.spielerLeben = 3
        spiel.spielerFeld = []
        spiel.kiFeld = [PlingyDuell.Karte(id: 2, art: .klinge)]
        spiel.spielerHand = []
        spiel.kiHand = []
        spiel.zugBeenden()
        #expect(spiel.ergebnis == .niederlage)
        #expect(spiel.phase == .vorbei)
        #expect(spiel.belohnung.isEmpty)
    }

    @Test func belohnungLegtDieGewaehlteKarteInsDeck() {
        var spiel = lauf()
        spiel.kiLeben = 1
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
        spiel.spielerHand = []
        spiel.zugBeenden()
        #expect(spiel.phase == .belohnung)
        let vorher = spiel.spielerDeck.count
        let karte = spiel.belohnung[0]
        let gewaehlt = spiel.belohnungWaehlen(0)
        #expect(gewaehlt)
        #expect(spiel.spielerDeck.count == vorher + 1)
        #expect(spiel.spielerDeck.last == karte)
        #expect(spiel.phase == .vorbei)
        let nochmal = spiel.belohnungWaehlen(0)
        #expect(!nochmal, "Nur einmal wählen")
    }

    @Test func einMitgebrachtesDeckBisZurGrenzeStartet() {
        var spiel = PlingyDuell(saat: 31, stufe: 2)
        let deck = Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze))
        #expect(deck.count == PlingyDuell.deckGrenze)
        let gestartet = spiel.starten(mit: deck)
        #expect(gestartet)
        #expect(spiel.phase == .laeuft)
        #expect(spiel.spielerHand.count + spiel.spielerNachziehstapel.count == PlingyDuell.deckGrenze)
    }

    @Test func einDeckUeberDerGrenzeWirdAbgelehnt() {
        var spiel = PlingyDuell(saat: 32)
        var deck = Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze))
        deck.append(.funke)
        #expect(deck.count == PlingyDuell.deckGrenze + 1)
        let gestartet = spiel.starten(mit: deck)
        #expect(!gestartet)
        #expect(spiel.phase == .deckwahl)
    }

    @Test func einSiegMitVollemDeckHaeltDasDeckBeiZwoelf() {
        var spiel = PlingyDuell(saat: 33)
        let gestartet = spiel.starten(mit: Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze)))
        #expect(gestartet)
        spiel.kiLeben = 1
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
        spiel.spielerHand = []
        spiel.kiFeld = []
        spiel.kiHand = []
        spiel.kiNachziehstapel = []
        spiel.zugBeenden()
        #expect(spiel.phase == .belohnung)
        let karte = spiel.belohnung[0]
        let gewaehlt = spiel.belohnungWaehlen(0)
        #expect(gewaehlt)
        #expect(spiel.spielerDeck.count == PlingyDuell.deckGrenze, "Das Deck wächst nicht über die Grenze")
        #expect(spiel.spielerDeck.contains(karte))
        #expect(spiel.phase == .vorbei)
    }

    @Test func belohnungAmLimitErsetztDieGenannteKarte() {
        var spiel = PlingyDuell(saat: 34)
        spiel.phase = .belohnung
        spiel.spielerDeck = Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze))
        spiel.belohnung = [.kern]
        let gewaehlt = spiel.belohnungWaehlen(0, ersetze: 0)
        #expect(gewaehlt)
        #expect(spiel.spielerDeck.count == PlingyDuell.deckGrenze)
        #expect(spiel.spielerDeck[0] == .kern)
        #expect(spiel.phase == .vorbei)
    }

    @Test func ohneAngabeVerlaesstDieSchwaechsteKarteDasDeck() {
        var spiel = PlingyDuell(saat: 35)
        spiel.phase = .belohnung
        spiel.spielerDeck = Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze))
        spiel.belohnung = [.titan]
        let gewaehlt = spiel.belohnungWaehlen(0)
        #expect(gewaehlt)
        #expect(spiel.spielerDeck.count == PlingyDuell.deckGrenze)
        #expect(!spiel.spielerDeck.contains(.funke), "Der Funke ist die schwächste Karte und macht Platz")
        #expect(spiel.spielerDeck.filter { $0 == .titan }.count == 2)
    }

    @Test func nachDemSiegStartetDasMitgebrachteDeckDieNaechsteInstanz() {
        var erstes = PlingyDuell(saat: 36, stufe: 1)
        let gestartet = erstes.starten(mit: Array(PlingyDuell.Kartenart.alle.prefix(PlingyDuell.deckGrenze)))
        #expect(gestartet)
        erstes.kiLeben = 1
        erstes.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
        erstes.spielerHand = []
        erstes.kiFeld = []
        erstes.kiHand = []
        erstes.kiNachziehstapel = []
        erstes.zugBeenden()
        #expect(erstes.phase == .belohnung)
        let gewaehlt = erstes.belohnungWaehlen(0)
        #expect(gewaehlt)
        let werte = erstes.durchlaufwerte
        #expect(werte.deck.count == PlingyDuell.deckGrenze)
        var zweites = PlingyDuell(saat: 37, stufe: 2)
        let naechstes = zweites.starten(mit: werte.deck, sterne: werte.sterne)
        #expect(naechstes, "Das mitgebrachte Deck startet die nächste Instanz")
        #expect(zweites.phase == .laeuft)
        #expect(zweites.sterne == werte.sterne)
    }

    @Test func dieBelohnungBietetDreiVerschiedeneKarten() {
        for saat in UInt64(1) ... 200 {
            var spiel = PlingyDuell(saat: saat, stufe: 1)
            let deck = Array(PlingyDuell.Kartenart.alle.prefix(10))
            let gestartet = spiel.starten(mit: deck)
            #expect(gestartet)
            spiel.kiLeben = 1
            spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
            spiel.spielerHand = []
            spiel.kiFeld = []
            spiel.kiHand = []
            spiel.kiNachziehstapel = []
            spiel.zugBeenden()
            #expect(spiel.phase == .belohnung)
            #expect(Set(spiel.belohnung).count == PlingyDuell.belohnungsGroesse,
                    "Seed \(saat): \(spiel.belohnung)")
        }
    }

    @Test func einZaeherDurchlaufEndetNachDerZuggrenze() {
        var spiel = lauf()
        spiel.spielerLeben = 500
        spiel.kiLeben = 400
        spiel.spielerHand = []
        spiel.kiHand = []
        spiel.spielerDeck = []
        spiel.kiDeck = []
        spiel.spielerNachziehstapel = []
        spiel.kiNachziehstapel = []
        for _ in 0 ..< PlingyDuell.zugGrenze { spiel.zugBeenden() }
        #expect(spiel.ergebnis == .sieg, "Mehr Heldenleben gewinnt am Limit")
        #expect(spiel.phase == .belohnung)
    }

    @Test func spielstandUeberlebtDenNeustart() throws {
        var spiel = lauf(77)
        for _ in 0 ..< 3 { PlingyDuellBot.zug(&spiel) }
        let daten = try JSONEncoder().encode(spiel)
        let zurueck = try JSONDecoder().decode(PlingyDuell.self, from: daten)
        #expect(zurueck == spiel)
        #expect(zurueck.phase == spiel.phase)
        #expect(zurueck.durchlaufwerte == spiel.durchlaufwerte)
    }

    @Test func einGanzesDuellVonDerDeckwahlBisZurBelohnung() {
        // Der öffentliche Weg von vorn: Angebot, Deckwahl, Züge, Ergebnis, Belohnung, Durchlaufwerte.
        var spiel = PlingyDuell(saat: 2026, stufe: 1)
        let deck = spiel.empfohlenesDeck
        let gestartet = spiel.starten(mit: deck)
        #expect(gestartet)
        var zuege = 0
        while spiel.phase == .laeuft, zuege < 100 {
            PlingyDuellBot.zug(&spiel)
            zuege += 1
        }
        print("Duell saat=2026: \(zuege) Züge, Ergebnis \(spiel.ergebnis.rawValue), "
              + "Helden \(spiel.spielerLeben):\(spiel.kiLeben), Sterne \(spiel.sterne)")
        #expect(spiel.phase == .belohnung || spiel.phase == .vorbei)
        if spiel.phase == .belohnung {
            let vorher = spiel.spielerDeck
            let karte = spiel.belohnung[0]
            let gewaehlt = spiel.belohnungWaehlen(0)
            #expect(gewaehlt)
            #expect(spiel.spielerDeck == vorher + [karte])
            #expect(spiel.phase == .vorbei)
            #expect(spiel.durchlaufwerte.sterne == 1)
        }
    }

    @Test func gleicherSeedGleicherVerlauf() {
        let a = PlingyDuellBot.spiele(saat: 123, stufe: 5)
        let b = PlingyDuellBot.spiele(saat: 123, stufe: 5)
        #expect(a == b)
        #expect(a.ergebnis == b.ergebnis)
    }

    @Test func durchlaufwerteTragenDeckUndSterne() throws {
        var spiel = lauf()
        spiel.sterne = 4
        spiel.spielerDeck = [.funke, .splitter, .puls, .schwarm, .bollwerk, .klinge, .kern, .titan]
        let werte = spiel.durchlaufwerte
        #expect(werte.sterne == 4)
        #expect(werte.deck == spiel.spielerDeck)
        let daten = try JSONEncoder().encode(werte)
        let wieder = try JSONDecoder().decode(PlingyDuell.Durchlaufwerte.self, from: daten)
        #expect(wieder == werte)
    }
}

/// Die Schwierigkeit: eine Kurve aus `stufe`, die steigt, abflacht und gedeckelt ist.
@Suite struct PlingyDuellStufeTests {
    @Test func kurveSteigtFlachtAbUndIstGedeckelt() {
        let werte = (1 ... 40).map { PlingyDuell.stufenWerte(stufe: $0) }
        for (a, b) in zip(werte, werte.dropFirst()) {
            #expect(a.heldLeben <= b.heldLeben)
            #expect(a.starthand <= b.starthand)
            #expect(a.fehler >= b.fehler)
            #expect(a.deckGuete <= b.deckGuete)
        }
        #expect(werte[3].heldLeben - werte[2].heldLeben > 0, "Der erste Schritt hebt das Leben an")
        #expect(werte[3].heldLeben - werte[2].heldLeben > werte[18].heldLeben - werte[17].heldLeben,
                "Oben flacht die Kurve ab")
        let zwanzig = PlingyDuell.stufenWerte(stufe: 20)
        let hundert = PlingyDuell.stufenWerte(stufe: 100)
        #expect(zwanzig.heldLeben == hundert.heldLeben, "Die Kurve ist gedeckelt")
        #expect(zwanzig.starthand == hundert.starthand)
        #expect(zwanzig.fehler == hundert.fehler)
        #expect(zwanzig.deckGuete == hundert.deckGuete)
        #expect(PlingyDuell.stufenWerte(stufe: 1).fehler > PlingyDuell.stufenWerte(stufe: 10).fehler)
        #expect(PlingyDuell.stufenWerte(stufe: 20).fehler == 0, "Ab Stufe 20 spielt die KI ohne Fehler")
    }

    @Test func dieKIDeckqualitaetSteigtMitDerStufe() {
        let angebot = PlingyDuell(saat: 3).angebot
        let schwach = PlingyDuell.kiDeck(aus: angebot, stufe: 1, saat: 3)
        let stark = PlingyDuell.kiDeck(aus: angebot, stufe: 20, saat: 3)
        #expect(schwach.count == PlingyDuell.deckGroesse)
        #expect(stark == PlingyDuell.empfohlenesDeck(aus: angebot),
                "Auf Stufe 20 nimmt die KI das beste Deck")
        #expect(schwach != stark)
    }

    /// Concept B.1 / E.2: the bot wins every duel on duel levels 1 and 3, each in 5 to 7 turns. D1 measured the
    /// plain duel; the three opponents of C.5 (Die Stille, Das Rauschen, Der Schwarmgeist) are tested in
    /// `PlingyDuellGegnerTests`, the boss duel in `PlingyDuellKartenTests`.
    @Test func derBotGewinntJedesDuellInFuenfBisSiebenZuegen() {
        for stufe in [1, 3] {
            var zuege: [Int] = []
            for saat in UInt64(1) ... 24 {
                let spiel = PlingyDuellBot.spiele(saat: saat, stufe: stufe, gegner: .stille)
                #expect(spiel.ergebnis == .sieg, "Stufe \(stufe), Seed \(saat): \(spiel.ergebnis)")
                #expect((5 ... 7).contains(spiel.zug), "Stufe \(stufe), Seed \(saat): \(spiel.zug) Züge")
                zuege.append(spiel.zug)
            }
            let mittel = Double(zuege.reduce(0, +)) / Double(zuege.count)
            print("Duell-Bot Stufe \(stufe): 24 Seeds, Züge im Mittel \(mittel), \(zuege.min() ?? 0)–\(zuege.max() ?? 0)")
        }
    }

    @Test func stufeEinsIstLeichtUndStufeZwanzigNochGewinnbar() {
        let saaten = Array(UInt64(1) ... 20)
        let stufe1 = PlingyDuellBot.siege(stufe: 1, saaten: saaten)
        let stufe20 = PlingyDuellBot.siege(stufe: 20, saaten: saaten)
        print("Duell-Siege des Bots: Stufe 1 \(stufe1)/20, Stufe 20 \(stufe20)/20")
        #expect(stufe1 >= 16, "Stufe 1 ist leicht; Siege: \(stufe1)/20")
        #expect(stufe20 >= 1, "Stufe 20 bleibt gewinnbar; Siege: \(stufe20)/20")
        #expect(stufe1 >= stufe20, "Die Stufe macht die KI stärker")
        // With energy that fills up (R1) the bot wins both levels; the stronger machine shows in longer duels.
        let dauer = { (stufe: Int) in saaten.map { PlingyDuellBot.spiele(saat: $0, stufe: stufe).zug }.reduce(0, +) }
        #expect(dauer(20) > dauer(1), "Die Stufe macht die KI stärker: \(dauer(1)) gegen \(dauer(20)) Züge")
    }
}

/// Die KI: sie erkennt den tödlichen Angriff und nimmt den vorteilhaften Abtausch.
@Suite struct PlingyDuellKITests {
    private func lauf(_ saat: UInt64 = 3, stufe: Int = 20) -> PlingyDuell {
        var spiel = PlingyDuell(saat: saat, stufe: stufe)
        _ = spiel.starten(mit: spiel.empfohlenesDeck)
        return spiel
    }

    @Test func kiErkenntDenToedlichenAngriff() {
        var spiel = lauf()
        spiel.spielerLeben = 4
        // Der Funke wäre ein lohnendes Ziel; der tödliche Zug geht trotzdem auf den Helden.
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
        spiel.kiFeld = [PlingyDuell.Karte(id: 2, art: .klinge)] // 5 Angriff
        spiel.kiHand = []
        spiel.spielerHand = []
        spiel.zugBeenden()
        #expect(spiel.spielerLeben == 0)
        #expect(spiel.ergebnis == .niederlage)
        #expect(spiel.spielerFeld.count == 1, "Der tödliche Zug tauscht nicht, er gewinnt")
    }

    @Test func kiNimmtDenVorteilhaftenAbtausch() {
        var spiel = lauf()
        spiel.spielerLeben = 30
        spiel.kiLeben = 30
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .puls)] // 2 Leben
        spiel.kiFeld = [PlingyDuell.Karte(id: 2, art: .klinge)] // seit dem letzten Zug bereit
        spiel.kiHand = []
        spiel.kiDeck = []
        spiel.kiNachziehstapel = []
        spiel.spielerHand = []
        let leben = spiel.spielerLeben
        spiel.zugBeenden()
        #expect(spiel.spielerFeld.isEmpty, "Die KI tötet den Puls statt am Helden zu kratzen")
        #expect(spiel.spielerLeben == leben)
        #expect(spiel.kiFeld.count == 1)
    }

    @Test func ohneVorteilGehtDieKIAufDenHelden() {
        var spiel = lauf()
        spiel.spielerLeben = 30
        spiel.kiLeben = 30
        // Das Bollwerk (7 wirksames Leben) ist für den Funken nicht tödbar: kein Kratzen, direkter Angriff.
        spiel.spielerFeld = [PlingyDuell.Karte(id: 1, art: .bollwerk)]
        spiel.kiFeld = [PlingyDuell.Karte(id: 2, art: .funke)] // 1 Angriff
        spiel.kiHand = []
        spiel.spielerHand = []
        let leben = spiel.spielerLeben
        spiel.zugBeenden()
        #expect(spiel.spielerLeben == leben - 1)
        #expect(spiel.spielerFeld.count == 1)
    }
}

/// Die Texte: ein Katalog, Deutsch und Englisch, kein Text nur im Code.
@Suite struct PlingyDuellTextTests {
    @Test func alleDuelltexteStehenAufDeutschUndEnglisch() {
        let deutsch = Locale(identifier: "de_DE")
        let englisch = Locale(identifier: "en_US")
        for schluessel in PlingyDuellText.schluessel {
            let de = PlingyDuellText.wert(schluessel, sprache: deutsch)
            let en = PlingyDuellText.wert(schluessel, sprache: englisch)
            #expect(!de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(!en.isEmpty, "Englisch fehlt: \(schluessel)")
            #expect(de != schluessel, "Kein deutscher Katalogwert für \(schluessel)")
            #expect(en != schluessel, "Kein englischer Katalogwert für \(schluessel)")
        }
        #expect(PlingyDuellText.wert("plingy.duell.titel", sprache: deutsch) == "DUELL")
        #expect(PlingyDuellText.wert("plingy.duell.titel", sprache: englisch) == "DUEL")
        #expect(PlingyDuellText.format("plingy.duell.energie.wert", sprache: deutsch, "3", "10") == "ENERGIE 3/10")
        #expect(PlingyDuellText.wert("plingy.duell.karte.kern", sprache: deutsch) == "Kern")
        #expect(PlingyDuellText.wert("plingy.duell.karte.kern", sprache: englisch) == "Core")
        #expect(!PlingyDuell.Kartenart.kern.name.isEmpty)
        #expect(PlingyDuell.Kartenart.kern.name != "plingy.duell.karte.kern")
    }
}

/// Die Rundenregel im Duell: ein verlorenes Duell kostet ein Leben und teilt neu, das letzte Leben beendet den Lauf.
@Suite struct PlingyDuellRundenregelTests {
    private func lauf(_ modus: PlingyModus) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 31)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        return lauf
    }

    @Test func einVerlorenesDuellKostetEinLebenUndTeiltNeu() throws {
        var lauf = lauf(.duell)
        _ = lauf.duellStarten()
        let ersteHand = try #require(lauf.duell).hand(.spieler).map(\.art)
        let vorher = lauf.leben
        var zuege = 0
        // Never play a card: the duel is lost.
        while lauf.leben == vorher, lauf.zustand == .laeuft, zuege < 200 {
            lauf.duellZugBeenden()
            lauf.duellAbspielenUeberspringen()
            zuege += 1
        }
        #expect(lauf.leben == vorher - 1)
        #expect(lauf.modus == .duell && lauf.zustand == .laeuft)
        _ = lauf.duellStarten()
        let neueHand = try #require(lauf.duell).hand(.spieler).map(\.art)
        #expect(neueHand != ersteHand, "Der neue Versuch wiederholt das verlorene Duell nicht Karte für Karte")
    }

    /// Ein verlorenes Duell mit dem letzten Leben beendet den Durchlauf, statt neu zu teilen.
    @Test func dasLetzteLebenImDuellBeendetDenDurchlauf() {
        var lauf = lauf(.duell)
        lauf.laborDuellAmAbgrund(punkte: 77)
        #expect(lauf.leben == 1 && lauf.duell?.phase == .laeuft)
        lauf.duellZugBeenden()
        // The loss counts only once the turn end has been shown (R3).
        #expect(lauf.zustand == .laeuft && lauf.leben == 1 && lauf.duell?.spieltAb == true)
        lauf.duellAbspielenUeberspringen()
        #expect(lauf.zustand == .vorbei)
        #expect(lauf.leben == 0 && lauf.wechsel == nil && lauf.modus == .duell)
        #expect(lauf.punkte == 77)
        #expect(lauf.verlauf.last?.gewonnen == false)
    }
}
