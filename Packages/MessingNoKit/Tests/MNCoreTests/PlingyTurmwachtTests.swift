import Foundation
import Testing
@testable import MNCore

/// Turmwacht (Board `docs/design/plingy-kurzspiele/board/Main.dc.html`): Pfad aus acht geseedeten Formen,
/// angekündigter Pfadschwenk, drei Turmarten, 20 Pixel und der Rauschkönig, Lebenskosten im Durchlauf.
@Suite struct PlingyTurmwachtTests {
    private func welle(saat: UInt64 = 7, stufe: Int = 1, runde: Int = 1) -> PlingyTurmwacht {
        var t = PlingyTurmwacht(saat: saat, stufe: stufe, runde: runde)
        t.los()
        return t
    }

    /// Spielt eine Turmwacht mit dem Bot bis zum Ende.
    private func gespielt(saat: UInt64, stufe: Int = 1, runde: Int = 1) -> PlingyTurmwacht {
        var t = PlingyTurmwacht(saat: saat, stufe: stufe, runde: runde)
        var schritte = 0
        while !t.istVorbei, schritte < 20_000 {
            schritte += 1
            if let wahl = PlingyTurmwacht.Bot.setzen(t) {
                t.setze(platz: wahl.platz, art: wahl.art)
            } else if t.phase == .aufbau {
                t.los()
            } else {
                t.schritt(dt: 1.0 / 60)
            }
        }
        return t
    }

    // MARK: Pfad

    @Test func gleicherSeedGleichePfadePlaetzeUndSchwenk() {
        let a = PlingyTurmwacht(saat: 42, stufe: 3, runde: 5)
        let b = PlingyTurmwacht(saat: 42, stufe: 3, runde: 5)
        #expect(a == b)
        #expect(gespielt(saat: 42, stufe: 3, runde: 5) == gespielt(saat: 42, stufe: 3, runde: 5))
        let andereRunde = PlingyTurmwacht(saat: 42, stufe: 3, runde: 6)
        #expect(a.pfad != andereRunde.pfad || a.plaetze != andereRunde.plaetze)
    }

    @Test func jedeRundeEinPfadAusAchtFormenUndAlleKommenVor() {
        var formen = Set<PlingyTurmwacht.Form>()
        var gespiegelt = Set<Bool>()
        for runde in 1 ... 60 {
            let t = PlingyTurmwacht(saat: 20_261_126, stufe: 1, runde: runde)
            formen.insert(t.form)
            gespiegelt.insert(t.gespiegelt)
            #expect(t.pfad == PlingyTurmwacht.pfad(t.form, gespiegelt: t.gespiegelt))
        }
        #expect(PlingyTurmwacht.Form.allCases.count == 8)
        #expect(formen == Set(PlingyTurmwacht.Form.allCases), "Alle acht Grundformen kommen vor")
        #expect(gespiegelt == [true, false])
    }

    @Test(arguments: PlingyTurmwacht.Form.allCases)
    func jedeFormHatSchwenkUndGenugFreiePlaetze(_ form: PlingyTurmwacht.Form) throws {
        for gespiegelt in [false, true] {
            let pfad = PlingyTurmwacht.pfad(form, gespiegelt: gespiegelt)
            for saat in UInt64(1) ... 20 {
                var zufall = PlingyZufall(saat: saat)
                let schwenk = try #require(PlingyTurmwacht.schwenk(pfad, zufall: &zufall), "\(form)")
                #expect(schwenk.alt == pfad[schwenk.ecke] && schwenk.neu.abstand(schwenk.alt) >= 20)
                let plaetze = PlingyTurmwacht.plaetze(pfad, schwenk: schwenk, zufall: &zufall)
                #expect(plaetze.count >= 6, "\(form): \(plaetze.count) Plätze")
                var nachher = pfad
                nachher[schwenk.ecke] = schwenk.neu
                for platz in plaetze {
                    #expect(PlingyTurmwacht.abstandZumPfad(platz, pfad) >= 9, "Kein Platz auf dem Pfad")
                    #expect(PlingyTurmwacht.abstandZumPfad(platz, nachher) >= 9, "Auch nicht auf dem geschwenkten")
                }
            }
        }
    }

    @Test func derSchwenkWirdAngekuendigtUndGiltDannMittenInDerWelle() throws {
        var t = welle()
        let schwenk = try #require(t.schwenk)
        var angekuendigtAb: Double?
        while !t.geschwenkt, t.zeit < 20 {
            t.schritt(dt: 1.0 / 60)
            if t.schwenkAngekuendigt, angekuendigtAb == nil { angekuendigtAb = t.zeit }
        }
        let ab = try #require(angekuendigtAb)
        #expect(ab >= PlingyTurmwacht.ankuendigungZeit && ab < PlingyTurmwacht.ankuendigungZeit + 0.05)
        #expect(t.geschwenkt && t.zeit >= PlingyTurmwacht.schwenkZeit && t.zeit < PlingyTurmwacht.schwenkZeit + 0.05)
        #expect(PlingyTurmwacht.schwenkZeit - ab >= 2.9, "Mindestens drei Sekunden Vorwarnung")
        #expect(t.pfad[schwenk.ecke] == schwenk.neu && !t.schwenkAngekuendigt)
        #expect(t.gespawnt > 0 && t.gespawnt < PlingyTurmwacht.pixelAnzahl, "Mitten in der Welle")
        // Ein Stand mit einer Schwenkecke außerhalb des Pfads gilt als unplausibel statt später abzustürzen.
        var kaputt = welle()
        #expect(kaputt.istPlausibel)
        kaputt.schwenk?.ecke = kaputt.pfad.count - 1
        #expect(!kaputt.istPlausibel)
    }

    // MARK: Welle

    @Test func zwanzigPixelDieLetztenDreiGepanzertDannDerKoenig() {
        var t = welle()
        var gesehen: [Int: PlingyTurmwacht.Pixel] = [:]
        while !t.istVorbei, t.zeit < 120 {
            t.schritt(dt: 1.0 / 60)
            for p in t.pixel where gesehen[p.id] == nil { gesehen[p.id] = p }
        }
        let reihe = gesehen.values.sorted { $0.id < $1.id }
        #expect(reihe.count == PlingyTurmwacht.gegnerGesamt)
        #expect(reihe.prefix(17).allSatisfy { !$0.gepanzert && !$0.koenig })
        #expect(reihe.dropFirst(17).prefix(3).allSatisfy { $0.gepanzert && !$0.koenig })
        #expect(reihe.last?.koenig == true && reihe.last?.maxLeben ?? 0 > reihe[19].maxLeben)
        // Ohne Türme kommt alles durch, der König auch.
        #expect(t.durchgelassen == PlingyTurmwacht.pixelAnzahl && t.koenigDurch && !t.gewonnen)
    }

    @Test func hoechstensDreiTuermeNurAufFreienPlaetzenAuchInDerWelle() {
        var t = PlingyTurmwacht(saat: 3, stufe: 1, runde: 1)
        let erster = t.setze(platz: 0, art: .netz)
        let doppelt = t.setze(platz: 0, art: .funke)
        let fremd = t.setze(platz: 99, art: .funke)
        let zweiter = t.setze(platz: 1, art: .funke)
        #expect(erster && zweiter && !fremd)
        #expect(!doppelt, "Ein Platz trägt einen Turm")
        t.los()
        t.schritt(dt: 0.5)
        let dritter = t.setze(platz: 2, art: .welle)
        let vierter = t.setze(platz: 3, art: .welle)
        #expect(dritter, "Den dritten Turm darf man für den Schwenk zurückhalten")
        #expect(!vierter, "Höchstens drei")
        #expect(t.tuerme.map(\.art) == [.netz, .funke, .welle])
    }

    @Test func dasAufbauEndetNachZehnSekundenVonSelbst() {
        var t = PlingyTurmwacht(saat: 3, stufe: 1, runde: 1)
        for _ in 0 ..< Int(PlingyTurmwacht.aufbauDauer * 60) - 2 { t.schritt(dt: 1.0 / 60) }
        #expect(t.phase == .aufbau)
        for _ in 0 ..< 4 { t.schritt(dt: 1.0 / 60) }
        #expect(t.phase == .welle)
    }

    // MARK: Türme

    /// Ein Pixel am Turm: wo er steht, ist er im Pfad.
    private func mitPixelAmPlatz(_ art: PlingyTurmwacht.Turmart, anzahl: Int) -> PlingyTurmwacht {
        var t = welle(saat: 11)
        t.setze(platz: 0, art: art)
        let ort = t.plaetze[0]
        t.gespawnt = PlingyTurmwacht.pixelAnzahl
        t.koenigGespawnt = true
        t.pixel = (0 ..< anzahl).map { i in
            PlingyTurmwacht.Pixel(id: 100 + i, x: ort.x + Double(i), y: ort.y + 6, ziel: 1, weg: Double(10 * i),
                                  leben: 5, maxLeben: 5, gepanzert: false, koenig: false, gebremst: false, treffer: 0)
        }
        t.tuerme[0].laden = 0
        return t
    }

    @Test func derFunkeTrifftGenauEinenDenVorderstenUndDieWelleAlle() {
        var funke = mitPixelAmPlatz(.funke, anzahl: 3)
        funke.schritt(dt: 0.001)
        #expect(funke.pixel.map(\.leben) == [5, 5, 3], "Nur der vorderste, dafür hart (2)")
        var welle = mitPixelAmPlatz(.welle, anzahl: 3)
        welle.schritt(dt: 0.001)
        #expect(welle.pixel.map(\.leben) == [4, 4, 4], "Die Welle trifft die ganze Gruppe leicht (1)")
        // Danach lädt der Turm nach.
        welle.schritt(dt: 0.1)
        #expect(welle.pixel.map(\.leben) == [4, 4, 4])
    }

    @Test func dasNetzBremstOhneSchaden() {
        var netz = mitPixelAmPlatz(.netz, anzahl: 1)
        var frei = netz
        frei.tuerme = []
        netz.schritt(dt: 0.05)
        frei.schritt(dt: 0.05)
        #expect(netz.pixel[0].gebremst && !frei.pixel[0].gebremst)
        #expect(netz.pixel[0].leben == 5)
        let weitNetz = netz.pixel[0].weg - 0, weitFrei = frei.pixel[0].weg - 0
        #expect(abs(weitNetz / weitFrei - 0.45) < 0.02, "Gebremst \(weitNetz) gegen frei \(weitFrei)")
    }

    @Test func derBotHaeltDieWelleAufStufeEinsMeistens() {
        var siege = 0
        var lecks = 0
        var dauer = 0.0
        for saat in UInt64(1) ... 24 {
            let t = gespielt(saat: saat &* 977, runde: Int(saat))
            #expect(t.istVorbei)
            if t.gewonnen { siege += 1 }
            lecks += t.durchgelassen
            dauer += t.uhr
        }
        print("plingy.turmwacht siege=\(siege)/24 lecks=\(lecks) dauer_s=\(dauer / 24)")
        #expect(siege >= 18, "Der Bot besiegt den König in \(siege) von 24")
        #expect(dauer / 24 < 50, "≈ 45 s je Turmwacht")
    }

    // MARK: Im Durchlauf

    private func laufInTurmwacht(saat: UInt64 = 5) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: saat)
        lauf.starten()
        lauf.laborSpringe(zu: .turmwacht)
        _ = lauf.nimmEreignisse()
        return lauf
    }

    /// Lässt im laufenden Durchlauf genau einen Pixel ins Postfach.
    private func lassDurch(_ lauf: inout PlingyDurchlauf, koenig: Bool = false) {
        lauf.laborTurmwacht { t in
            t.los()
            t.gespawnt = PlingyTurmwacht.pixelAnzahl
            t.koenigGespawnt = !koenig
            let ende = t.postfach
            t.pixel = [PlingyTurmwacht.Pixel(id: 900 + t.naechsteID, x: ende.x, y: ende.y - 0.1, ziel: t.pfad.count - 1,
                                             weg: 300, leben: 3, maxLeben: 3, gepanzert: false, koenig: koenig,
                                             gebremst: false, treffer: 0)]
            t.naechsteID += 1
            if koenig { t.koenigGespawnt = true }
        }
        lauf.schritt(dt: 1.0 / 60)
    }

    @Test func einDurchgelassenerPixelKostetEinenSplitterOderBrichtEinLebenAuf() {
        var lauf = laufInTurmwacht()
        lauf.laborSetzeLeben(3, splitter: 2)
        lassDurch(&lauf)
        #expect(lauf.leben == 3 && lauf.herzSplitter == 1 && !lauf.rundeOhneVerlust, "Ein Drittel Leben")
        var ohne = laufInTurmwacht()
        ohne.laborSetzeLeben(3, splitter: 0)
        lassDurch(&ohne)
        #expect(ohne.leben == 2 && ohne.herzSplitter == 2, "Ein Leben bricht in zwei Splitter auf")
        // Es war der letzte Gegner: Die Welle ist vorbei, der Verlust steht in der Rundenbilanz.
        #expect(ohne.verlauf.last?.modus == .turmwacht && ohne.verlauf.last?.verloren == 1)
        // Der König kostet ein ganzes Leben.
        var koenig = laufInTurmwacht()
        koenig.laborSetzeLeben(3, splitter: 1)
        lassDurch(&koenig, koenig: true)
        #expect(koenig.leben == 2 && koenig.herzSplitter == 1)
        // Mit dem Durchlass endet die Welle: der nächste Modus folgt, nicht gewonnen.
        #expect(koenig.zustand == .wechsel && koenig.verlauf.last?.modus == .turmwacht)
        #expect(koenig.verlauf.last?.gewonnen == false && koenig.verlauf.last?.verloren == 1)
    }

    @Test func dasLetzteLebenEndetDenDurchlaufUndDasSchildFaengtDenErstenAb() {
        var lauf = laufInTurmwacht()
        lauf.laborSetzeLeben(1, splitter: 0)
        lassDurch(&lauf)
        #expect(lauf.leben == 0 && lauf.zustand == .vorbei)
        var geschuetzt = laufInTurmwacht()
        geschuetzt.laborRundengaben([.starkerStart])
        geschuetzt.laborSpringe(zu: .turmwacht)
        #expect(geschuetzt.turmwacht?.schild == true)
        geschuetzt.laborSetzeLeben(2, splitter: 0)
        lassDurch(&geschuetzt)
        #expect(geschuetzt.leben == 2 && geschuetzt.herzSplitter == 0 && geschuetzt.turmwacht?.schild == false)
    }

    @Test func eineTurmwachtUeberstehtPauseUndFortsetzen() throws {
        var lauf = laufInTurmwacht(saat: 77)
        for _ in 0 ..< 900 { PlingyRundeBot.schritt(&lauf) }
        #expect(lauf.modus == .turmwacht && lauf.turmwacht?.phase == .welle)
        let stand = lauf.pausieren(geraet: .iPhone)
        let daten = try #require(stand.daten)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        #expect(geladen.turmwacht == lauf.turmwacht)
        var mac = PlingyDurchlauf(saat: 1)
        let fortgesetzt = mac.fortsetzen(geladen)
        #expect(fortgesetzt && mac.modus == .turmwacht && mac.turmwacht == lauf.turmwacht)
        lauf.fortsetzen(stand)
        for _ in 0 ..< 600 {
            PlingyRundeBot.schritt(&lauf)
            PlingyRundeBot.schritt(&mac)
        }
        #expect(mac.turmwacht == lauf.turmwacht && mac.punkte == lauf.punkte, "Beide spielen gleich weiter")
    }

    @Test func dieTexteStehenInBeidenSprachen() {
        for schluessel in PlingyTurmwachtText.schluessel {
            for sprache in ["de_DE", "en_US"] {
                let text = PlingyText.wert(schluessel, sprache: Locale(identifier: sprache))
                #expect(text != schluessel && !text.isEmpty, "\(schluessel) (\(sprache))")
            }
        }
    }
}
