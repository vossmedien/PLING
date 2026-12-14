import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Der Modus „Gewölbe“: der geseedete Gang, die Türen, Waffen und Stärkungen, der Schlund, der Spielstand, die
/// Stufenkurve und die Bot-Strategie als Beleg für die Machbarkeit.
@Suite struct PlingyGewoelbeTests {
    private func lauf(_ saat: UInt64 = 7, stufe: Int = 1) -> PlingyGewoelbe {
        var spiel = PlingyGewoelbe(saat: saat, stufe: stufe)
        spiel.starten()
        return spiel
    }

    private func gegner(_ x: Double, _ y: Double, art: PlingyGewoelbe.Gegnerart = .krabbler,
                        leben: Int = 99, tempo: Double = 30, kennung: Int = 1) -> PlingyGewoelbe.Gegner {
        PlingyGewoelbe.Gegner(kennung: kennung, art: art, x: x, y: y, leben: leben, maxLeben: leben,
                              halbmesser: art == .waechter ? 6 : 4, tempo: tempo, schussBis: 60,
                              punkte: 1)
    }

    // MARK: Gang und Türen

    @Test func gangHatVierBisSechsVerbundeneRaeume() {
        for saat in UInt64(1) ... 20 {
            let spiel = lauf(saat)
            #expect((4 ... 6).contains(spiel.raeume.count), "Seed \(saat): \(spiel.raeume.count) Räume")
            #expect(spiel.raeume.last?.istBossraum == true, "Seed \(saat): der letzte Raum hat den Schlund")
            #expect(spiel.raeume.last?.boss != nil)
            #expect(spiel.raeume[0].besucht, "Der Lauf beginnt im ersten Raum")
            for index in 0 ..< spiel.raeume.count - 1 {
                let raum = spiel.raeume[index]
                let naechster = spiel.raeume[index + 1]
                guard let tuer = raum.tuer else {
                    Issue.record("Seed \(saat): Raum \(index) hat keine Tür")
                    continue
                }
                let (dspalte, dreihe): (Int, Int) = switch tuer.seite {
                case .nord: (0, -1)
                case .ost: (1, 0)
                case .sued: (0, 1)
                case .west: (-1, 0)
                }
                #expect(naechster.spalte == raum.spalte + dspalte && naechster.reihe == raum.reihe + dreihe,
                        "Seed \(saat): Tür \(tuer.seite.rawValue) verbindet Raum \(index) nicht mit dem nächsten")
                #expect(!tuer.offen, "Seed \(saat): eine Tür ist erst nach dem leeren Raum offen")
            }
        }
    }

    @Test func gleicherSeedGleicherGang() {
        let a = lauf(42)
        let b = lauf(42)
        #expect(a.raeume == b.raeume)
        #expect(a.waffen == b.waffen)
        #expect(a.durchlaufwerte == b.durchlaufwerte)

        // Ein anderer Seed erzeugt einen anderen Gang: über mehrere Seeds ist nicht alles gleich.
        let andere = (1 ... 5).map { lauf(UInt64($0)).raeume }
        #expect(Set(andere.map { $0.map { "\($0.spalte)/\($0.reihe)" } }).count > 1,
                "Verschiedene Seeds ergeben verschiedene Gänge")
    }

    @Test func tuerOeffnetSichErstNachDemLetztenGegner() {
        var spiel = lauf(5)
        #expect(spiel.tuerOffen == false)
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.tuerOffen == false, "Mit Gegnern im Raum bleibt die Tür zu")

        spiel.raeume[0].gegner.removeAll()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.tuerOffen, "Ohne Gegner öffnet sich die Tür")
        #expect(spiel.punkte >= PlingyGewoelbe.raumBonus)
    }

    @Test func dieTuerFuehrtInDenNaechstenRaum() {
        var spiel = lauf(5)
        spiel.raeume[0].gegner.removeAll()
        spiel.raeume[0].funde.removeAll()
        spiel.schritt(dt: 1.0 / 60)
        let mitte = spiel.raeume[0].tuer!.mitte
        for _ in 0 ..< 180 where spiel.raum == 0 {
            spiel.schritt(dt: 1.0 / 60, eingabe: GewoelbeEingabe(zielX: mitte.x, zielY: mitte.y))
        }
        #expect(spiel.raum == 1, "Die offene Tür führt in den nächsten Raum")
        #expect(spiel.raeume[1].besucht)
        #expect(spiel.spieler.x == PlingyGewoelbe.raumBreite / 2, "Der neue Raum beginnt in der Mitte")
        #expect(spiel.kugeln.isEmpty, "Kugeln bleiben im alten Raum")
    }

    // MARK: Waffen und Stärkungen

    /// Jeder Gang führt bis zu vier Waffen mit, je Kampf- oder Elite-Raum eine Stärkung; die Lebensstärkung bleibt
    /// selten (Konzept B.2: das Gewölbe schenkt im Mittel höchstens 0,2 / 0,35 / 0,5 Leben).
    @Test func jederGangFuehrtWaffenUndStaerkungenUndDieLebensstaerkungIstSelten() {
        #expect(PlingyGewoelbe.Waffe.allCases.count == 8, "Acht Waffen nach C.6 und C.7")
        for stufe in [1, 5, 10] {
            var mitLeben = 0
            var gesehen = Set<PlingyGewoelbe.Waffe>()
            var staerkungenGesehen = Set<PlingyGewoelbe.Staerkung>()
            let seeds = 200
            for saat in 1 ... UInt64(seeds) {
                let spiel = lauf(saat, stufe: stufe)
                var waffen = Set<PlingyGewoelbe.Waffe>()
                var staerkungen: [PlingyGewoelbe.Staerkung: Int] = [:]
                for raum in spiel.raeume {
                    for gegenstand in raum.funde {
                        switch gegenstand.fund {
                        case let .waffe(waffe): waffen.insert(waffe)
                        case let .staerkung(staerkung): staerkungen[staerkung, default: 0] += 1
                        }
                    }
                }
                let kampfraeume = spiel.raeume.filter { !$0.istBossraum && $0.typ.hatKampf }.count
                #expect((3 ... 4).contains(waffen.count), "Seed \(saat): drei bis vier Waffen, gefunden: \(waffen)")
                #expect(staerkungen.values.reduce(0, +) == kampfraeume,
                        "Seed \(saat): eine Stärkung je Kampf- oder Elite-Raum")
                #expect(staerkungen[.leben, default: 0] <= 1, "Seed \(saat): höchstens eine Lebensstärkung")
                mitLeben += staerkungen[.leben, default: 0]
                gesehen.formUnion(waffen)
                staerkungenGesehen.formUnion(staerkungen.keys)
            }
            let anteil = Double(mitLeben) / Double(seeds)
            let grenze = [1: 0.2, 5: 0.35, 10: 0.5][stufe] ?? 0.5
            #expect(anteil > 0.03 && anteil <= grenze,
                    "Stufe \(stufe): Lebensstärkung in \(anteil) der Gänge, höchstens \(grenze)")
            // Eine Ruhe ersetzt die Lebensstärkung ihres Gangs; dadurch liegt der Anteil unter `lebensChance`.
            #expect(anteil <= PlingyGewoelbe.lebensChance(stufe: stufe))
            #expect(gesehen.contains(.funkenbogen) && gesehen.contains(.saegeblatt),
                    "Stufe \(stufe): die neuen Waffen ab Stufe 1 erscheinen")
            #expect(staerkungenGesehen.contains(.fernrohr) && staerkungenGesehen.contains(.taktgeber))
            if stufe >= 3 { #expect(staerkungenGesehen.contains(.schild)) }
        }
    }

    @Test func waffenRegelnUnterscheidenSich() {
        let regeln = PlingyGewoelbe.Waffe.allCases.map(PlingyGewoelbe.regel)
        #expect(regeln.contains { $0.bumerang }, "Der Bumerang kehrt zurück")
        #expect(regeln.contains { $0.durchschlag > 0 }, "Der Durchschlag trifft mehrere Gegner")
        #expect(regeln.contains { $0.anzahl > 1 }, "Der Streuschuss schießt einen Fächer")
        #expect(regeln.allSatisfy { $0.takt > 0 && $0.schaden > 0 && ($0.tempo > 0 || $0.bogen > 0) })
    }

    @Test func eineWaffeWirdAufgenommenUndBleibtImDurchlauf() {
        var spiel = lauf(9)
        #expect(spiel.waffe == .stakkato)
        spiel.aufnehmen(.waffe(.bumerang))
        #expect(spiel.waffenwahl == .bumerang, "Eine neue Waffe fragt zuerst")
        #expect(spiel.waffe == .stakkato, "Solange die Wahl offen ist, bleibt die getragene Waffe")
        spiel.waehleWaffe(nehmen: true)
        #expect(spiel.waffe == .bumerang, "„NEHMEN“ rüstet die gefundene Waffe aus")
        #expect(spiel.waffen.contains(.bumerang))
        #expect(spiel.durchlaufwerte.waffen.contains(.bumerang))

        // Der nächste Modus desselben Durchlaufs bekommt Waffen und Stärkungen.
        var naechster = lauf(10)
        naechster.uebernimm(spiel.durchlaufwerte)
        #expect(naechster.waffe == .bumerang)
        #expect(naechster.waffen.contains(.stakkato), "Die Startwaffe bleibt als Grundlage erhalten")
        #expect(naechster.schaden == spiel.schaden)

        // Ein Gegenstand im Raum wird beim Darüberlaufen eingesammelt.
        var fund = lauf(11)
        fund.raeume[0].funde = [PlingyGewoelbe.Gegenstand(fund: .waffe(.durchschlag),
                                                          x: fund.spieler.x, y: fund.spieler.y)]
        fund.schritt(dt: 1.0 / 60)
        #expect(fund.waffenwahl == .durchschlag, "Der Fund wartet auf NEHMEN oder BEHALTEN")
        fund.waehleWaffe(nehmen: true)
        #expect(fund.waffe == .durchschlag)
        #expect(fund.raeume[0].funde.isEmpty)
    }

    @Test func uebernimmVorDemStartenSetztDieStufeUndBehaeltDieWaffen() {
        var spiel = PlingyGewoelbe(saat: 5, stufe: 1)
        spiel.uebernimm(PlingyGewoelbe.Durchlaufwerte(waffen: [.stakkato, .durchschlag],
                                                     waffe: .durchschlag,
                                                     staerkungen: [.leben: 2, .schaden: 1],
                                                     punkte: 12, raum: 2, stufe: 20))
        spiel.starten()
        #expect(spiel.stufe == 20, "Die Stufe des Durchlaufs gilt für den neuen Lauf")
        #expect(spiel.waffe == .durchschlag)
        #expect(spiel.waffen.contains(.durchschlag))
        #expect(spiel.maxLeben == PlingyGewoelbe.lebenStart + 2)
        #expect(spiel.leben == spiel.maxLeben)
        #expect(spiel.punkte == 12)
        #expect(spiel.raeume.last?.boss?.maxLeben == lauf(5, stufe: 20).raeume.last?.boss?.maxLeben,
                "Die Räume entstehen auf der übernommenen Stufe")

        // In einem laufenden Spiel bleibt die erzeugte Stufe stehen: die Gegner sind schon gebaut.
        var laufend = lauf(6, stufe: 3)
        laufend.uebernimm(PlingyGewoelbe.Durchlaufwerte(stufe: 20))
        #expect(laufend.stufe == 3, "Eine laufende Gegnerschaft wird nicht nachträglich schwerer")
    }

    @Test func derBumerangDrehtAnDerWandUm() {
        var spiel = lauf(32)
        spiel.raeume[0].gegner = []
        spiel.spieler.x = 100
        spiel.spieler.y = 60
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 100, y: 60, vx: 95, vy: 0, schaden: 3,
                                              restTreffer: 64, wendeBis: 0.62)]
        for _ in 0 ..< 24 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.kugeln.count == 1, "Der Bumerang verschwindet nicht an der Wand")
        #expect(spiel.kugeln.first?.heimweg == true, "Er dreht an der Wand um")

        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.kugeln.isEmpty, "Auf dem Rückweg kommt er beim Schützen an")
    }

    @Test func derDurchlaufMerktSichDieGetrageneWaffe() {
        var spiel = lauf(33)
        spiel.aufnehmen(.waffe(.streuschuss))
        spiel.waehleWaffe(nehmen: true)
        spiel.aufnehmen(.waffe(.bumerang))
        spiel.waehleWaffe(nehmen: true)
        spiel.aufnehmen(.waffe(.streuschuss))
        #expect(spiel.waffenwahl == nil, "Eine schon getragene Waffe fragt nicht erneut")
        #expect(spiel.waffe == .bumerang, "Die zuletzt gewählte Waffe bleibt getragen")
        #expect(spiel.waffen == [.stakkato, .streuschuss, .bumerang], "Doppelte Funde sortieren die Liste nicht um")
        #expect(spiel.durchlaufwerte.waffe == .bumerang)

        var naechster = lauf(34)
        naechster.uebernimm(spiel.durchlaufwerte)
        #expect(naechster.waffe == .bumerang, "Der nächste Modus trägt dieselbe Waffe")
    }

    @Test func staerkungenErhoehenLebenSchadenUndTempo() {
        var spiel = lauf(11)
        let schadenVorher = spiel.schaden
        let tempoVorher = spiel.tempo
        let maxLebenVorher = spiel.maxLeben
        let lebenVorher = spiel.leben

        spiel.aufnehmen(.staerkung(.leben))
        spiel.aufnehmen(.staerkung(.schaden))
        spiel.aufnehmen(.staerkung(.tempo))
        #expect(spiel.maxLeben == maxLebenVorher + 1)
        #expect(spiel.leben == lebenVorher, "Die Lebensstärkung hebt nur das Höchstleben und heilt nicht (B.2)")
        #expect(spiel.schaden == schadenVorher + 1)
        #expect(spiel.tempo > tempoVorher)
        #expect(spiel.durchlaufwerte.staerkungen[.schaden] == 1)

        for _ in 0 ..< 20 { spiel.aufnehmen(.staerkung(.schaden)) }
        #expect(spiel.staerke(.schaden) == PlingyGewoelbe.staerkeMax, "Stärkungen sind gedeckelt")
    }

    // MARK: Gegner, Schaden, Boss

    @Test func beruehrungKostetEinLebenUndDieSchonzeitSchuetzt() {
        var spiel = lauf(12)
        spiel.raeume[0].gegner = [gegner(spiel.spieler.x, spiel.spieler.y)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == PlingyGewoelbe.lebenStart - 1, "Die Berührung kostet ein Leben")

        for _ in 0 ..< 20 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.leben == PlingyGewoelbe.lebenStart - 1,
                "Während der Schonzeit zählt keine zweite Berührung")

        for _ in 0 ..< 90 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.leben == PlingyGewoelbe.lebenStart - 2, "Danach trifft der Gegner wieder")
    }

    @Test func einFeindschussKostetEinLeben() {
        var spiel = lauf(13)
        spiel.raeume[0].gegner = []
        spiel.feindschuesse = [PlingyGewoelbe.Feindschuss(x: spiel.spieler.x, y: spiel.spieler.y, vx: 0, vy: 0)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == PlingyGewoelbe.lebenStart - 1)
        #expect(spiel.feindschuesse.isEmpty, "Der Treffer verbraucht den Schuss")
    }

    @Test func ohneLebenEndetDerLaufVerloren() {
        var spiel = lauf(14)
        spiel.leben = 1
        spiel.raeume[0].gegner = [gegner(spiel.spieler.x, spiel.spieler.y)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 0)
        #expect(spiel.ergebnis == .verloren)
        #expect(spiel.zustand == .vorbei)
    }

    @Test func einGefallenerGegnerWirdNichtNochEinmalGetroffen() {
        var spiel = lauf(38)
        spiel.raeume[0].gegner = [gegner(80, 60, leben: 1, kennung: 1),
                                  gegner(80, 60, leben: 1, kennung: 2)]
        spiel.kugeln = [
            PlingyGewoelbe.Kugel(x: 78, y: 60, vx: 0, vy: 0, schaden: 5, restTreffer: 1),
            PlingyGewoelbe.Kugel(x: 78, y: 60, vx: 0, vy: 0, schaden: 5, restTreffer: 1),
        ]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.raeume[0].gegner.isEmpty,
                "Zwei Schüsse erledigen zwei übereinanderstehende Gegner, der zweite trifft keinen Toten")
    }

    @Test func derDurchschlagTrifftZweiUebereinanderstehendeGegner() {
        var spiel = lauf(31)
        spiel.raeume[0].gegner = [gegner(80, 60, kennung: 1), gegner(80, 60, kennung: 2)]
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: 72, y: 60, vx: 200, vy: 0, schaden: 5, restTreffer: 4)]
        spiel.schritt(dt: 0.05)
        #expect(spiel.raeume[0].gegner.count == 2)
        #expect(spiel.raeume[0].gegner.allSatisfy { $0.leben == 94 },
                "Ein Schuss mit Durchschlag trifft beide Ziele im selben Bild")
    }

    @Test func derSchlundStehtImLetztenRaumUndSeinEndeGewinnt() {
        var spiel = lauf(15)
        #expect(spiel.raeume.last?.boss != nil)
        #expect(spiel.raeume.last?.tuer == nil, "Im Bossraum gibt es keine weitere Tür")

        spiel.raum = spiel.raeume.count - 1
        spiel.raeume[spiel.raum].boss?.leben = 1
        let boss = spiel.raeume[spiel.raum].boss!
        #expect(boss.maxLeben >= 20)
        spiel.kugeln = [PlingyGewoelbe.Kugel(x: boss.x, y: boss.y, vx: 0, vy: 0, schaden: 10, restTreffer: 2)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.raeume.last?.boss == nil, "Der Schlund ist besiegt")
        #expect(spiel.ergebnis == .gewonnen)
        #expect(spiel.zustand == .vorbei)
        #expect(spiel.punkte >= PlingyGewoelbe.bossBonus)
    }

    @Test func hoehereStufeMehrUndZaehereGegner() {
        let leicht = lauf(3, stufe: 1)
        let schwer = lauf(3, stufe: 20)
        #expect(schwer.raeume[0].gegner.count >= leicht.raeume[0].gegner.count)
        let leichtZaeh = leicht.raeume[0].gegner.map(\.maxLeben).max() ?? 0
        let schwerZaeh = schwer.raeume[0].gegner.map(\.maxLeben).max() ?? 0
        #expect(schwerZaeh > leichtZaeh, "Auf Stufe 20 halten die Gegner mehr aus")
        // Seit Bahn G1 gibt es zwei Bosse mit eigenen Leben; verglichen wird je Boss.
        for art in PlingyGewoelbe.Bossart.allCases {
            #expect(PlingyGewoelbe.bossLeben(art, faktor: schwer.faktor)
                > PlingyGewoelbe.bossLeben(art, faktor: leicht.faktor), "\(art) hält auf Stufe 20 mehr aus")
        }
        let boss = schwer.raeume.last?.boss
        #expect(boss?.maxLeben == boss.map { PlingyGewoelbe.bossLeben($0.art, faktor: schwer.faktor) })
    }

    // MARK: Stufenkurve

    @Test func dieStufenkurveSteigtFlachtAbUndIstGedeckelt() {
        #expect(PlingyGewoelbe.stufenFaktor(1) == 1)
        #expect(PlingyGewoelbe.stufenFaktor(20) > PlingyGewoelbe.stufenFaktor(10))
        #expect(PlingyGewoelbe.stufenFaktor(10) > PlingyGewoelbe.stufenFaktor(2))
        let frueh = PlingyGewoelbe.stufenFaktor(2) - PlingyGewoelbe.stufenFaktor(1)
        let spaet = PlingyGewoelbe.stufenFaktor(20) - PlingyGewoelbe.stufenFaktor(19)
        #expect(spaet < frueh, "Späte Stufen legen weniger zu als frühe")
        #expect(PlingyGewoelbe.stufenFaktor(10_000) == 3.0, "Die Kurve hat eine feste Obergrenze")
        #expect(PlingyGewoelbe.stufenFaktor(0) == 1, "Stufe 0 ist wie Stufe 1")
    }

    // MARK: Spielstand

    @Test func derSpielstandUeberlebtDasKodierenUndVerwirftUnsinn() {
        var spiel = lauf(17)
        spiel.aufnehmen(.waffe(.streuschuss))
        for _ in 0 ..< 120 { spiel.schritt(dt: 1.0 / 60) }
        let daten = spiel.spielstand!
        let geladen = PlingyGewoelbe(spielstand: daten)
        #expect(geladen?.waffe == spiel.waffe)
        #expect(geladen?.raeume == spiel.raeume)
        #expect(geladen?.punkte == spiel.punkte)
        #expect(geladen?.leben == spiel.leben)

        // Ein kaputter Stand (Stufe 0) wird verworfen.
        var kaputt = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        kaputt["stufe"] = 0
        let manipuliert = try! JSONSerialization.data(withJSONObject: kaputt)
        #expect(PlingyGewoelbe(spielstand: manipuliert) == nil)

        // Zu viele Leben ebenso.
        var zuViel = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        zuViel["leben"] = 99
        zuViel["maxLeben"] = 99
        let zuVieleLeben = try! JSONSerialization.data(withJSONObject: zuViel)
        #expect(PlingyGewoelbe(spielstand: zuVieleLeben) == nil)

        // Ein Raum ohne Tür macht den Gang unspielbar und wird beim Laden verworfen.
        var ohneTuer = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        var raeume = ohneTuer["raeume"] as! [[String: Any]]
        raeume[0]["tuer"] = NSNull()
        ohneTuer["raeume"] = raeume
        let kaputterGang = try! JSONSerialization.data(withJSONObject: ohneTuer)
        #expect(PlingyGewoelbe(spielstand: kaputterGang) == nil, "Ein Gang ohne Tür ist kein gültiger Stand")
    }

    @Test func derSpielstandEinesNichtGestartetenLaufsLaesstSichLaden() {
        let frisch = PlingyGewoelbe(saat: 99, stufe: 3)
        #expect(frisch.zustand == .bereit)
        #expect(frisch.raeume.isEmpty)
        let daten = frisch.spielstand
        #expect(daten != nil)
        let geladen = daten.flatMap { PlingyGewoelbe(spielstand: $0) }
        #expect(geladen != nil, "Ein geöffneter, noch nicht gestarteter Modus bleibt ladbar")
        #expect(geladen?.zustand == .bereit)
        #expect(geladen?.stufe == 3)
        #expect(geladen?.raeume.isEmpty == true)

        // Aus dem geladenen Stand lässt sich normal starten.
        var fortgesetzt = geladen!
        fortgesetzt.starten()
        #expect(fortgesetzt.raeume.count >= 4)
        #expect(fortgesetzt.zustand == .laeuft)

        // Ein laufender Stand ohne Gang bleibt ungültig.
        let laufend = lauf(7)
        var ohneGang = try! JSONSerialization.jsonObject(with: laufend.spielstand!) as! [String: Any]
        ohneGang["raeume"] = []
        let kaputt = try! JSONSerialization.data(withJSONObject: ohneGang)
        #expect(PlingyGewoelbe(spielstand: kaputt) == nil, "Ein laufender Stand ohne Räume wird verworfen")
    }

    @Test func manipulierteZeitfelderWerdenVerworfen() {
        let spiel = lauf(41)
        let daten = spiel.spielstand!
        #expect(PlingyGewoelbe(spielstand: daten) != nil, "Der unveränderte Stand bleibt gültig")

        for feld in ["angriffBis", "unverwundbarBis"] {
            var manipuliert = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
            manipuliert[feld] = 1e300
            let verdreht = try! JSONSerialization.data(withJSONObject: manipuliert)
            #expect(PlingyGewoelbe(spielstand: verdreht) == nil,
                    "\(feld) außerhalb des Wertebereichs wird verworfen")
        }
    }

    @Test func wirreRaumkoordinatenWerdenOhneAbsturzVerworfen() {
        var spiel = lauf(35)
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        let daten = spiel.spielstand!

        var wirr = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        var raeume = wirr["raeume"] as! [[String: Any]]
        raeume[0]["spalte"] = Int.max
        wirr["raeume"] = raeume
        let kaputt = try! JSONSerialization.data(withJSONObject: wirr)
        #expect(PlingyGewoelbe(spielstand: kaputt) == nil, "Eine Lage außerhalb des Rasters wird verworfen")
    }

    @Test func dieStufeIstAufObenBegrenztUndDerStandBleibtLesbar() {
        var spiel = PlingyGewoelbe(saat: 36, stufe: 5000)
        #expect(spiel.stufe == PlingyGewoelbe.stufeMax, "Die höchste Stufe ist begrenzt")
        spiel.starten()
        #expect(spiel.raeume.count >= 4)
        #expect(PlingyGewoelbe(spielstand: spiel.spielstand!) != nil,
                "Was ein Lauf erzeugt, lässt sich auch wieder laden")

        var andere = PlingyGewoelbe(saat: 37)
        andere.uebernimm(PlingyGewoelbe.Durchlaufwerte(stufe: 5000))
        #expect(andere.stufe == PlingyGewoelbe.stufeMax)
    }

    @Test func manipuliertePunkteWerdenVerworfenUndNichtUeberzaehlt() {
        var spiel = lauf(39)
        let daten = spiel.spielstand!
        var uebervoll = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        uebervoll["punkte"] = Int.max
        let manipuliert = try! JSONSerialization.data(withJSONObject: uebervoll)
        #expect(PlingyGewoelbe(spielstand: manipuliert) == nil, "Ein übervoller Punktestand wird verworfen")

        spiel.uebernimm(PlingyGewoelbe.Durchlaufwerte(punkte: Int.max))
        #expect(spiel.punkte == PlingyGewoelbe.punkteMax, "Übernommene Punkte werden begrenzt")
        spiel.aufnehmen(.staerkung(.tempo))
        #expect(spiel.punkte == PlingyGewoelbe.punkteMax, "Die Gutschrift läuft nicht über")

        // Auch der Zähler der besiegten Gegner und ein verdrehtes Geschoss werden beim Laden verworfen.
        var zaehler = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        zaehler["besiegt"] = Int.max
        let ueberzaehlt = try! JSONSerialization.data(withJSONObject: zaehler)
        #expect(PlingyGewoelbe(spielstand: ueberzaehlt) == nil, "Ein übervoller Zähler wird verworfen")

        var geschoss = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        geschoss["kugeln"] = [["x": 50, "y": 50, "vx": 0, "vy": 0, "schaden": Int.min, "restTreffer": 1]]
        let verdreht = try! JSONSerialization.data(withJSONObject: geschoss)
        #expect(PlingyGewoelbe(spielstand: verdreht) == nil, "Ein Geschoss mit unsinnigem Schaden wird verworfen")
    }

    @Test func einLangerLaufBleibtLadbar() {
        var spiel = lauf(40)
        let daten = spiel.spielstand!
        var lang = try! JSONSerialization.jsonObject(with: daten) as! [String: Any]
        lang["zeit"] = 100_000.0
        let langerLauf = try! JSONSerialization.data(withJSONObject: lang)
        #expect(PlingyGewoelbe(spielstand: langerLauf) != nil, "Ein langer Lauf bleibt ladbar")
    }

    @Test func gleicherSeedUndGleicheEingabeErgebenDenselbenVerlauf() {
        var a = lauf(21)
        var b = lauf(21)
        for _ in 0 ..< 900 {
            a.schritt(dt: 1.0 / 60, eingabe: PlingyGewoelbeBot.eingabe(fuer: a))
            b.schritt(dt: 1.0 / 60, eingabe: PlingyGewoelbeBot.eingabe(fuer: b))
        }
        #expect(a == b, "Die Simulation ist deterministisch")
    }

    // MARK: Bot

    @Test func derBotGewinntAufStufeEinsLeicht() {
        for saat in UInt64(1) ... 5 {
            var spiel = lauf(saat, stufe: 1)
            let ergebnis = PlingyGewoelbeBot.spiele(&spiel)
            #expect(ergebnis == .gewonnen,
                    "Seed \(saat): Stufe 1 muss leicht sein (Ergebnis \(String(describing: ergebnis)), Raum \(spiel.raum), Leben \(spiel.leben))")
            #expect(spiel.leben >= PlingyGewoelbe.lebenStart - 1, "Auf Stufe 1 bleibt der Lauf entspannt")
            #expect(spiel.punkte > 0)
        }
    }

    @Test func derBotGewinntNochAufStufeZwanzig() {
        for saat in UInt64(1) ... 5 {
            var spiel = lauf(saat, stufe: 20)
            let ergebnis = PlingyGewoelbeBot.spiele(&spiel)
            #expect(ergebnis == .gewonnen,
                    "Seed \(saat): Stufe 20 muss noch gewinnbar sein (Ergebnis \(String(describing: ergebnis)), Raum \(spiel.raum), Leben \(spiel.leben), Zeit \(spiel.zeit))")
            #expect(spiel.raum == spiel.raeume.count - 1, "Der Lauf endet erst im Bossraum")
            #expect(spiel.zeit < 240, "Der Lauf bleibt kurz genug")
        }
    }

    // MARK: Texte

    @Test func alleGewoelbeTexteStehenAufDeutschUndEnglisch() {
        let deutsch = Locale(identifier: "de_DE")
        let englisch = Locale(identifier: "en_US")
        for schluessel in PlingyGewoelbeText.schluessel {
            let de = PlingyGewoelbeText.wert(schluessel, sprache: deutsch)
            let en = PlingyGewoelbeText.wert(schluessel, sprache: englisch)
            #expect(!de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(!en.isEmpty, "Englisch fehlt: \(schluessel)")
            #expect(de != schluessel, "Kein deutscher Katalogwert für \(schluessel)")
            #expect(en != schluessel, "Kein englischer Katalogwert für \(schluessel)")
        }
        #expect(PlingyGewoelbeText.wert("plingy.modus.gewoelbe", sprache: deutsch) == "GEWÖLBE")
        #expect(PlingyGewoelbeText.wert("plingy.modus.gewoelbe", sprache: englisch) == "VAULT")
        #expect(PlingyGewoelbeText.wert("plingy.gewoelbe.waffe.bumerang.name", sprache: englisch) == "BOOMERANG")
        #expect(PlingyGewoelbeText.wert("plingy.gewoelbe.staerkung.tempo", sprache: englisch) == "SPEED")
    }
}
