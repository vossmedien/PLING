import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Die Runde aus den spielbaren Modi: Reihenfolge (A2) und Kurve (A3) sind reine, geseedete Funktionen.
@Suite struct PlingyReihenfolgeTests {
    @Test func gleicherSeedUndGleicheRundeErgebenDieselbeReihenfolge() {
        #expect(PlingyReihenfolge.runde(1, saat: 42) == PlingyReihenfolge.runde(1, saat: 42))
        #expect(PlingyReihenfolge.runde(7, saat: 9) == PlingyReihenfolge.runde(7, saat: 9))
    }

    /// Über 1000 Seeds und die Runden 1 … 20 kommt jeder spielbare Modus genau einmal vor. Seit 26.11.2026 sind es
    /// Flug, Abwehr, Schwarm und die kurzen Spiele; Durchbruch, Duell und Gewölbe kommen im Spielfluss nie vor.
    @Test func jedeRundeEnthaeltJedenSpielbarenModusGenauEinmal() {
        #expect(PlingyModus.spielbar == [.flug, .abwehr, .schwarm, .turmwacht, .kartenzug])
        var fehler: [String] = []
        for saat in UInt64(1) ... 1000 {
            for runde in 1 ... 20 {
                let reihe = PlingyReihenfolge.runde(runde, saat: saat)
                if reihe.count != PlingyModus.spielbar.count || Set(reihe) != Set(PlingyModus.spielbar) {
                    fehler.append("Runde \(runde), Seed \(saat): \(reihe.map(\.rawValue))")
                }
            }
        }
        #expect(fehler.isEmpty, "\(fehler.count) Reihenfolgen falsch, erste: \(fehler.prefix(3))")
    }

    @Test func derLetzteModusIstNieDerErsteDerNaechstenRunde() {
        for saat in UInt64(1) ... 40 {
            for runde in 1 ... 12 {
                let jetzt = PlingyReihenfolge.runde(runde, saat: saat)
                let danach = PlingyReihenfolge.runde(runde + 1, saat: saat)
                #expect(jetzt.last != danach.first, "Runde \(runde) auf \(runde + 1), Seed \(saat)")
            }
        }
    }

    @Test func zweiRundenSindNichtImmerDieselbeReihenfolge() {
        let reihen = Set((1 ... 8).map { PlingyReihenfolge.runde($0, saat: 5).map(\.rawValue).joined() })
        #expect(reihen.count > 1, "Die Reihenfolge muss je Runde neu gemischt werden")
        let ueberSaaten = Set((UInt64(1) ... 20).map { PlingyReihenfolge.runde(1, saat: $0).map(\.rawValue).joined() })
        #expect(ueberSaaten.count > 1, "Der Seed muss die Reihenfolge bestimmen")
    }
}

@Suite struct PlingyKurveTests {
    @Test func steigtAnfangsUndFlachtDannAb() {
        let steigungen = (1 ... 9).map { PlingyKurve.parameter($0 + 1).modusStufe - PlingyKurve.parameter($0).modusStufe }
        #expect(steigungen.first ?? 0 > 0, "Die erste Stufe muss spürbar steigen")
        #expect(steigungen.last ?? 1 <= (steigungen.first ?? 1), "Spätere Stufen steigen nicht stärker")
    }

    @Test func istMonotonUndNieUeberDerObergrenze() {
        var vorher = PlingyKurve.parameter(1)
        for stufe in 2 ... 60 {
            let jetzt = PlingyKurve.parameter(stufe)
            #expect(jetzt.modusStufe >= vorher.modusStufe)
            #expect(jetzt.punkteFaktor >= vorher.punkteFaktor)
            #expect(jetzt.modusStufe <= PlingyKurve.obergrenze)
            vorher = jetzt
        }
    }

    @Test func istAbDerObergrenzeFlach() {
        let hart = PlingyKurve.parameter(20)
        for stufe in 20 ... 40 {
            #expect(PlingyKurve.parameter(stufe) == hart, "Ab Stufe 20 darf nichts mehr steigen")
        }
        #expect(hart.modusStufe == PlingyKurve.obergrenze)
        #expect(PlingyKurve.parameter(1).modusStufe == 1)
    }
}

@Suite struct PlingySterneTests {
    @Test func jederVorteilWirdNachObenTeurer() {
        for vorteil in PlingySterne.Vorteil.allCases {
            let kosten = (1 ... vorteil.hoechsteStufe).compactMap { PlingySterne.kosten(vorteil, stufe: $0) }
            #expect(kosten.count == vorteil.hoechsteStufe, "\(vorteil) muss kaufbar sein")
            for index in 1 ..< kosten.count {
                #expect(kosten[index] > kosten[index - 1], "\(vorteil) muss nach oben teurer werden")
            }
            #expect(PlingySterne.kosten(vorteil, stufe: vorteil.hoechsteStufe + 1) == nil,
                    "\(vorteil) darf über die Höchststufe hinaus nichts kosten")
        }
    }

    @Test func ohneGuthabenKeinKaufUndSterneBleibenErhalten() {
        var sterne = PlingySterne()
        #expect(sterne.guthaben == 0)
        let ohneGuthaben = sterne.kaufe(.kartenAuswahl)
        #expect(ohneGuthaben == false)
        sterne.verdienen(2)
        #expect(sterne.guthaben == 2)
        let kosten = sterne.naechsteKosten(.kartenAuswahl) ?? 0
        let gekauft = sterne.kaufe(.kartenAuswahl)
        #expect(gekauft == (kosten <= 2))
    }

    @Test func vorteileWirkenUndSindGedeckelt() {
        var sterne = PlingySterne(verdient: 10_000, ausgegeben: 0, stufen: [:])
        let vorher = sterne.kartenAuswahl
        let auswahlGekauft = sterne.kaufe(.kartenAuswahl)
        #expect(auswahlGekauft)
        #expect(sterne.kartenAuswahl == vorher + 1)
        #expect(sterne.perkNeuwurf == false)
        let neuwurfGekauft = sterne.kaufe(.perkNeuwurf)
        #expect(neuwurfGekauft)
        #expect(sterne.perkNeuwurf)

        // Über die Höchststufe hinaus kauft niemand mehr, auch mit Guthaben.
        var voll = PlingySterne(verdient: 1_000_000, ausgegeben: 0, stufen: [:])
        while voll.kaufe(.startLeben) {}
        #expect(voll.stufe(.startLeben) == PlingySterne.Vorteil.startLeben.kaufbareStufe)
        #expect(voll.naechsteKosten(.startLeben) == nil)
    }

    @Test func dieSummeZaehltJedeGekaufteStufe() {
        #expect(PlingySterne.summe([.startLeben: 3]) == 5 + 10 + 15)
        #expect(PlingySterne.summe([.kartenAuswahl: 2]) == 3 + 6)
        #expect(PlingySterne.summe([:]) == 0)
        var sterne = PlingySterne()
        sterne.verdienen(30)
        let kauf1 = sterne.kaufe(.startLeben)
        let kauf2 = sterne.kaufe(.startLeben)
        let kauf3 = sterne.kaufe(.startLeben)
        // Startleben enden an der Lebensgrenze des Durchlaufs (#25): die dritte Stufe ist nicht mehr zu kaufen.
        #expect(kauf1 && kauf2 && !kauf3)
        #expect(sterne.ausgegeben == 5 + 10)
        #expect(sterne.istPlausibel)
    }

    @Test func ausgegebenPasstZuDenStufen() {
        var sterne = PlingySterne()
        sterne.verdienen(50)
        let startkarteGekauft = sterne.kaufe(.startkarte)
        #expect(startkarteGekauft)
        #expect(sterne.ausgegeben == PlingySterne.kosten(.startkarte, stufe: 1))
        #expect(sterne.istPlausibel)
        #expect(PlingySterne(verdient: 0, ausgegeben: 99, stufen: [:]).istPlausibel == false)
        #expect(PlingySterne(verdient: 5, ausgegeben: 999, stufen: [.kartenAuswahl: 9]).istPlausibel == false)
    }

    @Test func sterneUeberlebenDenNeustart() {
        let defaults = Testsuite.defaults("plingy-sterne")
        var sterne = PlingySterne()
        sterne.verdienen(6)
        let neuwurfGekauft = sterne.kaufe(.perkNeuwurf)
        #expect(neuwurfGekauft)
        sterne.speichern(defaults: defaults)
        let gelesen = PlingySterne.lesen(defaults)
        #expect(gelesen == sterne)
    }
}

@Suite struct PlingySpielstandTests {
    private func stand(_ punkte: Int, _ zeit: Int64, geraet: PlingySpielstand.Geraet,
                       kennung: UUID = UUID(), zustand: PlingySpielstand.Zustand = .pausiert) -> PlingySpielstand {
        PlingySpielstand(kennung: kennung, saat: 7, runde: 2, modus: .schwarm,
                         punkte: punkte, leben: 2, verdienteSterne: 3,
                         sterneStufen: [:], perks: [], deck: PlingyDuell.empfohlenesDeck(aus: PlingyDuell.Kartenart.alle),
                         waffen: [.stakkato], spiel: nil, schwarm: nil, duell: nil, gewoelbe: nil,
                         geraet: geraet, stand: zeit, zustand: zustand)
    }

    @Test func derNeuereStandGewinnt() {
        let alt = stand(10, 1_000, geraet: .mac)
        let neu = stand(40, 2_000, geraet: .iPhone)
        let ergebnis = try! #require(PlingySpielstand.zusammenfuehren(lokal: alt, fremd: neu))
        #expect(ergebnis.stand == neu)
        #expect(ergebnis.anderswoFortgesetzt, "Ein neuerer Stand eines anderen Geräts wurde anderswo fortgesetzt")
        #expect(PlingySpielstand.zusammenfuehren(lokal: neu, fremd: alt)?.stand == neu)
    }

    @Test func gleicherZeitstempelBehaeltDenLokalenStand() {
        let lokal = stand(10, 2_000, geraet: .mac)
        let fremd = stand(20, 2_000, geraet: .iPhone)
        let ergebnis = try! #require(PlingySpielstand.zusammenfuehren(lokal: lokal, fremd: fremd))
        #expect(ergebnis.stand == lokal)
        #expect(ergebnis.anderswoFortgesetzt == false)
    }

    @Test func einEigenerNeuererStandGiltNichtAlsAnderswo() {
        let alt = stand(10, 1_000, geraet: .mac)
        let neu = stand(20, 2_000, geraet: .mac)
        let ergebnis = try! #require(PlingySpielstand.zusammenfuehren(lokal: alt, fremd: neu))
        #expect(ergebnis.stand == neu)
        #expect(ergebnis.anderswoFortgesetzt == false)
    }

    @Test func manipulierteStaendeWerdenVerworfen() {
        var zuViel = stand(10, 1_000, geraet: .iPhone)
        zuViel.punkte = PlingySpielstand.punkteGrenze + 1
        #expect(zuViel.istPlausibel == false)
        #expect(PlingySpielstand.zusammenfuehren(lokal: nil, fremd: zuViel) == nil)

        var kaputt = stand(10, 1_000, geraet: .iPhone)
        kaputt.runde = 0
        #expect(kaputt.istPlausibel == false)

        var negativ = stand(10, 1_000, geraet: .iPhone)
        negativ.leben = -1
        #expect(negativ.istPlausibel == false)

        // Ein kaputter fremder Stand verdrängt den guten lokalen nicht.
        let gut = stand(5, 500, geraet: .mac)
        #expect(PlingySpielstand.zusammenfuehren(lokal: gut, fremd: zuViel)?.stand == gut)
    }

    @Test func derStandUeberlebtKodierenUndDekodieren() throws {
        var original = stand(12, 1_234, geraet: .mac)
        original.perks = [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 2)]
        original.waffen = [.stakkato, .streuschuss]
        let daten = try JSONEncoder().encode(original)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        #expect(geladen == original)

        let manipuliert = String(data: daten, encoding: .utf8)!
            .replacingOccurrences(of: "\"punkte\":12", with: "\"punkte\":999999999")
        let kaputt = try #require(manipuliert.data(using: .utf8))
        #expect(PlingySpielstand(spielstand: kaputt) == nil)
    }
}

/// Der Durchlauf als Ganzes: Reihenfolge, Erhalt der Durchlaufwerte, Pause und der Bot-Beleg für Runde 20.
@Suite struct PlingyDurchlaufTests {
    @Test func derDurchlaufBeginntMitDerSeedReihenfolge() {
        var lauf = PlingyDurchlauf(saat: 99)
        lauf.starten()
        #expect(lauf.modus == PlingyReihenfolge.runde(1, saat: 99).first)
        #expect(lauf.zustand == .laeuft)
        #expect(lauf.runde == 1)
    }

    @Test func perksWaffenUndDeckBleibenImDurchlauf() {
        var lauf = PlingyDurchlauf(saat: 3)
        lauf.starten()
        lauf.perks = [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 2)]
        lauf.waffen = [.stakkato, .streuschuss]
        lauf.aktuelleWaffe = .streuschuss
        lauf.staerkungen = [.schaden: 1]
        lauf.deck = Array(PlingyDuell.Kartenart.alle.prefix(8))

        lauf.reihenfolge = [.schwarm]
        lauf.index = 0
        lauf.modusStarten()
        // Schwarm 2.0 (Nutzerentscheidung 26.11.2026): Gaben gelten nur im laufenden Durchgang.
        #expect(lauf.schwarm?.stapel(.wucht) == 0, "Jeder Schwarm beginnt ohne Gaben")
        #expect(lauf.perks.isEmpty)

        lauf.reihenfolge = [.gewoelbe]
        lauf.index = 0
        lauf.modusStarten()
        #expect(lauf.gewoelbe?.waffen.contains(.streuschuss) == true)
        #expect(lauf.gewoelbe?.waffe == .streuschuss)
        #expect(lauf.gewoelbe?.staerke(.schaden) == 1)

        lauf.reihenfolge = [.duell]
        lauf.index = 0
        lauf.modusStarten()
        #expect(lauf.duell?.phase == .laeuft)
        #expect(lauf.duell?.spielerDeck == lauf.deck, "Das Deck bleibt im Durchlauf")
    }

    @Test func pausierenUndFortsetzenStelltDenStandWiederHer() {
        var lauf = PlingyDurchlauf(saat: 11)
        lauf.starten()
        for _ in 0 ..< 120 {
            lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        }
        let stand = lauf.pausieren()
        #expect(stand.istPlausibel)
        #expect(stand.zustand == .pausiert)

        var neu = PlingyDurchlauf(saat: 1)
        let fortgesetzt = neu.fortsetzen(stand)
        #expect(fortgesetzt)
        #expect(neu.runde == lauf.runde)
        #expect(neu.modus == lauf.modus)
        #expect(neu.punkte == lauf.punkte)
        #expect(neu.zustand == .laeuft)
    }

    @Test func einStandMitGekauftenStartlebenBleibtGueltig() {
        var lauf = PlingyDurchlauf(saat: 1,
                                   sterne: PlingySterne(verdient: 100, ausgegeben: 30, stufen: [.startLeben: 3]))
        lauf.starten()
        lauf.laborSpringe(zu: .flug)
        let stand = lauf.spielstand(geraet: .mac)
        // Drei gekaufte Stufen aus einer älteren Fassung heben den Start nur bis an die Lebensgrenze (#25).
        #expect(stand.spiel?.leben == PlingyDurchlauf.lebenGrenze, "Startleben aus den Sternen, gedeckelt")
        #expect(stand.istPlausibel, "Ein Stand mit gekauften Startleben darf nicht verworfen werden")

        lauf.laborSpringe(zu: .gewoelbe)
        let gewoelbe = lauf.spielstand(geraet: .mac)
        #expect(gewoelbe.gewoelbe?.maxLeben == PlingyDurchlauf.lebenGrenze)
        #expect(gewoelbe.istPlausibel)
    }

    @Test func dieGewoelbeEingabeWirdInRaumkoordinatenUmgerechnet() {
        var lauf = PlingyDurchlauf(saat: 4)
        lauf.starten()
        lauf.laborSpringe(zu: .gewoelbe)
        // Feldkoordinate 100 (rechter Rand) entspricht im 120 breiten Raum x = 120.
        for _ in 0 ..< 120 {
            lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 100, zielY: 180))
        }
        #expect((lauf.gewoelbe?.spieler.x ?? 0) > 105,
                "Ohne Umrechnung bliebe der Spieler bei 100 stehen")
    }

    @Test func dieStartkarteKommtAuchAlsDoppelInsDeck() {
        var lauf = PlingyDurchlauf(saat: 5,
                                   sterne: PlingySterne(verdient: 100, ausgegeben: 6, stufen: [.startkarte: 1]))
        lauf.starten()
        lauf.deck = Array(PlingyDuell.Kartenart.alle.prefix(8))
        lauf.laborSpringe(zu: .duell)
        let funken = lauf.duell?.spielerDeck.filter { $0 == .funke }.count ?? 0
        #expect(funken >= 2, "Die Startkarte darf auch als Doppel dazukommen")
        #expect(lauf.duell?.spielerDeck.count == 9)
    }

    @Test func dasGekaufteStartlebenBleibtBeiEinerLebensStaerkungErhalten() {
        var lauf = PlingyDurchlauf(saat: 1,
                                   sterne: PlingySterne(verdient: 100, ausgegeben: 5, stufen: [.startLeben: 1]))
        lauf.starten()
        lauf.laborSpringe(zu: .gewoelbe)
        #expect(lauf.gewoelbe?.leben == PlingyDurchlauf.lebenStart + 1)
        #expect(lauf.gewoelbe?.maxLeben == PlingyDurchlauf.lebenGrenze)
        lauf.laborGewoelbeStaerkung(.leben)
        // An der Lebensgrenze (#25) hebt die Stärkung nichts mehr, und seit X1 heilt sie auch nicht (Konzept B.2).
        #expect(lauf.gewoelbe?.maxLeben == PlingyDurchlauf.lebenGrenze)
        #expect(lauf.gewoelbe?.leben == PlingyDurchlauf.lebenStart + 1,
                "Eine Lebens-Stärkung darf das gekaufte Startleben nicht verdrängen")
        #expect(lauf.gewoelbe?.istPlausibel == true)
    }

    @Test func einFremderNeuererStandWirdAlsAnderswoFortgesetztErkannt() {
        var lauf = PlingyDurchlauf(saat: 5)
        lauf.starten()
        let lokal = lauf.spielstand(geraet: .iPhone, jetzt: Date(timeIntervalSince1970: 1_000))
        var fremd = lokal
        fremd.geraet = .mac
        fremd.stand = lokal.stand + 60_000
        fremd.kennung = UUID()
        let ergebnis = try! #require(PlingySpielstand.zusammenfuehren(lokal: lokal, fremd: fremd))
        #expect(ergebnis.anderswoFortgesetzt)
        lauf.alsAnderswoFortgesetztUebernehmen(ergebnis.stand)
        #expect(lauf.zustand == .pausiert)
        #expect(lauf.spiel == nil, "Der lokale Lauf wird nicht weitergespielt")
    }

    /// Review P2: der lokale Lauf, den ein fremder Stand ersetzt, liefert vorher Punkte und Sterne für Bestwert und
    /// Gerätekonto ab, statt sie mit dem Lauf zu verlieren.
    @Test func dieUebernahmeEinesFremdenStandsRechnetDenEigenenLaufAb() {
        var lauf = PlingyDurchlauf(saat: 5, sterne: PlingySterne(verdient: 9, ausgegeben: 0, stufen: [:]))
        lauf.starten()
        lauf.punkte = 4_321
        var fremd = lauf.spielstand(geraet: .mac, jetzt: Date(timeIntervalSince1970: 2_000))
        fremd.kennung = UUID()
        fremd.punkte = 10
        fremd.verdienteSterne = 2
        let abrechnung = lauf.alsAnderswoFortgesetztUebernehmen(fremd)
        #expect(abrechnung.punkte == 4_321, "Die eigenen Punkte gehen in den Bestwert")
        #expect(abrechnung.sterne.verdient == 9, "Die eigenen Sterne gehen in das Gerätekonto")
        #expect(lauf.punkte == 10)
    }

    /// Review P3: ein Kauf in der Pause steht nur im Gerätekonto. Beim Fortsetzen kommt er in den Lauf und damit auch
    /// in den nächsten Stand; ohne ihn hielte das andere Gerät die Sterne für unverbraucht.
    @Test func einKaufInDerPauseKommtInDenFortgesetztenLaufUndDenNaechstenStand() {
        var lauf = PlingyDurchlauf(saat: 3, sterne: PlingySterne(verdient: 100, ausgegeben: 0, stufen: [:]))
        lauf.starten()
        let pause = lauf.pausieren(geraet: .mac)
        var konto = PlingySterne(verdient: 100, ausgegeben: 0, stufen: [:])
        let gekauft = konto.kaufe(.startLeben)
        #expect(gekauft)

        var ohne = PlingyDurchlauf(saat: 1)
        ohne.fortsetzen(pause)
        #expect(ohne.sterne.stufe(.startLeben) == 0, "Der Stand allein kennt den Kauf nicht")

        var weiter = PlingyDurchlauf(saat: 1)
        let fortgesetzt = weiter.fortsetzen(pause, sterne: konto)
        #expect(fortgesetzt)
        #expect(weiter.sterne.stufe(.startLeben) == 1)
        #expect(weiter.sterne.guthaben == konto.guthaben)
        let naechster = weiter.spielstand(geraet: .mac)
        #expect(naechster.sterneStufen[.startLeben] == 1, "Der nächste Stand trägt den Kauf")
        #expect(naechster.istPlausibel)
    }

    /// Ein Modus der Bestandssimulation gilt als geschafft, wenn der Bot ihn ohne Lebensverlust zu Ende bringt.
    private func bestandGeschafft(_ modus: PlingySpiel.Modus, saat: UInt64, stufe: Int) -> Bool {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        spiel.springe(zu: modus, punkte: 0, stufe: stufe)
        var schritte = 0
        while schritte < 60 * 300 {
            schritte += 1
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.eingabe(fuer: spiel))
            if spiel.wechsel != nil { return true }
            if spiel.zustand == .vorbei { return false }
        }
        return false
    }

    @Test(.timeLimit(.minutes(3)))
    func runde20IstMitDemBotSchaffbar() {
        let kurve = PlingyKurve.parameter(PlingyDurchlauf.schaffbareRunde)
        #expect(kurve.modusStufe == PlingyKurve.obergrenze,
                "Runde 20 muss auf der gedeckelten Stufe stehen")
        let saat: UInt64 = 2026
        let bestandsStufe = min(6, kurve.modusStufe)
        let duellStufe = min(3, kurve.modusStufe)

        // Die drei neuen Modi bei den Parametern der Runde 20.
        var schwarm = PlingySchwarm(saat: saat, stufe: kurve.modusStufe)
        schwarm.starten()
        #expect(PlingySchwarm.Bot.spiele(&schwarm) == .gewonnen, "Schwarm muss auf Runde 20 schaffbar sein")

        #expect(PlingyDuellBot.spiele(saat: saat, stufe: duellStufe).ergebnis == .sieg,
                "Duell muss auf Runde 20 schaffbar sein")

        var gewoelbe = PlingyGewoelbe(saat: saat, stufe: kurve.modusStufe)
        gewoelbe.starten()
        #expect(PlingyGewoelbeBot.spiele(&gewoelbe) == .gewonnen, "Gewölbe muss auf Runde 20 schaffbar sein")

        // Die Bestandsmodi bei der gedeckelten Stufe.
        for modus in PlingyModus.bestand.compactMap(\.bestandsModus) {
            #expect(bestandGeschafft(modus, saat: saat, stufe: bestandsStufe),
                    "\(modus.rawValue) muss auf Runde 20 schaffbar sein")
        }
    }

    @Test(.timeLimit(.minutes(3)))
    func eineRundeLaeuftDurchAlleSechsModi() {
        var lauf = PlingyDurchlauf(saat: 2026)
        lauf.starten()
        var schritte = 0
        while lauf.rundenFertig < 1, schritte < 200_000 {
            schritte += 1
            // Turmwacht und Kartenzug brauchen Entscheidungen; ihr Bot trifft sie und lässt sonst die Zeit laufen.
            if lauf.modus == .turmwacht || lauf.modus == .kartenzug, lauf.zustand == .laeuft {
                PlingyRundeBot.schritt(&lauf)
                continue
            }
            if lauf.modus == .duell { lauf.duellBotZug() }
            if lauf.modus == .schwarm, let s = lauf.schwarm, s.zustand == .aufstieg {
                _ = lauf.schwarmPerkWaehlen(PlingyRundeBot.bestePerkWahl(s.wahl))
            }
            // Nach dem sechsten Modus steht die Rundenbilanz; erst die Wahl dort führt in die nächste Runde.
            if lauf.zustand == .bilanz { PlingyRundeBot.bilanz(&lauf) }
            lauf.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.eingabe(fuer: lauf))
        }
        #expect(lauf.verlauf.count == PlingyModus.spielbar.count,
                "Eine Runde muss alle sechs Modi durchlaufen: \(lauf.verlauf.map(\.modus.rawValue))")
        #expect(Set(lauf.verlauf.map(\.modus)) == Set(PlingyModus.spielbar))
    }
}

/// Der eine Moduswechsel für alle sechs Modi: der Weg aus „Plingy Excitement“ (Kamera, Mitte, Kreuzblende, Effekte),
/// getragen vom Durchlauf statt vom einzelnen Bestandsspiel.
@Suite struct PlingyDurchlaufWechselTests {
    /// Flug eine Signalstufe vor der Schwelle; die Laborreihenfolge setzt die Abwehr dahinter.
    private func flugKurzVorDemWechsel() -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 7)
        lauf.starten()
        lauf.laborSpringe(zu: .flug)
        _ = lauf.nimmEreignisse()
        lauf.laborSpiel { $0.labKurzVorDemWechsel() }
        var schritte = 0
        while lauf.wechsel == nil, schritte < 120 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        return lauf
    }

    @Test func derBestandsschnittWirdZumWechselDesDurchlaufs() throws {
        var lauf = flugKurzVorDemWechsel()
        let wechsel = try #require(lauf.wechsel, "Die Flug-Schwelle beginnt den Wechsel")
        #expect(wechsel.von == .flug)
        #expect(wechsel.ziel == .abwehr)
        #expect(lauf.zustand == .wechsel)
        #expect(lauf.spiel?.wechsel == nil, "Das Bestandsspiel führt keinen eigenen Schnitt mehr")
        #expect(lauf.modus == .flug, "Bis zur Mitte bleibt der alte Modus stehen")
        #expect(lauf.modusName == PlingyModus.abwehr.name, "Das HUD nennt schon das Ziel")
        let ereignisse = lauf.nimmEreignisse()
        #expect(ereignisse.filter { $0 == .modusWechsel }.count == 1, "Genau ein Wechselereignis: \(ereignisse)")
        #expect(lauf.effekte.funkenregen > 0, "Der Wechsel bringt seinen Funkenregen mit")
        #expect(lauf.verlauf.last?.modus == .flug)
        #expect(lauf.verlauf.last?.gewonnen == true)
    }

    @Test func dieKameraBlendetOhneSprungUndSchaltetInDerMitteUm() {
        var lauf = flugKurzVorDemWechsel()
        let start = PlingyModus.flug.blick
        let ziel = PlingyModus.abwehr.blick
        var vorher = lauf.blick
        var groessterSprung = 0.0
        var umgeschaltetBei: Double?
        var schritte = 0
        while lauf.wechsel != nil, schritte < 400 {
            let fortschritt = lauf.wechsel?.fortschritt ?? 0
            lauf.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(tipp: true, zielX: 0))
            groessterSprung = max(groessterSprung, abs(lauf.blick.winkel - vorher.winkel),
                                  abs(lauf.blick.skala - vorher.skala) * 100)
            vorher = lauf.blick
            if umgeschaltetBei == nil, lauf.modus == .abwehr { umgeschaltetBei = fortschritt }
            schritte += 1
        }
        #expect(abs(start.winkel - ziel.winkel) > 1, "Flug und Abwehr haben verschiedene Kameras")
        #expect(groessterSprung < 0.2, "Die Kamera springt um \(groessterSprung)")
        #expect(lauf.blick == ziel, "Nach dem Wechsel steht die Kamera der Abwehr")
        #expect((umgeschaltetBei ?? 0) >= 0.49 && (umgeschaltetBei ?? 1) <= 0.52,
                "Der Zielmodus entsteht in der Mitte, nicht bei \(umgeschaltetBei ?? -1)")
        #expect(lauf.zustand == .laeuft)
        #expect(lauf.spiel?.modus == .abwehr)
        #expect(lauf.spiel?.abwehr.x == 50, "Während des Wechsels ist die Eingabe gesperrt")
        let dauer = Double(schritte) * PlingySpiel.festerSchritt
        #expect(abs(dauer - PlingyDurchlauf.wechselDauer) < 0.02, "Der Wechsel dauert \(dauer) s")
    }

    @Test func einWechselZwischenNeuenModiNutztDenselbenWeg() throws {
        var lauf = PlingyDurchlauf(saat: 12)
        lauf.starten()
        lauf.laborSpringe(zu: .schwarm)
        lauf.laborModusAbschliessen()
        let wechsel = try #require(lauf.wechsel)
        #expect(wechsel.von == .schwarm)
        #expect(lauf.schwarm != nil, "Das alte Bild bleibt bis zur Mitte stehen")
        #expect(lauf.effekte.funkenregen > 0)
        // Ein Duell-Knopf im Wechsel ändert nichts.
        let gestartet = lauf.duellStarten()
        #expect(!gestartet)
        var schritte = 0
        while lauf.wechsel != nil, schritte < 400 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        #expect(lauf.modus == wechsel.ziel)
        #expect(lauf.schwarm == nil || wechsel.ziel == .schwarm)
        #expect(lauf.blick == wechsel.ziel.blick)
        #expect(lauf.effektZeit > 1, "Die Effektuhr lief durch den Wechsel weiter")
    }

    @Test func dieVorschauZeigtDenZielmodusSchonVorDerMitte() throws {
        // The camera move draws the new board from its first frame: the preview is exactly what the run builds at
        // the midpoint, so the board does not change when the run switches.
        var lauf = PlingyDurchlauf(saat: 12)
        lauf.starten()
        lauf.laborSpringe(zu: .schwarm)
        lauf.laborModusAbschliessen()
        let vorschau = try #require(lauf.wechselVorschau())
        let wechsel = try #require(lauf.wechsel)
        #expect(vorschau.modus == wechsel.ziel && vorschau.wechsel == nil)
        var schritte = 0
        while lauf.wechsel?.umgeschaltet == false, schritte < 400 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        #expect(lauf.wechselVorschau() == nil, "Nach der Mitte ist der Lauf selbst das neue Brett")
        #expect(lauf.modus == vorschau.modus)
        #expect(lauf.spiel == vorschau.spiel && lauf.schwarm == vorschau.schwarm)
        #expect(lauf.duell == vorschau.duell && lauf.gewoelbe == vorschau.gewoelbe)
    }

    @Test func dieKamerafahrtBeginntUndEndetInRuheOhneSprung() {
        typealias U = PlingySpiel.Uebergang
        let start = U.kamera(0), ende = U.kamera(1)
        #expect(start.alt == .ruhe && start.boden == 0)
        #expect(abs(ende.neu.neigung) < 1e-9 && abs(ende.neu.skala - 1) < 1e-9 && abs(ende.neu.versatz) < 1e-9)
        #expect(abs(ende.neu.rolle) < 1e-9 && ende.boden < 1e-9)
        // At 120 frames per second no value jumps: the largest step per frame stays small everywhere.
        let schritt = 1.0 / (120 * PlingyDurchlauf.wechselDauer)
        var vorher = start
        for i in 1 ... Int((1 / schritt).rounded()) {
            let jetzt = U.kamera(Double(i) * schritt)
            for (a, b) in [(vorher.alt, jetzt.alt), (vorher.neu, jetzt.neu)] {
                #expect(abs(a.neigung - b.neigung) < 1.5 && abs(a.rolle - b.rolle) < 0.2)
                #expect(abs(a.skala - b.skala) < 0.012 && abs(a.versatz - b.versatz) < 0.02)
            }
            vorher = jetzt
        }
        // Real perspective: in the middle both boards lie tilted, the old one has left upwards before the new one
        // stands at rest.
        let mitte = U.kamera(0.5)
        #expect(mitte.alt.neigung > 40 && mitte.neu.neigung > 40 && mitte.boden > 0.99)
        #expect(U.kamera(0.8).alt.versatz < -0.55)
    }

    @Test func dieRundeWechseltErstInDerMitteDesLetztenWechsels() throws {
        var lauf = PlingyDurchlauf(saat: 2026)
        lauf.starten()
        lauf.index = lauf.reihenfolge.count - 1
        lauf.modusStarten()
        lauf.laborModusAbschliessen()
        // Nach dem letzten Modus steht erst die Rundenbilanz (Konzept D.2); der Wechsel beginnt, wenn sie schließt.
        #expect(lauf.zustand == .bilanz && lauf.wechsel == nil)
        lauf.laborBilanzSchliessen()
        let wechsel = try #require(lauf.wechsel)
        #expect(wechsel.zielRunde == 2)
        #expect(wechsel.ziel == PlingyReihenfolge.runde(2, saat: 2026).first)
        #expect(lauf.runde == 1, "Bis zur Mitte bleibt Runde 1 stehen")
        var schritte = 0
        while lauf.wechsel != nil, schritte < 400 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        #expect(lauf.runde == 2)
        #expect(lauf.rundenFertig == 1)
        #expect(lauf.reihenfolge == PlingyReihenfolge.runde(2, saat: 2026))
        #expect(lauf.index == 0)
    }

    @Test func einStandAusDemWechselNenntDasZielUndRechnetNichtDoppelt() throws {
        var lauf = flugKurzVorDemWechsel()
        let wechsel = try #require(lauf.wechsel)
        let punkte = lauf.punkte
        let stand = lauf.pausieren(geraet: .iPhone)
        #expect(stand.modus == wechsel.ziel, "Der Stand nennt den Zielmodus")
        #expect(stand.spiel == nil && stand.schwarm == nil && stand.duell == nil && stand.gewoelbe == nil)
        #expect(stand.istPlausibel)
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))

        var mac = PlingyDurchlauf(saat: 1)
        let fortgesetzt = mac.fortsetzen(geladen)
        #expect(fortgesetzt)
        #expect(mac.modus == .abwehr)
        #expect(mac.spiel?.modus == .abwehr, "Der Zielmodus wird frisch aufgebaut")
        #expect(mac.punkte == punkte, "Der fertige Flug wird nicht ein zweites Mal abgerechnet")
        #expect(mac.wechsel == nil)
        #expect(mac.zustand == .laeuft)
    }

    @Test func einDurchbruchStandMitExcitementFeldernUeberstehtDenSync() throws {
        var lauf = PlingyDurchlauf(saat: 31)
        lauf.starten()
        lauf.laborSpringe(zu: .durchbruch)
        lauf.laborSpiel { $0.labDurchbruchZiegel() }
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50)) }
        let stand = lauf.spielstand(geraet: .mac)
        let laufend = try #require(stand.spiel)
        #expect(laufend.durchbruch.ziegel.contains { $0.art == .hart }, "Harte Ziegel reisen mit")
        let standDaten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: standDaten))
        #expect(geladen.spiel == stand.spiel, "Bälle, Ziegel-IDs, Power-ups und Effekte überstehen JSON")

        var manipuliert = laufend
        manipuliert.durchbruch.baelle = Array(repeating: laufend.durchbruch.baelle[0], count: 500)
        var falsch = stand
        falsch.spiel = manipuliert
        #expect(!falsch.istPlausibel, "500 Bälle sind kein echter Stand")
        let falscheDaten = try #require(falsch.daten)
        #expect(PlingySpielstand(spielstand: falscheDaten) == nil)
    }

    @Test func gewoelbeUebernimmtWerteOhneDasStartlebenDoppeltZuZaehlen() {
        var gewoelbe = PlingyGewoelbe(saat: 3, stufe: 1)
        gewoelbe.starten()
        gewoelbe.setzeStartLebenBonus(3)
        #expect(gewoelbe.maxLeben == PlingyGewoelbe.lebenStart + 3)
        gewoelbe.uebernimm(gewoelbe.durchlaufwerte)
        #expect(gewoelbe.maxLeben == PlingyGewoelbe.lebenStart + 3,
                "Ein zweites Übernehmen darf das gekaufte Startleben nicht verdoppeln")
        #expect(gewoelbe.istPlausibel)
    }
}
