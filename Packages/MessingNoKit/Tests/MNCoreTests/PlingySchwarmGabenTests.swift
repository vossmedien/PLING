import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Ein Schwarm, in dem nur das Getestete geschieht: kein Nachschub, keine Wellen, Plingy mit vielen Leben.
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

private func testGegner(_ x: Double, _ y: Double, leben: Int = 1, kennung: Int,
                        art: PlingySchwarm.Gegnerart = .kriecher) -> PlingySchwarm.Gegner {
    PlingySchwarm.Gegner(kennung: kennung, art: art, x: x, y: y, leben: leben, maxLeben: leben,
                         halbmesser: art == .brocken ? 8 : 5, tempo: 0, punkte: 1)
}

/// Konzept C.4 (Bahn S2): die sechs neuen Gaben mit ihren Zahlen.
@Suite struct PlingySchwarmNeueGabenTests {
    @Test func dieSechsNeuenGabenTragenStufeUndStapelgrenze() {
        #expect(PlingySchwarm.Perk.kettenblitz.abStufe == 1)
        #expect(PlingySchwarm.Perk.orbit.abStufe == 1)
        #expect(PlingySchwarm.Perk.rueckstoss.abStufe == 1)
        #expect(PlingySchwarm.Perk.splitterschuss.abStufe == 3)
        #expect(PlingySchwarm.Perk.zweiteLuft.abStufe == 3)
        #expect(PlingySchwarm.Perk.wagnis.abStufe == 4)
        #expect(PlingySchwarm.Perk.kettenblitz.stapelGrenze == 3)
        #expect(PlingySchwarm.Perk.orbit.stapelGrenze == 3)
        #expect(PlingySchwarm.Perk.rueckstoss.stapelGrenze == 3)
        #expect(PlingySchwarm.Perk.splitterschuss.stapelGrenze == 3)
        #expect(PlingySchwarm.Perk.zweiteLuft.stapelGrenze == 2)
        #expect(PlingySchwarm.Perk.wagnis.stapelGrenze == 1)
        // „ab Stufe“ gilt für die Wahl: auf Stufe 1 fehlen die späten Gaben, auf Stufe 4 sind alle da.
        var frueh = stiller(stufe: 1)
        frueh.perks = []
        #expect(!frueh.istWaehlbar(.splitterschuss) && !frueh.istWaehlbar(.zweiteLuft) && !frueh.istWaehlbar(.wagnis))
        #expect(frueh.istWaehlbar(.kettenblitz) && frueh.istWaehlbar(.orbit) && frueh.istWaehlbar(.rueckstoss))
        var spaet = stiller(stufe: 4)
        spaet.perks = []
        for perk in [PlingySchwarm.Perk.splitterschuss, .zweiteLuft, .wagnis] {
            #expect(spaet.istWaehlbar(perk), "\(perk) ist auf Stufe 4 wählbar")
        }
        // Die Stapelgrenze deckelt die Wahl.
        spaet.perks = [PlingySchwarm.PerkStufe(perk: .wagnis, stapel: 1)]
        #expect(!spaet.istWaehlbar(.wagnis))
    }

    @Test func kettenblitzSpringtMitSechzigProzentSchaden() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .kettenblitz, stapel: 3)]
        spiel.spieler.x = 50
        spiel.spieler.y = 150
        spiel.gegner = [
            testGegner(50, 100, leben: 99, kennung: 1),
            testGegner(50, 95, leben: 99, kennung: 2),
            testGegner(50, 90, leben: 99, kennung: 3),
            testGegner(50, 80, leben: 99, kennung: 4),
            testGegner(80, 100, leben: 99, kennung: 5),
        ]
        let schaden = spiel.schaden
        #expect(spiel.kettenblitzSpruenge == 3)
        spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: schaden, restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        #expect(spiel.gegner[0].leben == 99 - schaden, "Das Ziel nimmt vollen Schaden")
        let sprung = max(1, Int((Double(schaden) * 0.6).rounded()))
        #expect(spiel.gegner[1].leben == 99 - sprung && spiel.gegner[2].leben == 99 - sprung
                && spiel.gegner[3].leben == 99 - sprung, "Drei Sprünge mit 60 % Schaden")
        #expect(spiel.gegner[4].leben == 99, "Der Gegner außerhalb von 14 Einheiten bleibt heil")
    }

    @Test func rueckstossSchiebtVierSechsAchtEinheiten() {
        for (stapel, erwartet) in [(1, 4.0), (2, 6.0), (3, 8.0)] {
            var spiel = stiller()
            spiel.perks = [PlingySchwarm.PerkStufe(perk: .rueckstoss, stapel: stapel)]
            spiel.spieler.x = 50
            spiel.spieler.y = 150
            spiel.gegner = [testGegner(50, 100, leben: 99, kennung: 1)]
            spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: 1, restTreffer: 1)]
            spiel.kugelnSchritt(dt: 0)
            #expect(abs(spiel.gegner[0].y - (100 - erwartet)) < 0.001,
                    "Stapel \(stapel): \(spiel.gegner[0].y)")
            #expect(spiel.rueckstoss == erwartet)
        }
    }

    @Test func orbitFunkenKreisenInSechzehnSekundenUndTreffen() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .orbit, stapel: 2)]
        spiel.spieler.x = 50
        spiel.spieler.y = 120
        #expect(spiel.orbitFunken == 2)
        #expect(PlingySchwarm.orbitUmlauf == 1.6)
        let orte = spiel.orbitOrte()
        #expect(orte.count == 2)
        for ort in orte {
            #expect(abs(hypot(ort.x - 50, ort.y - 120) - 12) < 0.001, "Radius 12")
        }
        // Ein Umlauf bringt jeden Funken an seinen Startort zurück.
        let spaeter = spiel.orbitOrte()
        spiel.zeit += PlingySchwarm.orbitUmlauf
        let nachher = spiel.orbitOrte()
        for (a, b) in zip(spaeter, nachher) {
            #expect(abs(a.x - b.x) < 0.001 && abs(a.y - b.y) < 0.001)
        }
        // Ein Gegner auf der Bahn nimmt 1 Schaden, aber nicht in jedem Bild.
        spiel.zeit = 20
        let treffer = spiel.orbitOrte()[0]
        spiel.gegner = [testGegner(treffer.x, treffer.y, leben: 5, kennung: 1)]
        spiel.orbitSchritt()
        #expect(spiel.gegner[0].leben == 4, "1 Schaden je Berührung")
        spiel.orbitSchritt()
        #expect(spiel.gegner[0].leben == 4, "Derselbe Funke trifft nicht sofort wieder")
        spiel.zeit += PlingySchwarm.orbitUmlauf
        spiel.orbitSchritt()
        #expect(spiel.gegner[0].leben < 4, "Nach dem Umlauf trifft er wieder")
    }

    @Test func splitterschussWirftDreiBisFuenfSplitterMitHalbenSchaden() {
        for (stapel, anzahl) in [(1, 3), (2, 4), (3, 5)] {
            var spiel = stiller(stufe: 3)
            spiel.perks = [PlingySchwarm.PerkStufe(perk: .splitterschuss, stapel: stapel)]
            spiel.spieler.x = 50
            spiel.spieler.y = 150
            spiel.gegner = [testGegner(50, 100, leben: 1, kennung: 1)]
            for nummer in 1 ... 6 {
                spiel.gegner.append(testGegner(50, 100 - Double(nummer) * 3.5, leben: 99, kennung: nummer + 1))
            }
            spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: 2, restTreffer: 1)]
            spiel.kugelnSchritt(dt: 0)
            #expect(spiel.splitterschussSplitter == anzahl)
            let halb = Int((2.0 * 0.5).rounded())
            let getroffen = spiel.gegner.filter { $0.leben == 99 - halb }.count
            #expect(getroffen == anzahl, "Stapel \(stapel): \(getroffen) Splittertreffer, Leben \(spiel.gegner.map(\.leben))")
            // Reichweite 18: der Gegner bei 40 Einheiten bleibt heil.
            #expect(spiel.gegner.last?.leben == 99)
        }
    }

    @Test func zweiteLuftVerlaengertUndStoesst() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .zweiteLuft, stapel: 2)]
        spiel.spieler.x = 50
        spiel.spieler.y = 120
        spiel.gegner = [testGegner(60, 120, leben: 99, kennung: 1),
                        testGegner(80, 120, leben: 99, kennung: 2)]
        spiel.spieler.unverwundbarBis = 0
        spiel.spielerGetroffen()
        #expect(abs(spiel.spieler.unverwundbarBis - spiel.zeit - PlingySchwarm.unverwundbarDauer - 2) < 0.001,
                "Grundschutz plus 2 s aus zwei Stapeln")
        #expect(spiel.leben == 999)
        #expect(abs(spiel.gegner[0].x - 66) < 0.001, "Stoßwelle schiebt 6 Einheiten nach außen")
        #expect(spiel.gegner[1].x == 80, "Außerhalb von 16 Einheiten bleibt er stehen")
    }

    @Test func wagnisHebtSchadenUndGegnertempo() {
        var mit = stiller(stufe: 4)
        var ohne = stiller(stufe: 4)
        mit.perks = [PlingySchwarm.PerkStufe(perk: .wagnis, stapel: 1)]
        mit.spawne(art: .kriecher, x: 10, y: 10)
        ohne.spawne(art: .kriecher, x: 10, y: 10)
        #expect(mit.schaden == Int((Double(PlingySchwarm.grundSchaden) * 1.5).rounded()), "50 % mehr Schaden")
        // Dazu der Druck aus einem Stapel dieses Durchgangs (Schwarm 2.0).
        #expect(abs((mit.gegner.last?.tempo ?? 0) - (ohne.gegner.last?.tempo ?? 0) * 1.15
                    * PlingySchwarm.druckFaktor(stapel: 1)) < 0.001, "Gegnertempo 15 % höher")
        #expect(PlingySchwarm.Perk.wagnis.stapelGrenze == 1, "Höchstens ein Stapel")
        mit.perks = [PlingySchwarm.PerkStufe(perk: .wagnis, stapel: 1)]
        #expect(mit.istWaehlbar(.wagnis) == false)
    }

    /// Jede der sechs neuen Gaben erscheint über 24 Seeds mindestens einmal in der Gabenwahl.
    @Test func jedeNeueGabeErscheintUeberVierundzwanzigSeeds() {
        var gesehen = Set<PlingySchwarm.Perk>()
        for nummer in 1 ... 24 {
            var spiel = PlingySchwarm(saat: UInt64(nummer) &* 7919 &+ 20_261_109, stufe: 10)
            spiel.starten()
            var schritte = 0
            while spiel.zustand != .vorbei, schritte < 60 * 400 {
                if spiel.zustand == .aufstieg {
                    gesehen.formUnion(spiel.wahl)
                    spiel.schritt(dt: 1.0 / 60, eingabe: PlingySchwarm.Bot.eingabe(fuer: spiel))
                } else {
                    spiel.schritt(dt: 1.0 / 60, eingabe: PlingySchwarm.Bot.eingabe(fuer: spiel))
                }
                schritte += 1
            }
        }
        let neue: [PlingySchwarm.Perk] = [.kettenblitz, .orbit, .rueckstoss, .splitterschuss,
                                          .zweiteLuft, .wagnis]
        for perk in neue {
            #expect(gesehen.contains(perk), "\(perk) erscheint in 24 Seeds nicht in der Wahl")
        }
    }

    /// Ein Stand von vor dem Auftrag (S0/S1) wird fortgesetzt und lässt sich wieder speichern.
    @Test func einStandVonVorDemAuftragWirdFortgesetzt() throws {
        let stand = try #require(PlingySpielstand(spielstand: Data(PlingySchwarmStandS0Tests.standS0.utf8)))
        var lauf = PlingyDurchlauf(saat: 1)
        let fortgesetzt = lauf.fortsetzen(stand)
        #expect(fortgesetzt)
        let schwarm = try #require(lauf.schwarm)
        #expect(lauf.modus == .schwarm)
        #expect(schwarm.runde == nil, "Der alte Stand kennt die Runde nicht")
        let vorher = schwarm.zeit
        for _ in 0 ..< 120 { PlingyRundeBot.schritt(&lauf) }
        #expect((lauf.schwarm?.zeit ?? 0) > vorher, "Der Schwarm läuft weiter")
        #expect(PlingySpielstand(spielstand: try #require(lauf.spielstand(geraet: .mac).daten)) != nil)
    }
}

/// Konzept C.4 (Bahn S2): die drei neuen Funde und die sichere Truhe des Elite-Gegners.
@Suite struct PlingySchwarmFundeTests {
    @Test func dieBombeRaeumtImUmkreisUndNimmtDemBossZehnProzent() throws {
        var spiel = stiller(zeit: 40)
        spiel.schritt(dt: 1.0 / 60)
        let boss = try #require(spiel.boss)
        let erwartet = boss.maxLeben - max(1, Int((Double(boss.maxLeben) * 0.1).rounded()))
        spiel.spieler.x = 50
        spiel.spieler.y = 100
        spiel.gegner = [testGegner(50, 80, leben: 5, kennung: 1),
                        testGegner(50, 60, leben: 5, kennung: 2)]
        spiel.bombeZuenden()
        #expect(spiel.gegner.map(\.kennung) == [2], "Nur der Gegner im Radius 30 fällt")
        #expect(spiel.boss?.leben == erwartet, "Der Boss verliert 10 % seines Höchstlebens")
    }

    @Test func derMagnetkernZiehtSechsSekundenAlleFundeAn() {
        var spiel = stiller()
        spiel.spieler.x = 50
        spiel.spieler.y = 150
        spiel.funde = [PlingySchwarm.Fund(art: .erfahrung, x: 50, y: 40, menge: 1)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.funde.first?.y == 40, "Ohne Magnetkern bleibt der ferne Fund liegen")
        spiel.magnetkernNehmen()
        #expect(spiel.magnetkernAktiv)
        let ende = spiel.zeit + PlingySchwarm.magnetkernDauer
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.funde.isEmpty, "Der Kern zieht den Fund über das ganze Feld ein")
        #expect(abs((spiel.spieler.magnetkernBis ?? 0) - ende) < 0.001)
        for _ in 0 ..< 60 * 6 { spiel.schritt(dt: 1.0 / 60) }
        #expect(!spiel.magnetkernAktiv, "Nach 6 s ist der Kern vorbei")
    }

    @Test func dieTruheOeffnetEineFreieGabenwahl() {
        var spiel = stiller(stufe: 10)
        spiel.erfahrung = 0
        #expect(spiel.niveau == 1)
        spiel.truheOeffnen()
        #expect(spiel.zustand == .aufstieg)
        #expect(spiel.wahl.count == 3)
        #expect(Set(spiel.wahl).count == 3, "Drei verschiedene Gaben")
        #expect(spiel.erfahrung == 0, "Die Truhe kostet keine Erfahrung")
        spiel.waehlePerk(0)
        #expect(spiel.zustand == .laeuft)
        #expect(spiel.niveau == 1, "Kein Aufstieg durch die Truhe")
        #expect(spiel.stapelSumme == 1, "Die Gabe zählt trotzdem")
    }

    @Test func derEliteLaesstSicherDieTruheFallenUndNurEr() throws {
        var spiel = stiller(zeit: 12.5)
        spiel.spawne()
        spiel.spawne()
        let elite = try #require(spiel.gegner.first { $0.istElite })
        spiel.tropfen(bei: elite)
        #expect(spiel.funde.contains { $0.art == .truhe }, "Der Elite lässt sicher eine Truhe fallen")
        // Ein normaler Gegner lässt nie eine Truhe fallen.
        for nummer in 1 ... 200 {
            spiel.tropfen(bei: testGegner(20, 20, leben: 1, kennung: 1000 + nummer))
        }
        #expect(!spiel.funde.contains { $0.art == .truhe && $0.x != elite.x + 3 },
                "Truhen kommen nur von Elite-Gegnern")
        // Die neuen Funde kommen im Zufallspool vor.
        var arten = Set<PlingySchwarm.Fundart>()
        for nummer in 1 ... 400 {
            spiel.tropfen(bei: testGegner(20, 20, leben: 1, kennung: 2000 + nummer))
        }
        arten.formUnion(spiel.funde.map(\.art))
        #expect(arten.contains(.bombe) && arten.contains(.magnetkern))
    }
}

/// Konzept C.4 (Bahn S2): Ab Runde 20 hängt auch die Boss-Art an der Runde.
@Suite struct PlingySchwarmBossartRundeTests {
    @Test func abRundeZwanzigWechseltDieBossartMitDerRunde() {
        let saat: UInt64 = 20_261_103
        let arten = (20 ... 23).map { PlingySchwarm(saat: saat, stufe: 10, runde: $0).bossart }
        #expect(Set(arten).count == 2, "Verschiedene Runden desselben Durchlaufs zeigen verschiedene Bosse: \(arten)")
        // Vor Runde 20 entscheidet weiter allein die Stufe.
        #expect(PlingySchwarm(saat: saat, stufe: 10, runde: 18).bossart
                == PlingySchwarm(saat: saat, stufe: 10, runde: 19).bossart)
        // Der Durchlauf reicht die Runde in den Schwarm.
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten(ab: 20)
        lauf.laborSpringe(zu: .schwarm)
        #expect(lauf.schwarm?.runde == 20)
        #expect(lauf.schwarm?.bossart
                == PlingySchwarm(saat: saat, stufe: lauf.kurve.modusStufe, runde: 20).bossart)
    }
}

/// Konzept C.4, Spalte Darstellung: die sichtbaren Spuren der neuen Gaben.
@Suite struct PlingySchwarmGabenDarstellungTests {
    @Test func kettenblitzZiehtEineCyanLinieZwischenDenZielen() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .kettenblitz, stapel: 2)]
        spiel.spieler.x = 50
        spiel.spieler.y = 150
        spiel.gegner = [testGegner(50, 100, leben: 99, kennung: 1), testGegner(50, 92, leben: 99, kennung: 2),
                        testGegner(50, 84, leben: 99, kennung: 3)]
        spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: 2, restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        let linien = (spiel.spuren ?? []).filter { $0.art == .kette }
        #expect(linien.count == 2, "Eine Linie je Sprung")
        #expect(linien.first.map { $0.y == 100 && $0.zielY == 92 } == true, "Vom getroffenen zum nächsten Ziel")
        #expect(linien.last.map { $0.y == 92 && $0.zielY == 84 } == true, "Die Kette läuft weiter")
    }

    @Test func rueckstossLaesstDenGegnerZweiBilderZucken() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .rueckstoss, stapel: 1)]
        spiel.spieler.x = 50
        spiel.spieler.y = 150
        spiel.gegner = [testGegner(50, 100, leben: 99, kennung: 1)]
        spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: 1, restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        let x = spiel.gegner[0].x
        #expect(spiel.gegner[0].zucken == 2)
        let erstes = PlingySchwarm.gezeichnet(spiel.gegner[0]).x
        spiel.spurenSchritt(dt: 1.0 / 60)
        let zweites = PlingySchwarm.gezeichnet(spiel.gegner[0]).x
        #expect(erstes != x && zweites != x && erstes != zweites, "Zwei Bilder hin und her")
        spiel.spurenSchritt(dt: 1.0 / 60)
        #expect(spiel.gegner[0].zucken == nil && PlingySchwarm.gezeichnet(spiel.gegner[0]).x == x,
                "Ab dem dritten Bild steht er still")
        // Unter Dauerfeuer: ein Treffer während des Zuckens setzt es nicht zurück, danach beginnt es neu.
        spiel.gegner[0].zucken = 1
        spiel.kugeln = [PlingySchwarm.Kugel(x: spiel.gegner[0].x, y: spiel.gegner[0].y, vx: 0, vy: 0, schaden: 1,
                                            restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        #expect(spiel.gegner[0].zucken == 1, "Ein laufendes Zucken läuft erst aus")
    }

    @Test func splitterschussWirftWeisseSplitterZuDenZielen() {
        var spiel = stiller(stufe: 3)
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .splitterschuss, stapel: 1)]
        spiel.spieler.x = 50
        spiel.spieler.y = 150
        spiel.gegner = [testGegner(50, 100, leben: 1, kennung: 1)]
        for nummer in 1 ... 4 {
            spiel.gegner.append(testGegner(50, 100 - Double(nummer) * 3.5, leben: 99, kennung: nummer + 1))
        }
        spiel.kugeln = [PlingySchwarm.Kugel(x: 50, y: 100, vx: 0, vy: 0, schaden: 2, restTreffer: 1)]
        spiel.kugelnSchritt(dt: 0)
        let splitter = (spiel.spuren ?? []).filter { $0.art == .splitter }
        #expect(splitter.count == 3, "Ein sichtbarer Splitter je Splittertreffer")
        #expect(splitter.allSatisfy { $0.x == 50 && $0.y == 100 }, "Sie fliegen vom Besiegten aus")
    }

    @Test func zweiteLuftWeitetEinenRingUndAllesVergeht() {
        var spiel = stiller()
        spiel.perks = [PlingySchwarm.PerkStufe(perk: .zweiteLuft, stapel: 1)]
        spiel.spieler.x = 50
        spiel.spieler.y = 120
        spiel.spieler.unverwundbarBis = 0
        spiel.spielerGetroffen()
        let welle = try? #require(spiel.spuren?.first { $0.art == .welle })
        #expect(welle?.fortschritt == 0 && welle?.x == 50 && welle?.y == 120, "Der Ring beginnt bei Plingy")
        spiel.spurenSchritt(dt: 0.2)
        let mitte = spiel.spuren?.first { $0.art == .welle }?.fortschritt ?? 0
        #expect(mitte > 0.3 && mitte < 0.7, "Er weitet sich")
        spiel.spurenSchritt(dt: 0.3)
        #expect(spiel.spuren == nil, "Spuren vergehen und belasten den Stand nicht")
    }

    @Test func einStandOhneSpurenBleibtLesbar() throws {
        var spiel = PlingySchwarm(saat: 7)
        spiel.starten()
        spiel.spur(.welle, von: (50, 120), nach: (50, 120))
        #expect(spiel.istPlausibel)
        let daten = try JSONEncoder().encode(spiel)
        var json = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        json.removeValue(forKey: "spuren")
        let alt = try JSONDecoder().decode(PlingySchwarm.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(alt.spuren == nil && alt.istPlausibel)
    }
}
