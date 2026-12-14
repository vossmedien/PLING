import Foundation
import Testing
@testable import MNCore

// MARK: - Die sechs Karten aus C.5

/// Jede neue Karte mit ihren Zahlen und ihrem Schlüsselwort, je ein Test. Die Zahlen stehen in Konzept C.5.
@Suite struct PlingyDuellKartenTests {
    private func lauf(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingyDuell {
        var spiel = PlingyDuell(saat: saat, stufe: stufe)
        _ = spiel.starten(mit: spiel.empfohlenesDeck)
        spiel.spielerHand = []
        spiel.kiHand = []
        return spiel
    }

    /// Wall: Kosten 2, Angriff 0, Leben 5; DECKUNG: Gegner müssen diese Karte zuerst angreifen.
    @Test func wallDecktDieAnderenKarten() {
        let art = PlingyDuell.Kartenart.wall
        #expect(art.kosten == 2 && art.angriff == 0 && art.leben == 5)
        #expect(art.schluesselwort == .deckung)
        var d = lauf()
        d.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke), PlingyDuell.Karte(id: 2, art: .wall)]
        d.kiFeld = [PlingyDuell.Karte(id: 3, art: .klinge)] // 5 Angriff, würde den Funken töten
        d.kiDeck = []
        d.kiNachziehstapel = []
        d.zugBeenden()
        #expect(d.spielerFeld.contains { $0.id == 1 }, "Der Funke lebt, solange die Wand deckt")
        // Auch der Spieler muss zuerst die deckende Karte angreifen.
        var p = lauf()
        p.spielerFeld = [PlingyDuell.Karte(id: 4, art: .klinge)]
        p.kiFeld = [PlingyDuell.Karte(id: 5, art: .wall), PlingyDuell.Karte(id: 6, art: .funke)]
        let aufHeld = p.angreifen(0, ziel: .held)
        #expect(!aufHeld, "Vor der Wand geht kein Angriff auf den Helden")
        let aufAndere = p.angreifen(0, ziel: .karte(1))
        #expect(!aufAndere, "… und keiner auf eine andere Karte")
        let aufWand = p.angreifen(0, ziel: .karte(0))
        #expect(aufWand, "Die Wand selbst ist das Ziel")
    }

    /// Zünder: Kosten 1, 2 / 1; SOFORT 1 Schaden auf den gegnerischen Helden beim Ausspielen.
    @Test func zuenderTrifftDenHeldenBeimAusspielen() {
        let art = PlingyDuell.Kartenart.zuender
        #expect(art.kosten == 1 && art.angriff == 2 && art.leben == 1)
        #expect(art.schluesselwort == .sofort)
        var d = lauf()
        d.spielerEnergie = 1
        d.spielerHand = [PlingyDuell.Karte(id: 10, art: .zuender)]
        let leben = d.kiLeben
        let gespielt = d.spielen(0)
        #expect(gespielt)
        #expect(d.kiLeben == leben - 1, "SOFORT: 1 Schaden auf den Helden")
        #expect(d.spielerEnergie == 0)
        #expect(d.spielerFeld.count == 1, "Die Karte bleibt danach liegen")
    }

    /// Lötkolben: Kosten 2, 1 / 3; SOFORT heilt er den eigenen Helden um 3.
    @Test func loetkolbenHeiltDenEigenenHelden() {
        let art = PlingyDuell.Kartenart.loetkolben
        #expect(art.kosten == 2 && art.angriff == 1 && art.leben == 3)
        #expect(art.schluesselwort == .sofort)
        var d = lauf()
        d.spielerEnergie = 2
        d.spielerLeben = 20
        d.spielerHand = [PlingyDuell.Karte(id: 11, art: .loetkolben)]
        let geheilt = d.spielen(0)
        #expect(geheilt)
        #expect(d.spielerLeben == 23, "SOFORT: 3 Leben dazu")
        // Geheilt wird höchstens bis zum Startleben.
        var voll = lauf()
        voll.spielerEnergie = 2
        voll.spielerLeben = PlingyDuell.heldLebenSpieler - 1
        voll.spielerHand = [PlingyDuell.Karte(id: 12, art: .loetkolben)]
        let vollGeheilt = voll.spielen(0)
        #expect(vollGeheilt)
        #expect(voll.spielerLeben == PlingyDuell.heldLebenSpieler)
    }

    /// Relais: Kosten 2, 2 / 2; NACHHALL: wird sie zerstört, ziehst du 1 Karte.
    @Test func relaisZiehtBeimZerstoerenEineKarte() {
        let art = PlingyDuell.Kartenart.relais
        #expect(art.kosten == 2 && art.angriff == 2 && art.leben == 2)
        #expect(art.schluesselwort == .nachhall)
        var d = lauf()
        d.spielerFeld = [PlingyDuell.Karte(id: 13, art: .relais)]
        d.spielerNachziehstapel = [.funke, .puls]
        d.treffe(.karte(0), schaden: 5, seite: .spieler)
        #expect(d.spielerFeld.isEmpty, "Die Relais fällt")
        #expect(d.spielerHand.count == 1, "NACHHALL zieht eine Karte")
        #expect(d.spielerNachziehstapel.count == 1)
    }

    /// Verstärker: Kosten 3, 2 / 3; AURA: deine anderen Karten haben +1 Angriff.
    @Test func verstaerkerGibtDenAnderenKartenEinenAngriff() {
        let art = PlingyDuell.Kartenart.verstaerker
        #expect(art.kosten == 3 && art.angriff == 2 && art.leben == 3)
        #expect(art.schluesselwort == .aura)
        var d = lauf()
        d.spielerFeld = [PlingyDuell.Karte(id: 14, art: .verstaerker), PlingyDuell.Karte(id: 15, art: .funke)]
        #expect(d.auraBonus(.spieler) == 1)
        #expect(d.angriff(d.spielerFeld[1], von: .spieler) == 2, "Der Funke schlägt mit 1 + 1 zu")
        #expect(d.angriff(d.spielerFeld[0], von: .spieler) == 2, "Der Verstärker selbst bekommt nichts")
        let leben = d.kiLeben
        _ = d.angreifen(1, ziel: .held)
        #expect(d.kiLeben == leben - 2)
        // Ohne Verstärker gilt wieder der Grundwert.
        d.spielerFeld.removeAll { $0.art == .verstaerker }
        #expect(d.auraBonus(.spieler) == 0)
    }

    /// Überspannung: Kosten 2; AKTION: 3 Schaden auf eine gegnerische Karte oder den Helden, bleibt nicht liegen.
    @Test func ueberspannungMachtDreiSchadenUndBleibtNichtLiegen() {
        let art = PlingyDuell.Kartenart.ueberspannung
        #expect(art.kosten == 2)
        #expect(art.schluesselwort == .aktion)
        var d = lauf()
        d.spielerEnergie = 2
        d.spielerHand = [PlingyDuell.Karte(id: 16, art: .ueberspannung)]
        let leben = d.kiLeben
        let getroffen = d.spielen(0, ziel: .held)
        #expect(getroffen)
        #expect(d.kiLeben == leben - 3)
        #expect(d.spielerFeld.isEmpty, "Eine AKTION bleibt nicht auf dem Feld")
        #expect(d.spielerHand.isEmpty)
        #expect(d.spielerEnergie == 0)
        // Auf eine Karte: 3 Schaden, Rüstung zuerst.
        var k = lauf()
        k.spielerEnergie = 3
        k.spielerHand = [PlingyDuell.Karte(id: 17, art: .ueberspannung)]
        k.kiFeld = [PlingyDuell.Karte(id: 18, art: .schild)] // 4 Leben, 1 Rüstung
        let aufKarte = k.spielen(0, ziel: .karte(0))
        #expect(aufKarte)
        #expect(k.kiFeld[0].ruestung == 0 && k.kiFeld[0].leben == 2)
        // Die Bedienung wählt erst die Karte, dann das Ziel.
        var b = lauf()
        b.spielerEnergie = 2
        b.spielerHand = [PlingyDuell.Karte(id: 19, art: .ueberspannung)]
        let gewaehlt = b.aktionWaehlen(0)
        #expect(gewaehlt)
        #expect(b.aktion == 0)
        #expect(b.spielerEnergie == 2, "Die Wahl kostet noch nichts")
        let ausgefuehrt = b.aktionAusfuehren(.held)
        #expect(ausgefuehrt)
        #expect(b.aktion == nil && b.spielerHand.isEmpty)
    }

    /// Jede neue Karte trägt genau ein Schlüsselwort, und jedes steht auf Deutsch und Englisch.
    @Test func jedeNeueKarteTraegtIhrWort() {
        let neu: [PlingyDuell.Kartenart] = [.wall, .zuender, .loetkolben, .relais, .verstaerker, .ueberspannung]
        let alleNeuenMitWort = neu.allSatisfy { $0.schluesselwort != nil }
        #expect(alleNeuenMitWort)
        let klassischOhneWort = PlingyDuell.Kartenart.klassische.allSatisfy { $0.schluesselwort == nil }
        #expect(klassischOhneWort)
        for wort in PlingyDuell.Schluesselwort.allCases {
            #expect(!wort.wort.isEmpty)
            #expect(wort.wort != "plingy.duell.wort.\(wort.rawValue)")
            #expect(!wort.muster.isEmpty)
        }
        let de = Locale(identifier: "de_DE")
        let en = Locale(identifier: "en_US")
        #expect(PlingyDuellText.wert("plingy.duell.wort.deckung", sprache: de) == "DECKUNG")
        #expect(PlingyDuellText.wert("plingy.duell.wort.deckung", sprache: en) == "COVER")
        #expect(PlingyDuellText.wert("plingy.duell.karte.wall", sprache: de) == "Wall")
        #expect(PlingyDuellText.wert("plingy.duell.karte.ueberspannung", sprache: en) == "Overvoltage")
    }

    /// Die neuen Karten kommen über die Belohnung, nicht ins Startdeck (E.2 R6), und erst ab ihrer Stufe (C.5).
    @Test func neueKartenKommenNurUeberDieBelohnung() {
        let angebot = PlingyDuell(saat: 9).angebot
        #expect(angebot.contains(.wall), "Das Angebot kennt alle Arten")
        let start = PlingyDuell.empfohlenesDeck(aus: angebot)
        let nurKlassisch = start.allSatisfy(\.istKlassisch)
        #expect(nurKlassisch, "Das Startdeck bleibt klassisch: \(start)")
        #expect(start.contains(.funke) && start.contains(.kern))
        #expect(PlingyDuell.Kartenart.verstaerker.abStufe == 3)
        #expect(PlingyDuell.Kartenart.wall.abStufe == 1)
        // Stufe 1 bietet noch keinen Verstärker und keine Überspannung an.
        var stufe1 = PlingyDuell(saat: 21, stufe: 1)
        _ = stufe1.starten(mit: stufe1.empfohlenesDeck)
        var neue: Set<PlingyDuell.Kartenart> = []
        for saat in UInt64(1) ... 24 {
            var d = PlingyDuell(saat: saat, stufe: 1)
            _ = d.starten(mit: d.empfohlenesDeck)
            d.kiLeben = 1
            d.spielerFeld = [PlingyDuell.Karte(id: 1, art: .funke)]
            d.kiFeld = []
            d.kiHand = []
            d.zugBeenden()
            neue.formUnion(d.belohnung.filter { !$0.istKlassisch })
        }
        #expect(!neue.isEmpty, "Die neuen Karten erscheinen in der Belohnung")
        #expect(neue.isSubset(of: [.wall, .zuender, .loetkolben, .relais]), "Nur ab Stufe 1: \(neue)")
        #expect(!neue.contains(.verstaerker), "Der Verstärker erst ab Stufe 3")
        #expect(!neue.contains(.ueberspannung), "Die Überspannung erst ab Stufe 3")
    }
}

// MARK: - Gegner, Eigenschaften, Sperrplatz, Nullsender

/// Die zwei neuen Gegner, die Eigenschaft der Stille, der Sperrplatz und der Boss aus Konzept C.5.
@Suite struct PlingyDuellGegnerTests {
    /// Der erste Seed, der diesen Gegner auf Stufe 3 stellt.
    private func saat(fuer gegner: PlingyDuell.Gegner, stufe: Int = 3) -> UInt64? {
        (1 ... 400).first { PlingyDuell.gegner(saat: UInt64($0), stufe: stufe, boss: false) == gegner }
            .map(UInt64.init)
    }

    @Test func stufeEinsImmerDieStilleUndAbDreiDreiGegner() {
        for saat in UInt64(1) ... 24 {
            #expect(PlingyDuell.gegner(saat: saat, stufe: 1, boss: false) == .stille)
        }
        let gewaehlt = Set((1 ... 48).map { PlingyDuell.gegner(saat: UInt64($0), stufe: 3, boss: false) })
        #expect(gewaehlt == [.stille, .rauschen, .schwarmgeist], "Der Seed wählt aus den drei: \(gewaehlt)")
        #expect(PlingyDuell.gegner(saat: 3, stufe: 3, boss: true) == .nullsender)
    }

    /// Die Stille bekommt FUNKSTILLE: jeden dritten Zug 1 Schaden auf eine zufällige Karte des Spielers.
    @Test func dieStilleKratztJedenDrittenZug() {
        var d = PlingyDuell(saat: 1, stufe: 1)
        #expect(d.gegner == .stille)
        _ = d.starten(mit: d.empfohlenesDeck)
        d.spielerFeld = [PlingyDuell.Karte(id: 1, art: .bollwerk)] // 7 Leben, 2 Rüstung
        d.spielerHand = []
        d.kiFeld = []
        d.kiHand = []
        d.kiDeck = []
        d.kiNachziehstapel = []
        // Zug 2: nichts geschieht.
        d.zug = 2
        let vorZwei = d.spielerFeld[0].wirksamesLeben
        d.zugBeenden()
        #expect(d.spielerFeld[0].wirksamesLeben == vorZwei)
        // Zug 3: die Funkstille kratzt.
        d.zug = 3
        let vorDrei = d.spielerFeld[0].wirksamesLeben
        d.zugBeenden()
        #expect(d.spielerFeld[0].wirksamesLeben == vorDrei - 1, "FUNKSTILLE: 1 Schaden im dritten Zug")
    }

    /// Das Rauschen: Leben wie die Stille; seine Karten sind im Zug des Ausspielens geschützt (+1 Rüstung).
    @Test func dasRauschenSchuetztSeineKarteImZugDesAusspielens() throws {
        let saat = try #require(saat(fuer: .rauschen))
        var d = PlingyDuell(saat: saat, stufe: 3)
        _ = d.starten(mit: d.empfohlenesDeck)
        #expect(d.gegner == .rauschen)
        #expect(d.kiLeben == PlingyDuell.startLeben(gegner: .stille, stufe: 3), "Leben wie Die Stille")
        d.kiFeld = []
        d.kiHand = [PlingyDuell.Karte(id: 900, art: .puls)] // Kosten 2, 2 Rüstung nicht
        d.kiEnergie = 7
        var schritte: [PlingyDuell]? = nil
        d.kiSpielt(schlecht: false, &schritte)
        let karte = try #require(d.kiFeld.first)
        #expect(karte.schutz, "Im Zug des Ausspielens geschützt")
        #expect(karte.ruestung == karte.art.ruestung + 1)
        d.zugBeginn(.ki)
        #expect(d.kiFeld[0].ruestung == d.kiFeld[0].art.ruestung, "Bis zu seinem nächsten Zug")
        #expect(!d.kiFeld[0].schutz)
    }

    /// Der Schwarmgeist: 2 Leben weniger als die Stille und zwei Karten 1 / 1 von Beginn an.
    @Test func derSchwarmgeistBeginntMitZweiKarten() throws {
        let saat = try #require(saat(fuer: .schwarmgeist))
        var d = PlingyDuell(saat: saat, stufe: 3)
        _ = d.starten(mit: d.empfohlenesDeck)
        #expect(d.gegner == .schwarmgeist)
        #expect(d.kiLeben == PlingyDuell.startLeben(gegner: .stille, stufe: 3) - 2)
        #expect(d.kiFeld.count == 2)
        let zweiKleine = d.kiFeld.allSatisfy { $0.angriff == 1 && $0.leben == 1 }
        #expect(zweiKleine)
    }

    /// Der Nullsender: 8 Leben mehr als der Normalgegner, zwei Phasen, Rauschsplitter, fette Belohnung.
    @Test func derNullsenderHatAchtLebenMehrUndZweiPhasen() {
        var d = PlingyDuell(saat: 5, stufe: 3, boss: true)
        _ = d.starten(mit: d.empfohlenesDeck)
        #expect(d.gegner == .nullsender)
        #expect(d.boss)
        #expect(d.kiLeben == PlingyDuell.startLeben(gegner: .stille, stufe: 3) + 8)
        #expect(!d.kiPhase2)
        d.kiLeben = PlingyDuell.startLeben(gegner: .nullsender, stufe: 3) / 2
        #expect(d.kiPhase2, "Ab der Hälfte die zweite Phase")
        d.kiFeld = [PlingyDuell.Karte(id: 30, art: .funke)]
        #expect(d.angriff(d.kiFeld[0], von: .ki) == 2, "Alle seine Karten +1 Angriff")
        let splitter = d.rauschsplitter()
        #expect(splitter)
        #expect(d.kiFeld.count == 2)
        #expect(d.kiFeld.last?.art == .funke && d.kiFeld.last?.leben == 1)
    }

    /// Der Nullsender lässt mindestens eine Karte ab Kosten 4 fallen (C.5).
    @Test func derNullsenderGibtEineTeureKarte() {
        var d = PlingyDuell(saat: 5, stufe: 3, boss: true)
        _ = d.starten(mit: d.empfohlenesDeck)
        d.kiLeben = 1
        d.spielerFeld = [PlingyDuell.Karte(id: 31, art: .funke)]
        d.kiFeld = []
        d.kiHand = []
        d.zugBeenden()
        #expect(d.phase == .belohnung)
        #expect(d.belohnung.contains { $0.kosten >= 4 }, "Belohnung: \(d.belohnung.map(\.rawValue))")
        #expect(Set(d.belohnung).count == PlingyDuell.belohnungsGroesse)
    }

    /// Der Sperrplatz: drei Züge lang ist je Seite ein Feldplatz gesperrt, und nur im Bossduell.
    @Test func derSperrplatzSperrtDreiZuegeLangJeEinenPlatz() {
        var normal = PlingyDuell(saat: 5, stufe: 3)
        _ = normal.starten(mit: normal.empfohlenesDeck)
        #expect(normal.sperrplatzRest == 0)
        #expect(normal.platzGrenze(.spieler) == PlingyDuell.feldGrenze)

        var d = PlingyDuell(saat: 5, stufe: 3, boss: true)
        _ = d.starten(mit: d.empfohlenesDeck)
        #expect(d.sperrplatzRest == PlingyDuell.sperrplatzZuege)
        #expect(d.platzGrenze(.spieler) == PlingyDuell.feldGrenze - 1)
        #expect(d.platzGrenze(.ki) == PlingyDuell.feldGrenze - 1)
        d.spielerEnergie = 10
        d.spielerHand = (1 ... 5).map { PlingyDuell.Karte(id: $0, art: .funke) }
        for _ in 0 ..< 4 {
            let gespielt = d.spielen(0)
            #expect(gespielt)
        }
        let fuenfte = d.spielen(0)
        #expect(!fuenfte, "Der gesperrte Platz nimmt keine fünfte Karte")
        #expect(d.spielerFeld.count == 4)
        for _ in 0 ..< PlingyDuell.sperrplatzZuege { d.naechsterZug() }
        #expect(d.sperrplatzRest == 0)
        #expect(d.platzGrenze(.spieler) == PlingyDuell.feldGrenze)
    }

    /// Jede dritte Runde des Durchlaufs ist ein Bossduell.
    @Test func jedeDritteRundeIstEinBossduell() {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        for runde in [1, 2, 4, 5] {
            lauf.runde = runde
            lauf.duellAufbauen(saat: 11)
            #expect(lauf.duell?.gegner != .nullsender, "Runde \(runde) ist kein Bossduell")
            #expect(lauf.duell?.boss == false)
        }
        for runde in [3, 6, 9] {
            lauf.runde = runde
            lauf.duellAufbauen(saat: 11)
            #expect(lauf.duell?.gegner == .nullsender, "Runde \(runde) ist ein Bossduell")
            #expect(lauf.duell?.boss == true)
            #expect(lauf.duell?.sperrplatzRest == PlingyDuell.sperrplatzZuege)
        }
    }

    /// Das Bossduell muss für den Bot gewinnbar bleiben: Sieg in mindestens 22 von 24 Seeds (C.5, G.3 D2).
    @Test func derBotGewinntDasBossduellInMindestens22Von24Seeds() {
        var siege = 0
        var zuege: [Int] = []
        for saat in UInt64(1) ... 24 {
            let spiel = PlingyDuellBot.spiele(saat: saat, stufe: 3, boss: true)
            if spiel.ergebnis == .sieg { siege += 1 }
            zuege.append(spiel.zug)
        }
        let mittel = Double(zuege.reduce(0, +)) / Double(zuege.count)
        print("Bossduell Stufe 3: \(siege)/24 Siege, Züge im Mittel \(mittel), \(zuege.min() ?? 0)–\(zuege.max() ?? 0)")
        #expect(siege >= 22, "Der Bot gewinnt das Bossduell nur \(siege)/24")
    }

    /// Der Bot gewinnt auf Stufe 3 gegen jeden der drei Gegner 24 von 24 Seeds, und der gemischte Verlauf (so kommt
    /// die Stufe im Durchlauf vor) bleibt im Mittel bei 5 bis 7 Zügen — die Grundmessung aus D1 (5 bis 7 Züge je
    /// Seed) gilt für das Duell gegen Die Stille. Die Eigenschaften der beiden neuen Gegner kosten einzelne Seeds
    /// einen Zug.
    @Test func derBotGewinntGegenJedenGegnerDerDrittenStufe() {
        for gegner in PlingyDuell.Gegner.allCases where gegner != .nullsender {
            var siege = 0
            var zuege: [Int] = []
            for saat in UInt64(1) ... 24 {
                let spiel = PlingyDuellBot.spiele(saat: saat, stufe: 3, gegner: gegner)
                if spiel.ergebnis == .sieg { siege += 1 }
                zuege.append(spiel.zug)
            }
            print("Bot gegen \(gegner.rawValue): \(siege)/24 Siege, Züge \(zuege.min() ?? 0)–\(zuege.max() ?? 0)")
            #expect(siege == 24, "Der Bot gewinnt gegen \(gegner.rawValue) nur \(siege)/24")
        }
        // Der gemischte Verlauf der Stufe 3: der Seed wählt den Gegner (C.5).
        var siege = 0
        var zuege: [Int] = []
        for saat in UInt64(1) ... 24 {
            let spiel = PlingyDuellBot.spiele(saat: saat, stufe: 3)
            if spiel.ergebnis == .sieg { siege += 1 }
            zuege.append(spiel.zug)
        }
        let mittel = Double(zuege.reduce(0, +)) / Double(zuege.count)
        print("Bot auf Stufe 3 (gemischt): \(siege)/24 Siege, Züge \(zuege.min() ?? 0)–\(zuege.max() ?? 0), "
              + "Mittel \(mittel)")
        #expect(siege == 24, "Der Bot gewinnt auf Stufe 3 nur \(siege)/24")
        #expect((5.0 ... 7.0).contains(mittel), "Mittel \(mittel) Züge auf Stufe 3")
    }
}

// MARK: - Spielstand

/// Ein Spielstand mit den neuen Karten wird fortgesetzt; die duldsame Dekodierung bleibt intakt.
@Suite struct PlingyDuellStandTests {
    private let neuesDeck: [PlingyDuell.Kartenart] = [
        .wall, .zuender, .loetkolben, .relais, .verstaerker, .ueberspannung, .funke, .klinge,
    ]

    @Test func einDuellMitNeuenKartenUeberlebtDenNeustart() throws {
        var d = PlingyDuell(saat: 3, stufe: 3)
        let gestartet = d.starten(mit: neuesDeck)
        #expect(gestartet)
        let zurueck = try JSONDecoder().decode(PlingyDuell.self, from: JSONEncoder().encode(d))
        #expect(zurueck == d)
        #expect(zurueck.spielerDeck == neuesDeck)
    }

    @Test func einStandMitNeuenKartenWirdFortgesetzt() throws {
        var lauf = PlingyDurchlauf(saat: 41)
        lauf.starten()
        lauf.deck = neuesDeck
        lauf.laborSpringe(zu: .duell)
        #expect(lauf.duell?.spielerDeck == neuesDeck, "Das Duell führt die neuen Karten")

        let daten = try #require(lauf.spielstand(geraet: .mac).daten)
        let stand = try #require(PlingySpielstand(spielstand: daten))
        #expect(stand.deck == neuesDeck, "Der Stand trägt die neuen Karten")

        var fort = PlingyDurchlauf(saat: 1)
        let fortgesetzt = fort.fortsetzen(stand)
        #expect(fortgesetzt)
        #expect(fort.deck == neuesDeck)
        // Das Duell ist seit 26.11.2026 nicht mehr im Spielfluss: der Lauf setzt mit dem ersten Modus der Runde fort,
        // das Deck bleibt für eine spätere Rückkehr erhalten.
        #expect(fort.modus == fort.reihenfolge.first && fort.duell == nil)
    }

    /// Ein Stand von vor D2 kennt weder Gegner noch Sperrplatz: Er liest sich als Die Stille ohne Sperrplatz.
    @Test func einAlterStandOhneGegnerLiestDieStille() throws {
        var d = PlingyDuell(saat: 6, stufe: 1)
        _ = d.starten(mit: d.empfohlenesDeck)
        var objekt = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        objekt["gegner"] = nil
        objekt["boss"] = nil
        objekt["sperrplatzRest"] = nil
        let alt = try JSONSerialization.data(withJSONObject: objekt)
        let zurueck = try JSONDecoder().decode(PlingyDuell.self, from: alt)
        #expect(zurueck.gegner == .stille)
        #expect(!zurueck.boss)
        #expect(zurueck.sperrplatzRest == 0)
        #expect(zurueck.spielerHand == d.spielerHand)
    }
}
