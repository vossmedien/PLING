import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Die Modus-Schleife: Flug → Abwehr (mit Rauschkönig) → Durchbruch → Flug mit Stufe + 1.
@Suite struct PlingyModusTests {
    private func lauf(_ saat: UInt64 = 11) -> PlingySpiel {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        return spiel
    }

    /// Einfacher Regler, der Plingy durch die Lücken hält.
    private func regler(_ spiel: PlingySpiel) -> Bool {
        let ziel = spiel.flug.saeulen
            .filter { $0.x + $0.breite > PlingySpiel.vogelX - PlingySpiel.halbBreite }
            .min { $0.x < $1.x }?.lueckeMitte ?? PlingySpiel.feldHoehe / 2
        return spiel.flug.hoehe > ziel
    }

    @Test func abwehrSchwelleBringtDenBossUndSeinSiegOeffnetDenDurchbruch() {
        var spiel = lauf(6)
        spiel.modus = .abwehr
        spiel.abwehr.fortschritt = PlingySpiel.schwelleAbwehr
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.abwehr.boss != nil, "Bei Schwelle B erscheint der Rauschkönig")

        // Ein letzter Treffer besiegt ihn.
        var boss = spiel.abwehr.boss!
        boss.treffer = 1
        spiel.abwehr.boss = boss
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: boss.x, y: boss.y, vy: 0, feindlich: false)]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.abwehr.boss == nil)
        #expect(spiel.wechsel?.ziel == .durchbruch)
    }

    @Test func leereWandFuehrtZurueckInDenFlugMitHoehererStufe() {
        var spiel = lauf(9)
        spiel.modus = .durchbruch
        spiel.stufe = 2
        var rng = PlingyZufall(saat: 1)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 2)
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.bereit = true
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.wechsel?.ziel == .flug)

        for _ in 0 ..< 90 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.modus == .flug)
        #expect(spiel.stufe == 3, "Jede Runde ist eine Stufe schwerer")
        #expect(!spiel.flug.saeulen.isEmpty)
    }

    @Test func einLebenGiltUeberAlleModi() {
        var spiel = lauf(12)
        spiel.modus = .durchbruch
        spiel.leben = 2
        spiel.durchbruch.ballY = PlingySpiel.feldHoehe - 1
        spiel.durchbruch.ballVY = 40
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 1)
        #expect(spiel.modus == .durchbruch, "Der Modus bleibt, nur das Leben ist weg")

        spiel.modus = .flug
        spiel.flug.hoehe = PlingySpiel.feldHoehe
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 0)
        #expect(spiel.zustand == .vorbei)
    }

    @Test func modusWechselIstDeterministisch() {
        func lauf() -> PlingySpiel {
            var spiel = PlingySpiel(saat: 99)
            spiel.starten()
            spiel.modus = .abwehr
            spiel.abwehr.fortschritt = 14
            spiel.abwehr.gegner = [PlingySpiel.Gegner(x: 50, y: 150, breite: 8, hoehe: 6, magenta: false)]
            spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 150, vy: 0, feindlich: false)]
            for _ in 0 ..< 240 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50)) }
            return spiel
        }
        let a = lauf()
        let b = lauf()
        #expect(a.punkte == b.punkte)
        #expect(a.modus == b.modus)
        #expect(a.abwehr == b.abwehr)
    }
}
/// Der Bestwert: ein gemeinsamer Wert für Mac und iPhone, höherer gewinnt, Gleichstand der frühere Tag.
@Suite struct PlingyBestwertTests {
    private func defaults() -> UserDefaults {
        Testsuite.defaults("plingy-test")
    }

    @Test func hoehererWertGewinntUndGleichstandDenFrueherenTag() {
        let mac = PlingyBestwertEintrag(punkte: 42, geraet: .mac, datum: 1_000)
        let iphone = PlingyBestwertEintrag(punkte: 42, geraet: .iPhone, datum: 2_000)
        #expect(PlingyBestwertEintrag.zusammenfuehren(mac, iphone) == mac, "Gleichstand: der frühere Tag bleibt")
        #expect(PlingyBestwertEintrag.zusammenfuehren(iphone, mac) == mac)

        let besser = PlingyBestwertEintrag(punkte: 50, geraet: .iPhone, datum: 3_000)
        #expect(PlingyBestwertEintrag.zusammenfuehren(mac, besser) == besser)
        #expect(PlingyBestwertEintrag.zusammenfuehren(besser, mac) == besser)
    }

    @Test func lokalerBestwertUeberlebtDenNeustartUndNimmtDenFremdenAn() {
        let speicher = defaults()
        let best = PlingyBestwert(defaults: speicher)
        #expect(best.wert == 0)
        best.merken(7, geraet: .mac, jetzt: Date(timeIntervalSince1970: 100))
        #expect(best.wert == 7)
        best.merken(3, geraet: .mac, jetzt: Date(timeIntervalSince1970: 200))
        #expect(best.wert == 7, "Ein kleinerer Wert überschreibt nichts")

        // Ein besserer Wert vom iPhone kommt über den Sync und gewinnt.
        best.uebernehmen(PlingyBestwertEintrag(punkte: 12, geraet: .iPhone, datum: 300_000))
        #expect(best.wert == 12)
        #expect(PlingyBestwert(defaults: speicher).eintrag?.geraet == .iPhone)
    }

    @Test func offlineGemerkterWertWirdBeimNaechstenSyncNachgereicht() {
        // Offline: nur lokal. Der Sync liest den lokalen Wert und führt ihn mit dem Serverwert zusammen.
        let speicher = defaults()
        let lokal = PlingyBestwert(defaults: speicher)
        lokal.merken(18, geraet: .mac, jetzt: Date(timeIntervalSince1970: 500))
        let serverwert = PlingyBestwertEintrag(punkte: 9, geraet: .iPhone, datum: 400_000)
        #expect(PlingyBestwertEintrag.zusammenfuehren(lokal.eintrag, serverwert) == lokal.eintrag,
                "Der offline erreichte höhere Wert bleibt und geht beim nächsten Sync hinaus")
    }

    @Test func anzeigeNenntWertGeraetUndTag() {
        let eintrag = PlingyBestwertEintrag(punkte: 42, geraet: .iPhone, datum: 1_700_000_000_000)
        let text = PlingyBestwert.anzeige(eintrag)
        #expect(text?.contains("42") == true)
        #expect(text?.contains("iPhone") == true)
        #expect(text?.contains(eintrag.tag.formatted(date: .numeric, time: .omitted)) == true)
        #expect(PlingyBestwert.anzeige(nil) == nil)
    }

    @Test func einSchlechtererLaufUeberschreibtDenSynchronisiertenBestwertNicht() {
        let speicher = defaults()
        let lauf = PlingyBestwert(defaults: speicher)
        lauf.merken(10, geraet: .mac, jetzt: Date(timeIntervalSince1970: 100))

        // Der Gerätesync schreibt während des Laufs den besseren Wert des anderen Geräts.
        PlingyBestwert(defaults: speicher).uebernehmen(
            PlingyBestwertEintrag(punkte: 25, geraet: .iPhone, datum: 200_000))

        lauf.merken(12, geraet: .mac, jetzt: Date(timeIntervalSince1970: 300))
        #expect(lauf.wert == 25, "Ein schlechterer Lauf überschreibt den besseren Sync-Wert nicht")
        #expect(PlingyBestwert.lesen(speicher)?.punkte == 25)

        lauf.merken(30, geraet: .mac, jetzt: Date(timeIntervalSince1970: 400))
        #expect(lauf.wert == 30, "Ein besserer Lauf gewinnt weiterhin")
    }

    @Test func unplausibleWerteWerdenVerworfen() {
        #expect(!PlingyBestwertEintrag(punkte: 1_000_000_000, geraet: .mac, datum: 1_000).istPlausibel)
        #expect(!PlingyBestwertEintrag(punkte: 42, geraet: .mac, datum: -1).istPlausibel)
        #expect(!PlingyBestwertEintrag(punkte: 42, geraet: .mac,
                                       datum: PlingyBestwertEintrag.datumGrenze + 1).istPlausibel)
        #expect(PlingyBestwertEintrag(punkte: 42, geraet: .mac, datum: 1_000).istPlausibel)

        // Ein manipulierter lokaler Eintrag wird beim Lesen und beim Merken verworfen.
        let speicher = defaults()
        let falsch = PlingyBestwertEintrag(punkte: 1_000_000_000, geraet: .mac, datum: 1_000)
        speicher.set(try? JSONEncoder().encode(falsch), forKey: PlingyBestwert.schluessel)
        #expect(PlingyBestwert.lesen(speicher) == nil)

        let best = PlingyBestwert(defaults: speicher)
        best.merken(-5, geraet: .mac, jetzt: Date(timeIntervalSince1970: 100))
        #expect(best.wert == 0)
    }
}

/// Die Regeln hinter Review-Befund 4: die Grenzen der Stufenformeln (die Schussrate steht bei Abwehr).
@Suite struct PlingyBalanceTests {
    @Test func stufenformelnBleibenUeberAlleStufenSpielbar() {
        var spiel = PlingySpiel(saat: 51)
        spiel.starten()
        for stufe in 1 ... 30 {
            spiel.stufe = stufe
            for fortschritt in [0, 100, 10_000] {
                spiel.flug.fortschritt = fortschritt
                #expect(spiel.luecke >= 2 * PlingySpiel.halbHoehe,
                        "Stufe \(stufe), Fortschritt \(fortschritt): Lücke \(spiel.luecke)")
            }
            var rng = PlingyZufall(saat: UInt64(stufe))
            spiel.durchbruch.aufbauen(zufall: &rng, stufe: stufe)
            let unterkante = spiel.durchbruch.ziegel.map { $0.y + $0.hoehe }.max() ?? 0
            #expect(unterkante < spiel.durchbruch.ballY,
                    "Stufe \(stufe): Wand reicht bis \(unterkante), der Ball startet bei \(spiel.durchbruch.ballY)")
            #expect(spiel.durchbruch.ziegel.allSatisfy {
                $0.x >= 0 && $0.x + $0.breite <= PlingySpiel.feldBreite
            }, "Stufe \(stufe): Ziegel bleiben im Feld")
        }
    }
}

/// Die Spieltexte: ein Katalog, Deutsch und Englisch, kein Text nur im Code.
@Suite struct PlingyTextTests {
    @Test func alleSpieltexteStehenAufDeutschUndEnglisch() {
        let deutsch = Locale(identifier: "de_DE")
        let englisch = Locale(identifier: "en_US")
        for schluessel in PlingyText.schluessel {
            let de = PlingyText.wert(schluessel, sprache: deutsch)
            let en = PlingyText.wert(schluessel, sprache: englisch)
            #expect(!de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(!en.isEmpty, "Englisch fehlt: \(schluessel)")
            #expect(de != schluessel, "Kein deutscher Katalogwert für \(schluessel)")
            #expect(en != schluessel, "Kein englischer Katalogwert für \(schluessel)")
        }
        #expect(PlingyText.wert("plingy.start.tippen", sprache: deutsch) == "TIPPEN ZUM STARTEN")
        #expect(PlingyText.wert("plingy.start.tippen", sprache: englisch) == "TAP TO START")
        #expect(PlingyText.format("plingy.stufe.wert", sprache: englisch, "7") == "LEVEL 7")
        #expect(PlingyText.format("plingy.ansage.leben", sprache: deutsch, "13") == "Noch 13 Leben")
    }
}
