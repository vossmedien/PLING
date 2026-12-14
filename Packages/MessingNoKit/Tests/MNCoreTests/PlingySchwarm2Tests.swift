import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Ein Schwarm, in dem nur das Getestete geschieht: kein Nachschub, keine Ereignisse, keine Wände.
private func ruhigerSchwarm(_ saat: UInt64 = 7, stufe: Int = 1, zeit: Double = 2) -> PlingySchwarm {
    var spiel = PlingySchwarm(saat: saat, stufe: stufe)
    spiel.starten()
    spiel.labSpringe(zeit: zeit)
    spiel.gegner = []
    spiel.spawnBis = 9999
    spiel.leben = 1000
    spiel.maxLeben = 1000
    spiel.ereignisplan = []
    spiel.waende = []
    return spiel
}

/// Schwarm 2.0: Jede Gabe hat einen Haken, der in der Simulation wirkt (Liste in SCHWARM2.md).
@Suite struct PlingySchwarmHakenTests {
    /// Der Wert, den ein Haken trifft; „schlechter“ heißt je Art: Takt länger, Reichweite, Tempo und Kugeltempo
    /// kleiner, Gegner schneller.
    private func wert(_ spiel: PlingySchwarm, _ art: PlingySchwarm.Haken.Art) -> Double {
        switch art {
        case .takt: spiel.takt
        case .reichweite: spiel.reichweite
        case .tempo: spiel.tempo
        case .kugeltempo: spiel.kugeltempo
        case .gegnertempo: {
            var probe = spiel
            probe.spawne(art: .kriecher, x: 10, y: 10)
            return probe.gegner.last?.tempo ?? 0
        }()
        }
    }

    @Test(arguments: PlingySchwarm.Perk.allCases)
    func jedeGabeHatEinenWirksamenHaken(_ perk: PlingySchwarm.Perk) {
        let haken = perk.haken
        #expect(haken.jeStapel > 0)
        let ohne = ruhigerSchwarm(stufe: 10)
        var mit = ohne
        mit.perks = [.init(perk: perk, stapel: 1)]
        let vorher = wert(ohne, haken.art)
        let nachher = wert(mit, haken.art)
        switch haken.art {
        case .takt:
            // Takt selbst macht schneller, ist also hier nie dabei; die übrigen Takt-Haken verlängern ihn.
            #expect(abs(nachher - vorher * (1 + haken.jeStapel)) < 1e-9, "\(perk): Takt \(vorher) → \(nachher)")
        case .reichweite:
            let gabe = perk == .reichweite ? 5.0 : 0
            #expect(abs(nachher - (vorher + gabe - haken.jeStapel)) < 1e-9, "\(perk): Reichweite \(nachher)")
        case .tempo:
            #expect(abs(nachher - (vorher - haken.jeStapel)) < 1e-9, "\(perk): Tempo \(vorher) → \(nachher)")
        case .kugeltempo:
            #expect(abs(nachher - vorher * (1 - haken.jeStapel)) < 1e-9, "\(perk): Kugeltempo \(nachher)")
        case .gegnertempo:
            // Dazu kommt der Druck, der mit jedem Stapel des Durchgangs wächst.
            let erwartet = vorher * (1 + haken.jeStapel) * PlingySchwarm.druckFaktor(stapel: 1)
            #expect(abs(nachher - erwartet) < 1e-6, "\(perk): Gegnertempo \(vorher) → \(nachher)")
        }
        // Der Haken steht im Katalog, Deutsch und Englisch.
        for sprache in [Locale(identifier: "de"), Locale(identifier: "en")] {
            let text = PlingySchwarmText.perkHaken(perk, sprache: sprache)
            #expect(!text.isEmpty && !text.hasPrefix("plingy."), "\(perk): Haken-Text fehlt")
        }
    }

    /// Die Kugeln fliegen wirklich mit dem gebremsten Tempo (Durchschlag, Splitterschuss).
    @Test func kugelnFliegenMitDemKugeltempo() throws {
        var spiel = ruhigerSchwarm()
        spiel.perks = [.init(perk: .durchschlag, stapel: 2)]
        spiel.gegner = [PlingySchwarm.Gegner(kennung: 1, art: .kriecher, x: spiel.spieler.x, y: spiel.spieler.y - 30,
                                             leben: 99, maxLeben: 99, halbmesser: 5, tempo: 0, punkte: 1)]
        spiel.schritt(dt: 1.0 / 60)
        let kugel = try #require(spiel.kugeln.first)
        #expect(abs(hypot(kugel.vx, kugel.vy) - spiel.kugeltempo) < 1e-9)
        #expect(spiel.kugeltempo < 95)
    }

    /// Die Untergrenzen halten auch bei drei Gaben mit demselben Haken.
    @Test func hakenHabenUntergrenzen() {
        var spiel = ruhigerSchwarm()
        spiel.perks = [.init(perk: .panzer, stapel: 3), .init(perk: .zweiteLuft, stapel: 2),
                       .init(perk: .orbit, stapel: 3)]
        #expect(spiel.tempo == 40)
        spiel.perks = [.init(perk: .takt, stapel: 3), .init(perk: .schritt, stapel: 3),
                       .init(perk: .kettenblitz, stapel: 3)]
        #expect(spiel.reichweite == 26)
    }
}

/// Schwarm 2.0: vier Ereignisse, geseedet etwa alle 10 s, je 1,5 s vorher angekündigt.
@Suite struct PlingySchwarmEreignisTests {
    @Test func derPlanIstJeSeedGleichUndEtwaAlleZehnSekunden() {
        var verschieden = Set<[PlingySchwarm.Ereignis]>()
        var gesehen = Set<PlingySchwarm.Ereignis>()
        for saat in SchwarmMessung.saaten {
            var a = PlingySchwarm(saat: saat, stufe: 5)
            var b = PlingySchwarm(saat: saat, stufe: 5)
            a.starten()
            b.starten()
            let plan = a.ereignisplan ?? []
            #expect(plan == b.ereignisplan, "Seed \(saat): gleicher Plan")
            #expect(plan.count == 3 && Set(plan.map(\.art)).count == 3, "Drei verschiedene Ereignisse")
            for (eins, zwei) in zip(plan, plan.dropFirst()) {
                #expect(zwei.ab - eins.ab >= 8.5 && zwei.ab - eins.ab <= 11.5, "Abstand \(zwei.ab - eins.ab) s")
            }
            #expect(plan.allSatisfy { $0.ankuendigungAb > 3 && $0.bis < PlingySchwarm.bossAb })
            // Die Horde (19,2 bis 25,2 s) bleibt frei.
            #expect(plan.allSatisfy { $0.bis <= PlingySchwarm.hordeAb || $0.ankuendigungAb >= 25.2 - 1.5 })
            verschieden.insert(plan.map(\.art))
            gesehen.formUnion(plan.map(\.art))
            // Ein Neustart plant dasselbe.
            a.starten()
            #expect(a.ereignisplan == plan)
        }
        #expect(gesehen == Set(PlingySchwarm.Ereignis.allCases), "Alle vier kommen vor")
        #expect(verschieden.count >= 6, "Die Reihenfolge wechselt je Seed: \(verschieden.count)")
    }

    /// Ein ganzer Durchgang mit dem Bot: Ereignisse kommen zur geplanten Zeit, gleicher Seed → gleicher Verlauf.
    @Test func ereignisseLaufenReproduzierbarImDurchgang() {
        for saat in SchwarmMessung.saaten.prefix(8) {
            var a = PlingySchwarm(saat: saat, stufe: 6)
            var b = PlingySchwarm(saat: saat, stufe: 6)
            a.starten()
            b.starten()
            // Viele Leben, damit beide den ganzen Wellenteil erleben.
            a.maxLeben = 1000
            a.leben = 1000
            b.maxLeben = 1000
            b.leben = 1000
            var folgeA: [String] = []
            var folgeB: [String] = []
            for _ in 0 ..< 60 * 33 {
                a.schritt(dt: 1.0 / 60, eingabe: PlingySchwarm.Bot.eingabe(fuer: a))
                b.schritt(dt: 1.0 / 60, eingabe: PlingySchwarm.Bot.eingabe(fuer: b))
                if let art = a.aktivesEreignis?.art.rawValue, folgeA.last != art { folgeA.append(art) }
                if let art = b.aktivesEreignis?.art.rawValue, folgeB.last != art { folgeB.append(art) }
            }
            #expect(a == b, "Seed \(saat): gleicher Verlauf")
            // Der Plan bleibt der geplante; ein Ereignis, das ein Treffer im ersten Augenblick beendet, fehlt in der Folge.
            let plan = a.ereignisplan ?? []
            #expect(plan.map(\.art) == PlingySchwarm.ereignisplan(saat: saat).map(\.art)
                    && plan.map(\.ab) == PlingySchwarm.ereignisplan(saat: saat).map(\.ab))
            let gewirkt = plan.filter { ($0.abgebrochen ?? .infinity) > $0.ab + 1.0 / 60 }.map(\.art.rawValue)
            #expect(folgeA == folgeB && folgeA == gewirkt, "Seed \(saat): Folge \(folgeA)")
        }
    }

    @Test func jedesEreignisWirdEinundeinhalbSekundenVorherAngekuendigt() throws {
        var spiel = PlingySchwarm(saat: 77, stufe: 3)
        spiel.starten()
        spiel.maxLeben = 1000
        spiel.leben = 1000
        let plan = try #require(spiel.ereignisplan)
        var beginnAnkuendigung: [PlingySchwarm.Ereignis: Double] = [:]
        var beginnWirkung: [PlingySchwarm.Ereignis: Double] = [:]
        for _ in 0 ..< 60 * 31 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingySchwarm.Bot.eingabe(fuer: spiel))
            if let an = spiel.angekuendigtesEreignis, beginnAnkuendigung[an.slot.art] == nil {
                beginnAnkuendigung[an.slot.art] = spiel.zeit
            }
            if let aktiv = spiel.aktivesEreignis, beginnWirkung[aktiv.art] == nil { beginnWirkung[aktiv.art] = spiel.zeit }
        }
        for slot in plan {
            let an = try #require(beginnAnkuendigung[slot.art])
            let ab = try #require(beginnWirkung[slot.art])
            #expect(abs(ab - an - PlingySchwarm.ereignisAnkuendigung) < 0.05, "\(slot.art): \(ab - an) s Vorlauf")
        }
    }

    /// Im Durchlauf erscheint die Ankündigung als Einblendung mit dem Namen des Ereignisses, 1,5 s lang.
    @Test func dieAnkuendigungIstEineEinblendung() throws {
        var lauf = PlingyDurchlauf(saat: 20_261_103)
        lauf.starten(ab: 3)
        lauf.laborSpringe(zu: .schwarm)
        let plan = try #require(lauf.schwarm?.ereignisplan)
        var gezeigt: [String] = []
        var schritte = 0
        while (lauf.schwarm?.zeit ?? 99) < plan[2].ab, lauf.modus == .schwarm, schritte < 60 * 40 {
            PlingyRundeBot.schritt(&lauf)
            schritte += 1
            if let e = lauf.effekte.einblendung, e.schluessel.hasPrefix("plingy.schwarm.ereignis."),
               gezeigt.last != e.schluessel {
                #expect(e.dauer == PlingySchwarm.ereignisAnkuendigung && e.art == .warnung && e.istPlausibel)
                #expect(!e.text(sprache: Locale(identifier: "de")).isEmpty)
                gezeigt.append(e.schluessel)
            }
        }
        #expect(gezeigt == plan.map { "plingy.schwarm.ereignis.\($0.art.rawValue)" }, "\(gezeigt)")
    }

    @Test func einkreisenSchliesstEinenRingUmPlingy() {
        var spiel = ruhigerSchwarm(stufe: 10)
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .einkreisen, ab: spiel.zeit + 0.01)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.gegner.count == 7, "Stufe 10: 7 Kriecher im Ring")
        let abstaende = spiel.gegner.map { hypot($0.x - spiel.spieler.x, $0.y - spiel.spieler.y) }
        #expect(abstaende.allSatisfy { abs($0 - PlingySchwarm.einkreisRadius) < 2 })
        // Die Lücke zeigt zur Feldmitte: dort steht keiner.
        let luecke = PlingySchwarm.einkreisLuecke(spieler: (spiel.spieler.x, spiel.spieler.y))
        let winkel = spiel.gegner.map { atan2($0.y - spiel.spieler.y, $0.x - spiel.spieler.x) }
        #expect(winkel.allSatisfy { abs(remainder($0 - luecke, 2 * .pi)) >= PlingySchwarm.einkreisLueckeBreite(stufe: 10) / 2 - 0.01 })
        spiel.spieler.angriffBis = 9999
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        let danach = spiel.gegner.map { hypot($0.x - spiel.spieler.x, $0.y - spiel.spieler.y) }
        #expect(danach.allSatisfy { $0 < PlingySchwarm.einkreisRadius - 10 }, "Der Ring zieht sich zu")
    }

    @Test func spurtSchicktNurSchnelleLaeufer() {
        var spiel = ruhigerSchwarm(stufe: 5, zeit: 8)
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .spurt, ab: spiel.zeit)]
        spiel.spawnBis = 0
        spiel.spieler.angriffBis = 9999
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.gegner.count >= 4)
        #expect(spiel.gegner.allSatisfy { $0.art == .sprinter }, "\(spiel.gegner.map(\.art))")
    }

    /// Ein Treffer beendet das laufende Ereignis; der Plan danach bleibt.
    @Test func einTrefferBeendetDasEreignis() {
        var spiel = ruhigerSchwarm(stufe: 5, zeit: 8)
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .dunkel, ab: spiel.zeit),
                              PlingySchwarm.Ereignisslot(art: .spurt, ab: spiel.zeit + 10)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.aktivesEreignis?.art == .dunkel)
        spiel.spielerGetroffen()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.aktivesEreignis == nil, "Nach dem Treffer ist es vorbei")
        #expect(spiel.ereignisplan?.count == 2 && spiel.ereignisplan?[1].abgebrochen == nil)
        // Ein abgebrochener Plan bleibt im Spielstand lesbar (mit plausiblen Leben statt der 1000 des Helfers).
        spiel.maxLeben = 4
        spiel.leben = 3
        let daten = try? JSONEncoder().encode(spiel)
        let zurueck = daten.flatMap { try? JSONDecoder().decode(PlingySchwarm.self, from: $0) }
        #expect(zurueck?.ereignisplan == spiel.ereignisplan && zurueck?.istPlausibel == true)
    }

    /// Mit dem letzten Leben bleibt ein Ereignis aus: keine Ankündigung, keine Wirkung, kein Ring.
    @Test func mitDemLetztenLebenBleibtDasEreignisAus() {
        var spiel = ruhigerSchwarm(stufe: 5, zeit: 8)
        spiel.maxLeben = 4
        spiel.leben = 1
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .einkreisen, ab: spiel.zeit + 1.6)]
        for _ in 0 ..< 60 * 3 {
            spiel.schritt(dt: 1.0 / 60)
            #expect(spiel.angekuendigtesEreignis == nil && spiel.aktivesEreignis == nil)
        }
        #expect(spiel.gegner.isEmpty, "Kein Ring")
        // Mit zwei Leben kommt es.
        var mehr = ruhigerSchwarm(stufe: 5, zeit: 8)
        mehr.maxLeben = 4
        mehr.leben = 2
        mehr.ereignisplan = [PlingySchwarm.Ereignisslot(art: .einkreisen, ab: mehr.zeit + 1.6)]
        for _ in 0 ..< 60 * 2 { mehr.schritt(dt: 1.0 / 60) }
        #expect(mehr.aktivesEreignis?.art == .einkreisen && !mehr.gegner.isEmpty)
        // Fällt Plingy während der Ankündigung auf das letzte Leben, bleibt das Ereignis aus.
        var knapp = ruhigerSchwarm(stufe: 5, zeit: 8)
        knapp.maxLeben = 4
        knapp.leben = 2
        knapp.ereignisplan = [PlingySchwarm.Ereignisslot(art: .einkreisen, ab: knapp.zeit + 1.0)]
        knapp.schritt(dt: 1.0 / 60)
        #expect(knapp.angekuendigtesEreignis != nil)
        knapp.spielerGetroffen()
        #expect(knapp.leben == 1 && knapp.angekuendigtesEreignis == nil)
        for _ in 0 ..< 60 * 2 { knapp.schritt(dt: 1.0 / 60) }
        #expect(knapp.aktivesEreignis == nil && knapp.gegner.isEmpty, "Kein Ring")
    }

    /// Ein Stand von vor Schwarm 2.0 mit drei vollen alten Gaben und einer Wahl aus lauter neuen bleibt nicht im
    /// Aufstieg stehen: Die Wahl wird neu gezogen.
    @Test func eineAlteWahlOhneErlaubteKarteWirdNeuGezogen() {
        var spiel = ruhigerSchwarm(stufe: 5, zeit: 8)
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 5), PlingySchwarm.PerkStufe(perk: .takt, stapel: 5),
                       PlingySchwarm.PerkStufe(perk: .panzer, stapel: 4), PlingySchwarm.PerkStufe(perk: .orbit, stapel: 1)]
        spiel.wahl = [.reichweite, .schritt, .magnet]
        spiel.zustand = .aufstieg
        spiel.waehlePerk(0)
        #expect(spiel.perks.count == 4, "Keine fünfte Gabe")
        #expect(spiel.zustand == .aufstieg)
        #expect(spiel.wahl.allSatisfy { spiel.istWaehlbar($0) })
        #expect(!spiel.wahl.isEmpty || spiel.bietetBonus, "Neue Wahl oder Bonuswahl")
    }

    @Test func splitterTeiltBesiegteGegner() {
        var spiel = ruhigerSchwarm(stufe: 5, zeit: 8)
        spiel.spieler.angriffBis = 9999
        spiel.spawne(art: .brocken, x: 50, y: 60)
        let brocken = spiel.gegner[0]
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .splitter, ab: spiel.zeit)]
        spiel.besiegen([brocken.kennung])
        let teile = spiel.gegner
        #expect(teile.count == 2 && teile.allSatisfy { $0.geteilt == true && $0.art == .kriecher })
        #expect(teile.allSatisfy { $0.maxLeben == max(1, brocken.maxLeben / 4) })
        // Teilstücke teilen sich nicht weiter und lassen nichts fallen.
        let funde = spiel.funde.count
        spiel.besiegen(Set(teile.map(\.kennung)))
        #expect(spiel.gegner.isEmpty && spiel.funde.count == funde)
        // Ohne Ereignis teilt sich nichts.
        spiel.ereignisplan = []
        spiel.spawne(art: .kriecher, x: 50, y: 60)
        spiel.besiegen([spiel.gegner[0].kennung])
        #expect(spiel.gegner.isEmpty)
        // Auf Stufe 1 zerfällt ein Gegner nur in ein Teilstück.
        var leicht = ruhigerSchwarm(stufe: 1, zeit: 8)
        leicht.spawne(art: .brocken, x: 50, y: 60)
        leicht.ereignisplan = [PlingySchwarm.Ereignisslot(art: .splitter, ab: leicht.zeit)]
        leicht.besiegen([leicht.gegner[0].kennung])
        #expect(leicht.gegner.count == 1)
    }

    @Test func imDunkelTrifftPlingyNurImLichtkegel() {
        var spiel = ruhigerSchwarm(stufe: 1, zeit: 8)
        spiel.perks = [.init(perk: .reichweite, stapel: 3)]
        spiel.gegner = [PlingySchwarm.Gegner(kennung: 1, art: .kriecher, x: spiel.spieler.x, y: spiel.spieler.y - 45,
                                             leben: 99, maxLeben: 99, halbmesser: 5, tempo: 0, punkte: 1)]
        #expect(spiel.naechstesZiel() != nil, "Ohne Dunkel in Reichweite")
        spiel.ereignisplan = [PlingySchwarm.Ereignisslot(art: .dunkel, ab: spiel.zeit)]
        #expect(spiel.wirksameReichweite == PlingySchwarm.lichtRadius)
        #expect(spiel.naechstesZiel() == nil, "Im Dunkel außerhalb des Lichtkegels")
        spiel.gegner[0].y = spiel.spieler.y - 20
        #expect(spiel.naechstesZiel() != nil, "Im Lichtkegel trifft er")
    }

    @Test func einAlterStandOhnePlanHatKeineEreignisse() throws {
        var spiel = PlingySchwarm(saat: 9, stufe: 3)
        spiel.starten()
        spiel.ereignisplan = nil
        spiel.waende = nil
        var daten = try #require(spiel.spielstand)
        var json = try #require(String(data: daten, encoding: .utf8))
        json = json.replacingOccurrences(of: "\"ereignisplan\":null,", with: "")
        daten = Data(json.utf8)
        let geladen = try #require(PlingySchwarm(spielstand: daten))
        #expect(geladen.aktivesEreignis == nil && geladen.stehendeWaende.isEmpty)
        // Der neue Stand mit Plan und Wänden übersteht Speichern und Laden.
        var neu = PlingySchwarm(saat: 9, stufe: 3)
        neu.starten()
        let neuDaten = try #require(neu.spielstand)
        let wieder = try #require(PlingySchwarm(spielstand: neuDaten))
        #expect(wieder == neu && wieder.ereignisplan != nil && wieder.waende != nil)
    }
}

/// Schwarm 2.0: Wandsegmente tauchen auf, verschwinden und halten Plingy und Gegner auf.
@Suite struct PlingySchwarmWandTests {
    @Test func zweiOderDreiWaendeJeSeedImWellenteil() {
        var anzahlen = Set<Int>()
        for saat in SchwarmMessung.saaten {
            let waende = PlingySchwarm.waende(saat: saat)
            #expect(waende == PlingySchwarm.waende(saat: saat), "Seed \(saat): reproduzierbar")
            anzahlen.insert(waende.count)
            #expect((2 ... 3).contains(waende.count))
            for wand in waende {
                #expect(wand.ab >= 3 && wand.bis < PlingySchwarm.bossAb && wand.bis - wand.ab >= 5)
                #expect(wand.x - wand.halbBreite > 0 && wand.x + wand.halbBreite < PlingySchwarm.feldBreite)
                #expect(wand.istPlausibel)
            }
        }
        #expect(anzahlen == [2, 3])
    }

    @Test func eineWandTauchtAufUndVerschwindet() throws {
        var spiel = PlingySchwarm(saat: 5, stufe: 1)
        spiel.starten()
        let wand = try #require(spiel.waende?.first)
        spiel.labSpringe(zeit: wand.ab - 0.5)
        #expect(!spiel.stehendeWaende.contains(wand) && spiel.kommendeWaende.contains(wand), "Erst der Umriss")
        spiel.labSpringe(zeit: wand.ab + 0.1)
        #expect(spiel.stehendeWaende.contains(wand))
        spiel.labSpringe(zeit: wand.bis + 0.1)
        #expect(!spiel.stehendeWaende.contains(wand), "Danach ist sie fort")
        spiel.labKurzVorDemBoss()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.boss != nil && spiel.stehendeWaende.isEmpty, "Im Bosskampf stehen keine Wände")
    }

    @Test func plingyKommtNichtDurchDieWand() {
        var spiel = ruhigerSchwarm()
        spiel.waende = [PlingySchwarm.Wand(x: 50, y: 100, halbBreite: 20, halbHoehe: 1.6, ab: 0, bis: 30)]
        spiel.spieler.x = 50
        spiel.spieler.y = 120
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 50, zielY: 70)) }
        #expect(spiel.spieler.y >= 100 + 1.6 + PlingySchwarm.spielerHalb - 1e-6, "Plingy bleibt unter der Wand")
        // Zur Seite gleitet er an ihr entlang und kommt um sie herum.
        for _ in 0 ..< 240 { spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 90, zielY: 70)) }
        #expect(spiel.spieler.y < 100, "Um das Ende herum: \(spiel.spieler.x), \(spiel.spieler.y)")
    }

    @Test func gegnerLaufenUmDieWandHerum() {
        var spiel = ruhigerSchwarm()
        spiel.spieler.angriffBis = 9999
        spiel.waende = [PlingySchwarm.Wand(x: 50, y: 100, halbBreite: 18, halbHoehe: 1.6, ab: 0, bis: 30)]
        spiel.spieler.x = 50
        spiel.spieler.y = 130
        spiel.gegner = [PlingySchwarm.Gegner(kennung: 1, art: .kriecher, x: 50, y: 70, leben: 99, maxLeben: 99,
                                             halbmesser: 5, tempo: 20, punkte: 1)]
        var durchgedrungen = false
        for _ in 0 ..< 60 * 6 {
            spiel.schritt(dt: 1.0 / 60, eingabe: SchwarmEingabe(zielX: 50, zielY: 130))
            guard let g = spiel.gegner.first else { break }
            if abs(g.x - 50) < 18, abs(g.y - 100) < 1.6 + 5 - 1e-6 { durchgedrungen = true }
        }
        #expect(!durchgedrungen, "Der Gegner steckt nie in der Wand")
        #expect(spiel.leben < 1000, "Er findet um die Wand herum zu Plingy")
    }

    @Test func eineAuftauchendeWandSchiebtPlingyHeraus() {
        var spiel = ruhigerSchwarm()
        spiel.spieler.x = 50
        spiel.spieler.y = 100
        spiel.waende = [PlingySchwarm.Wand(x: 50, y: 100.5, halbBreite: 20, halbHoehe: 1.6, ab: spiel.zeit + 0.001,
                                           bis: 30)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(abs(spiel.spieler.y - 100.5) >= 1.6 + PlingySchwarm.spielerHalb - 1e-6)
    }
}
