import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Der Modus „Schwarm“: Wellen, Autoangriff, Drops, Aufstiege mit Gabe, Boss, Spielstand und die Bot-Strategie.
@Suite struct PlingySchwarmTests {
    private func lauf(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingySchwarm {
        var spiel = PlingySchwarm(saat: saat, stufe: stufe)
        spiel.starten()
        return spiel
    }

    private func gegner(_ x: Double, _ y: Double, leben: Int = 1, art: PlingySchwarm.Gegnerart = .kriecher,
                        kennung: Int = 1) -> PlingySchwarm.Gegner {
        PlingySchwarm.Gegner(kennung: kennung, art: art, x: x, y: y, leben: leben, maxLeben: leben,
                             halbmesser: art == .brocken ? 8 : 5, tempo: 0, punkte: 1)
    }

    // MARK: Wellen und Bewegung

    @Test func wellenStroemenAufPlingyZu() {
        var spiel = lauf(11)
        #expect(spiel.gegner.isEmpty, "Der Lauf beginnt ohne Gegner")
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.gegner.count >= 2, "Binnen zwei Sekunden sind Gegner unterwegs")
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        let abstaende = spiel.gegner.map { hypot($0.x - spiel.spieler.x, $0.y - spiel.spieler.y) }
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60) }
        let naeher = zip(abstaende, spiel.gegner).filter { $0.0 > hypot($0.1.x - spiel.spieler.x, $0.1.y - spiel.spieler.y) }
        #expect(!naeher.isEmpty, "Die Wellen strömen auf Plingy zu")
        #expect(spiel.zeit >= 4.9, "Nach fünf Sekunden Spielzeit")
    }

    @Test func eingabeBewegtPlingy() {
        var spiel = lauf(12)
        let start = spiel.spieler.x
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 80, zielY: 100)) }
        #expect(spiel.spieler.x > start, "Der Zielpunkt zieht Plingy nach rechts")
        #expect(spiel.spieler.x <= 80.001, "Er läuft nicht über den Zielpunkt hinaus")
    }

    // MARK: Autoangriff, Drops, Erfahrung

    @Test func autoangriffBesiegtUndLässtErfahrungFallen() {
        var spiel = lauf(13)
        spiel.gegner = [gegner(50, 120)]
        for _ in 0 ..< 40 where spiel.besiegt == 0 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.besiegt >= 1, "Plingy schießt von selbst")
        #expect(spiel.funde.contains { $0.art == .erfahrung }, "Der besiegte Gegner lässt Erfahrung fallen")
        #expect(spiel.punkte >= 1)
    }

    @Test func erfahrungWirdEingesammeltUndHebtDieStufe() {
        var spiel = lauf(14)
        let schwelle = PlingySchwarm.naechsteErfahrung(niveau: 1)
        spiel.funde = [PlingySchwarm.Fund(art: .erfahrung, x: spiel.spieler.x, y: spiel.spieler.y, menge: schwelle)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.niveau == 2, "Genug Erfahrung hebt die Stufe")
        #expect(spiel.erfahrung == 0, "Die Erfahrung ist mit dem Aufstieg verrechnet")
        #expect(spiel.zustand == .aufstieg, "Genug Erfahrung öffnet die Gabenwahl")
        #expect(spiel.wahl.count == 3, "Drei Gaben stehen zur Wahl")
        #expect(Set(spiel.wahl).count == 3, "Die drei Gaben sind verschieden")
    }

    @Test func derAufstiegPausiertBisZurWahl() {
        var spiel = lauf(15)
        spiel.funde = [PlingySchwarm.Fund(art: .erfahrung, x: spiel.spieler.x, y: spiel.spieler.y, menge: 5)]
        spiel.schritt(dt: 1.0 / 60)
        let zeitVorDerPause = spiel.zeit
        let gegnerVorDerPause = spiel.gegner.count
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.zeit == zeitVorDerPause, "Ohne Wahl läuft die Simulation nicht weiter")
        #expect(spiel.gegner.count == gegnerVorDerPause)

        spiel.waehlePerk(1)
        #expect(spiel.zustand == .laeuft)
        #expect(spiel.perks.count == 1)
        #expect(spiel.perks.first?.stapel == 1)
    }

    @Test func sechsEigeneGabenSindStapelbar() {
        #expect(PlingySchwarm.Perk.allCases.count >= 6, "Mindestens sechs eigene Gaben")
        for perk in PlingySchwarm.Perk.allCases {
            // Jede Gabe ist wählbar und stapelt bis zu ihrer eigenen Grenze, nie darüber.
            var spiel = lauf(16, stufe: 10)
            for _ in 0 ..< perk.stapelGrenze + 1 { spiel.aufstiegErzwingen(fuer: perk) }
            #expect(spiel.stapel(perk) == perk.stapelGrenze, "\(perk) ist stapelbar, Stapel: \(spiel.stapel(perk))")
            #expect(perk.stapelGrenze <= PlingySchwarm.perkMaxStapel)
        }
    }

    /// Panzer hebt nur das Höchstleben (Konzept C.4): Platz für eine Heilung, keine Heilung selbst.
    @Test func panzerHebtNurDasHoechstleben() {
        var spiel = lauf(17)
        #expect(spiel.maxLeben == PlingySchwarm.lebenStart)
        let leben = spiel.leben
        spiel.aufstiegErzwingen(fuer: .panzer)
        #expect(spiel.maxLeben == PlingySchwarm.lebenStart + spiel.stapel(.panzer))
        #expect(spiel.leben == leben, "Panzer heilt nicht")
        spiel.funde = [PlingySchwarm.Fund(art: .heilung, x: spiel.spieler.x, y: spiel.spieler.y, menge: 1)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == leben + 1, "Eine Heilung füllt den Platz")
    }

    @Test func gabenWachsenMitDemStapel() {
        var spiel = lauf(18)
        let reichweite = spiel.reichweite
        let takt = spiel.takt
        let schaden = spiel.schaden
        // Jede für sich: zusammen heben die Haken einander teils auf (Schwarm 2.0).
        var weit = spiel, schnell = spiel, wuchtig = spiel
        weit.aufstiegErzwingen(fuer: .reichweite)
        schnell.aufstiegErzwingen(fuer: .takt)
        wuchtig.aufstiegErzwingen(fuer: .wucht)
        #expect(weit.reichweite > reichweite)
        #expect(schnell.takt < takt)
        #expect(wuchtig.schaden > schaden)
        #expect(schnell.takt >= 0.16, "Der Takt bleibt gedeckelt")
    }

    @Test func heilungUndSchildWirken() {
        var spiel = lauf(19)
        spiel.leben = 1
        spiel.funde = [PlingySchwarm.Fund(art: .heilung, x: spiel.spieler.x, y: spiel.spieler.y, menge: 1)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 2)

        spiel.funde = [PlingySchwarm.Fund(art: .schild, x: spiel.spieler.x, y: spiel.spieler.y, menge: 1)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.spieler.schild)
        let lebenVorher = spiel.leben
        spiel.spieler.unverwundbarBis = 0
        spiel.gegner = [gegner(spiel.spieler.x, spiel.spieler.y, leben: 99, kennung: 99)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == lebenVorher, "Das Schild fängt den Treffer")
        #expect(!spiel.spieler.schild)
    }

    // MARK: Boss

    @Test func derBossKommtNachEinerHalbenMinuteMitEigenemMuster() {
        var spiel = lauf(20)
        #expect(PlingySchwarm.bossAb >= 28 && PlingySchwarm.bossAb <= 36, "Etwa eine halbe Minute")
        spiel.labKurzVorDemBoss()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.boss != nil, "Zur Bosszeit erscheint der Rauschschwarm")
        let start = spiel.boss!
        var geschossen = false
        for _ in 0 ..< 240 {
            spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 20, zielY: 160))
            if !spiel.feindschuesse.isEmpty { geschossen = true }
            if spiel.zustand == .vorbei { break }
        }
        #expect(geschossen, "Der Boss schießt nach seinem eigenen Muster")
        #expect(spiel.boss == nil || spiel.boss!.x != start.x || spiel.boss!.y != start.y,
                "Der Boss bewegt sich nach seinem eigenen Muster")
    }

    @Test func einBesiegterBossGewinntDenLauf() {
        var spiel = lauf(21)
        spiel.labKurzVorDemBoss()
        spiel.schritt(dt: 1.0 / 60)
        var boss = spiel.boss!
        boss.leben = 1
        spiel.boss = boss
        spiel.kugeln = [PlingySchwarm.Kugel(x: boss.x, y: boss.y, vx: 0, vy: 0,
                                            schaden: 9, restTreffer: 1)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.boss == nil)
        #expect(spiel.ergebnis == .gewonnen)
        #expect(spiel.zustand == .vorbei)
    }

    @Test func ohneLebenVerliertDerLauf() {
        var spiel = lauf(22)
        spiel.leben = 1
        spiel.spieler.unverwundbarBis = 0
        spiel.gegner = [gegner(spiel.spieler.x, spiel.spieler.y, leben: 99, kennung: 77)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 0)
        #expect(spiel.ergebnis == .verloren)
        #expect(spiel.zustand == .vorbei)
    }

    // MARK: Spielstand und Durchlauf

    @Test func derSpielstandUeberlebtDenNeustart() throws {
        var spiel = lauf(23)
        spiel.aufstiegErzwingen(fuer: .wucht)
        for _ in 0 ..< 240 { spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 30, zielY: 120)) }
        let daten = try #require(spiel.spielstand)
        let geladen = try #require(PlingySchwarm(spielstand: daten))
        #expect(geladen == spiel, "Der ganze Zustand ist Codable")

        // Ein kaputter Stand wird verworfen.
        #expect(PlingySchwarm(spielstand: Data("kein json".utf8)) == nil)
        var manipuliert = spiel
        manipuliert.zeit = 99_999
        #expect(PlingySchwarm(spielstand: manipuliert.spielstand!) == nil)
    }

    /// Schwarm 2.0: Ein Neustart verwirft die Gaben des alten Durchgangs.
    @Test func einNeustartBeginntOhneGaben() {
        var spiel = lauf(24)
        spiel.aufstiegErzwingen(fuer: .wucht)
        spiel.aufstiegErzwingen(fuer: .panzer)
        #expect(spiel.perks.count == 2)
        spiel.starten()
        #expect(spiel.perks.isEmpty && spiel.niveau == 1 && spiel.maxLeben == PlingySchwarm.lebenStart)
    }

    // MARK: Schwierigkeitskurve und Bot

    @Test func dieStufenkurveSteigtFlachtAbUndIstGedeckelt() {
        let werte = (1 ... 40).map(PlingySchwarm.stufenFaktor)
        #expect(werte[0] == 1.0)
        #expect(zip(werte, werte.dropFirst()).allSatisfy { $0 <= $1 }, "Die Kurve steigt nur")
        #expect(PlingySchwarm.stufenFaktor(1000) == PlingySchwarm.stufenFaktor(2000), "Feste Obergrenze")
        #expect(PlingySchwarm.stufenFaktor(1000) <= 3.2)
        #expect(werte[1] - werte[0] > werte[39] - werte[38], "Der Zuwachs wird kleiner")
    }

    @Test func derBotGewinntStufeEinsLeicht() {
        var spiel = lauf(4711, stufe: 1)
        let ergebnis = PlingySchwarm.Bot.spiele(&spiel, maxSchritte: 60 * 420)
        #expect(ergebnis == .gewonnen, "Stufe 1 ist gewinnbar")
        #expect(spiel.leben >= 2, "Stufe 1 ist leicht: es bleiben Leben übrig, übrig: \(spiel.leben)")
        #expect(spiel.niveau >= 4, "Bis zum Boss steigt Plingy mehrmals auf, Niveau: \(spiel.niveau)")
    }

    /// Die Modusstufe ist bei 10 gedeckelt (`PlingyKurve.obergrenze`); auch dort bleibt der Schwarm gewinnbar, für
    /// den Bot in mindestens drei Vierteln der Seeds.
    @Test func derBotGewinntNochDieHoechsteStufe() {
        var spiel = lauf(4711, stufe: PlingyKurve.obergrenze)
        let ergebnis = PlingySchwarm.Bot.spiele(&spiel, maxSchritte: 60 * 420)
        #expect(ergebnis == .gewonnen, "Auch die höchste Stufe bleibt gewinnbar, bis dahin: \(spiel.zeit)")
        #expect(spiel.punkte > 0)
        let laeufe = SchwarmMessung.saaten.map { SchwarmMessung.lauf(saat: $0, stufe: PlingyKurve.obergrenze) }
        let siege = laeufe.filter { $0.ergebnis == .gewonnen }.count
        #expect(4 * siege >= 3 * laeufe.count, "Stufe 10 bleibt gewinnbar: \(siege) von \(laeufe.count) Seeds")
    }
}

/// Schwarm 2.0 (ersetzt Konzept D.3): Gaben gelten nur im laufenden Durchgang, höchstens drei verschiedene mit je
/// höchstens drei Stapeln; Gegner und Boss wachsen mit den Gaben dieses Durchgangs.
@Suite struct PlingySchwarmGabenTests {
    static let fuenfStapel: [PlingySchwarm.PerkStufe] = [
        .init(perk: .wucht, stapel: 2), .init(perk: .takt, stapel: 2), .init(perk: .panzer, stapel: 1),
    ]

    private func durchlauf(runde: Int = 2, gaben: [PlingySchwarm.PerkStufe] = fuenfStapel) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten(ab: runde)
        lauf.laborSchwarmMitGaben(gaben)
        return lauf
    }

    @Test func grenzenDerGaben() {
        #expect(PlingySchwarm.perkMaxStapel == 3)
        #expect(PlingySchwarm.hoechstensGaben == 3)
        #expect(PlingySchwarm.Perk.allCases.allSatisfy { $0.stapelGrenze <= 3 })
    }

    /// Sind drei Gaben belegt, bietet der Aufstieg nur noch deren Stapel; sind auch die voll, die Bonuswahl.
    @Test func dreiGehalteneGabenBietenNurNochIhreStapel() {
        for saat in SchwarmMessung.saaten.prefix(8) {
            var spiel = PlingySchwarm(saat: saat, stufe: 10)
            spiel.starten()
            spiel.perks = [.init(perk: .wucht, stapel: 1), .init(perk: .orbit, stapel: 3),
                           .init(perk: .kettenblitz, stapel: 2)]
            spiel.aufstiegFuerTest()
            #expect(spiel.zustand == .aufstieg && !spiel.bietetBonus)
            #expect(Set(spiel.wahl) == [.wucht, .kettenblitz], "Seed \(saat): nur die nicht vollen gehaltenen, \(spiel.wahl)")
            spiel.waehlePerk(0)
            #expect(spiel.perks.count == 3, "Keine vierte Gabe")
        }
        // Zwei belegt: eine neue Gabe darf noch dazukommen.
        var zwei = PlingySchwarm(saat: 3, stufe: 10)
        zwei.starten()
        zwei.perks = [.init(perk: .wucht, stapel: 3), .init(perk: .orbit, stapel: 3)]
        zwei.aufstiegFuerTest()
        #expect(zwei.wahl.count == 3 && !zwei.wahl.contains(.wucht) && !zwei.wahl.contains(.orbit))
        // Alle drei voll: die Bonuswahl.
        var voll = PlingySchwarm(saat: 4, stufe: 10)
        voll.starten()
        voll.perks = [.init(perk: .wucht, stapel: 3), .init(perk: .orbit, stapel: 3), .init(perk: .wagnis, stapel: 1)]
        voll.aufstiegFuerTest()
        #expect(voll.bietetBonus && voll.wahl.isEmpty)
        // Eine vierte Gabe lässt sich auch nicht unterschieben.
        var unterschoben = PlingySchwarm(saat: 5, stufe: 10)
        unterschoben.starten()
        unterschoben.perks = [.init(perk: .wucht, stapel: 1), .init(perk: .orbit, stapel: 1),
                              .init(perk: .takt, stapel: 1)]
        unterschoben.wahl = [.panzer]
        unterschoben.zustand = .aufstieg
        unterschoben.waehlePerk(0)
        #expect(unterschoben.stapel(.panzer) == 0)
    }

    /// Der Neuwurf (Sternvorteil) bietet bei drei belegten Plätzen auch keine vierte Gabe an.
    @Test func derNeuwurfHaeltDieGrenze() throws {
        var lauf = PlingyDurchlauf(saat: 20_261_103, sterne: PlingySterne(verdient: 100, stufen: [.perkNeuwurf: 1]))
        lauf.starten(ab: 5)
        lauf.laborSchwarmMitGaben([.init(perk: .wucht, stapel: 1), .init(perk: .orbit, stapel: 1),
                                   .init(perk: .takt, stapel: 1)])
        lauf.laborSchwarm { $0.aufstiegFuerTest() }
        let vorher = try #require(lauf.schwarm).wahl
        _ = lauf.schwarmPerkNeuwurf()
        let nachher = try #require(lauf.schwarm).wahl
        #expect(Set(vorher).union(nachher).isSubset(of: [.wucht, .orbit, .takt]))
    }

    @Test func einFrischerSchwarmBringtNichtsMit() throws {
        let lauf = durchlauf(runde: 1, gaben: [])
        let schwarm = try #require(lauf.schwarm)
        #expect(schwarm.niveau == 1)
        #expect(schwarm.mitgebrachteStapel == nil)
        #expect(schwarm.gegnerLebenFaktor == 1)
        #expect(schwarm.bossLebenFaktor == 1)
        #expect(lauf.hudInhalt.istLeer, "Ohne Gaben zeigt das HUD nichts Neues")
    }

    @Test func gegnerUndBossWachsenMitDenGabenDiesesDurchgangs() throws {
        #expect(abs(PlingySchwarm.gegnerLebenFaktor(stapel: 6) - 1.18) < 1e-9)
        #expect(abs(PlingySchwarm.bossLebenFaktor(stapel: 6) - 1.18) < 1e-9)
        #expect(PlingySchwarm.gegnerLebenFaktor(stapel: 40) == 1.3, "Gegner-Faktor gedeckelt")
        #expect(PlingySchwarm.bossLebenFaktor(stapel: 40) == 1.3, "Boss-Faktor gedeckelt")
        #expect(abs(PlingySchwarm.druckFaktor(stapel: 6) - 1.09) < 1e-9)
        #expect(PlingySchwarm.druckFaktor(stapel: 40) == 1.15, "Druck gedeckelt")
        #expect(PlingySchwarm.druckFaktor(stapel: 0) == 1)

        func bossLeben(_ gaben: [PlingySchwarm.PerkStufe]) throws -> Int {
            var lauf = durchlauf(gaben: gaben)
            lauf.laborSchwarm { $0.labKurzVorDemBoss() }
            lauf.schritt(dt: 1.0 / 60)
            return try #require(lauf.schwarm?.boss).maxLeben
        }
        let ohne = try bossLeben([])
        let mit = try bossLeben(Self.fuenfStapel)
        #expect(abs(Double(mit) - Double(ohne) * PlingySchwarm.bossLebenFaktor(stapel: 5)) <= 1.5,
                "Boss mit 5 Stapeln: \(mit), ohne: \(ohne)")
        #expect(mit > ohne)

        // Gleicher Seed, gleiche Gegner; nur ihr Leben wächst.
        var ohneGaben = durchlauf(gaben: [])
        var mitGaben = durchlauf(gaben: [.init(perk: .reichweite, stapel: 3), .init(perk: .wucht, stapel: 3),
                                         .init(perk: .takt, stapel: 3)])
        for _ in 0 ..< 3 {
            ohneGaben.laborSchwarm { $0.spawne() }
            mitGaben.laborSchwarm { $0.spawne() }
        }
        let a = try #require(ohneGaben.schwarm).gegner
        let b = try #require(mitGaben.schwarm).gegner
        #expect(a.count == 3 && b.count == 3)
        let faktor = PlingySchwarm.gegnerLebenFaktor(stapel: 9)
        for (alt, neu) in zip(a, b) {
            #expect(neu.maxLeben == max(alt.maxLeben, Int((Double(alt.maxLeben) * faktor).rounded())))
        }
    }

    @Test func dieGabenleisteZeigtJedeGabeMitStapel() {
        let lauf = durchlauf()
        let gaben = lauf.hudInhalt.gaben
        #expect(gaben.map(\.stapel) == [2, 2, 1])
        #expect(gaben.map(\.name) == Self.fuenfStapel.map(\.perk.name))
        #expect(gaben.allSatisfy { !$0.kurz.isEmpty && $0.kurz.count <= 3 }, "Kurzzeichen: \(gaben.map(\.kurz))")
        #expect(lauf.hudInhalt.wirkzeiten.isEmpty)
    }

    /// Die Leiste blinkt nicht mehr (es gibt nichts Mitgebrachtes); sie steht, sobald eine Gabe gewählt ist.
    @Test func dieLeisteStehtVonAnfangAn() {
        var lauf = durchlauf()
        for _ in 0 ..< 180 {
            #expect(!lauf.hudInhalt.gaben.isEmpty)
            lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 120))
            if lauf.schwarm?.zustand == .aufstieg { _ = lauf.schwarmPerkWaehlen(0) }
        }
    }

    @Test func dieZielEinblendungTraegtKeinenGabenZusatzMehr() {
        var lauf = durchlauf()
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.effekte.einblendung?.schluessel != "plingy.ziel.schwarm.gaben")
    }

    /// Abnahme Schwarm 2.0: Gaben verfallen mit dem Ende des Durchgangs, der Durchlauf trägt keine weiter.
    @Test func gabenVerfallenMitDemDurchgang() throws {
        var lauf = durchlauf()
        lauf.laborSchwarm { $0.aufstiegFuerTest() }
        _ = lauf.schwarmPerkWaehlen(0)
        #expect(try #require(lauf.schwarm).stapelSumme == 6)
        lauf.laborModusAbschliessen()
        #expect(lauf.perks.isEmpty, "Der Durchlauf trägt keine Gaben weiter")
        lauf.laborSpringe(zu: .schwarm)
        #expect(lauf.schwarm?.perks.isEmpty == true)
        #expect(lauf.schwarm?.niveau == 1)
    }

    /// Abnahme Schwarm 2.0, der echte Weg: Schwarm in Runde 1 mit Gaben abschließen, dann über Moduswechsel und
    /// Rundenabrechnung bis in den Schwarm der nächsten Runde. Dort beginnt er ohne Gaben auf Niveau 1.
    @Test func einNeuerDurchgangBeginntOhneGaben() throws {
        var lauf = durchlauf(runde: 1)
        #expect(lauf.schwarm?.stapelSumme == 5)
        lauf.laborModusAbschliessen()
        var schritte = 0
        while !(lauf.runde == 2 && lauf.modus == .schwarm && lauf.wechsel == nil), schritte < 20_000 {
            if lauf.zustand == .laeuft, lauf.wechsel == nil { lauf.laborModusAbschliessen() }
            else if lauf.zustand == .bilanz { lauf.laborBilanzSchliessen() }
            else { lauf.schritt(dt: 1.0 / 60) }
            schritte += 1
        }
        try #require(lauf.runde == 2 && lauf.modus == .schwarm, "Nach \(schritte) Schritten im Schwarm der Runde 2")
        lauf.schritt(dt: 1.0 / 60)
        let schwarm = try #require(lauf.schwarm)
        #expect(lauf.perks.isEmpty && schwarm.perks.isEmpty)
        #expect(schwarm.niveau == 1 && schwarm.erfahrung == 0)
        #expect(PlingySchwarm.naechsteErfahrung(niveau: schwarm.niveau) == 5)
        #expect(lauf.hudInhalt.gaben.isEmpty)
    }

    /// Während einer Aufstiegswahl steht die Leiste sichtbar.
    @Test func dieLeisteStehtInDerAufstiegswahl() throws {
        var lauf = durchlauf()
        while (lauf.schwarm?.zeit ?? 99) < 0.25 { lauf.schritt(dt: 1.0 / 60) }
        lauf.laborSchwarm { $0.aufstiegFuerTest() }
        for _ in 0 ..< 30 {
            #expect(lauf.schwarm?.zustand == .aufstieg)
            #expect(!lauf.hudInhalt.gaben.isEmpty)
            lauf.schritt(dt: 1.0 / 60)
        }
    }

    /// Ein echter Stand aus dem Build 3022d3f3 (vor S0), pausiert mitten im Schwarm der Runde 2 mit 8 Stapeln.
    @Test func einStandVonVorDemAuftragWirdFortgesetzt() throws {
        let stand = try #require(PlingySpielstand(spielstand: Data(Self.standVorS0.utf8)), "Alter Stand gelesen")
        var lauf = PlingyDurchlauf(saat: 1)
        let fortgesetzt = lauf.fortsetzen(stand)
        #expect(fortgesetzt)
        let schwarm = try #require(lauf.schwarm, "Die eingebettete Simulation bleibt")
        #expect(lauf.modus == .schwarm && lauf.runde == 2)
        #expect(abs(schwarm.zeit - 9.966) < 0.01, "Der Schwarm läuft an seiner Stelle weiter")
        #expect(schwarm.niveau == 3 && schwarm.stapelSumme == 8)
        #expect(schwarm.mitgebrachteStapel == nil, "Das neue Feld fehlt im alten Stand")
        #expect(schwarm.gegnerLebenFaktor == PlingySchwarm.gegnerLebenFaktor(stapel: 8),
                "Gegner wachsen mit den Gaben, die der Durchgang hält")
        #expect(schwarm.ereignisplan == nil && schwarm.waende == nil, "Ein alter Stand bekommt keine Ereignisse")
        #expect(lauf.hudInhalt.gaben.count == 4, "Die Gabenleiste zeigt auch die Gaben des alten Stands")
        let punkte = schwarm.punkte
        for _ in 0 ..< 240 { PlingyRundeBot.schritt(&lauf) }
        #expect((lauf.schwarm?.zeit ?? 0) > schwarm.zeit + 3)
        #expect((lauf.schwarm?.punkte ?? 0) >= punkte)
        // Der fortgesetzte Stand wird wieder gespeichert und gelesen.
        let wieder = lauf.spielstand(geraet: .mac)
        #expect(PlingySpielstand(spielstand: try #require(wieder.daten)) != nil)
    }

    static let standVorS0 = #"""
        {
          "deck": [],
          "durchlaufLeben": 3,
          "geraet": "Mac",
          "herzSplitter": 0,
          "kennung": "FD5AAA86-345C-4979-8A8D-63BF1BDA538A",
          "leben": 3,
          "modus": "schwarm",
          "perks": [
            {
              "perk": "wucht",
              "stapel": 2
            },
            {
              "perk": "takt",
              "stapel": 2
            },
            {
              "perk": "panzer",
              "stapel": 1
            },
            {
              "perk": "magnet",
              "stapel": 1
            }
          ],
          "punkte": 0,
          "runde": 2,
          "rundeOhneVerlust": true,
          "saat": 20261103,
          "schwarm": {
            "besiegt": 13,
            "erfahrung": 1,
            "feindschuesse": [],
            "funde": [
              {
                "art": "erfahrung",
                "menge": 1,
                "x": 20.76615646645209,
                "y": 118.3044578508827
              },
              {
                "art": "heilung",
                "menge": 1,
                "x": 23.76615646645209,
                "y": 118.3044578508827
              },
              {
                "art": "erfahrung",
                "menge": 1,
                "x": 57.736036701793516,
                "y": 126.72034647553821
              }
            ],
            "gegner": [
              {
                "art": "kriecher",
                "halbmesser": 5,
                "kennung": 13,
                "leben": 1,
                "maxLeben": 1,
                "punkte": 1,
                "tempo": 21.38529325012981,
                "x": 52.66382825398752,
                "y": 82.16521311449837
              },
              {
                "art": "sprinter",
                "halbmesser": 4,
                "kennung": 15,
                "leben": 1,
                "maxLeben": 1,
                "punkte": 2,
                "tempo": 33.14720453770121,
                "x": 37.98030164329871,
                "y": 49.015808023777424
              },
              {
                "art": "sprinter",
                "halbmesser": 4,
                "kennung": 16,
                "leben": 1,
                "maxLeben": 1,
                "punkte": 2,
                "tempo": 33.14720453770121,
                "x": 75.4225387946239,
                "y": 99.78287491373028
              },
              {
                "art": "sprinter",
                "halbmesser": 4,
                "kennung": 17,
                "leben": 1,
                "maxLeben": 1,
                "punkte": 2,
                "tempo": 33.14720453770121,
                "x": 3.606831265822112,
                "y": 137.8878303874452
              },
              {
                "art": "kriecher",
                "halbmesser": 5,
                "kennung": 18,
                "leben": 1,
                "maxLeben": 1,
                "punkte": 1,
                "tempo": 21.38529325012981,
                "x": -4.220943003839883,
                "y": 79.60812567929705
              }
            ],
            "kugeln": [
              {
                "restTreffer": 1,
                "schaden": 4,
                "vx": 88.75438230012442,
                "vy": 33.87712535802532,
                "x": 46.24252000844776,
                "y": 79.37298253432024
              }
            ],
            "leben": 3,
            "maxLeben": 5,
            "naechsteKennung": 19,
            "niveau": 3,
            "perks": [
              {
                "perk": "wucht",
                "stapel": 2
              },
              {
                "perk": "takt",
                "stapel": 4
              },
              {
                "perk": "panzer",
                "stapel": 1
              },
              {
                "perk": "magnet",
                "stapel": 1
              }
            ],
            "punkte": 15,
            "saat": 20261103,
            "spawnBis": 0.4417018350626434,
            "spieler": {
              "angriffBis": 0.27734946133333344,
              "schild": false,
              "schubBis": 0,
              "unverwundbarBis": 0,
              "x": 29.674277841082144,
              "y": 78.94917457775942
            },
            "stufe": 3,
            "wahl": [],
            "welle": 1,
            "wellenBis": 12,
            "zeit": 9.966666666666741,
            "zufall": {
              "zustand": 6503384058620773142
            },
            "zustand": "laeuft"
          },
          "staerkungen": [],
          "stand": 1794000000000,
          "sterneStufen": [],
          "verdienteSterne": 0,
          "waffe": "stakkato",
          "waffen": [
            "stakkato"
          ],
          "zustand": "laeuft"
        }
        """#
}

/// Die Texte des Modus: ein Katalog, Deutsch und Englisch, kein Text nur im Code.
@Suite struct PlingySchwarmTextTests {
    @Test func alleSchwarmTexteStehenAufDeutschUndEnglisch() {
        let deutsch = Locale(identifier: "de_DE")
        let englisch = Locale(identifier: "en_US")
        #expect(PlingySchwarmText.schluessel.count >= 20)
        #expect(Set(PlingySchwarmText.schluessel).count == PlingySchwarmText.schluessel.count,
                "Kein Schlüssel doppelt")
        for schluessel in PlingySchwarmText.schluessel {
            let de = PlingySchwarmText.wert(schluessel, sprache: deutsch)
            let en = PlingySchwarmText.wert(schluessel, sprache: englisch)
            #expect(!de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(!en.isEmpty, "Englisch fehlt: \(schluessel)")
            #expect(de != schluessel, "Kein deutscher Katalogwert für \(schluessel)")
            #expect(en != schluessel, "Kein englischer Katalogwert für \(schluessel)")
        }
        #expect(PlingySchwarmText.wert("plingy.modus.schwarm", sprache: englisch) == "SWARM")
        #expect(PlingySchwarmText.perkName(.panzer, sprache: deutsch) == "PANZERPLATTE")
        #expect(PlingySchwarmText.gegnerName(.brocken, sprache: englisch) == "HULK")
    }
}

/// Testhilfe: ein ganzer Schwarm-Durchgang, gemessen in Spielzeit und verlorenen Leben. `stehend` lässt Plingy ohne
/// Eingabe stehen (die Gabenwahl übernimmt dann die Bot-Reihenfolge, damit der Lauf nicht pausiert).
struct SchwarmMessung {
    let zeit: Double
    let verloren: Int
    let ergebnis: PlingySchwarm.Ergebnis?
    /// Verlorene Leben, bevor der Boss erscheint.
    let vorBoss: Int

    static func lauf(saat: UInt64, stufe: Int, stehend: Bool = false) -> SchwarmMessung {
        var spiel = PlingySchwarm(saat: saat, stufe: stufe)
        spiel.starten()
        var verloren = 0
        var vorBoss = 0
        var schritte = 0
        while spiel.zustand != .vorbei, schritte < 60 * 600 {
            let vorher = spiel.leben
            var eingabe = PlingySchwarm.Bot.eingabe(fuer: spiel)
            if stehend, spiel.zustand == .laeuft { eingabe = SchwarmEingabe() }
            spiel.schritt(dt: 1.0 / 60, eingabe: eingabe)
            verloren += max(0, vorher - spiel.leben)
            if spiel.boss == nil, spiel.zeit < PlingySchwarm.bossAb { vorBoss += max(0, vorher - spiel.leben) }
            schritte += 1
        }
        return SchwarmMessung(zeit: spiel.zeit, verloren: verloren, ergebnis: spiel.ergebnis, vorBoss: vorBoss)
    }

    static let saaten: [UInt64] = (1 ... 24).map { UInt64($0) * 7919 + 3 }
}

/// Dauer und Schwierigkeit eines ganzen Durchgangs, gemessen mit dem Bot und mit einem stehenden Spieler über
/// 24 Seeds auf den Modusstufen 1, 5 und 10. Die Zeilen `plingy.schwarm.mess` machen eine Balanceänderung messbar.
@Suite struct PlingySchwarmBalanceTests {
    /// Die mittlere Bot-Dauer vor der Neueinstellung (Spielzeit bis Modusende, 24 Seeds; Bossstart nach 150 s).
    static let dauerVorher: [Int: Double] = [1: 154.4, 5: 152.1, 10: 155.1]

    struct Auswertung {
        let laeufe: [SchwarmMessung]
        var mittlereZeit: Double { laeufe.map(\.zeit).reduce(0, +) / Double(laeufe.count) }
        var hoechsteZeit: Double { laeufe.map(\.zeit).max() ?? 0 }
        var mittlererVerlust: Double { Double(laeufe.map(\.verloren).reduce(0, +)) / Double(laeufe.count) }
        var siege: Int { laeufe.filter { $0.ergebnis == .gewonnen }.count }
        /// Die Dauer bis zum Modusende zählt nur gewonnene Läufe, damit ein früher Tod sie nicht verkürzt.
        var mittlereSiegZeit: Double {
            let zeiten = laeufe.filter { $0.ergebnis == .gewonnen }.map(\.zeit)
            return zeiten.isEmpty ? .infinity : zeiten.reduce(0, +) / Double(zeiten.count)
        }
        /// Der Median der Siegzeiten, robust gegen einzelne lange Bosskämpfe.
        var medianSiegZeit: Double {
            let zeiten = laeufe.filter { $0.ergebnis == .gewonnen }.map(\.zeit).sorted()
            return zeiten.isEmpty ? .infinity : zeiten[zeiten.count / 2]
        }
    }

    static func auswertung(stufe: Int, stehend: Bool) -> Auswertung {
        let laeufe = SchwarmMessung.saaten.map { SchwarmMessung.lauf(saat: $0, stufe: stufe, stehend: stehend) }
        let a = Auswertung(laeufe: laeufe)
        let format = "plingy.schwarm.mess stufe=%d %@ n=%d zeit_mittel=%.1f zeit_sieg=%.1f zeit_max=%.1f "
            + "verlust_mittel=%.2f siege=%d"
        print(String(format: format, stufe, stehend ? "stehend" : "bot", laeufe.count, a.mittlereZeit,
                     a.mittlereSiegZeit, a.hoechsteZeit, a.mittlererVerlust, a.siege))
        return a
    }

    @Test(arguments: [1, 5, 10])
    func einDurchgangIstDeutlichKuerzer(_ stufe: Int) throws {
        let bot = Self.auswertung(stufe: stufe, stehend: false)
        let vorher = try #require(Self.dauerVorher[stufe])
        #expect(bot.mittlereSiegZeit <= 0.6 * vorher,
                "Stufe \(stufe): \(bot.mittlereSiegZeit) s gegen vorher \(vorher) s")
        #expect(bot.hoechsteZeit <= 75, "Kein Durchgang über 75 s Spielzeit, Stufe \(stufe): \(bot.hoechsteZeit) s")
    }

    @Test func stufeEinsDauertFuenfzigSekundenOderWeniger() {
        let bot = Self.auswertung(stufe: 1, stehend: false)
        #expect(bot.medianSiegZeit >= 40 && bot.medianSiegZeit <= 50,
                "Der Bot braucht auf Stufe 1 im Median 40 bis 50 s: \(bot.medianSiegZeit) s")
    }

    @Test(arguments: [1, 5, 10])
    func werStehenBleibtVerliertLeben(_ stufe: Int) {
        let stehend = Self.auswertung(stufe: stufe, stehend: true)
        for (saat, lauf) in zip(SchwarmMessung.saaten, stehend.laeufe) {
            #expect(lauf.verloren >= 1, "Stufe \(stufe), Seed \(saat): stehend kein Leben verloren")
        }
        // Der Druck kommt schon aus den Wellen, nicht erst vom Boss.
        let vorBoss = Double(stehend.laeufe.map(\.vorBoss).reduce(0, +)) / Double(stehend.laeufe.count)
        #expect(vorBoss >= 2, "Stufe \(stufe): stehend vor dem Boss im Mittel nur \(vorBoss) Leben verloren")
    }

    @Test func stufeEinsBleibtSpielbar() {
        let bot = Self.auswertung(stufe: 1, stehend: false)
        #expect(Double(bot.siege) >= 0.8 * Double(bot.laeufe.count),
                "Der Bot übersteht Stufe 1 in mindestens 80 % der Seeds: \(bot.siege) von \(bot.laeufe.count)")
    }

    /// Konzept B.2 (Bahn S1): Stufe 1 ist fast ohne Verlust, höhere Stufen kosten mehr, aber nie viel.
    @Test func hoehereStufenKostenMehrLeben() {
        let eins = Self.auswertung(stufe: 1, stehend: false)
        let zehn = Self.auswertung(stufe: 10, stehend: false)
        #expect(eins.mittlererVerlust <= 0.35, "Stufe 1 kostet den Bot kaum etwas: \(eins.mittlererVerlust)")
        #expect(zehn.mittlererVerlust > eins.mittlererVerlust,
                "Stufe 10 kostet mehr als Stufe 1: \(zehn.mittlererVerlust) gegen \(eins.mittlererVerlust)")
        #expect(zehn.mittlererVerlust <= 1.2, "Stufe 10 bleibt fair: \(zehn.mittlererVerlust)")
    }

    @Test func gleicherSeedGleicherVerlauf() {
        var a = PlingySchwarm(saat: 909, stufe: 5)
        var b = PlingySchwarm(saat: 909, stufe: 5)
        a.starten()
        b.starten()
        PlingySchwarm.Bot.spiele(&a)
        PlingySchwarm.Bot.spiele(&b)
        #expect(a == b, "Gleicher Seed, gleicher Verlauf")
        #expect(a.zustand == .vorbei)
    }
}

/// Testhilfe: genug Erfahrung für den nächsten Aufstieg; der nächste Schritt öffnet die Wahl.
extension PlingySchwarm {
    mutating func aufstiegFuerTest() {
        erfahrung = PlingySchwarm.naechsteErfahrung(niveau: niveau)
        schritt(dt: 1.0 / 60)
    }
}

/// Testhilfe: erzwingt einen Aufstieg und nimmt genau die gewünschte Gabe.
private extension PlingySchwarm {
    mutating func aufstiegErzwingen(fuer perk: Perk) {
        erfahrung = PlingySchwarm.naechsteErfahrung(niveau: niveau)
        schritt(dt: 1.0 / 60)
        guard zustand == .aufstieg else { return }
        // Falls die Gabe nicht angeboten wurde: so lange neu würfeln, bis sie in der Wahl steht.
        var versuche = 0
        while !wahl.contains(perk), versuche < 50 {
            wahl = []
            zustand = .laeuft
            erfahrung = PlingySchwarm.naechsteErfahrung(niveau: niveau)
            schritt(dt: 1.0 / 60)
            versuche += 1
        }
        if let index = wahl.firstIndex(of: perk) { waehlePerk(index) }
    }
}


// MARK: - Bahn S1: neue Gegner, Horde, Bosse, Bonuswahl, Messung (Konzept C.4, D.3, B, A.3)

/// Ein Schwarm, in dem nur das Getestete geschieht: kein Nachschub, Plingy mit vielen Leben.
private func stiller(_ saat: UInt64 = 7, stufe: Int = 1, zeit: Double = 20) -> PlingySchwarm {
    var spiel = PlingySchwarm(saat: saat, stufe: stufe)
    spiel.starten()
    spiel.labSpringe(zeit: zeit)
    spiel.gegner = []
    spiel.spawnBis = 9999
    spiel.leben = 1000
    spiel.maxLeben = 1000
    // Ereignisse und Wände (Schwarm 2.0) haben eigene Tests; hier stören sie nur.
    spiel.ereignisplan = []
    spiel.waende = []
    return spiel
}

/// Die sechs neuen Gegner aus Konzept C.4, je mit ihrer Regel und ihrer Vorwarnung.
@Suite struct PlingySchwarmGegnerTests {
    @Test func neueArtenKommenMitStufeUndWelle() {
        var spiel = stiller(stufe: 1, zeit: 13)
        #expect(spiel.welle == 2)
        #expect(!spiel.istFrei(.spucker), "Spucker erst ab Welle 3")
        spiel.labSpringe(zeit: 19)
        #expect(spiel.istFrei(.spucker))
        #expect(!spiel.istFrei(.jaeger) && !spiel.istFrei(.spalter), "Jäger und Spalter erst ab Stufe 3")
        #expect(!spiel.istFrei(.sprengling) && !spiel.istFrei(.schirmer))
        var hoch = stiller(stufe: 5, zeit: 25)
        #expect(hoch.welle == 4)
        for art in [PlingySchwarm.Gegnerart.spucker, .jaeger, .spalter, .sprengling, .schirmer] {
            #expect(hoch.istFrei(art), "\(art) ist auf Stufe 5 in Welle 4 frei")
        }
        // Im Nachschub erscheinen die neuen Arten tatsächlich.
        var arten = Set<PlingySchwarm.Gegnerart>()
        for _ in 0 ..< 200 { arten.insert(hoch.naechsteArt()) }
        #expect(arten.isSuperset(of: [.spucker, .jaeger, .spalter, .sprengling, .schirmer, .kriecher, .sprinter]))
    }

    @Test func derSpuckerHaeltAbstandUndSchiesstNachDemLaden() throws {
        var spiel = stiller(31)
        spiel.spawne(art: .spucker, x: 50, y: 20)
        spiel.gegner[0].leben = 999
        var ladenSeit: Double?
        var ersterSchuss: Double?
        for _ in 0 ..< 60 * 8 {
            let vorher = spiel.feindschuesse.count
            if spiel.spuckerLaedt(spiel.gegner[0]), ladenSeit == nil { ladenSeit = spiel.zeit }
            spiel.schritt(dt: 1.0 / 60)
            if spiel.feindschuesse.count > vorher, ersterSchuss == nil {
                ersterSchuss = spiel.zeit
                let schuss = try #require(spiel.feindschuesse.last)
                let zuPlingy = (spiel.spieler.x - schuss.x) * schuss.vx + (spiel.spieler.y - schuss.y) * schuss.vy
                #expect(zuPlingy > 0, "Der Schuss fliegt auf Plingy zu")
                #expect(abs(hypot(schuss.vx, schuss.vy) - 42) < 0.01, "Tempo 42 auf Stufe 1")
            }
        }
        let laden = try #require(ladenSeit), schuss = try #require(ersterSchuss)
        #expect(schuss - laden >= 0.48, "Die Mündung leuchtet mindestens 0,5 s vorher: \(schuss - laden)")
        let g = spiel.gegner[0]
        let abstand = hypot(g.x - spiel.spieler.x, g.y - spiel.spieler.y)
        #expect(abstand >= 33 && abstand <= 39, "Er hält Abstand 38: \(abstand)")
        #expect(PlingySchwarm.spuckerSchuss(stufe: 10).takt == 1.6)
        #expect(PlingySchwarm.spuckerSchuss(stufe: 10).tempo == 55)
    }

    @Test func derJaegerBlinktUndSprintetSchnellerAlsPlingy() throws {
        var spiel = stiller(32, stufe: 3)
        spiel.spawne(art: .jaeger, x: 50, y: 40)
        spiel.gegner[0].leben = 999
        var blinkStart: Double?
        var sprintStart: Double?
        let start = (spiel.gegner[0].x, spiel.gegner[0].y)
        for _ in 0 ..< 60 * 2 {
            if spiel.jaegerBlinkt(spiel.gegner[0]), blinkStart == nil { blinkStart = spiel.zeit }
            spiel.schritt(dt: 1.0 / 60)
            if spiel.gegner[0].tempo > 0, sprintStart == nil { sprintStart = spiel.zeit }
            if sprintStart == nil {
                #expect(spiel.gegner[0].x == start.0 && spiel.gegner[0].y == start.1, "In der Pause steht er")
            }
        }
        let blinken = try #require(blinkStart), sprint = try #require(sprintStart)
        #expect(abs((sprint - blinken) - PlingySchwarm.jaegerBlinken) < 0.05, "0,3 s Blinken vor dem Sprung")
        #expect(PlingySchwarm.jaegerTempo > PlingySchwarm.spielerTempo, "Schneller als Plingy")
        #expect(hypot(spiel.gegner[0].x - start.0, spiel.gegner[0].y - start.1) > 40, "Er ist gesprungen")
    }

    @Test func derSpalterZerfaelltInDreiKriecher() {
        var spiel = stiller(33, stufe: 3)
        spiel.spawne(art: .spalter, x: 50, y: 60)
        let kennung = spiel.gegner[0].kennung
        spiel.besiegen([kennung])
        #expect(spiel.besiegt == 1)
        #expect(spiel.gegner.count == 3)
        #expect(spiel.gegner.allSatisfy { $0.art == .kriecher && hypot($0.x - 50, $0.y - 60) < 6 })
    }

    @Test func einBesiegterSprenglingTrifftGegnerImUmkreis() {
        var spiel = stiller(34, stufe: 4)
        spiel.spawne(art: .sprengling, x: 50, y: 60)
        spiel.spawne(art: .kriecher, x: 58, y: 60)
        spiel.spawne(art: .kriecher, x: 80, y: 60)
        spiel.gegner[1].leben = 2
        spiel.gegner[2].leben = 2
        let fern = spiel.gegner[2].kennung
        spiel.besiegen([spiel.gegner[0].kennung])
        #expect(spiel.besiegt == 2, "Der nahe Kriecher fällt mit")
        #expect(spiel.gegner.map(\.kennung) == [fern], "Der ferne bleibt")
        #expect(spiel.gegner.first?.leben == 2)
    }

    @Test func derSchirmerHalbiertAuchDieExplosion() {
        var spiel = stiller(40, stufe: 5)
        spiel.spawne(art: .sprengling, x: 50, y: 60)
        spiel.spawne(art: .schirmer, x: 70, y: 60)
        spiel.spawne(art: .kriecher, x: 58, y: 60)
        spiel.gegner[1].leben = 50
        spiel.gegner[2].leben = 5
        spiel.besiegen([spiel.gegner[0].kennung])
        #expect(spiel.gegner.map(\.leben) == [50, 4], "Der geschirmte Kriecher nimmt nur 1 statt 2")
    }

    @Test func einEliteIstNieEinSprengling() {
        var arten = Set<PlingySchwarm.Gegnerart>()
        for saat: UInt64 in 1 ... 60 {
            var spiel = stiller(saat, stufe: 10, zeit: 12.5)
            spiel.spawne()
            if let elite = spiel.gegner.first(where: \.istElite) { arten.insert(elite.art) }
        }
        #expect(!arten.isEmpty && !arten.contains(.sprengling))
    }

    @Test func derSprenglingWarntUndExplodiertNurImRadius() {
        // Nah genug: nach 0,6 s Aufblähen kostet die Explosion ein Leben, vorher nichts.
        var nah = stiller(35, stufe: 4)
        nah.spawne(art: .sprengling, x: nah.spieler.x, y: nah.spieler.y - 11)
        nah.gegner[0].leben = 999
        let leben = nah.leben
        var zuendet = false
        for schritt in 1 ... 60 {
            nah.schritt(dt: 1.0 / 60)
            if nah.gegner.first?.zuendet == true { zuendet = true }
            if Double(schritt) / 60 < PlingySchwarm.sprengAufblaehen - 0.02 {
                #expect(nah.leben == leben, "Während des Aufblähens kein Treffer")
            }
        }
        #expect(zuendet)
        #expect(nah.leben == leben - 1, "Die Explosion trifft")
        #expect(nah.gegner.isEmpty && nah.besiegt == 0, "Er ist weg und zählt nicht als besiegt")
        // Außerhalb des Radius bleibt Plingy heil.
        var fern = stiller(36, stufe: 4)
        fern.spawne(art: .sprengling, x: fern.spieler.x, y: fern.spieler.y - 13.5)
        fern.gegner[0].leben = 999
        for _ in 0 ..< 60 { fern.schritt(dt: 1.0 / 60) }
        #expect(fern.leben == 1000)
        #expect(fern.gegner.isEmpty)
    }

    @Test func derSchirmerHalbiertDenSchadenInSeinerNaehe() {
        var spiel = stiller(37, stufe: 5)
        spiel.spawne(art: .schirmer, x: 50, y: 60)
        spiel.spawne(art: .kriecher, x: 62, y: 60)
        spiel.spawne(art: .kriecher, x: 50, y: 100)
        for index in spiel.gegner.indices { spiel.gegner[index].leben = 50 }
        spiel.kugeln = [(50.0, 60.0), (62.0, 60.0), (50.0, 100.0)].map {
            PlingySchwarm.Kugel(x: $0.0, y: $0.1, vx: 0, vy: 0, schaden: 4, restTreffer: 1)
        }
        spiel.kugelnSchritt(dt: 0)
        #expect(spiel.gegner.map(\.leben) == [46, 48, 46], "Schirmer voll, Nachbar halb, ferner voll")
    }

    @Test func jedeDritteWelleBringtEinenEliteGegnerMitSicheremFund() throws {
        var spiel = stiller(38, zeit: 12.5)
        #expect(spiel.welle == 2)
        spiel.spawne()
        spiel.spawne()
        #expect(spiel.gegner.filter(\.istElite).count == 1, "Genau ein Elite-Gegner je dritter Welle")
        let elite = try #require(spiel.gegner.first)
        #expect(elite.istElite && elite.halbmesser >= 5)
        var normal = stiller(38, zeit: 12.5)
        normal.eliteWelle = 2
        normal.spawne(art: elite.art, x: 0, y: 0)
        #expect(elite.maxLeben == 5 * normal.gegner[0].maxLeben, "Fünffaches Leben")
        spiel.tropfen(bei: elite)
        #expect(spiel.funde.contains { $0.art == .truhe }, "Der Elite lässt sicher die Truhe fallen")
        var frueh = stiller(38, zeit: 7)
        frueh.spawne()
        #expect(!frueh.gegner[0].istElite, "Welle 1 hat keinen")
    }

    @Test func einNeuerEliteGegnerBekommtTonUndSchild() {
        let vorher = stiller(39, zeit: 12.5)
        var nachher = vorher
        nachher.spawne()
        #expect(nachher.gegner.first?.istElite == true)
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        let ereignisse = PlingyEffektSchicht.schwarm(vorher: vorher, nachher: nachher, effekte: &effekte,
                                                     zufall: &zufall, ruhig: false)
        #expect(ereignisse.contains(.sonderGegner))
        #expect(effekte.popups.contains { $0.text == "ELITE" })
    }
}

/// Die Horde: einmal je Durchgang dreifacher Nachschub nach einer Warnung, danach Ruhe und ein sicherer Fund.
@Suite struct PlingySchwarmHordeTests {
    @Test func dieHordeFolgtIhrerUhr() {
        var spiel = stiller(zeit: PlingySchwarm.hordeAb - 3.2)
        spiel.spawnBis = 0.1
        func zaehle(bis ende: Double) -> Int {
            let vorher = spiel.naechsteKennung
            while spiel.zeit < ende { spiel.schritt(dt: 1.0 / 60) }
            return spiel.naechsteKennung - vorher
        }
        let davor = zaehle(bis: PlingySchwarm.hordeAb)
        #expect(spiel.hordephase == .warnung)
        _ = zaehle(bis: PlingySchwarm.hordeAb + 1)
        #expect(spiel.hordephase == .ansturm)
        let ansturm = zaehle(bis: PlingySchwarm.hordeAb + 4)
        #expect(spiel.hordephase == .ruhe)
        let ruhe = zaehle(bis: PlingySchwarm.hordeAb + 5.99)
        #expect(ansturm >= 2 * davor, "Dreifacher Nachschub: \(ansturm) gegen \(davor) in 3 s davor")
        #expect(ruhe == 0, "In der Ruhe kommt niemand")
        func sichererFund(_ fund: PlingySchwarm.Fund) -> Bool {
            fund.art == .schild && fund.x == PlingySchwarm.feldBreite / 2 && fund.y == PlingySchwarm.feldHoehe / 2 + 20
        }
        #expect(!spiel.funde.contains(where: sichererFund))
        _ = zaehle(bis: PlingySchwarm.hordeAb + 6.05)
        #expect(spiel.hordephase == nil)
        #expect(spiel.funde.contains(where: sichererFund), "Danach ein sicherer Fund")
    }

    @Test func dieHordeKuendigtSichMitBannerUndTonAn() {
        var vorher = stiller(zeit: PlingySchwarm.hordeAb - 0.01)
        vorher.leben = 4
        vorher.maxLeben = 4
        var nachher = vorher
        nachher.schritt(dt: 1.0 / 60)
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        let ereignisse = PlingyEffektSchicht.schwarm(vorher: vorher, nachher: nachher, effekte: &effekte,
                                                     zufall: &zufall, ruhig: false)
        #expect(ereignisse.contains(.horde))
        #expect(effekte.einblendung?.schluessel == "plingy.schwarm.horde")
        #expect(effekte.einblendung?.text(sprache: Locale(identifier: "de")) == "HORDE")
        #expect(PlingySchwarm.hordeWarnung >= 0.5, "Mindestens 0,5 s Warnung")
    }
}

/// Zwei Bosse: der Rauschschwarm mit Phase 2 und ab Stufe 6 je Seed die Brutmutter.
@Suite struct PlingySchwarmBossTests {
    private func mitBoss(_ saat: UInt64, stufe: Int = 1) throws -> PlingySchwarm {
        var spiel = PlingySchwarm(saat: saat, stufe: stufe)
        spiel.starten()
        spiel.labKurzVorDemBoss()
        spiel.schritt(dt: 1.0 / 60)
        _ = try #require(spiel.boss)
        return spiel
    }

    @Test func unterDerHaelfteBeginntPhaseZweiMitTrabanten() throws {
        var spiel = try mitBoss(41)
        #expect(spiel.boss?.inZweiterPhase == false)
        var vorher = spiel
        spiel.labZweitePhase()
        let boss = try #require(spiel.boss)
        #expect(boss.inZweiterPhase)
        #expect(boss.leben * 2 < boss.maxLeben)
        #expect(boss.trabanten?.count == 2)
        #expect(boss.trabanten?.allSatisfy { $0.leben == 6 } == true, "6·√f Leben auf Stufe 1")
        let orte = spiel.trabantOrte(boss)
        #expect(orte.allSatisfy { abs(hypot($0.x - boss.x, $0.y - boss.y) - 14) < 0.001 }, "Radius 14")

        // Ein Trabant fängt den Schuss ab, der Boss bleibt unberührt.
        let ort = try #require(orte.first)
        spiel.kugeln = [PlingySchwarm.Kugel(x: ort.x, y: ort.y, vx: 0, vy: 0, schaden: 2, restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        #expect(spiel.boss?.leben == boss.leben)
        #expect(spiel.boss?.trabanten?.first?.leben == 4)

        // Der Wechsel kündigt sich an.
        vorher.zeit = spiel.zeit
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        let ereignisse = PlingyEffektSchicht.schwarm(vorher: vorher, nachher: spiel, effekte: &effekte,
                                                     zufall: &zufall, ruhig: false)
        #expect(ereignisse.contains(.bossPhase))
        #expect(effekte.einblendung?.text(sprache: Locale(identifier: "de")) == "RAUSCHSCHWARM · PHASE 2")
    }

    @Test func inPhaseZweiStuerztErOefterUndSchiesstDichter() throws {
        var eins = try mitBoss(42)
        var zwei = eins
        zwei.labZweitePhase()
        for spiel in [eins, zwei] {
            var boss = try #require(spiel.boss)
            boss.phase = 2.5
            #expect(spiel.bossStuerzt(boss) == boss.inZweiterPhase, "Bei 2,5 s stürzt nur Phase 2")
        }
        func ring(_ spiel: inout PlingySchwarm) -> Int {
            spiel.feindschuesse = []
            spiel.boss?.phase = 3.5
            spiel.boss?.brutBis = 0
            spiel.bossSchritt(dt: 1.0 / 60)
            return spiel.feindschuesse.count
        }
        #expect(ring(&eins) == 8)
        #expect(ring(&zwei) == 12)
    }

    @Test func dieBrutmutterWechseltJeSeedAbStufeSechs() {
        #expect(PlingySchwarm(saat: 3, stufe: 6).bossart == .brutmutter)
        #expect(PlingySchwarm(saat: 4, stufe: 6).bossart == .rauschschwarm)
        #expect(PlingySchwarm(saat: 3, stufe: 5).bossart == .rauschschwarm, "Vor Stufe 6 immer der Rauschschwarm")
        #expect(PlingySchwarm(saat: 5, stufe: 10).bossart == .brutmutter)
        #expect(PlingySchwarm(saat: 5, stufe: 9).bossart == .rauschschwarm)
        // Im selben Durchlauf (gleicher Seed) wechseln die Bosse mit der Stufe.
        let arten = (6 ... 10).map { PlingySchwarm(saat: 20_261_103, stufe: $0).bossart }
        #expect(arten == [.brutmutter, .rauschschwarm, .brutmutter, .rauschschwarm, .brutmutter])
    }

    @Test func einTrabantBleibtAufSeinerBahnWennDerAndereFaellt() throws {
        var spiel = try mitBoss(43)
        spiel.labZweitePhase()
        let boss = try #require(spiel.boss)
        let orte = spiel.trabantOrte(boss)
        let ersterOrt = try #require(orte.first), zweiterOrt = try #require(orte.last)
        let leben = try #require(boss.trabanten?.first).leben
        spiel.kugeln = [PlingySchwarm.Kugel(x: ersterOrt.x, y: ersterOrt.y, vx: 0, vy: 0, schaden: leben,
                                            restTreffer: 1)]
        let vorher = spiel
        spiel.kugelnSchritt(dt: 0)
        let nachher = try #require(spiel.boss)
        #expect(nachher.trabanten?.count == 1)
        let bleibt = try #require(spiel.trabantOrte(nachher).first)
        #expect(abs(bleibt.x - zweiterOrt.x) < 0.001 && abs(bleibt.y - zweiterOrt.y) < 0.001, "Kein Sprung")
        // Die Splitter erscheinen am gefallenen, nicht am bleibenden Trabanten.
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        _ = PlingyEffektSchicht.schwarm(vorher: vorher, nachher: spiel, effekte: &effekte, zufall: &zufall,
                                        ruhig: false)
        let splitter = effekte.splitter
        #expect(!splitter.isEmpty)
        #expect(splitter.allSatisfy { hypot($0.x - ersterOrt.x, $0.y - ersterOrt.y) < 3 })
    }

    @Test func dieBrutmutterSetztBrutUndSchiesstRingeMitLuecke() throws {
        var spiel = try mitBoss(3, stufe: 6)
        let boss = try #require(spiel.boss)
        #expect(boss.bossart == .brutmutter && boss.art == .brutmutter)
        #expect(abs(boss.x - 50) <= 6 && boss.y == 52, "Sie steht in der Mitte")
        spiel.leben = 1000
        spiel.maxLeben = 1000
        var ring: [PlingySchwarm.Feindschuss] = []
        for _ in 0 ..< 60 * 2 {
            let vorher = spiel.feindschuesse.count
            spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 50, zielY: 160))
            if spiel.feindschuesse.count >= vorher + 10, ring.isEmpty {
                ring = Array(spiel.feindschuesse.suffix(10))
            }
        }
        let brut = spiel.gegner.filter { $0.brut == true }
        #expect(!brut.isEmpty && brut.count <= PlingySchwarm.brutGrenze, "Brut: \(brut.count)")
        #expect(brut.allSatisfy { $0.art == .kriecher })
        #expect(ring.count == 10, "Ein Ring aus 10 Geschossen")
        let winkel = ring.map { atan2($0.vy, $0.vx) }.map { $0 < 0 ? $0 + 2 * .pi : $0 }.sorted()
        var luecken = zip(winkel.dropFirst(), winkel).map { $0 - $1 }
        luecken.append(winkel[0] + 2 * .pi - winkel[winkel.count - 1])
        let groesste = (luecken.max() ?? 0) * 180 / .pi
        #expect(abs(groesste - 60) < 0.5, "Lücke von 60°: \(groesste)")
        // Brut lässt nichts fallen.
        let funde = spiel.funde.count
        spiel.tropfen(bei: try #require(brut.first))
        #expect(spiel.funde.count == funde)
    }

    @Test func derBotBesiegtDieBrutmutter() {
        var gewonnen = 0
        for saat: UInt64 in [3, 5, 7, 9, 11, 13] {
            var spiel = PlingySchwarm(saat: saat, stufe: 6)
            spiel.starten()
            spiel.labKurzVorDemBoss()
            if PlingySchwarm.Bot.spiele(&spiel, maxSchritte: 60 * 120) == .gewonnen { gewonnen += 1 }
        }
        #expect(gewonnen >= 5, "Der Bot besiegt die Brutmutter in \(gewonnen) von 6")
    }
}

/// Konzept D.3: Sind alle Gaben voll, bietet der Aufstieg „+1 Splitter“ oder „+50 Punkte“.
@Suite struct PlingySchwarmBonusTests {
    @Test func volleGabenBietenSplitterOderPunkte() {
        var spiel = PlingySchwarm(saat: 51, stufe: 1)
        spiel.starten()
        spiel.labAlleGabenVoll()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.bietetBonus && spiel.wahl.isEmpty && spiel.zustand == .aufstieg)
        let punkte = spiel.punkte
        spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(perkWahl: 1))
        #expect(spiel.punkte == punkte + 50, "+50 Punkte")
        #expect(spiel.zustand == .laeuft && !spiel.bietetBonus)
        #expect(spiel.perks.allSatisfy { $0.stapel == $0.perk.stapelGrenze }, "Keine Gabe wächst")
        spiel.erfahrung = PlingySchwarm.naechsteErfahrung(niveau: spiel.niveau)
        spiel.schritt(dt: 1.0 / 60)
        spiel.waehleBonus(0)
        #expect(spiel.splitterGewonnen == 1)
        #expect(PlingySchwarm.Bot.eingabe(fuer: { var s = spiel; s.labAlleGabenVoll(); s.schritt(dt: 1.0 / 60)
            return s }()).perkWahl == 0, "Der Bot nimmt den Splitter")
    }

    @Test func derSplitterGehtAnDasHerzDesDurchlaufs() throws {
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten(ab: 2)
        lauf.laborSpringe(zu: .schwarm)
        let leben = lauf.leben
        #expect(lauf.herzSplitter == 0)
        for nummer in 1 ... PlingyDurchlauf.splitterJeLeben {
            lauf.laborSchwarm { $0.labAlleGabenVoll() }
            lauf.schritt(dt: 1.0 / 60)
            #expect(lauf.schwarm?.bietetBonus == true)
            let gewaehlt = lauf.schwarmPerkWaehlen(0)
            #expect(gewaehlt)
            if nummer < PlingyDurchlauf.splitterJeLeben {
                #expect(lauf.herzSplitter == nummer)
                #expect(lauf.ereignisse.contains(.herzSplitter))
            }
        }
        #expect(lauf.herzSplitter == 0)
        #expect(lauf.leben == leben + 1, "Drei Splitter ergeben ein Leben")
        #expect(lauf.schwarm?.leben == lauf.leben, "Der Schwarm trägt das neue Leben")
        // Ein weiterer Schritt hält das Leben (der Schwarm überschreibt es nicht).
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == leben + 1)

        // „+50 Punkte“ zählt in die Punkte des Schwarms.
        lauf.laborSchwarm { $0.labAlleGabenVoll() }
        lauf.schritt(dt: 1.0 / 60)
        let punkte = try #require(lauf.schwarm).punkte
        let punkteGewaehlt = lauf.schwarmBonusWaehlen(1)
        #expect(punkteGewaehlt)
        #expect(lauf.schwarm?.punkte == punkte + 50)
        #expect(lauf.herzSplitter == 0)
    }

    @Test func dieBonusTexteStehenImKatalog() {
        let de = Locale(identifier: "de"), en = Locale(identifier: "en")
        #expect(PlingySchwarmText.wert("plingy.schwarm.bonus.splitter", sprache: de) == "+1 SPLITTER")
        #expect(PlingySchwarmText.wert("plingy.schwarm.bonus.punkte", sprache: en) == "+50 POINTS")
        #expect(PlingySchwarmText.bossName(.brutmutter, sprache: de) == "BRUTMUTTER")
        #expect(PlingySchwarmText.gegnerName(.jaeger, sprache: de) == "JÄGER")
    }
}

/// Ein echter Stand aus dem Build 507553e3 (S0), gespeichert mitten im Bosskampf des Schwarms in Runde 3 mit 8
/// mitgebrachten Stapeln. Er kennt weder Bossart noch Phase 2 noch die neuen Gegner.
@Suite struct PlingySchwarmStandS0Tests {
    @Test func einStandAusS0WirdFortgesetzt() throws {
        let stand = try #require(PlingySpielstand(spielstand: Data(Self.standS0.utf8)), "S0-Stand gelesen")
        var lauf = PlingyDurchlauf(saat: 1)
        let fortgesetzt = lauf.fortsetzen(stand)
        #expect(fortgesetzt)
        let schwarm = try #require(lauf.schwarm)
        #expect(lauf.modus == .schwarm && lauf.runde == 3)
        #expect(schwarm.mitgebrachteStapel == 8)
        let boss = try #require(schwarm.boss, "Der Bosskampf läuft weiter")
        #expect(boss.art == nil && boss.bossart == .rauschschwarm)
        #expect(!boss.inZweiterPhase && boss.trabanten == nil)
        #expect(boss.leben == 80 && boss.maxLeben == 92)
        var schritte = 0
        while lauf.modus == .schwarm, lauf.zustand == .laeuft, schritte < 60 * 90 {
            PlingyRundeBot.schritt(&lauf)
            schritte += 1
            if let b = lauf.schwarm?.boss, b.inZweiterPhase { break }
        }
        #expect(lauf.schwarm?.boss?.inZweiterPhase == true || lauf.modus != .schwarm,
                "Der alte Boss erreicht Phase 2 oder fällt")
        let wieder = try #require(lauf.spielstand(geraet: .mac).daten)
        #expect(PlingySpielstand(spielstand: wieder) != nil, "Der fortgesetzte Stand wird wieder gelesen")
    }

    static let standS0 = #"""
        {
          "deck" : [
        
          ],
          "durchlaufLeben" : 5,
          "geraet" : "Mac",
          "herzSplitter" : 0,
          "kennung" : "77D9DD3A-73E9-4241-843D-DC1E90CB66C9",
          "leben" : 5,
          "modus" : "schwarm",
          "perks" : [
            {
              "perk" : "wucht",
              "stapel" : 3
            },
            {
              "perk" : "takt",
              "stapel" : 2
            },
            {
              "perk" : "panzer",
              "stapel" : 2
            },
            {
              "perk" : "reichweite",
              "stapel" : 1
            }
          ],
          "punkte" : 0,
          "runde" : 3,
          "rundeOhneVerlust" : true,
          "saat" : 20261103,
          "schwarm" : {
            "besiegt" : 58,
            "boss" : {
              "brutBis" : 0,
              "leben" : 80,
              "maxLeben" : 92,
              "phase" : 2.5166666666666626,
              "schussBis" : 0.8899999999999999,
              "winkel" : 2.7683333333333398,
              "x" : 62.39817681411944,
              "y" : 34.826274699286145
            },
            "erfahrung" : 16,
            "feindschuesse" : [
              {
                "vx" : -13.382926976096783,
                "vy" : 52.315363570871426,
                "x" : 71.00272396208702,
                "y" : 91.48314530508827
              },
              {
                "vx" : -24.477126373960512,
                "vy" : 48.133878759904306,
                "x" : 60.833041180712485,
                "y" : 87.65011756170156
              },
              {
                "vx" : -34.39140341448515,
                "vy" : 41.632095445487,
                "x" : 51.744953893564514,
                "y" : 81.69014952348564
              },
              {
                "vx" : 2.840804162185801,
                "vy" : 53.92522444748939,
                "x" : 62.44552355015587,
                "y" : 35.72502844007764
              },
              {
                "vx" : -8.995747869801997,
                "vy" : 53.24543661444568,
                "x" : 62.24824768295607,
                "y" : 35.71369864286024
              },
              {
                "vx" : -20.398658964107796,
                "vy" : 49.99894711357455,
                "x" : 62.05819916471764,
                "y" : 35.659590484512385
              }
            ],
            "funde" : [
              {
                "art" : "erfahrung",
                "menge" : 3,
                "x" : 43.99181860484751,
                "y" : 167.64374933361597
              },
              {
                "art" : "erfahrung",
                "menge" : 1,
                "x" : 74.23170675646094,
                "y" : 100.69360221136373
              },
              {
                "art" : "erfahrung",
                "menge" : 1,
                "x" : 78.73412223209053,
                "y" : 109.83061064478407
              },
              {
                "art" : "erfahrung",
                "menge" : 1,
                "x" : 70.99277214490863,
                "y" : 117.61039138347743
              },
              {
                "art" : "erfahrung",
                "menge" : 1,
                "x" : 76.11790841413875,
                "y" : 132.87167260951063
              },
              {
                "art" : "erfahrung",
                "menge" : 1,
                "x" : 99.79299034137179,
                "y" : 147.28803554797807
              }
            ],
            "gegner" : [
        
            ],
            "kugeln" : [
              {
                "restTreffer" : 1,
                "schaden" : 6,
                "vx" : 29.783187843180965,
                "vy" : -90.21065193145319,
                "x" : 67.85493754266291,
                "y" : 54.02371645025676
              }
            ],
            "leben" : 5,
            "maxLeben" : 5,
            "mitgebrachteStapel" : 8,
            "naechsteKennung" : 70,
            "niveau" : 11,
            "perks" : [
              {
                "perk" : "wucht",
                "stapel" : 4
              },
              {
                "perk" : "takt",
                "stapel" : 2
              },
              {
                "perk" : "panzer",
                "stapel" : 3
              },
              {
                "perk" : "reichweite",
                "stapel" : 1
              }
            ],
            "punkte" : 86,
            "saat" : 20261103,
            "spawnBis" : 0.013522012578616398,
            "spieler" : {
              "angriffBis" : -0.007469333333333283,
              "schild" : true,
              "schubBis" : 36.83333333333286,
              "unverwundbarBis" : 0,
              "x" : 51.68076214889766,
              "y" : 98.26218147291132
            },
            "stufe" : 4,
            "wahl" : [
        
            ],
            "welle" : 5,
            "wellenBis" : 36,
            "zeit" : 34.51666666666599,
            "zufall" : {
              "zustand" : 15005483167536113597
            },
            "zustand" : "laeuft"
          },
          "staerkungen" : [
        
          ],
          "stand" : 1794000000000,
          "sterneStufen" : [
        
          ],
          "verdienteSterne" : 0,
          "waffe" : "stakkato",
          "waffen" : [
            "stakkato"
          ],
          "zustand" : "laeuft"
        }
        """#
}

/// Konzept B und Schwarm 2.0 im echten Durchlauf mit dem Rundenbot, 24 Seeds (die Abnahme misst mit 96 Seeds per
/// `messen.sh`). Die Zeilen `plingy.schwarm.durchlauf` und `plingy.schwarm2` machen Änderungen messbar.
@Suite struct PlingySchwarmDurchlaufMessungTests {
    struct Ergebnis {
        var dauer = 0.0, verloren = 0, geheilt = 0, gewonnen = false, bosskampf: Double?
        /// Alle Treffer an Plingy, auch die, die ein Schild oder die Reserve fängt.
        var treffer = 0
    }

    static let saaten: [UInt64] = (1 ... 24).map { UInt64($0) &* 7919 &+ 20_261_109 }

    static func runde(fuer stufe: Int) -> Int {
        (1 ... 40).first { PlingyKurve.parameter($0).modusStufe == stufe } ?? 1
    }

    /// Wie `messung/PlingyUmfangMessung.swift`: Spielzeit ohne Gabenwahl, jede Ab- und Zunahme der Leben. `reaktion`:
    /// Der Bot entscheidet im Schwarm nur alle so vielen Bilder neu und hält dazwischen sein Ziel (15 = 0,25 s, die
    /// Reaktionszeit eines Menschen); 1 ist der perfekte Bot.
    static func spiele(_ lauf: inout PlingyDurchlauf, reaktion: Int = 1) -> Ergebnis {
        var e = Ergebnis()
        let start = lauf.verlauf.count
        var letzte = lauf.leben
        var bossSeit: Double?
        var schritte = 0
        var gehalten: PlingyEingabe?
        while lauf.verlauf.count == start, lauf.zustand == .laeuft, schritte < 60 * 400 {
            let wahl = lauf.schwarm?.zustand == .aufstieg
            let geschuetzt = lauf.schwarm?.spieler.unverwundbarBis ?? 0
            if reaktion > 1, lauf.modus == .schwarm, let schwarm = lauf.schwarm, schwarm.zustand == .laeuft {
                if schritte % reaktion == 0 || gehalten == nil {
                    let e = PlingySchwarm.Bot.eingabe(fuer: schwarm)
                    gehalten = PlingyEingabe(zielX: e.zielX, zielY: e.zielY)
                }
                lauf.schritt(dt: 1.0 / 60, eingabe: gehalten ?? PlingyEingabe())
            } else {
                PlingyRundeBot.schritt(&lauf)
            }
            if let nach = lauf.schwarm?.spieler.unverwundbarBis, nach > geschuetzt { e.treffer += 1 }
            schritte += 1
            if !wahl { e.dauer += 1.0 / 60 }
            e.verloren += max(0, letzte - lauf.leben)
            e.geheilt += max(0, lauf.leben - letzte)
            letzte = lauf.leben
            if bossSeit == nil, lauf.schwarm?.boss != nil { bossSeit = e.dauer }
        }
        e.gewonnen = lauf.verlauf.count > start && (lauf.verlauf.last?.gewonnen ?? false)
        if let bossSeit, e.gewonnen { e.bosskampf = e.dauer - bossSeit }
        return e
    }

    static func frisch(runde: Int, saat: UInt64, reaktion: Int = 1) -> Ergebnis {
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten(ab: runde)
        lauf.laborSpringe(zu: .schwarm)
        return spiele(&lauf, reaktion: reaktion)
    }

    static func mittel(_ werte: [Double]) -> Double { werte.isEmpty ? 0 : werte.reduce(0, +) / Double(werte.count) }

    /// Siege: Auf Stufe 1 und 5 mindestens 23 von 24. Auf Stufe 10 mindestens 20 (Nutzerentscheidung 26.11.2026,
    /// Schwarm 2.0): Kostet ein Durchgang dort im Mittel 0,7 bis 1,5 Leben, verliert der Bot mit 3 Leben einige.
    @Test(arguments: [(1, 0.2, 23), (5, 0.35, 23), (10, 0.5, 20)])
    func botNachKonzeptB(_ stufe: Int, _ hoechsterGewinn: Double, _ mindestSiege: Int) {
        let es = Self.saaten.map { Self.frisch(runde: Self.runde(fuer: stufe), saat: $0) }
        let dauer = Self.mittel(es.map(\.dauer))
        let verloren = Self.mittel(es.map { Double($0.verloren) })
        let geheilt = Self.mittel(es.map { Double($0.geheilt) })
        let siege = es.filter(\.gewonnen).count
        print(String(format: "plingy.schwarm.durchlauf stufe=%d n=%d dauer=%.1f verloren=%.2f geheilt=%.2f siege=%d",
                     stufe, es.count, dauer, verloren, geheilt, siege))
        #expect(dauer >= 40 && dauer <= 50, "Stufe \(stufe): Bot \(dauer) s")
        #expect(siege >= mindestSiege, "Stufe \(stufe): \(siege) von 24 gewonnen")
        #expect(geheilt <= hoechsterGewinn, "Stufe \(stufe): Lebensgewinn \(geheilt)")
    }

    /// Schwarm 2.0, Abnahme: Auf Stufe 10 kostet ein Durchgang den Rundenbot im Mittel 0,7 bis 1,5 Leben.
    @Test func stufeZehnKostetEtwaEinLeben() {
        let es = Self.saaten.map { Self.frisch(runde: Self.runde(fuer: 10), saat: $0) }
        let verloren = Self.mittel(es.map { Double($0.verloren) })
        print(String(format: "plingy.schwarm2 stufe=10 n=%d verloren=%.2f treffer=%.2f siege=%d", es.count, verloren,
                     Self.mittel(es.map { Double($0.treffer) }), es.filter(\.gewonnen).count))
        #expect(verloren >= 0.7 && verloren <= 1.5, "Stufe 10: \(verloren) Leben je Durchgang")
    }

    /// Schwarm 2.0: Ab Runde 3 wird kein Durchgang trivial. Kennzahl: Ein Durchgang ist trivial, wenn ein Spieler mit
    /// menschlicher Reaktionszeit (der Bot entscheidet nur alle 0,25 s neu) keinen einzigen Treffer nimmt, auch keinen,
    /// den ein Schild oder die Reserve fängt. Der perfekte Bot reagiert in jedem Bild und misst deshalb nicht, was
    /// für einen Menschen leicht ist. Ab Runde 5 sind höchstens 25 % der Durchgänge trivial und Plingy nimmt im Mittel
    /// mindestens einen Treffer; in Runde 3 und 4 höchstens die Hälfte (Nutzerentscheidung 26.11.2026: mehr Druck dort
    /// kostete auf Stufe 10 sofort Siege).
    @Test func abRundeDreiIstKeinDurchgangTrivial() {
        for runde in 1 ... 8 {
            let es = Self.saaten.map { Self.frisch(runde: runde, saat: $0, reaktion: 15) }
            let trivial = Double(es.filter { $0.treffer == 0 }.count) / Double(es.count)
            let treffer = Self.mittel(es.map { Double($0.treffer) })
            let stufe = PlingyKurve.parameter(runde).modusStufe
            print(String(format: "plingy.schwarm2 runde=%d stufe=%d n=%d treffer=%.2f verloren=%.2f trivial=%.2f "
                         + "siege=%d", runde, stufe, es.count, treffer, Self.mittel(es.map { Double($0.verloren) }),
                         trivial, es.filter(\.gewonnen).count))
            guard runde >= 3 else { continue }
            #expect(trivial <= (runde >= 5 ? 0.25 : 0.5), "Runde \(runde): \(Int(trivial * 100)) % trivial")
            if runde >= 5 { #expect(treffer >= 1, "Runde \(runde): im Mittel \(treffer) Treffer") }
        }
    }
}
