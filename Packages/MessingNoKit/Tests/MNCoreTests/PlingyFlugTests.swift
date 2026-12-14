import Foundation
import Testing
@testable import MNCore

/// Die Regeln des Flugs: Schwerkraft, Klappe, Säulen, Lücke und Funken.
@Suite struct PlingyFlugTests {
    private func lauf(_ saat: UInt64 = 7) -> PlingySpiel {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        return spiel
    }

    @Test func schwerkraftZiehtNachUntenUndDieKlappeHebt() {
        var spiel = lauf()
        let beginn = spiel.flug.hoehe
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.flug.hoehe > beginn, "Ohne Eingabe fällt Plingy")

        let vorDerKlappe = spiel.flug.hoehe
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        #expect(spiel.flug.hoehe < vorDerKlappe, "Die Klappe gibt Auftrieb")
        #expect(spiel.zustand == .laeuft)
    }

    @Test func kollisionAnDerSaeulenkanteKostetEinLeben() {
        var spiel = lauf(3)
        spiel.flug.saeulen = [PlingySpiel.Saeule(x: 18, lueckeMitte: 90, luecke: 40, breite: 16,
                                                 funke: false, funkeGenommen: false, passiert: false)]
        spiel.flug.hoehe = 40
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 2)
        #expect(spiel.zustand == .laeuft, "Ein Leben ist weg, der Lauf geht weiter")
        #expect(spiel.flug.saeulen.allSatisfy { $0.x > PlingySpiel.feldBreite - 5 },
                "Der Flug beginnt neu: die erste Säule kommt vom rechten Rand")
        #expect(abs(spiel.flug.hoehe - PlingySpiel.feldHoehe / 2) < 2, "Der neue Flug startet in der Feldmitte")
    }

    @Test func einFlugDurchDieLueckeTrifftNicht() {
        var spiel = lauf(3)
        spiel.flug.saeulen = [PlingySpiel.Saeule(x: 18, lueckeMitte: 90, luecke: 40, breite: 16,
                                                 funke: false, funkeGenommen: false, passiert: false)]
        spiel.flug.hoehe = 90
        spiel.flug.fall = 0
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.zustand == .laeuft)
        #expect(spiel.leben == 3)
    }

    @Test func punktUndFunkeZaehlenAufDasSignal() {
        var spiel = lauf(9)
        // Der Funke sitzt in der Mitte der Säule, also auf Plingys Bahn.
        spiel.flug.saeulen = [PlingySpiel.Saeule(x: 18, lueckeMitte: 90, luecke: 44, breite: 16,
                                                 funke: true, funkeGenommen: false, passiert: false)]
        spiel.flug.hoehe = 90
        spiel.flug.fall = 0
        let vorher = spiel.punkte
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.punkte == vorher + 1, "Der Funke gibt +1")
        #expect(spiel.flug.saeulen.first?.funkeGenommen == true)

        // Dieselbe Säule zählt beim Passieren noch einmal, aber nur einmal.
        for _ in 0 ..< 120 where spiel.flug.saeulen.first?.passiert == false {
            spiel.schritt(dt: 1.0 / 60)
        }
        #expect(spiel.punkte >= vorher + 2, "Die passierte Säule gibt den zweiten Punkt")
    }

    @Test func gleicherSeedGleicheSaeulenfolge() {
        var a = lauf(42)
        var b = lauf(42)
        for _ in 0 ..< 600 {
            a.schritt(dt: 1.0 / 60)
            b.schritt(dt: 1.0 / 60)
        }
        #expect(a.flug.saeulen == b.flug.saeulen)
        #expect(a.punkte == b.punkte)
        #expect(a.leben == b.leben)
    }

    @Test func derBodenKostetEinLeben() {
        var spiel = lauf(13)
        spiel.flug.hoehe = PlingySpiel.feldHoehe - 1
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 2)
    }

    // MARK: Schwelle, Sicherungspunkte und Wechsel

    @Test func dieSchwelleWaechstMitDerStufeBisStufeSechs() {
        #expect(PlingySpiel.schwelleFlug(stufe: 1) == 25)
        let schwellen = (1 ... 6).map { PlingySpiel.schwelleFlug(stufe: $0) }
        #expect(schwellen == schwellen.sorted() && Set(schwellen).count == 6, "Jede Stufe verlangt mehr: \(schwellen)")
        #expect(PlingySpiel.schwelleFlug(stufe: 10) == PlingySpiel.schwelleFlug(stufe: 6), "Der Flug endet bei Stufe 6")
    }

    @Test func einVerlorenesLebenFaelltAufDenLetztenSicherungspunktZurueck() {
        var spiel = lauf(21)
        let schwelle = spiel.flugSchwelle
        let punkte = PlingySpiel.sicherungsPunkte(schwelle: schwelle)
        #expect(punkte == [schwelle / 3, schwelle * 2 / 3])
        #expect(PlingySpiel.sicherung(punkte[0] - 1, schwelle: schwelle) == 0)
        #expect(PlingySpiel.sicherung(punkte[1] + 1, schwelle: schwelle) == punkte[1])

        spiel.flug.fortschritt = punkte[0] + 2
        spiel.flug.hoehe = PlingySpiel.feldHoehe - 1
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 2)
        #expect(spiel.flug.fortschritt == punkte[0], "Der Flug beginnt am Sicherungspunkt neu")
        #expect(spiel.flug.falke == nil)
    }

    /// Verschoben aus PlingySpielTests (F1): Die Schwelle führt über den Rauschfalken zur Abwehr.
    @Test func flugSchwelleOeffnetDieAbwehr() {
        var spiel = lauf(4)
        spiel.labKurzVorDemWechsel()
        let vorher = spiel.punkte
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.wechsel?.ziel == .abwehr, "Der letzte Treffer am Rauschfalken kündigt die Abwehr an")
        #expect(spiel.flug.falkeBesiegt)

        // Die Überblendung sperrt die Eingabe und schaltet nach 1,2 s.
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true)) }
        #expect(spiel.modus == .flug, "Während der Überblendung läuft der alte Modus nicht weiter")
        for _ in 0 ..< 60 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.modus == .abwehr)
        #expect(spiel.wechsel == nil)
        #expect(spiel.punkte >= vorher + PlingySpiel.Falke.punkteJeTreffer + PlingySpiel.Falke.punkteSieg,
                "SIGNAL läuft durch die Modi")
    }

    /// Verschoben aus PlingyKollisionTests (F1): Der Wechsel schaltet in der Mitte und springt nicht.
    @Test func derWechselSchaltetInDerMitteUndBleibtStetig() {
        var spiel = PlingySpiel(saat: 31)
        spiel.starten()
        spiel.labKurzVorDemWechsel()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.wechsel != nil)
        let ziel = spiel.wechsel!.ziel
        var letzter = spiel.blick
        var groessterSprung = 0.0
        var mitteGesehen = false
        for _ in 0 ..< 80 {
            spiel.schritt(dt: 1.0 / 60)
            let jetzt = spiel.blick
            groessterSprung = max(groessterSprung, abs(jetzt.skala - letzter.skala))
            groessterSprung = max(groessterSprung, abs(jetzt.neigung - letzter.neigung) / 10)
            if spiel.wechsel?.umgeschaltet == true { mitteGesehen = true }
            letzter = jetzt
        }
        #expect(mitteGesehen, "Der Zielzustand entsteht in der Mitte des Wechsels")
        #expect(spiel.modus == ziel)
        #expect(groessterSprung < 0.05, "Auch der laufende Wechsel springt nicht; größter: \(groessterSprung)")
    }

    // MARK: Hindernisse

    @Test func diePendelsaeuleSchwingtUndTrifftMitIhrerLage() {
        let ruhig = PlingySpiel.Saeule(x: 18, lueckeMitte: 90, luecke: 24, breite: 16,
                                       funke: false, funkeGenommen: false, passiert: false)
        var pendel = ruhig
        pendel.pendel = 14
        pendel.periode = 2
        pendel.alter = 0.5
        #expect(abs(pendel.mitte - 104) < 0.01, "Nach einer Viertelperiode steht die Lücke ganz unten")
        #expect(abs(pendel.mitte(nach: 1) - 76) < 0.01, "Eine halbe Periode später ganz oben")

        var spiel = lauf(3)
        spiel.flug.hoehe = 90
        spiel.flug.saeulen = [ruhig]
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 3, "Die ruhende Lücke lässt Plingy durch")

        var getroffen = lauf(3)
        getroffen.flug.hoehe = 90
        getroffen.flug.saeulen = [pendel]
        getroffen.schritt(dt: 1.0 / 60)
        #expect(getroffen.leben == 2, "Die geschwungene Lücke trifft")
    }

    @Test func dieStoerdrohneWarntErstUndTrifftDann() {
        var spiel = lauf(5)
        spiel.flug.saeulen = []
        spiel.flug.hoehe = 60
        spiel.flug.drohne = PlingySpiel.Drohne(x: PlingySpiel.vogelX + 2, y: 60, warnung: 0.3)
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 3, "Während der Warnung trifft die Drohne nicht")

        var treffer = lauf(5)
        treffer.flug.saeulen = []
        treffer.flug.hoehe = 60
        treffer.flug.drohne = PlingySpiel.Drohne(x: PlingySpiel.vogelX + 2, y: 60, warnung: 0)
        treffer.schritt(dt: 1.0 / 60)
        #expect(treffer.leben == 2, "Die fliegende Drohne kostet ein Leben")
    }

    @Test func dieFlauteHebtSchwaecher() {
        var spiel = lauf(8)
        var saeule = PlingySpiel.Saeule(x: PlingySpiel.vogelX - 8, lueckeMitte: 90, luecke: 50, breite: 16,
                                        funke: false, funkeGenommen: false, passiert: false)
        saeule.flaute = true
        spiel.flug.saeulen = [saeule]
        spiel.flug.hoehe = 90
        spiel.flug.fall = 0
        spiel.schritt(dt: 1.0 / 120, eingabe: PlingyEingabe(tipp: true))
        let inDerFlaute = spiel.flug.fall

        var frei = lauf(8)
        saeule.flaute = false
        frei.flug.saeulen = [saeule]
        frei.flug.hoehe = 90
        frei.flug.fall = 0
        frei.schritt(dt: 1.0 / 120, eingabe: PlingyEingabe(tipp: true))
        #expect(inDerFlaute < 0 && frei.flug.fall < inDerFlaute,
                "Die Flaute dämpft den Klapp: \(inDerFlaute) gegen \(frei.flug.fall)")
    }

    /// Ein Flug auf Stufe 6 mit dem Bot: Säulen, Hindernisse und Drohnen erscheinen, wie C.1 sie vorsieht, und
    /// jede Gefahr zeigt sich mindestens 0,5 s, bevor sie treffen kann.
    @Test func alleHindernisseErscheinenMitVorwarnung() {
        var gesehen: Set<String> = []
        var kuerzesteWarnung = Double.infinity
        for saat in [11, 12, 13] as [UInt64] {
            var spiel = PlingySpiel(saat: saat)
            spiel.starten()
            spiel.springe(zu: .flug, punkte: 0, stufe: 6)
            var bekannt: Set<String> = []
            var drohneSeit: Double?
            var zeit = 0.0
            while spiel.modus == .flug, spiel.wechsel == nil, spiel.zustand == .laeuft, zeit < 90 {
                let tempo = spiel.tempo
                for saeule in spiel.flug.saeulen {
                    let schluessel = "\(saeule.lueckeMitte)-\(saeule.tor)-\(saeule.alter < 0.02)"
                    guard saeule.alter < 0.02, !bekannt.contains(schluessel) else { continue }
                    bekannt.insert(schluessel)
                    // Vom Erscheinen bis zur ersten möglichen Berührung.
                    let bisTreffer = (saeule.x - PlingySpiel.vogelX - PlingySpiel.halbBreite) / tempo
                    kuerzesteWarnung = min(kuerzesteWarnung, bisTreffer)
                    if saeule.pendel > 0 { gesehen.insert("pendel") }
                    if saeule.tor == 1 { gesehen.insert("tor") }
                    if saeule.flaute { gesehen.insert("flaute") }
                }
                if let drohne = spiel.flug.drohne {
                    if drohneSeit == nil { drohneSeit = 0; gesehen.insert("drohne") }
                    let reichweite = PlingySpiel.Hindernis.drohneHalbBreite + PlingySpiel.halbHoehe
                    if abs(drohne.x - PlingySpiel.vogelX) < reichweite, drohne.warnung == 0, let seit = drohneSeit {
                        kuerzesteWarnung = min(kuerzesteWarnung, seit)
                        // Sie trifft Plingy zwischen zwei Säulen, nie in einer.
                        let links = PlingySpiel.vogelX - reichweite
                        let rechts = PlingySpiel.vogelX + reichweite
                        #expect(!spiel.flug.saeulen.contains { $0.x < rechts && $0.x + $0.breite > links },
                                "Saat \(saat): Drohne in einer Säule")
                    }
                } else {
                    drohneSeit = nil
                }
                spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.flugEingabe(spiel))
                zeit += 1.0 / 60
                drohneSeit = drohneSeit.map { $0 + 1.0 / 60 }
            }
        }
        #expect(gesehen == ["pendel", "tor", "flaute", "drohne"], "Gesehen: \(gesehen.sorted())")
        #expect(kuerzesteWarnung >= PlingySpiel.Hindernis.vorwarnung, "Kürzeste Vorwarnung: \(kuerzesteWarnung) s")
    }

    @Test func dasDoppeltorStehtAlsPaarImFesterAbstand() {
        var spiel = PlingySpiel(saat: 3)
        spiel.starten()
        spiel.springe(zu: .flug, punkte: 0, stufe: 6)
        var paar: (PlingySpiel.Saeule, PlingySpiel.Saeule)?
        for _ in 0 ..< 60 * 90 where paar == nil && spiel.modus == .flug && spiel.zustand == .laeuft {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.flugEingabe(spiel))
            let saeulen = spiel.flug.saeulen
            if let index = saeulen.firstIndex(where: { $0.tor == 1 }), index + 1 < saeulen.count {
                paar = (saeulen[index], saeulen[index + 1])
            }
        }
        guard let (erste, zweite) = paar else {
            Issue.record("Auf Stufe 6 erscheint ein Doppeltor")
            return
        }
        #expect(zweite.tor == 2)
        #expect(abs(zweite.x - erste.x - PlingySpiel.Hindernis.torAbstand) < 0.001)
        #expect(abs(zweite.lueckeMitte - erste.lueckeMitte) <= PlingySpiel.Hindernis.torVersatz + 0.001)
    }

    @Test func aufStufeEinsGibtEsNurPendelsaeulen() {
        var spiel = PlingySpiel(saat: 17)
        spiel.starten()
        spiel.springe(zu: .flug, punkte: 0, stufe: 1)
        for _ in 0 ..< 60 * 30 where spiel.modus == .flug && spiel.wechsel == nil {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.flugEingabe(spiel))
            #expect(spiel.flug.drohne == nil)
            #expect(!spiel.flug.saeulen.contains { $0.tor > 0 || $0.flaute })
        }
    }

    // MARK: Rauschfalke

    @Test func derRauschfalkeKommtAnDerSchwelleUndWirdStaerker() {
        var spiel = lauf(19)
        spiel.flug.fortschritt = spiel.flugSchwelle
        spiel.flug.saeulen = []
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.flug.falke != nil, "An der Schwelle erscheint der Rauschfalke")

        let treffer = [1, 3, 5].map { stufe -> Int in
            var falke = PlingySpiel(saat: 2)
            falke.starten()
            falke.labFalke(stufe: stufe)
            return falke.flug.falke?.gesamt ?? 0
        }
        #expect(treffer == [3, 4, 5])
    }

    @Test func einFunkeTrifftDenFalkenUndEinBlockKostetEinLeben() {
        var spiel = lauf(23)
        spiel.labFalke(stufe: 3)
        var falke = spiel.flug.falke!
        falke.alter = PlingySpiel.Falke.auftritt
        falke.funken = [PlingySpiel.FalkenFunke(x: PlingySpiel.vogelX, y: spiel.flug.hoehe)]
        spiel.flug.falke = falke
        let punkte = spiel.punkte
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.flug.falke?.treffer == falke.gesamt - 1)
        #expect(spiel.punkte == punkte + PlingySpiel.Falke.punkteJeTreffer)

        var block = spiel.flug.falke!
        block.bloecke = [PlingySpiel.Block(x: PlingySpiel.vogelX, y: spiel.flug.hoehe)]
        spiel.flug.falke = block
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == 2)
        #expect(spiel.flug.falke?.treffer == falke.gesamt - 1, "Der Rauschfalke bleibt mit seinen Resttreffern")
        #expect(spiel.flug.falke?.bloecke.isEmpty == true, "Seine Blöcke sind geräumt")
    }

    /// Jeder Wurf: Ansage (der Falke steht und blinkt) plus Flugzeit des Blocks bis in Plingys Spalte.
    @Test func einWurfIstMindestensEineHalbeSekundeAngesagt() {
        var spiel = lauf(29)
        spiel.labFalke(stufe: 6)
        let dt = 1.0 / 120
        let bisSpalte = (PlingySpiel.Falke.x - 6 - PlingySpiel.vogelX - PlingySpiel.Falke.blockHalb
            - PlingySpiel.halbHoehe) / 70
        var zeit = 0.0
        var ansageSeit: Double?
        var warnungen: [Double] = []
        var vorherAngesagt = false
        for _ in 0 ..< 120 * 8 {
            let bloecke = spiel.flug.falke?.bloecke.count ?? 0
            spiel.schritt(dt: dt, eingabe: PlingyEingabe(tipp: spiel.flug.hoehe > 90))
            zeit += dt
            guard let falke = spiel.flug.falke else { break }
            if falke.wirftGleich, !vorherAngesagt { ansageSeit = zeit }
            vorherAngesagt = falke.wirftGleich
            if falke.bloecke.count > bloecke, let seit = ansageSeit {
                warnungen.append(zeit - seit + bisSpalte)
                ansageSeit = nil
            }
        }
        #expect(warnungen.count >= 3, "Mehrere Würfe gesehen: \(warnungen.count)")
        #expect((warnungen.min() ?? 0) >= PlingySpiel.Hindernis.vorwarnung, "Kürzeste Warnung: \(warnungen)")
    }

    // MARK: Bot und Spielstände

    @Test func derBotSchafftDenFlugAufStufeEinsUndSechs() {
        for (stufe, saat) in [(1, 41), (6, 43)] as [(Int, UInt64)] {
            var spiel = PlingySpiel(saat: saat)
            spiel.starten()
            spiel.springe(zu: .flug, punkte: 0, stufe: stufe)
            var zeit = 0.0
            while spiel.modus == .flug, spiel.wechsel == nil, spiel.zustand == .laeuft, zeit < 120 {
                spiel.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.flugEingabe(spiel))
                zeit += 1.0 / 60
            }
            #expect(spiel.wechsel?.ziel == .abwehr, "Stufe \(stufe): der Bot besiegt den Rauschfalken")
            #expect((30 ... 60).contains(zeit), "Stufe \(stufe): \(zeit) s")
        }
    }

    @Test func alteSpielstaendeLadenOhneHindernisse() throws {
        var spiel = lauf(37)
        spiel.flug.saeulen[0].pendel = 12
        let daten = try JSONEncoder().encode(spiel.flug)
        var objekt = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        for schluessel in ["drohne", "drohnePause", "drohneNeu", "seitPendel", "seitTor", "seitFlaute", "falke",
                           "falkeBesiegt", "falkeTrefferNeu"] {
            objekt.removeValue(forKey: schluessel)
        }
        objekt["saeulen"] = (objekt["saeulen"] as? [[String: Any]])?.map {
            $0.filter { !["pendel", "periode", "alter", "tor", "flaute"].contains($0.key) }
        }
        let alt = try JSONSerialization.data(withJSONObject: objekt)
        let flug = try JSONDecoder().decode(PlingySpiel.Flug.self, from: alt)
        #expect(flug.saeulen.count == spiel.flug.saeulen.count)
        #expect(flug.saeulen[0].pendel == 0)
        #expect(flug.falke == nil && flug.drohne == nil && !flug.falkeBesiegt)
    }
}
