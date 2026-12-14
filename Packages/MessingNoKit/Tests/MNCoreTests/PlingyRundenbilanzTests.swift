import Foundation
import Testing
@testable import MNCore

/// X1 (Konzept D.2 Nr. 2 bis 4, B.3): Rundenbilanz, Rundengaben, Sturmrunde, die zwei neuen Sterne-Vorteile und die
/// Punkteskala, dazu die Herzmarke des Duells (B.2).
@Suite struct PlingyRundenbilanzTests {
    private func gestartet(saat: UInt64 = 31, runde: Int = 1, sterne: PlingySterne = PlingySterne()) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: saat, sterne: sterne)
        lauf.starten(ab: runde)
        _ = lauf.nimmEreignisse()
        return lauf
    }

    /// Schließt die Modi der Runde als geschafft ab, bis die Bilanz offen ist.
    private func bisZurBilanz(_ lauf: inout PlingyDurchlauf) {
        var schritte = 0
        while lauf.zustand != .bilanz, schritte < 5_000 {
            schritte += 1
            if lauf.zustand == .laeuft, lauf.wechsel == nil {
                lauf.laborModusAbschliessen()
            } else {
                lauf.schritt(dt: 1.0 / 60)
            }
        }
    }

    private func wechselAuslaufen(_ lauf: inout PlingyDurchlauf) {
        var schritte = 0
        while lauf.wechsel != nil, schritte < 1_000 {
            schritte += 1
            lauf.schritt(dt: 1.0 / 60)
        }
    }

    /// Das Schild, mit dem der laufende Modus begonnen hat.
    private func schild(_ lauf: PlingyDurchlauf) -> Bool {
        switch lauf.modus {
        case .flug: lauf.spiel?.flug.schild ?? false
        case .abwehr: lauf.spiel?.abwehr.hilfen.schild ?? false
        case .durchbruch: lauf.spiel?.durchbruch.fangnetz ?? false
        case .schwarm: lauf.schwarm?.spieler.schild ?? false
        case .gewoelbe: (lauf.gewoelbe?.schilde ?? 0) > 0
        case .duell: lauf.duell?.heldSchild ?? false
        case .turmwacht: lauf.turmwacht?.schild ?? false
        case .kartenzug: lauf.kartenzug?.schild ?? false
        }
    }

    /// Ein echter Fehler im Durchbruch: der Ball geht am Schläger vorbei.
    private func verliereEinLeben(_ lauf: inout PlingyDurchlauf, springen: Bool = true) {
        if springen { lauf.laborSpringe(zu: .durchbruch) }
        lauf.laborSpiel {
            $0.durchbruch.x = 10
            $0.durchbruch.ballX = 80
            $0.durchbruch.ballY = PlingySpiel.feldHoehe - 2
            $0.durchbruch.ballVX = 0
            $0.durchbruch.ballVY = 62
        }
        // Der Verlust kostet ein Leben oder, mit „Reserve“, einen Herz-Splitter.
        let vorher = [lauf.leben, lauf.herzSplitter]
        var schritte = 0
        while [lauf.leben, lauf.herzSplitter] == vorher, schritte < 30 {
            schritte += 1
            lauf.schritt(dt: 1.0 / 30)
        }
    }

    /// Ein echter Fehler im Flug: Plingy fliegt gegen eine Säule. Für Bilanztests, die den Stand fortsetzen: der
    /// Flug ist im Spielfluss, die Reihenfolge der Runde bleibt also dieselbe.
    private func verliereEinLebenImFlug(_ lauf: inout PlingyDurchlauf) {
        lauf.laborSpringe(zu: .flug)
        lauf.laborSpiel {
            $0.flug.saeulen = [PlingySpiel.Saeule(x: 18, lueckeMitte: 90, luecke: 40, breite: 16,
                                                  funke: false, funkeGenommen: false, passiert: false)]
            $0.flug.hoehe = 40
        }
        let vorher = [lauf.leben, lauf.herzSplitter]
        var schritte = 0
        while [lauf.leben, lauf.herzSplitter] == vorher, schritte < 30 {
            schritte += 1
            lauf.schritt(dt: 1.0 / 30)
        }
    }

    // MARK: Bilanz

    @Test func nachDemLetztenModusStehtDieBilanzUndHaeltDenDurchlaufAn() throws {
        var lauf = gestartet()
        verliereEinLebenImFlug(&lauf)
        bisZurBilanz(&lauf)
        let bilanz = try #require(lauf.bilanz)
        #expect(lauf.zustand == .bilanz && lauf.wechsel == nil && lauf.runde == 1)
        #expect(bilanz.runde == 1)
        #expect(bilanz.zeilen.map(\.modus) == lauf.reihenfolge, "Eine Zeile je Modus, in der Reihenfolge der Runde")
        #expect(bilanz.punkte == lauf.verlauf.reduce(0) { $0 + $1.punkte })
        #expect(bilanz.verloren == 1 && bilanz.perfekteModi == lauf.reihenfolge.count - 1)
        #expect(bilanz.zeilen.first { $0.modus == .flug }?.verloren == 1)
        #expect(bilanz.bonus == .splitter(1), "Eine Runde mit Verlust bringt einen Herz-Splitter")
        #expect(bilanz.angebot.count == PlingyRundengabe.angebotGroesse && Set(bilanz.angebot).count == 3)
        #expect(!bilanz.sturmFolgt)
        // Solange die Bilanz offen ist, läuft nur das Bild weiter.
        for _ in 0 ..< 600 { lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true)) }
        #expect(lauf.zustand == .bilanz && lauf.runde == 1 && lauf.herzSplitter == 0)
    }

    @Test func eineGewaehlteRundengabeSchliesstDieBilanzUndZahltDenBonusAus() throws {
        var lauf = gestartet()
        bisZurBilanz(&lauf)
        let bilanz = try #require(lauf.bilanz)
        #expect(bilanz.bonus == .leben, "Eine perfekte Runde bringt ein Leben")
        let falscheWahl = lauf.rundengabeWaehlen(7)
        let ohneWahlWeiter = lauf.bilanzWeiter()
        #expect(!falscheWahl && !ohneWahlWeiter, "Ohne gültige Wahl bleibt die Bilanz offen")
        #expect(lauf.zustand == .bilanz)
        let gewaehlt = lauf.rundengabeWaehlen(1)
        #expect(gewaehlt)
        #expect(lauf.rundengaben == [bilanz.angebot[1]] && lauf.bilanz == nil)
        #expect(lauf.zustand == .wechsel && lauf.wechsel?.zielRunde == 2)
        #expect(lauf.leben == PlingyDurchlauf.lebenStart + 1, "Der Bonus kommt mit dem Schließen")
        wechselAuslaufen(&lauf)
        #expect(lauf.runde == 2 && lauf.zustand == .laeuft)
    }

    @Test func dasAngebotNenntNurFehlendeGabenUndEndetNachVier() throws {
        var lauf = gestartet()
        var gewaehlt: [PlingyRundengabe] = []
        for runde in 1 ... 4 {
            bisZurBilanz(&lauf)
            let bilanz = try #require(lauf.bilanz)
            #expect(bilanz.angebot.count == min(3, 4 - gewaehlt.count), "Runde \(runde)")
            #expect(bilanz.angebot.allSatisfy { !gewaehlt.contains($0) }, "Keine Gabe zweimal")
            gewaehlt.append(bilanz.angebot[0])
            let genommen = lauf.rundengabeWaehlen(0)
            #expect(genommen)
            wechselAuslaufen(&lauf)
        }
        #expect(Set(lauf.rundengaben) == Set(PlingyRundengabe.allCases))
        bisZurBilanz(&lauf)
        #expect(lauf.bilanz?.angebot.isEmpty == true, "Mit vier Gaben gibt es nichts mehr zu wählen")
        let nochEineWahl = lauf.rundengabeWaehlen(0)
        let weiter = lauf.bilanzWeiter()
        #expect(!nochEineWahl && weiter)
        #expect(lauf.rundengaben.count == PlingyRundengabe.hoechstens && lauf.zustand == .wechsel)
    }

    @Test func derBotNimmtImmerEineGabeUndKommtDurchDieBilanz() {
        var lauf = gestartet()
        bisZurBilanz(&lauf)
        PlingyRundeBot.bilanz(&lauf)
        #expect(lauf.rundengaben.count == 1 && lauf.zustand == .wechsel)
    }

    // MARK: Rundengaben

    @Test(arguments: PlingyModus.spielbar)
    func starkerStartGibtJedemModusEinSchild(_ modus: PlingyModus) {
        var lauf = gestartet()
        lauf.laborSpringe(zu: modus)
        #expect(!schild(lauf), "Ohne Gabe beginnt \(modus) ohne Schild")
        lauf.laborRundengaben([.starkerStart])
        lauf.laborSpringe(zu: modus)
        #expect(schild(lauf), "Mit „Starker Start“ beginnt \(modus) mit Schild")
    }

    @Test func dasSchildDesDuellsFaengtDenErstenTrefferAb() throws {
        var lauf = gestartet()
        lauf.laborRundengaben([.starkerStart])
        lauf.laborSpringe(zu: .duell)
        let start = try #require(lauf.duell).spielerLeben
        lauf.duell?.treffe(.held, schaden: 4, seite: .spieler)
        #expect(lauf.duell?.spielerLeben == start && lauf.duell?.heldSchild == nil)
        lauf.duell?.treffe(.held, schaden: 4, seite: .spieler)
        #expect(lauf.duell?.spielerLeben == start - 4)
    }

    @Test func sammlerUndItemGlueckHebenDieItemChance() {
        var lauf = gestartet(sterne: PlingySterne(verdient: 100, stufen: [.itemGlueck: 2]))
        lauf.laborSpringe(zu: .flug)
        #expect(abs((lauf.spiel?.flug.itemFaktor ?? 0) - 1.2) < 1e-9, "Item-Glück: +10 % je Stufe")
        lauf.laborRundengaben([.sammler])
        for modus in [PlingyModus.flug, .abwehr, .durchbruch] {
            lauf.laborSpringe(zu: modus)
            #expect(abs((lauf.spiel?.rundenwerte?.itemFaktor ?? 0) - 1.5) < 1e-9, "\(modus): 1,25 × 1,2")
        }
        #expect(abs((lauf.spiel?.durchbruch.zusatzItemChance ?? 0) - 0.5 / 9) < 1e-9)
        lauf.laborSpringe(zu: .abwehr)
        #expect(abs((lauf.spiel?.abwehr.itemFaktor ?? 0) - 1.5) < 1e-9)
        lauf.laborSpringe(zu: .schwarm)
        #expect(abs((lauf.schwarm?.itemFaktor ?? 0) - 1.5) < 1e-9)
        // Der Wurf selbst: mit Faktor fallen aus denselben Würfen mehr Items.
        var ohne = PlingyZufall(saat: 5)
        var mit = PlingyZufall(saat: 5)
        let wuerfe = 4_000
        let grund = (0 ..< wuerfe).count { _ in FlugItem.wurf(stufe: 6, faktor: 1, zufall: &ohne) != nil }
        let mehr = (0 ..< wuerfe).count { _ in FlugItem.wurf(stufe: 6, faktor: 1.5, zufall: &mit) != nil }
        #expect(Double(mehr) > Double(grund) * 1.3 && Double(mehr) < Double(grund) * 1.7,
                "Faktor 1,5: \(grund) → \(mehr) Items in \(wuerfe) Würfen")
    }

    @Test func zaehlerLaesstKombosUndKettenBeiMalZweiBeginnen() {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .flug)
        #expect(lauf.spiel?.flug.funkenkette == 0)
        lauf.laborRundengaben([.zaehler])
        lauf.laborSpringe(zu: .flug)
        #expect(lauf.spiel?.flug.funkenkette == 3, "Die Funkenkette beginnt bei drei")
        lauf.laborSpringe(zu: .abwehr)
        #expect(lauf.spiel?.abwehr.hilfen.serieAktiv == true
            && lauf.spiel?.abwehr.hilfen.serie == PlingySpiel.Abwehr.serieAb, "Die Serie zählt von Beginn doppelt")
        lauf.laborSpiel { $0.abwehr.serieReissen() }
        #expect(lauf.spiel?.abwehr.hilfen.serieAktiv == true, "Auch nach einem Riss fällt sie nur auf ×2")
        lauf.laborSpringe(zu: .durchbruch)
        #expect(lauf.spiel?.durchbruch.kombo == PlingySpiel.Durchbruch.komboStufe)
    }

    @Test func reserveZahltEinmalJeRundeMitEinemSplitterStattEinemLeben() {
        var lauf = gestartet()
        lauf.laborRundengaben([.reserve])
        // Ohne Splitter trägt die Reserve nichts.
        verliereEinLeben(&lauf)
        #expect(lauf.leben == PlingyDurchlauf.lebenStart - 1 && lauf.herzSplitter == 0)
        lauf.laborSetzeLeben(3, splitter: 2)
        verliereEinLeben(&lauf)
        #expect(lauf.leben == 3, "Der Treffer kostet kein Leben")
        #expect(lauf.herzSplitter == 1, "Er kostet einen Herz-Splitter")
        #expect(!lauf.rundeOhneVerlust, "Die Runde ist trotzdem nicht mehr perfekt")
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.reserve")
        verliereEinLeben(&lauf)
        #expect(lauf.leben == 2 && lauf.herzSplitter == 1, "In derselben Runde wirkt sie kein zweites Mal")
        // Die nächste Runde lädt sie wieder.
        bisZurBilanz(&lauf)
        lauf.laborBilanzSchliessen()
        wechselAuslaufen(&lauf)
        let leben = lauf.leben
        let splitter = lauf.herzSplitter
        #expect(splitter > 0)
        verliereEinLeben(&lauf)
        #expect(lauf.leben == leben && lauf.herzSplitter == splitter - 1)
    }

    @Test func dieReserveFolgtDenSplitternMittenImModus() {
        // Scharf gestartet, dann sind die Splitter weg (im Spiel: die Bonuswahl im Schwarm macht aus dreien ein Leben).
        var lauf = gestartet()
        lauf.laborSetzeLeben(3, splitter: 2)
        lauf.laborRundengaben([.reserve])
        lauf.laborSpringe(zu: .durchbruch)
        #expect(lauf.spiel?.rundenwerte?.reserve == true)
        lauf.laborSetzeLeben(3, splitter: 0)
        #expect(lauf.spiel?.rundenwerte?.reserve == false)
        verliereEinLeben(&lauf, springen: false)
        #expect(lauf.leben == 2 && lauf.herzSplitter == 0, "Ohne Splitter kostet der Treffer ein Leben")
        // Umgekehrt: ohne Splitter gestartet, ein Splitter mitten im Modus schaltet sie scharf.
        var spaet = gestartet()
        spaet.laborRundengaben([.reserve])
        spaet.laborSpringe(zu: .durchbruch)
        #expect(spaet.spiel?.rundenwerte?.reserve == false)
        spaet.laborSetzeLeben(3, splitter: 1)
        verliereEinLeben(&spaet, springen: false)
        #expect(spaet.leben == 3 && spaet.herzSplitter == 0, "Der neue Splitter trägt den Treffer")
    }

    // MARK: Sturmrunde

    @Test func jedeFuenfteRundeIstEineSturmrundeMitAnderthalbfachenPunkten() {
        #expect([1, 4, 5, 6, 10, 15, 20].map(PlingyDurchlauf.istSturmrunde) == [false, false, true, false, true, true, true])
        let ruhig = gestartet(runde: 4)
        let sturm = gestartet(runde: 5)
        #expect(!ruhig.istSturmrunde && sturm.istSturmrunde)
        #expect(sturm.modusPunkteFaktor
            == sturm.modus.punkteSkala * sturm.kurve.punkteFaktor * PlingyDurchlauf.sturmPunkteFaktor)
        #expect(PlingyDurchlauf.sturmPunkteFaktor == 1.5)
        // Derselbe Modus mit denselben Punkten zählt in der Sturmrunde das Anderthalbfache.
        var a = gestartet(runde: 4)
        var b = gestartet(runde: 5)
        for index in 0 ..< 2 {
            var lauf = index == 0 ? a : b
            lauf.laborSpringe(zu: .flug)
            lauf.laborSpiel { $0.punkte = 40 }
            lauf.laborModusAbschliessen()
            if index == 0 { a = lauf } else { b = lauf }
        }
        let ohne = Double(a.verlauf.last?.punkte ?? 0) / a.kurve.punkteFaktor
        let mit = Double(b.verlauf.last?.punkte ?? 0) / b.kurve.punkteFaktor
        #expect(ohne > 0 && abs(mit / ohne - 1.5) < 0.02, "Flugpunkte \(ohne) → \(mit)")
    }

    @Test func dieBilanzVorEinerSturmrundeKuendigtSieAnUndDerWechselTraegtDasBanner() throws {
        var lauf = gestartet(runde: 4)
        bisZurBilanz(&lauf)
        #expect(lauf.bilanz?.sturmFolgt == true)
        lauf.laborBilanzSchliessen()
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.sturm")
        wechselAuslaufen(&lauf)
        #expect(lauf.runde == 5 && lauf.istSturmrunde)
    }

    @Test func inDerSturmrundeBeginnenDieBosseInPhaseZwei() throws {
        var lauf = gestartet(runde: 5)
        lauf.laborSpringe(zu: .abwehr)
        lauf.laborSpiel { $0.labBoss() }
        #expect(lauf.spiel?.abwehr.boss?.phase == 2, "Rauschkönig")
        #expect(lauf.spiel?.abwehr.boss?.rufBis == 2, "Schonfrist vor dem ersten Pixelruf wie nach einem Phasenwechsel")
        // Saat 32 bringt in Runde 5 den Rauschschwarm (Saat 31 die Brutmutter, die keine zweite Phase hat).
        var schwarmLauf = gestartet(saat: 32, runde: 5)
        schwarmLauf.laborSpringe(zu: .schwarm)
        try #require(schwarmLauf.schwarm?.bossart == .rauschschwarm)
        schwarmLauf.laborSchwarm { $0.labKurzVorDemBoss() }
        var schritte = 0
        while schwarmLauf.schwarm?.boss == nil, schritte < 600 {
            schritte += 1
            schwarmLauf.schritt(dt: 1.0 / 60)
        }
        let boss = try #require(schwarmLauf.schwarm?.boss)
        #expect(boss.inZweiterPhase, "Rauschschwarm")
        var ruhigerSchwarm = gestartet(saat: 32, runde: 4)
        ruhigerSchwarm.laborSpringe(zu: .schwarm)
        try #require(ruhigerSchwarm.schwarm?.bossart == .rauschschwarm)
        ruhigerSchwarm.laborSchwarm { $0.labKurzVorDemBoss() }
        schritte = 0
        while ruhigerSchwarm.schwarm?.boss == nil, schritte < 600 {
            schritte += 1
            ruhigerSchwarm.schritt(dt: 1.0 / 60)
        }
        #expect(ruhigerSchwarm.schwarm?.boss?.inZweiterPhase == false, "Ohne Sturm beginnt er in Phase 1")
        lauf.laborSpringe(zu: .gewoelbe)
        lauf.laborGewoelbe { $0.labZumBoss(.schlund) }
        #expect(lauf.gewoelbe?.aktuellerRaum?.boss?.phaseZwei == true, "Schlund")
        // Eine Runde ohne Sturm: alle drei beginnen in Phase 1.
        var ruhig = gestartet(runde: 4)
        ruhig.laborSpringe(zu: .abwehr)
        ruhig.laborSpiel { $0.labBoss() }
        #expect(ruhig.spiel?.abwehr.boss?.phase == 1)
        ruhig.laborSpringe(zu: .gewoelbe)
        ruhig.laborGewoelbe { $0.labZumBoss(.schlund) }
        #expect(ruhig.gewoelbe?.aktuellerRaum?.boss?.phaseZwei == false)
    }

    /// Runde 20 ist eine Sturmrunde auf der höchsten Stufe: Der Bot schafft die drei Modi, deren Boss dort in Phase 2
    /// beginnt, im Durchlauf mit den Regeln der Sturmrunde (Seed wie der Beleg für Runde 20 in `PlingyRundeTests`).
    /// Die Quoten über viele Seeds stehen in der Messung (`plingy.umfang sturm …`).
    @Test(.timeLimit(.minutes(5)), arguments: [PlingyModus.abwehr, .schwarm, .gewoelbe])
    func runde20BleibtAlsSturmrundeFuerDenBotSchaffbar(_ modus: PlingyModus) {
        var lauf = PlingyDurchlauf(saat: 2026)
        lauf.starten(ab: PlingyDurchlauf.schaffbareRunde)
        #expect(lauf.istSturmrunde && lauf.kurve.modusStufe == PlingyKurve.obergrenze)
        lauf.laborSpringe(zu: modus)
        var schritte = 0
        while lauf.verlauf.isEmpty, lauf.zustand != .vorbei, schritte < 400_000 {
            schritte += 1
            PlingyRundeBot.schritt(&lauf)
        }
        #expect(lauf.verlauf.last?.gewonnen == true, "\(modus): der Bot schafft die Sturmrunde")
    }

    // MARK: Sterne

    @Test func startschildUndItemGlueckKostenUndStufen() {
        typealias V = PlingySterne.Vorteil
        #expect(V.startSchild.hoechsteStufe == 1 && PlingySterne.kosten(.startSchild, stufe: 1) == 4)
        #expect(V.itemGlueck.hoechsteStufe == 2 && PlingySterne.kosten(.itemGlueck, stufe: 1) == 3)
        var sterne = PlingySterne(verdient: 13)
        let kaeufe = [sterne.kaufe(.startSchild), sterne.kaufe(.itemGlueck), sterne.kaufe(.itemGlueck)]
        #expect(kaeufe == [true, true, true])
        #expect(sterne.startSchild && abs(sterne.itemFaktor - 1.2) < 1e-9 && sterne.guthaben == 0)
        #expect(!PlingySterne().startSchild && PlingySterne().itemFaktor == 1)
        for vorteil in [V.startSchild, .itemGlueck] {
            #expect(vorteil.name != "plingy.sterne.vorteil.\(vorteil.rawValue)" && !vorteil.beschreibung.isEmpty)
        }
    }

    @Test func dasStartschildGiltNurImErstenModusDesDurchlaufs() {
        var lauf = gestartet(sterne: PlingySterne(verdient: 100, stufen: [.startSchild: 1]))
        #expect(schild(lauf), "Der erste Modus (\(lauf.modus)) beginnt mit Schild")
        let erster = lauf.modus
        lauf.laborSpringe(zu: erster)
        #expect(!schild(lauf), "Danach nicht mehr")
    }

    // MARK: Punkteskala

    @Test func diePunkteskalaGleichtDieModiAus() {
        #expect(PlingyModus.flug.punkteSkala == 1.6 && PlingyModus.abwehr.punkteSkala == 1.5)
        #expect(PlingyModus.durchbruch.punkteSkala == 1.5 && PlingyModus.schwarm.punkteSkala == 0.7)
        #expect(PlingyModus.duell.punkteSkala == 1.6 && PlingyModus.gewoelbe.punkteSkala == 0.6)
        #expect(PlingyModus.turmwacht.punkteSkala == 0.8)
        #expect(PlingyModus.kartenzug.punkteSkala == 1.8)
        // 40 Punkte im Flug zählen in Runde 1 mit der Skala 64.
        var lauf = gestartet()
        lauf.laborSpringe(zu: .flug)
        lauf.laborSpiel { $0.punkte = 40 }
        lauf.laborModusAbschliessen()
        #expect(lauf.verlauf.last?.punkte == 64 && lauf.punkte == 64)
    }

    /// B.3: Auf Stufe 1 bringt kein Modus mehr als das 1,8-Fache und keiner weniger als das 0,6-Fache seines fairen
    /// Anteils an den Punkten einer Runde (Bot). Bei sechs Modi waren das 30 % und 10 %; die Regel skaliert mit der
    /// Zahl der Modi im Spielfluss (seit 26.11.2026 drei).
    @Test(.timeLimit(.minutes(5))) func keinModusUeber30UndKeinerUnter10ProzentDerRundenpunkte() {
        var summe: [PlingyModus: Int] = [:]
        for saat in UInt64(1) ... 4 {
            var lauf = PlingyDurchlauf(saat: saat &* 7919 &+ 20_261_109)
            lauf.starten()
            var schritte = 0
            while lauf.zustand != .bilanz, lauf.zustand != .vorbei, schritte < 400_000 {
                schritte += 1
                PlingyRundeBot.schritt(&lauf)
            }
            #expect(lauf.zustand == .bilanz, "Saat \(saat): der Bot schafft Runde 1")
            for zeile in lauf.bilanz?.zeilen ?? [] { summe[zeile.modus, default: 0] += zeile.punkte }
        }
        let gesamt = Double(summe.values.reduce(0, +))
        let fair = 1.0 / Double(PlingyModus.spielbar.count)
        for modus in PlingyModus.spielbar {
            let anteil = Double(summe[modus] ?? 0) / max(1, gesamt)
            print(String(format: "plingy.anteil modus=%@ anteil=%.3f fair=%.3f faktor=%.2f", modus.rawValue, anteil,
                         fair, anteil / fair))
            #expect(anteil >= 0.6 * fair && anteil <= 1.8 * fair, "\(modus): \(Int((anteil * 100).rounded())) %")
        }
    }

    // MARK: Spielstand

    @Test func einStandMitRundengabenWirdFortgesetzt() throws {
        var lauf = gestartet()
        lauf.laborRundengaben([.zaehler, .sammler])
        lauf.laborSpringe(zu: .flug)
        let stand = lauf.pausieren(geraet: .mac)
        #expect(stand.rundengaben == ["zaehler", "sammler"])
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        var neu = PlingyDurchlauf(saat: 99)
        let fortgesetzt = neu.fortsetzen(geladen)
        #expect(fortgesetzt)
        #expect(neu.rundengaben == [.zaehler, .sammler])
        #expect(neu.spiel?.flug.funkenkette == 3 && neu.spiel?.rundenwerte?.itemFaktor == 1.25)
    }

    @Test func einStandOhneRundengabenUndMitUnbekanntenWirdFortgesetzt() throws {
        var lauf = gestartet()
        lauf.laborRundengaben([.zaehler])
        let stand = lauf.pausieren(geraet: .mac)
        let daten = try #require(stand.daten)
        var objekt = try #require(JSONSerialization.jsonObject(with: daten) as? [String: Any])
        // Ein Stand aus der Zeit vor X1 kennt die neuen Felder nicht.
        for feld in ["rundengaben", "rundenverlauf", "bilanzOffen", "modusVerloren", "reserveBenutzt"] {
            objekt.removeValue(forKey: feld)
        }
        let alt = try #require(PlingySpielstand(spielstand: JSONSerialization.data(withJSONObject: objekt)))
        var ohne = PlingyDurchlauf(saat: 99)
        let ohneFelder = ohne.fortsetzen(alt)
        #expect(ohneFelder)
        #expect(ohne.rundengaben.isEmpty && ohne.zustand == .laeuft && ohne.runde == 1)
        // Auch derselbe Lauf verliert so seine Gaben: eine Fassung vor X1 hat ihn ohne sie weitergespielt.
        let zurueck = lauf.fortsetzen(alt)
        #expect(zurueck && lauf.rundengaben.isEmpty)
        // Eine Gabe doppelt kann kein echter Lauf tragen: der Stand gilt als beschädigt.
        objekt["rundengaben"] = ["sammler", "sammler"]
        let doppelt = try JSONSerialization.data(withJSONObject: objekt)
        let beschaedigt = PlingySpielstand(spielstand: doppelt)
        #expect(beschaedigt == nil)
        // Unbekannte Namen einer neueren Fassung fallen weg, der Rest bleibt.
        objekt["rundengaben"] = ["sammler", "gibtEsNicht", "reserve"]
        let fremd = try #require(PlingySpielstand(spielstand: JSONSerialization.data(withJSONObject: objekt)))
        var mit = PlingyDurchlauf(saat: 99)
        let mitFremden = mit.fortsetzen(fremd)
        #expect(mitFremden)
        #expect(mit.rundengaben == [.sammler, .reserve])
    }

    @Test func eineOffeneBilanzUeberstehtPauseUndFortsetzen() throws {
        var lauf = gestartet()
        verliereEinLebenImFlug(&lauf)
        bisZurBilanz(&lauf)
        let vorher = try #require(lauf.bilanz)
        let stand = lauf.pausieren(geraet: .mac)
        #expect(stand.bilanzOffen == true)
        // Der Stand nennt die nächste Runde ohne Simulation: Eine Fassung vor X1 beginnt sie, statt den letzten
        // Modus neu zu spielen und seine Punkte doppelt zu zählen.
        #expect(stand.runde == 2 && stand.spiel == nil && stand.schwarm == nil && stand.duell == nil
            && stand.gewoelbe == nil)
        #expect(stand.gespielteRunde == 1, "Die Fortsetzen-Karte nennt die Runde der Bilanz")
        #expect(stand.modus == PlingyReihenfolge.runde(2, saat: lauf.saat).first)
        #expect(stand.rundenverlauf?.count == PlingyModus.spielbar.count && stand.punkte == lauf.punkte)
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        var neu = PlingyDurchlauf(saat: 99)
        let fortgesetzt = neu.fortsetzen(geladen)
        #expect(fortgesetzt)
        #expect(neu.zustand == .bilanz)
        let bilanz = try #require(neu.bilanz)
        #expect(bilanz.zeilen == vorher.zeilen && bilanz.bonus == vorher.bonus && bilanz.angebot == vorher.angebot)
        #expect(neu.runde == 1 && neu.punkte == lauf.punkte)
        let gewaehlt = neu.rundengabeWaehlen(0)
        #expect(gewaehlt)
        #expect(neu.herzSplitter == 1 && neu.wechsel?.zielRunde == 2)
        // Fehlen die Zeilen der Runde (beschädigter Stand), beginnt die nächste Runde; nichts wird neu gespielt.
        var ohneZeilen = geladen
        ohneZeilen.rundenverlauf = nil
        var weiter = PlingyDurchlauf(saat: 99)
        let ohneBilanz = weiter.fortsetzen(ohneZeilen)
        #expect(ohneBilanz && weiter.zustand == .laeuft && weiter.runde == 2 && weiter.punkte == lauf.punkte)
    }

    /// X1: Nach dem Fortsetzen einer offenen Bilanz trägt der Lauf keinen Moduszustand mehr. Das HUD nennt dann das
    /// Rundenergebnis, weder den früheren Platzhalter noch eine leere Zeile.
    @Test func dieFortschrittszeileBleibtHinterDerBilanzOhneModuszustand() throws {
        for modus in PlingyModus.spielbar {
            let saat = try #require((UInt64(1) ... 200).first {
                PlingyReihenfolge.runde(1, saat: $0).last == modus
            }, "Kein Seed mit \(modus) als letztem Modus der Runde")
            var lauf = gestartet(saat: saat)
            bisZurBilanz(&lauf)
            #expect(lauf.modus == modus)
            let bilanz = try #require(lauf.bilanz)
            let stand = lauf.pausieren(geraet: .mac)
            let daten = try #require(stand.daten)
            var neu = PlingyDurchlauf(saat: 99)
            let fortgesetzt = neu.fortsetzen(try #require(PlingySpielstand(spielstand: daten)))
            #expect(fortgesetzt)
            #expect(neu.zustand == .bilanz && neu.duell == nil && neu.gewoelbe == nil && neu.schwarm == nil)
            let text = neu.fortschrittText
            #expect(!text.isEmpty, "\(modus): keine leere Fortschrittszeile hinter der Bilanz")
            #expect(text == PlingyRundeText.format("plingy.bilanz.titel", "\(bilanz.runde)"), "\(modus): \(text)")
        }
    }

    // MARK: Herzmarke des Duells (B.2)

    @Test func derErsteTrefferAufDenHeldenKostetEinLebenUndJederWeitereKeins() throws {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .duell)
        _ = lauf.nimmEreignisse()
        #expect(PlingyDuell.herzMarke == PlingyDuell.heldLebenSpieler - 1)
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == PlingyDurchlauf.lebenStart && lauf.rundeOhneVerlust)
        lauf.duell?.treffe(.held, schaden: 2, seite: .spieler)
        #expect(lauf.duell?.herzGetroffen == true)
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == PlingyDurchlauf.lebenStart - 1 && !lauf.rundeOhneVerlust)
        // Ton, Haptik und Ansage des Lebensverlusts hängen an diesem Ereignis.
        let ereignisse = lauf.nimmEreignisse()
        #expect(ereignisse.filter { $0 == .leben }.count == 1)
        #expect(lauf.effekte.einblendung?.schluessel == "plingy.einblendung.herzmarke")
        lauf.duell?.treffe(.held, schaden: 9, seite: .spieler)
        for _ in 0 ..< 30 { lauf.schritt(dt: 1.0 / 60) }
        #expect(lauf.leben == PlingyDurchlauf.lebenStart - 1, "Ein Duell kostet höchstens ein Leben")
        #expect(lauf.zustand == .laeuft && lauf.modus == .duell)
    }

    @Test func dieHerzmarkeNimmtAuchDasLetzteLebenUndEinGewonnenesDuellOhneTrefferKostetNichts() throws {
        var lauf = gestartet()
        lauf.laborSpringe(zu: .duell)
        lauf.laborSetzeLeben(1)
        lauf.duell?.treffe(.held, schaden: 1, seite: .spieler)
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == 0 && lauf.zustand == .vorbei)
        // Der Bot gewinnt Duelle, in denen nichts durchbricht, ohne Verlust; bricht etwas durch, kostet es genau eins.
        for saat in UInt64(1) ... 12 {
            var duell = gestartet(saat: saat)
            duell.laborSpringe(zu: .duell)
            var zuege = 0
            while duell.modus == .duell, duell.zustand == .laeuft, duell.wechsel == nil, zuege < 400 {
                zuege += 1
                duell.duellBotZug()
            }
            let getroffen = duell.verlauf.last?.verloren ?? -1
            #expect(duell.verlauf.last?.gewonnen == true, "Saat \(saat)")
            #expect(duell.leben == PlingyDurchlauf.lebenStart - getroffen && (0 ... 1).contains(getroffen))
        }
    }
}
