import Foundation
import Testing
@testable import MNCore

/// Bahn G1 (Konzept C.6): die fünf neuen Gegner, Säulen und Stachelfelder, der Schlund in Phase 2 und der Hüter,
/// dazu der Bot als Beleg, dass niemand an einer Säule hängen bleibt.
@Suite struct PlingyGewoelbeGegnerTests {
    private typealias G = PlingyGewoelbe

    /// Ein laufender erster Raum ohne Gegner und ohne Funde; Plingy steht in der Mitte und schießt nicht von selbst.
    private func leererRaum(_ saat: UInt64 = 7, stufe: Int = 1) -> G {
        var spiel = G(saat: saat, stufe: stufe)
        spiel.starten()
        spiel.raeume[0].gegner = []
        spiel.raeume[0].funde = []
        return spiel
    }

    /// Ein Gegner mit den Werten seiner Art, aber so vielen Leben, dass Plingys Feuer ihn im Test nicht fällt.
    private func gegner(_ art: G.Gegnerart, _ x: Double, _ y: Double, kennung: Int = 1, takt: Double = 1,
                        leben: Int = 999) -> G.Gegner {
        var gegner = G.neuerGegner(art, x: x, y: y, faktor: 1, kennung: kennung, takt: takt)
        gegner.leben = leben
        gegner.maxLeben = leben
        return gegner
    }

    private func schritte(_ spiel: inout G, _ sekunden: Double, eingabe: GewoelbeEingabe = GewoelbeEingabe()) {
        for _ in 0 ..< Int((sekunden * 60).rounded()) { spiel.schritt(dt: 1.0 / 60, eingabe: eingabe) }
    }

    // MARK: Die fünf Gegner

    @Test func derHuepferSpringtInSaetzenUndZeigtVorherSeinenSchatten() {
        var spiel = leererRaum()
        spiel.raeume[0].gegner = [gegner(.huepfer, 20, 60, takt: G.huepferTakt)]
        #expect(G.Gegnerart.huepfer.grundLeben == 2 && G.Gegnerart.huepfer.abStufe == 1)

        schritte(&spiel, 1.0)
        #expect(spiel.raeume[0].gegner[0].zielX == nil, "Bis kurz vor dem Sprung liegt kein Schatten")
        #expect(spiel.raeume[0].gegner[0].x == 20, "Zwischen den Sätzen steht er")

        schritte(&spiel, 0.1)
        let springend = spiel.raeume[0].gegner[0]
        #expect(abs((springend.zielX ?? 0) - (20 + G.huepferWeite)) < 0.01, "Der Schatten liegt 22 Einheiten voraus")
        #expect(abs((springend.zielY ?? 0) - 60) < 0.01, "… in Richtung Plingy")
        #expect(springend.schussBis <= G.huepferSchatten && springend.schussBis > 0)

        var bilder = 0
        while spiel.raeume[0].gegner[0].zielX != nil, bilder < 60 {
            spiel.schritt(dt: 1.0 / 60)
            bilder += 1
        }
        #expect(Double(bilder) / 60 <= G.huepferSchatten + 0.02, "Der Schatten liegt 0,35 s vor der Landung")
        #expect(abs(spiel.raeume[0].gegner[0].x - (20 + G.huepferWeite)) < 0.01, "Er landet auf seinem Schatten")
        #expect(abs(spiel.raeume[0].gegner[0].schussBis - G.huepferTakt) < 0.02, "Der nächste Satz folgt nach 1,4 s")
    }

    @Test func derTurmStehtFestUndSchiesstGezielt() {
        var spiel = leererRaum()
        spiel.raeume[0].gegner = [gegner(.turm, 20, 20, takt: G.turmTakt)]
        #expect(G.Gegnerart.turm.grundLeben == 5 && G.Gegnerart.turm.abStufe == 3)

        schritte(&spiel, G.turmTakt - 0.1)
        #expect(spiel.feindschuesse.isEmpty)
        schritte(&spiel, 0.2)
        #expect(spiel.feindschuesse.count == 1, "Ein Schuss je 1,8 s")
        let schuss = spiel.feindschuesse[0]
        #expect(abs(hypot(schuss.vx, schuss.vy) - G.turmSchussTempo) < 0.01, "Tempo 50")
        #expect(schuss.vx > 0 && abs(schuss.vx - schuss.vy) < 0.01, "Er zielt auf Plingy in der Raummitte")
        #expect(spiel.raeume[0].gegner[0].x == 20 && spiel.raeume[0].gegner[0].y == 20, "Der Turm bewegt sich nie")

        // Auch wer in ihn hineinläuft, schiebt ihn nicht weg.
        schritte(&spiel, 2.0, eingabe: GewoelbeEingabe(zielX: 10, zielY: 10))
        #expect(spiel.leben < G.lebenStart, "Die Berührung kostet ein Leben")
        #expect(spiel.raeume[0].gegner[0].x == 20 && spiel.raeume[0].gegner[0].y == 20, "Plingy verschiebt ihn nicht")
    }

    @Test func derMinenlegerFliehtUndLegtHoechstensDreiMinen() {
        var spiel = leererRaum()
        spiel.raeume[0].gegner = [gegner(.minenleger, 44, 60, takt: G.minenTakt)]
        #expect(G.Gegnerart.minenleger.grundLeben == 3 && G.Gegnerart.minenleger.abStufe == 3)

        schritte(&spiel, 0.5)
        #expect(spiel.raeume[0].gegner[0].x < 44, "Er weicht vor Plingy zurück")
        var hoechstens = 0
        for _ in 0 ..< 60 * 20 {
            spiel.schritt(dt: 1.0 / 60)
            hoechstens = max(hoechstens, spiel.minen.count)
        }
        #expect(hoechstens == G.minenHoechstens, "Nie mehr als drei Minen zugleich, gesehen: \(hoechstens)")

        // Die Grenze selbst: liegen schon drei frische Minen dieses Legers, kommt beim nächsten Takt keine dazu.
        var voll = leererRaum()
        voll.raeume[0].gegner = [gegner(.minenleger, 44, 60, takt: 0.05)]
        voll.minen = (0 ..< 3).map { G.Mine(x: 20 + 10 * Double($0), y: 104, leger: 1) }
        schritte(&voll, 0.2)
        #expect(voll.minen.count == G.minenHoechstens, "Die vierte Mine bleibt aus")

        // An die Mauer gedrückt legt er die Mine im Raum, und der Stand bleibt ladbar.
        var wand = leererRaum()
        wand.raeume[0].gegner = [gegner(.minenleger, -1, 60, takt: 0.02)]
        schritte(&wand, 0.1)
        #expect(wand.minen.count == 1 && wand.minen[0].x >= G.rand && wand.istPlausibel)
    }

    @Test func eineMineWirdErstScharfUndVergehtVonSelbst() {
        var spiel = leererRaum()
        spiel.minen = [G.Mine(x: spiel.spieler.x + 3, y: spiel.spieler.y, leger: 1)]
        schritte(&spiel, G.minenScharfNach - 0.1)
        #expect(spiel.leben == G.lebenStart && spiel.minen.count == 1, "Eine frische Mine zündet noch nicht")
        schritte(&spiel, 0.2)
        #expect(spiel.leben == G.lebenStart - 1, "Scharf kostet sie im Radius 8 ein Leben")
        #expect(spiel.minen.isEmpty, "… und ist verbraucht")

        var fern = leererRaum()
        fern.minen = [G.Mine(x: 20, y: 20, leger: 1)]
        schritte(&fern, G.minenDauer - 0.1)
        #expect(fern.minen.count == 1)
        schritte(&fern, 0.2)
        #expect(fern.minen.isEmpty, "Nach 6 s vergeht eine Mine")
        #expect(fern.leben == G.lebenStart)
    }

    @Test func derTeilerZerfaelltInZweiKrabblerMitJeEinemLeben() {
        var spiel = leererRaum()
        spiel.raeume[0].gegner = [gegner(.teiler, 90, 60, leben: 1)]
        #expect(G.Gegnerart.teiler.grundLeben == 4 && G.Gegnerart.teiler.abStufe == 4)
        spiel.kugeln = [G.Kugel(x: 90, y: 60, vx: 0, vy: 0, schaden: 5, restTreffer: 1)]
        spiel.schritt(dt: 1.0 / 60)

        let stuecke = spiel.raeume[0].gegner
        #expect(stuecke.count == 2 && stuecke.allSatisfy { $0.art == .krabbler }, "Zwei Krabbler bleiben übrig")
        #expect(stuecke.allSatisfy { $0.leben == 1 && $0.maxLeben == 1 })
        #expect(Set(stuecke.map(\.kennung)).count == 2, "Jeder hat seine eigene Kennung")
        #expect(spiel.besiegt == 1)
        #expect(!spiel.tuerOffen, "Der Raum ist erst leer, wenn auch die Stücke liegen")
    }

    @Test func derBeschwoererRuftKrabblerUndSieSterbenMitIhm() {
        var spiel = leererRaum()
        spiel.spieler.x = 20
        spiel.spieler.y = 20
        spiel.raeume[0].gegner = [gegner(.beschwoerer, 100, 100, kennung: 5, takt: G.beschwoererTakt)]
        #expect(G.Gegnerart.beschwoerer.grundLeben == 5 && G.Gegnerart.beschwoerer.abStufe == 6)

        schritte(&spiel, G.beschwoererTakt - 0.1)
        #expect(spiel.raeume[0].gegner.count == 1)
        schritte(&spiel, 0.15)
        let gerufen = spiel.raeume[0].gegner.filter { $0.herr == 5 }
        #expect(gerufen.count == 1 && gerufen.first?.art == .krabbler, "Alle 4 s ein Krabbler")
        #expect(gerufen.first?.punkte == 0, "Gerufene Krabbler bringen keine Punkte")

        // Mit drei lebenden ruft er keinen vierten.
        var voll = leererRaum()
        var herr = gegner(.beschwoerer, 100, 100, kennung: 5, takt: 0.01, leben: 1)
        herr.punkte = 6
        voll.raeume[0].gegner = [herr] + (0 ..< G.beschwoererHoechstens).map { nummer in
            var krabbler = gegner(.krabbler, 20 + Double(nummer) * 10, 20, kennung: 10 + nummer)
            krabbler.herr = 5
            krabbler.tempo = 0
            return krabbler
        }
        voll.schritt(dt: 1.0 / 60)
        #expect(voll.raeume[0].gegner.filter { $0.herr == 5 }.count == G.beschwoererHoechstens)

        // Fällt der Beschwörer, vergehen seine Krabbler mit ihm.
        voll.kugeln = [G.Kugel(x: voll.raeume[0].gegner[0].x, y: voll.raeume[0].gegner[0].y, vx: 0, vy: 0,
                               schaden: 5, restTreffer: 1)]
        voll.schritt(dt: 1.0 / 60)
        #expect(voll.raeume[0].gegner.isEmpty, "Seine Krabbler sterben mit ihm")
        #expect(voll.besiegt == 1)
    }

    @Test func jedeNeueArtKommtAbIhrerStufeVor() {
        var gesehen: [Int: Set<G.Gegnerart>] = [:]
        for stufe in [1, 3, 4, 6] {
            for saat in UInt64(1) ... 60 {
                var spiel = G(saat: saat, stufe: stufe)
                spiel.starten()
                for raum in spiel.raeume { gesehen[stufe, default: []].formUnion(raum.gegner.map(\.art)) }
            }
        }
        for art in G.Gegnerart.allCases {
            for stufe in [1, 3, 4, 6] {
                #expect(gesehen[stufe]?.contains(art) == (stufe >= art.abStufe),
                        "\(art.rawValue) auf Stufe \(stufe) (ab Stufe \(art.abStufe))")
            }
        }
        #expect(G.Gegnerart.allCases.filter(\.istNeu).count == 5, "Fünf neue Gegner")
    }

    // MARK: Säulen

    @Test func saeulenHaltenBewegungUndGeschosseAuf() {
        var spiel = leererRaum()
        spiel.raeume[0].saeulen = [G.Saeule(x: 80, y: 60)]
        let bloecke = G.kaesten(spiel.raeume[0].saeulen)

        // Plingy läuft gegen die Säule und kommt nicht hinein.
        schritte(&spiel, 2, eingabe: GewoelbeEingabe(zielX: 110, zielY: 61))
        #expect(!G.trifft(x: spiel.spieler.x, y: spiel.spieler.y, halb: G.spielerHalb - 0.01, kaesten: bloecke))
        #expect(spiel.spieler.x < 110, "Der gerade Weg ist versperrt")

        // Ein eigenes Geschoss und ein feindlicher Schuss enden an der Säule; dahinter steht kein Ziel.
        var feuer = leererRaum()
        feuer.raeume[0].saeulen = [G.Saeule(x: 80, y: 60)]
        feuer.raeume[0].gegner = [gegner(.turm, 100, 60, takt: 99, leben: 5)]
        #expect(feuer.naechstesZiel() == nil, "Hinter der Säule ist nichts zu treffen")
        feuer.kugeln = [G.Kugel(x: 70, y: 60, vx: 135, vy: 0, schaden: 1, restTreffer: 1)]
        feuer.feindschuesse = [G.Feindschuss(x: 92, y: 60, vx: -46, vy: 0)]
        schritte(&feuer, 1.5)
        #expect(feuer.kugeln.isEmpty && feuer.feindschuesse.isEmpty, "Beide Geschosse enden an der Säule")
        #expect(feuer.raeume[0].gegner[0].leben == 5 && feuer.leben == G.lebenStart)
    }

    @Test func gegnerLaufenUmEineSaeuleHerum() {
        var spiel = leererRaum()
        spiel.raeume[0].saeulen = [G.Saeule(x: 80, y: 60)]
        spiel.raeume[0].gegner = [gegner(.krabbler, 100, 60), gegner(.waechter, 100, 62, kennung: 2)]
        // Genau hinter der Säule: der gerade Weg führt mitten hindurch.
        var bilder = 0
        while spiel.leben == G.lebenStart, bilder < 60 * 10 {
            spiel.schritt(dt: 1.0 / 60)
            bilder += 1
            let bloecke = G.kaesten(spiel.raeume[0].saeulen)
            for gegner in spiel.raeume[0].gegner {
                #expect(!G.trifft(x: gegner.x, y: gegner.y, halb: gegner.halbmesser - 0.01, kaesten: bloecke),
                        "\(gegner.art.rawValue) steckt in der Säule")
            }
        }
        #expect(spiel.leben == G.lebenStart - 1, "Der Gegner erreicht Plingy um die Säule herum (\(bilder) Bilder)")
        #expect(bilder < 60 * 6, "… ohne an der Kante zu hängen")
    }

    @Test func gegnerErreichenPlingyAuchWennErAnEinerSaeuleLehnt() {
        for start in [(100.0, 60.0), (20.0, 60.0), (60.0, 20.0)] {
            var spiel = leererRaum()
            spiel.raeume[0].saeulen = [G.Saeule(x: 60 - G.saeuleHalb - G.spielerHalb, y: 60)]
            // Plingy steht in der Raummitte, mittig an der Ostfläche der Säule.
            spiel.raeume[0].gegner = [gegner(.krabbler, start.0, start.1),
                                      gegner(.waechter, start.0, start.1 + 9, kennung: 2)]
            var bilder = 0
            while spiel.leben == G.lebenStart, bilder < 60 * 8 {
                spiel.schritt(dt: 1.0 / 60)
                bilder += 1
            }
            #expect(spiel.leben == G.lebenStart - 1, "Von \(start) aus erreicht ihn niemand (\(bilder) Bilder)")
        }
    }

    @Test func saeulenStehenAbRaumZweiUndLassenTuerenUndMitteFrei() {
        var anzahlen = Set<Int>()
        for saat in UInt64(1) ... 40 {
            var spiel = G(saat: saat, stufe: 5)
            spiel.starten()
            #expect(spiel.raeume[0].saeulen.isEmpty, "Der erste Raum bleibt frei")
            #expect(spiel.raeume.last?.saeulen.isEmpty == true, "Der Bossraum bleibt frei")
            for raum in spiel.raeume.dropFirst().dropLast() {
                anzahlen.insert(raum.saeulen.count)
                #expect((2 ... 4).contains(raum.saeulen.count), "Seed \(saat): \(raum.saeulen.count) Säulen")
                let bloecke = G.kaesten(raum.saeulen)
                #expect(!G.trifft(x: G.raumBreite / 2, y: G.raumHoehe / 2, halb: 20, kaesten: bloecke),
                        "Seed \(saat): die Mitte bleibt frei")
                for seite in G.Seite.allCases {
                    let tuer = G.Tuer(seite: seite).mitte
                    #expect(!G.trifft(x: tuer.x, y: tuer.y, halb: 18, kaesten: bloecke),
                            "Seed \(saat): die Tür \(seite.rawValue) bleibt frei")
                }
                for (nummer, saeule) in raum.saeulen.enumerated() {
                    for andere in raum.saeulen.dropFirst(nummer + 1) {
                        #expect(max(abs(saeule.x - andere.x), abs(saeule.y - andere.y)) >= 30,
                                "Seed \(saat): zwischen zwei Säulen passt jeder Gegner durch")
                    }
                }
                for gegner in raum.gegner {
                    #expect(!G.trifft(x: gegner.x, y: gegner.y, halb: gegner.halbmesser - 0.01, kaesten: bloecke),
                            "Seed \(saat): \(gegner.art.rawValue) steht in einer Säule")
                }
                for fund in raum.funde {
                    #expect(!G.trifft(x: fund.x, y: fund.y, halb: 1, kaesten: bloecke), "Kein Fund in einer Säule")
                }
            }
        }
        #expect(anzahlen == [2, 3, 4], "Zwei bis vier Säulen je Raum, gesehen: \(anzahlen.sorted())")
    }

    // MARK: Stachelfelder

    @Test func einStachelfeldSchaltetUndKostetNurScharfEinLeben() {
        var spiel = leererRaum()
        let feld = G.Stachelfeld(x: spiel.spieler.x, y: spiel.spieler.y, versatz: 0)
        spiel.raeume[0].stachelfelder = [feld]
        #expect(!feld.scharf(0.2) && !feld.warnt(0.2), "Erst harmlos")
        #expect(!feld.scharf(0.7) && feld.warnt(0.7), "Die letzte halbe Sekunde warnt es")
        #expect(feld.scharf(1.5) && !feld.warnt(1.5), "Dann eine Sekunde scharf")
        #expect(!feld.scharf(2.2), "… und wieder harmlos")

        schritte(&spiel, 0.9)
        #expect(spiel.leben == G.lebenStart, "Harmlos kostet es nichts")
        schritte(&spiel, 0.2)
        #expect(spiel.leben == G.lebenStart - 1, "Scharf kostet es ein Leben")
        schritte(&spiel, 1.8)
        #expect(spiel.leben == G.lebenStart - 1, "Schonzeit und harmlose Sekunde: kein zweiter Treffer")
        schritte(&spiel, 0.2)
        #expect(spiel.leben == G.lebenStart - 2, "Wer stehen bleibt, wird in der nächsten scharfen Sekunde getroffen")

        // Daneben geschieht nichts.
        var daneben = leererRaum()
        daneben.raeume[0].stachelfelder = [G.Stachelfeld(x: 90, y: 90, versatz: 1)]
        schritte(&daneben, 3)
        #expect(daneben.leben == G.lebenStart)
    }

    @Test func stachelfelderGibtEsAbStufeDreiAnFreienStellen() {
        var felderGesamt = 0
        for saat in UInt64(1) ... 40 {
            var leicht = G(saat: saat, stufe: 2)
            leicht.starten()
            let ohneFelder = leicht.raeume.allSatisfy { $0.stachelfelder.isEmpty }
            #expect(ohneFelder, "Unter Stufe 3 gibt es keine Stachelfelder")

            var spiel = G(saat: saat, stufe: 3)
            spiel.starten()
            #expect(spiel.raeume[0].stachelfelder.isEmpty && spiel.raeume.last?.stachelfelder.isEmpty == true)
            for raum in spiel.raeume.dropFirst().dropLast() {
                felderGesamt += raum.stachelfelder.count
                #expect(raum.stachelfelder.count <= 2)
                for feld in raum.stachelfelder {
                    #expect(hypot(feld.x - G.raumBreite / 2, feld.y - G.raumHoehe / 2) >= 22, "Die Mitte bleibt frei")
                    for seite in G.Seite.allCases {
                        let tuer = G.Tuer(seite: seite).mitte
                        #expect(hypot(feld.x - tuer.x, feld.y - tuer.y) >= 26, "Vor der Tür liegt kein Feld")
                    }
                    for saeule in raum.saeulen {
                        #expect(max(abs(feld.x - saeule.x), abs(feld.y - saeule.y)) >= G.saeuleHalb + G.stachelHalb + 9,
                                "Zwischen Feld und Säule bleibt ein Durchgang")
                    }
                    for fund in raum.funde {
                        #expect(max(abs(fund.x - feld.x), abs(fund.y - feld.y)) >= G.stachelHalb,
                                "Kein Fund liegt auf einem Stachelfeld")
                    }
                }
            }
        }
        #expect(felderGesamt > 60, "Ab Stufe 3 liegen in den Räumen Stachelfelder (\(felderGesamt))")
    }

    // MARK: Schlund, Phase 2

    /// Der Schlund im Bossraum mit so vielen Leben, dass Plingys Feuer die Phase nicht verschiebt.
    private func schlund(leben: Int) -> G {
        var spiel = G(saat: 15, stufe: 1)
        spiel.starten()
        spiel.labZumBoss(.schlund)
        spiel.raeume[spiel.raum].boss?.maxLeben = 1000
        spiel.raeume[spiel.raum].boss?.leben = leben
        return spiel
    }

    @Test func derSchlundSchiesstInPhaseZweiEinenBreiterenFaecher() {
        var eins = schlund(leben: 900)
        eins.raeume[eins.raum].boss?.schussBis = 0.001
        eins.schritt(dt: 1.0 / 60)
        #expect(eins.feindschuesse.count == G.schlundFaecher, "Über der Hälfte: 5er-Fächer")
        #expect(eins.raeume[eins.raum].boss?.phaseZwei == false)

        var zwei = schlund(leben: 499)
        zwei.raeume[zwei.raum].boss?.schussBis = 0.001
        zwei.schritt(dt: 1.0 / 60)
        #expect(zwei.raeume[zwei.raum].boss?.phaseZwei == true, "Unter 50 % beginnt Phase 2")
        #expect(zwei.feindschuesse.count == G.schlundFaecherZwei, "Unter der Hälfte: 7er-Fächer")
        #expect(schlund(leben: 500).raeume.last?.boss?.phaseZwei == false, "Genau die Hälfte ist noch Phase 1")
    }

    @Test func derSchlundSpringtInPhaseZweiMitSchattenUndStosswelle() throws {
        var spiel = schlund(leben: 400)
        spiel.raeume[spiel.raum].boss?.schussBis = 1000

        // Über der Hälfte springt er nie.
        var ruhig = schlund(leben: 900)
        ruhig.raeume[ruhig.raum].boss?.schussBis = 1000
        for _ in 0 ..< 60 * 8 {
            ruhig.spieler = G.Spieler()
            ruhig.spieler.y = 100
            ruhig.leben = G.lebenStart
            ruhig.schritt(dt: 1.0 / 60)
            #expect(ruhig.raeume[ruhig.raum].boss?.takt == .ruhe)
        }

        // Der erste Sprung folgt kurz nach dem Phasenwechsel; sein Schatten liegt 0,6 s am Landeplatz.
        var bilder = 0
        while spiel.raeume[spiel.raum].boss?.takt != .sprung, bilder < 60 * 3 {
            spiel.schritt(dt: 1.0 / 60)
            bilder += 1
        }
        let springend = try #require(spiel.raeume[spiel.raum].boss)
        #expect(springend.takt == .sprung, "In Phase 2 springt er")
        #expect(G.schlundPlaetze.contains { $0.x == springend.zielX && $0.y == springend.zielY },
                "Er springt an eine Raumseite")
        #expect(abs(springend.taktBis - G.schlundSchatten) < 0.02)

        // Plingy steht in der Stoßwelle: die Landung kostet ein Leben. Der Flug selbst trifft nicht.
        spiel.spieler.x = springend.zielX + 12
        spiel.spieler.y = springend.zielY
        let lebenVorher = spiel.leben
        var flug = 0
        while spiel.raeume[spiel.raum].boss?.takt == .sprung, flug < 60 {
            #expect(spiel.leben == lebenVorher, "Vor der Landung nimmt Plingy keinen Schaden")
            spiel.schritt(dt: 1.0 / 60)
            flug += 1
        }
        #expect(abs(Double(flug) / 60 - G.schlundSchatten) < 0.05, "Der Schatten liegt 0,6 s vorher")
        let gelandet = try #require(spiel.raeume[spiel.raum].boss)
        #expect(gelandet.x == springend.zielX && gelandet.y == springend.zielY, "Er landet auf seinem Schatten")
        #expect(spiel.leben == lebenVorher - 1, "Die Stoßwelle (Radius 18) kostet ein Leben")
        #expect(abs(gelandet.taktBis - (G.schlundSprungTakt - G.schlundSchatten)) < 0.02, "Alle 5 s ein Sprung")
        #expect(gelandet.schussBis >= G.schlundAtem, "Nach der Landung schießt er nicht sofort")

        // Außerhalb der Stoßwelle bleibt Plingy unversehrt.
        var fern = schlund(leben: 400)
        fern.raeume[fern.raum].boss?.schussBis = 1000
        var schritteFern = 0
        var gesprungen = false
        while schritteFern < 60 * 4 {
            if let boss = fern.raeume[fern.raum].boss, boss.takt == .sprung {
                gesprungen = true
                fern.spieler.x = boss.zielX > 60 ? boss.zielX - 30 : boss.zielX + 30
                fern.spieler.y = boss.zielY > 60 ? boss.zielY - 30 : boss.zielY + 30
            } else if gesprungen {
                break
            }
            fern.schritt(dt: 1.0 / 60)
            schritteFern += 1
        }
        #expect(gesprungen && fern.leben == G.lebenStart, "30 Einheiten neben dem Schatten trifft die Welle nicht")
    }

    @Test func diePhaseZweiWirdAngesagt() {
        var vorher = schlund(leben: 500)
        vorher.raeume[vorher.raum].boss?.schussBis = 1000
        var nachher = vorher
        nachher.raeume[nachher.raum].boss?.leben = 499
        var effekte = PlingyEffekte()
        var zufall = PlingyZufall(saat: 1)
        let ereignisse = PlingyEffektSchicht.gewoelbe(vorher: vorher, nachher: nachher, effekte: &effekte,
                                                      zufall: &zufall, ruhig: false)
        #expect(ereignisse.contains(.bossPhase))
        #expect(effekte.einblendung?.schluessel == "plingy.gewoelbe.phase2")
        #expect(effekte.einblendung?.text(sprache: Locale(identifier: "de_DE")) == "DER SCHLUND · PHASE 2")

        // Über der Hälfte bleibt ein Treffer ein Treffer.
        var oben = schlund(leben: 900)
        var danach = oben
        danach.raeume[danach.raum].boss?.leben = 899
        oben.raeume[oben.raum].boss?.schussBis = 1000
        var andere = PlingyEffekte()
        let nur = PlingyEffektSchicht.gewoelbe(vorher: oben, nachher: danach, effekte: &andere, zufall: &zufall,
                                               ruhig: false)
        #expect(!nur.contains(.bossPhase))
    }

    // MARK: Der Hüter

    private func hueter() -> G {
        var spiel = G(saat: 15, stufe: 6)
        spiel.starten()
        spiel.labZumBoss(.hueter)
        spiel.raeume[spiel.raum].boss?.maxLeben = 1000
        spiel.raeume[spiel.raum].boss?.leben = 1000
        return spiel
    }

    @Test func derHueterWechseltAbStufeSechsJeSeedMitDemSchlund() {
        var arten: [Int: Set<G.Bossart>] = [:]
        for stufe in [5, 6, 10] {
            for saat in UInt64(1) ... 40 {
                var spiel = G(saat: saat, stufe: stufe)
                spiel.starten()
                let boss = spiel.raeume.last?.boss
                arten[stufe, default: []].insert(boss?.art ?? .schlund)
                #expect(spiel.bossart == boss?.art)
                if boss?.art == .hueter {
                    #expect(boss?.maxLeben == max(24, Int(30 * G.stufenFaktor(stufe))), "Leben max(24; 30·f)")
                } else {
                    #expect(boss?.maxLeben == Int(136 + 2 * G.stufenFaktor(stufe)),
                            "Der Schlund hält auf jeder Stufe fast gleich viel aus")
                }
            }
        }
        #expect(arten[5] == [.schlund], "Unter Stufe 6 wartet immer der Schlund")
        #expect(arten[6] == [.schlund, .hueter] && arten[10] == [.schlund, .hueter], "Ab Stufe 6 beide, je nach Seed")
        #expect(G.Bossart.hueter.name != G.Bossart.schlund.name)
    }

    @Test func dieSchildplattenFangenGeschosseAbUndNachDemStossIstErOffen() throws {
        var spiel = hueter()
        spiel.angriffBis = 1000
        var boss = try #require(spiel.raeume[spiel.raum].boss)
        #expect(boss.platten.count == 4, "Vier Schildplatten")
        for platte in boss.platten {
            #expect(abs(hypot(platte.x - boss.x, platte.y - boss.y) - G.hueterPlattenRadius) < 0.001, "Radius 14")
        }
        // Eine Platte steht genau unter ihm: ein Schuss von dort bleibt an ihr hängen.
        let unten = try #require(boss.platten.min { abs($0.x - boss.x) + abs($0.y - boss.y - 14)
            < abs($1.x - boss.x) + abs($1.y - boss.y - 14) })
        spiel.kugeln = [G.Kugel(x: unten.x, y: unten.y + 2, vx: 0, vy: -135, schaden: 1, restTreffer: 1)]
        schritte(&spiel, 0.3)
        #expect(spiel.kugeln.isEmpty, "Die Platte fängt das Geschoss")
        #expect(spiel.raeume[spiel.raum].boss?.leben == 1000, "… und der Hüter bleibt unverletzt")

        // Nach einem Viertel des Umlaufs steht die Platte an der Stelle ihrer Nachbarin.
        let vorher = boss.platten[0]
        boss.phase += G.hueterUmlauf / 4
        #expect(abs(boss.platten[0].x - vorher.x) > 5 || abs(boss.platten[0].y - vorher.y) > 5, "Die Platten kreisen")

        // Offen: keine Platten, derselbe Schuss trifft.
        var offen = hueter()
        offen.angriffBis = 1000
        offen.raeume[offen.raum].boss?.takt = .offen
        offen.raeume[offen.raum].boss?.taktBis = G.hueterOffen
        let frei = try #require(offen.raeume[offen.raum].boss)
        #expect(frei.platten.isEmpty && !frei.schildeStehen, "Nach dem Stoß stehen keine Schilde")
        offen.kugeln = [G.Kugel(x: frei.x, y: frei.y + 16, vx: 0, vy: -135, schaden: 1, restTreffer: 1)]
        schritte(&offen, 0.3)
        #expect(offen.raeume[offen.raum].boss?.leben == 999, "Ohne Schilde trifft der Schuss")
    }

    @Test func derHueterWarntStoesstVorUndIstDanachOffen() throws {
        var spiel = hueter()
        spiel.angriffBis = 1000
        var takte: [G.Bosstakt] = [.ruhe]
        var stossBeginn: [Double] = []
        var offenDauer = 0.0
        var warnDauer = 0.0
        var stossTempo = 0.0
        var letzter = try #require(spiel.raeume[spiel.raum].boss)
        var getroffen = false
        for _ in 0 ..< 60 * 10 {
            // Plingy bleibt stehen, damit die Zeiten nicht vom Ausweichen abhängen; seine Leben werden aufgefüllt,
            // damit der Lauf die zehn Sekunden übersteht.
            if spiel.leben < G.lebenStart {
                getroffen = true
                spiel.leben = G.lebenStart
            }
            spiel.schritt(dt: 1.0 / 60)
            let boss = try #require(spiel.raeume[spiel.raum].boss)
            if boss.takt != takte.last {
                takte.append(boss.takt)
                if boss.takt == .stoss { stossBeginn.append(spiel.zeit) }
            }
            if boss.takt == .offen { offenDauer += 1.0 / 60 }
            if boss.takt == .warnung { warnDauer += 1.0 / 60 }
            if boss.takt == .stoss, letzter.takt == .stoss {
                stossTempo = max(stossTempo, hypot(boss.x - letzter.x, boss.y - letzter.y) * 60)
            }
            if boss.takt == .warnung { #expect(boss.x == letzter.x || letzter.takt != .warnung, "In der Warnung steht er") }
            letzter = boss
        }
        #expect(Array(takte.prefix(5)) == [.ruhe, .warnung, .stoss, .offen, .ruhe], "Reihenfolge: \(takte)")
        #expect(stossBeginn.count >= 2)
        if stossBeginn.count >= 2 {
            #expect(abs(stossBeginn[1] - stossBeginn[0] - G.hueterStossTakt) < 0.05, "Ein Stoß alle 4 s")
        }
        #expect(abs(warnDauer / max(1, Double(takte.filter { $0 == .warnung }.count)) - G.hueterWarnung) < 0.05,
                "0,5 s Warnung")
        #expect(abs(offenDauer / max(1, Double(takte.filter { $0 == .offen }.count)) - G.hueterOffen) < 0.05,
                "1,2 s ohne Schilde")
        #expect(abs(stossTempo - G.hueterStossTempo) < 0.5, "Tempo 90, gemessen \(stossTempo)")
        #expect(getroffen, "Wer in der Bahn stehen bleibt, wird getroffen")
    }

    // MARK: Bot

    /// Abnahme G1: Der Bot bleibt nie an einer Säule hängen. Kein Raum dauert länger als 30 s, über 24 Seeds und die
    /// drei Messstufen, mit den drei Startleben des Durchlaufs.
    @Test func derBotBrauchtFuerKeinenRaumLaengerAlsDreissigSekunden() {
        for stufe in [1, 5, 10] {
            for nummer in UInt64(1) ... 24 {
                var spiel = G(saat: nummer &* 7919 &+ 20_261_109, stufe: stufe)
                spiel.starten()
                spiel.durchlaufLebenUebernehmen(PlingyDurchlauf.lebenStart)
                var raum = 0
                var raumSeit = 0.0
                var laengster = 0.0
                var bilder = 0
                while spiel.zustand == .laeuft, bilder < 60 * 240 {
                    if let angebot = spiel.waffenwahl {
                        spiel.waehleWaffe(nehmen: PlingyGewoelbeBot.nehmen(angebot, fuer: spiel))
                        continue
                    }
                    spiel.schritt(dt: 1.0 / 60, eingabe: PlingyGewoelbeBot.eingabe(fuer: spiel))
                    bilder += 1
                    if spiel.raum != raum {
                        laengster = max(laengster, spiel.zeit - raumSeit)
                        raum = spiel.raum
                        raumSeit = spiel.zeit
                    }
                }
                laengster = max(laengster, spiel.zeit - raumSeit)
                #expect(laengster <= 30, "Stufe \(stufe), Seed \(nummer), Raum \(raum) (\(spiel.raeume.indices.contains(raum) ? spiel.raeume[raum].typ.rawValue : "?")): ein Raum dauert \(laengster) s, Boss \(spiel.bossart.rawValue), Waffe \(spiel.waffe.rawValue), Waffen \(spiel.waffen.map(\.rawValue))")
                #expect(spiel.zustand == .vorbei, "Stufe \(stufe), Seed \(nummer): der Lauf endet")
            }
        }
    }

    // MARK: Spielstand und Labor

    @Test func einStandMitNeuenInhaltenBleibtLadbar() throws {
        for saat in UInt64(1) ... 6 {
            var spiel = G(saat: saat, stufe: 10)
            spiel.starten()
            for bild in 0 ..< 60 * 40 where spiel.zustand == .laeuft {
                if let angebot = spiel.waffenwahl {
                    spiel.waehleWaffe(nehmen: PlingyGewoelbeBot.nehmen(angebot, fuer: spiel))
                    continue
                }
                spiel.schritt(dt: 1.0 / 60, eingabe: PlingyGewoelbeBot.eingabe(fuer: spiel))
                if bild % 240 == 0 {
                    let daten = try #require(spiel.spielstand)
                    let geladen = try #require(G(spielstand: daten),
                                               "Seed \(saat), Bild \(bild): der Stand wird verworfen")
                    #expect(geladen == spiel)
                }
            }
        }
    }

    @Test func einStandMitUebergrossenZaehlernIstNichtPlausibel() {
        var spiel = leererRaum()
        #expect(spiel.istPlausibel)
        var kennung = spiel
        kennung.naechsteKennung = .max
        #expect(!kennung.istPlausibel, "Die Kennung würde beim nächsten Ruf überlaufen")
        var zeit = spiel
        zeit.zeit = 1e19
        #expect(!zeit.istPlausibel, "Aus dieser Zeit ließe sich kein Blinken mehr rechnen")
        spiel.raeume[0].gegner = [gegner(.turm, 20, 20, takt: -1e300)]
        #expect(!spiel.istPlausibel, "Ein Takt außerhalb des Zahlenbereichs")
    }

    @Test func dieLaborzustaendeSindGueltigeStaende() {
        var schau = leererRaum()
        schau.labGegnerschau()
        #expect(Set(schau.raeume[0].gegner.map(\.art)).isSuperset(of: G.Gegnerart.allCases.filter(\.istNeu)))
        #expect(schau.minen.contains(where: \.scharf) && schau.minen.contains { !$0.scharf })
        #expect(schau.istPlausibel)

        var hindernisse = leererRaum()
        hindernisse.labHindernisse(stachelfelder: true)
        #expect(hindernisse.raeume[0].saeulen.count == 4 && hindernisse.raeume[0].stachelfelder.count == 2)
        #expect(hindernisse.raeume[0].stachelfelder[0].scharf(hindernisse.zeit))
        #expect(hindernisse.raeume[0].stachelfelder[1].warnt(hindernisse.zeit))
        #expect(hindernisse.istPlausibel)

        var boss = leererRaum()
        boss.labZumBoss(.hueter)
        #expect(boss.aktuellerRaum?.boss?.art == .hueter && boss.bossart == .hueter && boss.istPlausibel)
        boss.labZumBoss(.schlund)
        boss.labZweitePhase()
        #expect(boss.aktuellerRaum?.boss?.phaseZwei == true && boss.istPlausibel)
    }
}
