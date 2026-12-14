import Foundation
import Testing
@testable import MNCore

/// Kartenzug (Board `docs/design/plingy-kurzspiele/board/Kartenzug.dc.html`): drei Züge, drei Karten, drei Energie,
/// sichtbare Absicht, eine Regeländerung je Gegner, Kartenwahl mit Deckgrenze 8 und die Lebensregel im Durchlauf.
@Suite struct PlingyKartenzugTests {
    private func kampf(saat: UInt64 = 9, stufe: Int = 1, runde: Int = 1,
                       deck: [PlingyKartenzug.Karte] = []) -> PlingyKartenzug {
        PlingyKartenzug(saat: saat, stufe: stufe, runde: runde, deck: deck)
    }

    /// Ein Kampf mit dieser Regel (der Seed wird gesucht).
    private func kampf(regel: PlingyKartenzug.Regel, deck: [PlingyKartenzug.Karte] = []) throws -> PlingyKartenzug {
        let saat = try #require((UInt64(1) ... 400).first { kampf(saat: $0, deck: deck).regel == regel })
        return kampf(saat: saat, deck: deck)
    }

    private func gespielt(_ start: PlingyKartenzug) -> PlingyKartenzug {
        var k = start
        var schritte = 0
        while !k.istVorbei, schritte < 5_000 {
            schritte += 1
            switch k.phase {
            case .zug: if let karte = PlingyKartenzug.Bot.karte(k) { k.spielen(karte) } else { k.zugBeenden() }
            case .gegner: k.schritt(dt: 1.0 / 60)
            case .wahl:
                k.waehle(PlingyKartenzug.Bot.wahl(k))
                if k.tauschOffen { if let platz = PlingyKartenzug.Bot.tausch(k) { k.tauschen(platz) } else { k.auslassen() } }
            case .vorbei: break
            }
        }
        return k
    }

    // MARK: Grundregeln

    @Test func dreiKartenDreiEnergieDreiZuegeUndSechsGrundkarten() throws {
        #expect(PlingyKartenzug.Karte.allCases.map(\.rawValue) == ["schlag", "block", "gift", "ziehen", "doppel", "konter"])
        var k = try kampf(regel: .giftDoppelt)
        #expect(k.handkarten.count == 3 && k.energieRest == 3 && k.zug == 1 && k.phase == .zug)
        #expect(k.deck == PlingyKartenzug.startDeck)
        // Der Kampf endet spätestens nach dem dritten Zug.
        var zuege = 0
        while k.phase == .zug || k.phase == .gegner {
            if k.phase == .zug { zuege += 1; k.zugBeenden() } else { k.schritt(dt: 0.05) }
        }
        #expect(zuege <= PlingyKartenzug.zuege)
        #expect(k.phase == .wahl || k.phase == .vorbei)
    }

    @Test func dieAbsichtStehtVorherFestUndTrifftSo() throws {
        var k = try kampf(regel: .giftDoppelt)
        let absicht = try #require(k.absicht)
        #expect(k.absichten.count == 3 && k.absichten.contains { $0.istAngriff }, "Jeder Gegner greift an")
        let leben = k.heldLeben
        k.zugBeenden()
        #expect(k.phase == .gegner)
        if absicht.istAngriff { #expect(k.heldLeben == leben - absicht.schaden) } else { #expect(k.heldLeben == leben) }
        #expect(!PlingyKartenzugText.absicht(absicht).isEmpty)
    }

    @Test func karteWirkungenSchlagBlockGiftDoppelKonterZiehen() throws {
        var k = try kampf(regel: .giftDoppelt, deck: [.schlag, .doppel, .ziehen, .block, .gift, .konter])
        k.handkarten = [.doppel, .schlag, .ziehen]
        k.stapel = [.block, .gift]
        k.ablage = []
        let start = k.gegnerLeben
        let doppel = k.spielen(0)
        #expect(doppel && k.doppelt)
        let schlag = k.spielen(0)
        #expect(schlag && k.gegnerLeben == start - 12 && k.energieRest == 1, "Schlag mit Doppel")
        let ziehen = k.spielen(0)
        #expect(ziehen && k.handkarten.count == 2, "Ziehen kostet nichts und zieht zwei")
        let giftIndex = try #require(k.handkarten.firstIndex(of: .gift))
        let zuTeuer = k.spielen(giftIndex)
        #expect(!zuTeuer && k.gift == 0, "Gift kostet zwei Energie")
        let blockIndex = try #require(k.handkarten.firstIndex(of: .block))
        let block = k.spielen(blockIndex)
        #expect(block && k.heldBlock == 5 && k.energieRest == 0)
        let ohneEnergie = k.spielen(0)
        #expect(!ohneEnergie, "Ohne Energie keine Karte")
        // Gift wirkt nach jedem Gegnerzug, unter dieser Regel doppelt, und an Block vorbei.
        var gift = try kampf(regel: .giftDoppelt)
        gift.handkarten = [.gift]
        let gelegt = gift.spielen(0)
        #expect(gelegt && gift.gift == 3 && gift.energieRest == 1)
        let vorGift = gift.gegnerLeben
        gift.zugBeenden()
        #expect(gift.gegnerLeben == vorGift - 6, "Gift wirkt doppelt (Regel)")
        // Konter: Block und Schaden zurück, wenn der Gegner angreift.
        var konter = try kampf(regel: .handZwei)
        konter.handkarten = [.konter]
        let angriff = konter.absicht?.istAngriff == true
        let gegner = konter.gegnerLeben
        let gespielt = konter.spielen(0)
        #expect(gespielt && konter.heldBlock == 3)
        konter.zugBeenden()
        #expect(konter.gegnerLeben == (angriff ? gegner - 5 : gegner))
    }

    // MARK: Regeln der Gegner

    @Test func jedeRegelKommtVorUndWirkt() throws {
        var regeln = Set<PlingyKartenzug.Regel>()
        for runde in 1 ... 60 { regeln.insert(kampf(saat: 20_261_126, runde: runde).regel) }
        #expect(regeln == Set(PlingyKartenzug.Regel.allCases), "Alle Regeln kommen im Spielfluss vor")
        #expect(try kampf(regel: .zweiEnergie).energieRest == 2)
        #expect(try kampf(regel: .handZwei).handkarten.count == 2)
        var leben = try kampf(regel: .kartenKostenLeben)
        let vorher = leben.heldLeben
        let karte = leben.spielen(0)
        #expect(karte && leben.heldLeben == vorher - 1, "Karten kosten Leben")
        #expect(try kampf(regel: .panzer).gegnerBlock == 4)
        let wut = try kampf(regel: .wut)
        let ruhig = try kampf(regel: .giftDoppelt)
        let wutAngriff = wut.absichten.compactMap { if case .angriff(let n) = $0 { n } else { nil } }.max() ?? 0
        let ruhigAngriff = ruhig.absichten.compactMap { if case .angriff(let n) = $0 { n } else { nil } }.max() ?? 0
        #expect(wutAngriff >= 8 && ruhigAngriff <= 7)
        for regel in PlingyKartenzug.Regel.allCases { #expect(!regel.name.isEmpty && regel.name != regel.rawValue) }
    }

    @Test func panzerStapeltNichtUndGiftSiegZaehltDenZug() throws {
        var panzer = try kampf(regel: .panzer)
        let erste = try #require(panzer.absicht)
        panzer.zugBeenden()
        panzer.gegnerUeberspringen()
        let absichtsBlock = if case .block(let n) = erste { n } else { 0 }
        #expect(panzer.phase == .zug && panzer.gegnerBlock == PlingyKartenzug.panzerBlock + absichtsBlock,
                "Jeden Zug frisch 4 Block, kein Stapeln")

        var gift = kampf()
        gift.gift = 3
        gift.gegnerLeben = 2
        gift.zugBeenden()
        gift.gegnerUeberspringen()
        #expect(gift.gewonnen && gift.phase == .wahl)
        #expect(gift.punkte == 2 * gift.schadenGesamt + 25 + 10 * (PlingyKartenzug.zuege - 1),
                "Sieg durch Gift im ersten Zug gibt den vollen Bonus")
    }

    @Test func gegnerSkalierenMitDerStufeUndSindGeseedet() {
        #expect(kampf(saat: 5, stufe: 1) == kampf(saat: 5, stufe: 1))
        #expect(gespielt(kampf(saat: 5, stufe: 4)) == gespielt(kampf(saat: 5, stufe: 4)))
        #expect(kampf(saat: 5, stufe: 6).gegnerMax > kampf(saat: 5, stufe: 1).gegnerMax)
    }

    // MARK: Kartenwahl und Deck

    @Test func nachDemKampfEineVonDreiKartenUndHoechstensAcht() throws {
        var k = gespielt(kampf(saat: 3))
        #expect(k.istVorbei && k.deck.count == 7, "Eine Karte mehr im Deck")
        var voll = kampf(saat: 3, deck: [.schlag, .schlag, .schlag, .block, .block, .gift, .ziehen, .konter])
        while voll.phase != .wahl, !voll.istVorbei {
            // Der Held hält still und überlebt: hier geht es nur um die Kartenwahl.
            voll.heldBlock = 99
            if voll.phase == .zug { voll.zugBeenden() } else { voll.schritt(dt: 0.05) }
        }
        try #require(voll.phase == .wahl)
        #expect(voll.angebot.count == 3 && Set(voll.angebot).count == 3)
        let neu = voll.angebot[1]
        let gewaehlt = voll.waehle(1)
        #expect(gewaehlt && voll.tauschOffen && voll.phase == .wahl && voll.deck.count == 8, "Volles Deck: erst tauschen")
        let getauscht = voll.tauschen(0)
        #expect(getauscht && voll.deck.count == 8 && voll.deck[0] == neu && voll.istVorbei)
        k = kampf(saat: 3)
        k.phase = .wahl
        k.angebot = [.gift, .doppel, .ziehen]
        k.auslassen()
        #expect(k.istVorbei && k.deck == PlingyKartenzug.startDeck)
    }

    @Test func derBotGewinntMeistensAufStufeEins() {
        var siege = 0
        var punkte = 0
        for saat in UInt64(1) ... 40 {
            let k = gespielt(kampf(saat: saat &* 131, runde: Int(saat)))
            if k.gewonnen { siege += 1 }
            punkte += k.punkte
        }
        print("plingy.kartenzug siege=\(siege)/40 punkte_mittel=\(punkte / 40)")
        #expect(siege >= 20 && siege < 40, "Fordernd, aber schaffbar: \(siege) von 40")
    }

    // MARK: Im Durchlauf

    private func laufImKartenzug(saat: UInt64 = 5) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten()
        lauf.laborSpringe(zu: .kartenzug)
        _ = lauf.nimmEreignisse()
        return lauf
    }

    @Test func dieRegelWirdNachDemZielSichtbarAngesagt() throws {
        var lauf = laufImKartenzug()
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.ziel.kartenzug", "Zuerst das Ziel des Modus")
        for _ in 0 ..< Int(PlingyDurchlauf.regelAnsage * 60) + 2 { lauf.schritt(dt: 1.0 / 60) }
        let ansage = try #require(lauf.effekte.einblendung)
        let regel = try #require(lauf.kartenzug?.regel)
        #expect(ansage.schluessel == "plingy.kartenzug.regel" && ansage.art == .warnung)
        #expect(ansage.argumente == [.schluessel("plingy.kartenzug.regel.\(regel.rawValue)")])
        #expect(ansage.istPlausibel && ansage.text.contains(regel.name))
    }

    @Test func heldAufNullKostetEinLebenZeitlimitKeines() {
        var lauf = laufImKartenzug()
        lauf.laborKartenzug { $0.heldLeben = 1; $0.handkarten = [] }
        let vorher = lauf.leben
        // Zeit überbrücken, bis der Gegner angreift.
        var schritte = 0
        while lauf.modus == .kartenzug, lauf.zustand == .laeuft, lauf.wechsel == nil, schritte < 2_000 {
            schritte += 1
            if lauf.kartenzug?.phase == .zug { lauf.kartenzugZugBeenden() }
            else if lauf.kartenzug?.phase == .wahl { lauf.kartenzugAuslassen() }
            else { lauf.schritt(dt: 1.0 / 60) }
        }
        #expect(lauf.leben == vorher - 1 && lauf.verlauf.last?.modus == .kartenzug)
        #expect(lauf.verlauf.last?.gewonnen == false && lauf.verlauf.last?.verloren == 1)

        var zeit = laufImKartenzug()
        let lebenVorher = zeit.leben
        schritte = 0
        while zeit.modus == .kartenzug, zeit.zustand == .laeuft, zeit.wechsel == nil, schritte < 2_000 {
            schritte += 1
            zeit.laborKartenzug { $0.heldLeben = PlingyKartenzug.heldLeben }
            if zeit.kartenzug?.phase == .zug { zeit.kartenzugZugBeenden() }
            else if zeit.kartenzug?.phase == .wahl { zeit.kartenzugAuslassen() }
            else { zeit.schritt(dt: 1.0 / 60) }
        }
        #expect(zeit.leben == lebenVorher, "Nach drei Zügen ohne Sieg: kein Lebensverlust")
        #expect(zeit.verlauf.last?.gewonnen == false && zeit.verlauf.last?.punkte ?? -1 >= 0)
    }

    @Test func dasDeckReistImDurchlaufMitUndInDenSpielstand() throws {
        var lauf = laufImKartenzug(saat: 21)
        var schritte = 0
        while lauf.modus == .kartenzug, lauf.wechsel == nil, lauf.zustand == .laeuft, schritte < 5_000 {
            schritte += 1
            PlingyRundeBot.schritt(&lauf)
        }
        #expect(lauf.kartenzugDeck.count == PlingyKartenzug.startDeck.count + 1)
        let stand = lauf.spielstand(geraet: .mac)
        #expect(stand.kartenzugDeck == lauf.kartenzugDeck.map(\.rawValue))
        var neu = PlingyDurchlauf(saat: 1)
        let daten = try #require(stand.daten)
        let fortgesetzt = neu.fortsetzen(try #require(PlingySpielstand(spielstand: daten)))
        #expect(fortgesetzt && neu.kartenzugDeck == lauf.kartenzugDeck)
        neu.laborSpringe(zu: .kartenzug)
        #expect(neu.kartenzug?.deck == lauf.kartenzugDeck)
        // Auch wenn ein anderes Gerät den Lauf übernimmt, reist das Deck mit; Unbekanntes fällt weg.
        var fremd = stand
        fremd.kartenzugDeck = (stand.kartenzugDeck ?? []) + ["zukunftskarte"]
        var anderswo = PlingyDurchlauf(saat: 3)
        anderswo.alsAnderswoFortgesetztUebernehmen(fremd)
        #expect(anderswo.kartenzugDeck == lauf.kartenzugDeck)
    }

    @Test func einKartenzugUeberstehtPauseUndFortsetzen() throws {
        var lauf = laufImKartenzug(saat: 77)
        for _ in 0 ..< 3 { PlingyRundeBot.schritt(&lauf) }
        let stand = lauf.pausieren(geraet: .iPhone)
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        #expect(geladen.kartenzug == lauf.kartenzug && geladen.kartenzug != nil)
        var mac = PlingyDurchlauf(saat: 1)
        let fortgesetzt = mac.fortsetzen(geladen)
        #expect(fortgesetzt && mac.modus == .kartenzug && mac.kartenzug == lauf.kartenzug)
    }

    @Test func dieTexteStehenInBeidenSprachen() {
        for schluessel in PlingyKartenzugText.schluessel {
            for sprache in ["de_DE", "en_US"] {
                let text = PlingyText.wert(schluessel, sprache: Locale(identifier: sprache))
                #expect(text != schluessel && !text.isEmpty, "\(schluessel) (\(sprache))")
            }
        }
    }
}
