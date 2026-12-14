import Foundation
import Testing
@testable import MNCore

/// Vertrag A7: Nur ein erreichtes Ziel schaltet weiter; ein Fehler kostet ein Leben des Durchlaufs; ohne Leben endet
/// der Durchlauf ohne Wechsel.
@Suite struct PlingyRundenregelTests {
    private func lauf(_ modus: PlingyModus) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 31)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        return lauf
    }

    @Test func einFehlerKostetEinLebenUndDerModusBleibt() {
        var lauf = lauf(.durchbruch)
        let vorher = lauf.leben
        #expect(vorher == PlingyDurchlauf.lebenStart)
        lauf.laborSpiel {
            $0.durchbruch.x = 10
            $0.durchbruch.ballX = 80
            $0.durchbruch.ballY = PlingySpiel.feldHoehe - 2
            $0.durchbruch.ballVX = 0
            $0.durchbruch.ballVY = 62
        }
        lauf.schritt(dt: 1.0 / 30)
        #expect(lauf.leben == vorher - 1)
        #expect(lauf.modus == .durchbruch && lauf.wechsel == nil && lauf.zustand == .laeuft)
    }

    @Test func dieLebenWandernInDenNaechstenModus() throws {
        var lauf = lauf(.durchbruch)
        lauf.laborSpiel { $0.leben = 2 }
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == 2)
        lauf.laborModusAbschliessen()
        var schritte = 0
        while lauf.wechsel != nil, schritte < 400 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        #expect(lauf.modus != .durchbruch)
        #expect(lauf.leben == 2, "Der nächste Modus beginnt mit den übrigen Leben, nicht mit vollen")
        switch lauf.modus {
        case .flug, .abwehr, .durchbruch: #expect(try #require(lauf.spiel).leben == 2)
        case .schwarm: #expect(try #require(lauf.schwarm).leben == 2)
        case .gewoelbe: #expect(try #require(lauf.gewoelbe).leben == 2)
        case .duell, .turmwacht, .kartenzug: break
        }
    }

    @Test func ohneLebenEndetDerDurchlaufOhneWechsel() {
        var lauf = lauf(.flug)
        lauf.laborSpiel { $0.leben = 1 }
        var schritte = 0
        // Kein Flügelschlag: Plingy stürzt ab.
        while lauf.zustand == .laeuft, schritte < 3000 {
            lauf.schritt(dt: 1.0 / 60)
            schritte += 1
        }
        #expect(lauf.zustand == .vorbei)
        #expect(lauf.wechsel == nil && lauf.modus == .flug)
        #expect(lauf.leben == 0)
        #expect(lauf.verlauf.last?.gewonnen == false)
        #expect(lauf.effekte.einblendung?.art == .niederlage)
        // Danach passiert nichts mehr, auch nicht nach langer Zeit.
        for _ in 0 ..< 300 { lauf.schritt(dt: 1.0 / 60) }
        #expect(lauf.zustand == .vorbei && lauf.wechsel == nil)
    }

    @Test func derStandTraegtDieDurchlaufleben() throws {
        var lauf = lauf(.durchbruch)
        lauf.laborSpiel { $0.leben = 3 }
        lauf.schritt(dt: 1.0 / 60)
        let stand = lauf.pausieren(geraet: .mac)
        #expect(stand.durchlaufLeben == 3)
        let daten = try JSONEncoder().encode(stand)
        let geladen = try JSONDecoder().decode(PlingySpielstand.self, from: daten)
        var weiter = PlingyDurchlauf(saat: 1)
        let aufgenommen = weiter.fortsetzen(geladen)
        #expect(aufgenommen)
        #expect(weiter.leben == 3)
    }

    /// Schwarm und Gewölbe enden mit dem letzten Leben als Niederlage des Durchlaufs, ohne Wechsel.
    @Test(arguments: [PlingyModus.schwarm, .gewoelbe])
    func schwarmUndGewoelbeEndenOhneWechsel(_ modus: PlingyModus) {
        var lauf = lauf(modus)
        if modus == .schwarm {
            lauf.laborSchwarm { $0.leben = 1 }
        } else {
            lauf.laborGewoelbe { $0.leben = 1 }
        }
        var schritte = 0
        // Keine Eingabe: die Schwarm-Gegner erreichen die Figur. Ein Gewölbe-Raum ohne Eingabe tötet nicht
        // zuverlässig, dort kommt der letzte Treffer direkt, sobald die Schonzeit vorbei ist.
        while lauf.zustand == .laeuft, schritte < 20_000 {
            if modus == .gewoelbe { lauf.laborGewoelbe { if $0.verwundbar { $0.verletzen() } } }
            lauf.schritt(dt: 1.0 / 30)
            schritte += 1
        }
        #expect(lauf.zustand == .vorbei)
        #expect(lauf.wechsel == nil && lauf.modus == modus)
        #expect(lauf.leben == 0)
        #expect(lauf.verlauf.last?.gewonnen == false)
    }

    /// Mehr Leben in einem Modus (etwa ein Gewölbe aus einer älteren Fassung) bleiben ein gültiger Stand, und mehr als
    /// die Grenze erreicht der Durchlauf gar nicht erst.
    @Test(arguments: [9, PlingyDurchlauf.standLebenGrenze, PlingyDurchlauf.lebenGrenze])
    func vieleLebenBleibenEinGueltigerStand(_ anzahl: Int) throws {
        var lauf = lauf(.gewoelbe)
        lauf.laborGewoelbe {
            $0.maxLeben = anzahl
            $0.leben = anzahl
        }
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.leben == min(anzahl, PlingyDurchlauf.lebenGrenze))
        let stand = lauf.pausieren(geraet: .mac)
        let daten = try #require(stand.daten)
        // Mehr bringt auch ein großzügiger Durchlauf nicht in das Gewölbe.
        var gewoelbe = try #require(lauf.gewoelbe)
        gewoelbe.durchlaufLebenUebernehmen(40)
        #expect(gewoelbe.maxLeben == PlingyDurchlauf.lebenGrenze && gewoelbe.istPlausibel)
        #expect(PlingySpielstand(spielstand: daten) != nil, "Ein Lauf mit \(anzahl) Leben wurde verworfen")
    }

    /// Die Wandbremse fragt die Simulationszeit: in der Trefferpause steht sie, die Figur bewegt sich nicht.
    @Test func dieSimulationszeitStehtInDerTrefferpause() throws {
        var lauf = lauf(.abwehr)
        lauf.schritt(dt: 1.0 / 60)
        let vorher = try #require(lauf.simulationsZeit)
        lauf.laborEffekte { $0.pause(0.1) }
        lauf.schritt(dt: 1.0 / 60)
        #expect(lauf.simulationsZeit == vorher)
    }

    /// Ein Stand mit einem Banner als übersetztem Text (vor den Katalogschlüsseln) lädt weiter; nur das kurze Banner
    /// fällt weg.
    @Test func einAlterBannerTextVerhindertDasLadenNicht() throws {
        let alt = #"{"blitze":[],"splitter":[],"popups":[],"funkenregen":0,"funkenregenDauer":0,"#
            + #""einblendung":{"text":"PUNKT!","art":"belohnung","rest":0.5,"dauer":0.9}}"#
        let effekte = try JSONDecoder().decode(PlingyEffekte.self, from: Data(alt.utf8))
        #expect(effekte.einblendung == nil)
        #expect(effekte.istPlausibel)
    }

    /// Ein Banner, dessen Argumente nicht zur Vorlage passen, wird beim Laden verworfen und nie formatiert; der Rest
    /// des Stands lädt.
    @Test(arguments: [
        #"{"schluessel":"plingy.einblendung.raum","argumente":[{"wert":{"_0":"2"}}],"art":"info","rest":1,"dauer":1}"#,
        #"{"schluessel":"plingy.einblendung.sieg","argumente":[{"wert":{"_0":"x"}}],"art":"info","rest":1,"dauer":1}"#,
        #"{"schluessel":"plingy.einblendung.naht","argumente":[{"schluessel":{"_0":"plingy.einblendung.raum"}}],"art":"info","rest":1,"dauer":1}"#,
    ])
    func einBannerOhnePassendeArgumenteWirdVerworfen(_ banner: String) throws {
        let json = #"{"blitze":[],"splitter":[],"popups":[],"funkenregen":0,"funkenregenDauer":0,"einblendung":"#
            + banner + "}"
        let effekte = try JSONDecoder().decode(PlingyEffekte.self, from: Data(json.utf8))
        #expect(effekte.einblendung == nil)
        #expect(effekte.istPlausibel)
        let roh = try JSONDecoder().decode(PlingyEffekte.Einblendung.self, from: Data(banner.utf8))
        #expect(!roh.istPlausibel)
        // Eine Vorlage mit mehr Platzhaltern als Argumenten wird nie formatiert (ein Schlüssel-Argument wird nur
        // übersetzt, nie formatiert).
        if roh.schluessel == "plingy.einblendung.raum" { #expect(roh.text() == "") }
    }

    /// Alle eigenen Banner passen zu ihren Vorlagen, in beiden Sprachen.
    @Test func eigeneBannerPassenZuIhrenVorlagen() throws {
        let gut = #"{"schluessel":"plingy.einblendung.raum","argumente":[{"wert":{"_0":"2"}},{"wert":{"_0":"5"}}],"#
            + #""art":"info","rest":1,"dauer":1}"#
        let banner = try JSONDecoder().decode(PlingyEffekte.Einblendung.self, from: Data(gut.utf8))
        #expect(banner.istPlausibel)
        #expect(PlingyEffekte.Einblendung.platzhalter("%1$@ von %2$@") == 2)
        #expect(PlingyEffekte.Einblendung.platzhalter("100 %% %@") == 1)
        #expect(PlingyEffekte.Einblendung.platzhalter("%d") == nil)
        for modus in PlingyModus.allCases {
            let ziel = PlingyEffektSchicht.zielEinblendung(modus)
            let e = PlingyEffekte.Einblendung(schluessel: ziel.schluessel, argumente: ziel.argumente, art: .info,
                                              rest: 1, dauer: 1)
            #expect(e.istPlausibel, "Ziel \(modus) passt nicht zu seiner Vorlage")
        }
    }
}

/// U4: `ping` ist gelöscht. Ein im Ping gespeicherter Stand läuft weiter: Kennung, Punkte, Leben, Gaben, Deck und
/// Waffen bleiben, die Ping-Simulation fällt weg, und der erste Modus der Runde beginnt frisch
/// (`PlingySpielstand.ohnePing`).
@Suite struct PlingyPingStandTests {
    /// Ein echter Stand, den der Build `e0fcf85c` (U3) im Ping pausiert hat, mit den Feldern aus #25 und der
    /// Ping-Simulation (35 Punkte im Modus).
    private static let pingStand =
        #"{"deck":["funke","splitter","schild"],"durchlaufLeben":2,"geraet":"iPhone","herzSplitter":1,"kennung"#
            + #"":"A0E8E232-2F25-462E-A198-2F7C16DE3F47","leben":2,"modus":"ping","perks":[{"perk":"wucht","stapel":"#
            + #"2}],"punkte":480,"runde":1,"rundeOhneVerlust":false,"saat":20261103,"spiel":{"abwehr":{"fortschritt""#
            + #":0,"gegner":[],"geschosse":[],"schussBis":0,"spawnBis":0.8,"x":50},"durchbruch":{"baelle":[{"durchdr"#
            + #"ungen":[],"vx":45,"vy":-100,"x":50,"y":120}],"bereit":false,"bestKombo":0,"breite":22,"breiteBis":0,"#
            + #""durchschlagBis":0,"funken":[],"gefangen":0,"kombo":0,"naechstesPowerUp":0,"powerUps":[],"temposchub"#
            + #"":0,"trefferGesamt":0,"x":50,"zeitlupeRest":0,"ziegel":[],"ziegelGesamt":0},"effektZeit":1.499999999"#
            + #"9999971,"effekte":{"blitze":[],"bossAuftritt":0,"funkenregen":0,"funkenregenDauer":0,"popups":[],"sp"#
            + #"litter":[],"trefferPause":0},"ereignisse":[],"flug":{"abgestuerzt":false,"fall":0,"fortschritt":0,"h"#
            + #"oehe":90,"klappeBis":0,"punktZuwachs":0,"saeulen":[{"breite":16,"funke":true,"funkeGenommen":false,""#
            + #"luecke":58,"lueckeMitte":81.83078700641684,"passiert":false,"x":100}],"stoerung":0},"leben":2,"modus"#
            + #"":"ping","ping":{"ballVX":26.19569892473122,"ballVY":62,"ballX":89.08643369175613,"ballY":92.9133333"#
            + #"3333326,"fehlgriff":false,"gegnerPunkte":0,"gegnerRueckgaben":1,"gegnerX":59.04166666666693,"gewonne"#
            + #"n":0,"rueckgaben":0,"sprungRest":0,"x":88.64983870967728,"zielFehler":0,"zwillingRest":0,"zwillingVX"#
            + #"":0,"zwillingX":50},"punkte":35,"restzeit":0,"ruhig":false,"saat":20261103,"stufe":1,"tippGepuffert""#
            + #":false,"zeit":1.4999999999999971,"zielGepuffert":88.64983870967728,"zufall":{"zustand":1575540038428"#
            + #"0304942},"zustand":{"laeuft":{}}},"staerkungen":["leben",1,"schaden",2],"stand":1794400000000,"stern"#
            + #"eStufen":[],"verdienteSterne":0,"waffe":"streuschuss","waffen":["stakkato","streuschuss"],"zustand":"#
            + #""laeuft"}"#

    private func objekt() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(Self.pingStand.utf8)) as? [String: Any])
    }

    private func pruefeFortgesetzt(_ mac: PlingyDurchlauf, aus stand: PlingySpielstand, pingPunkte: Int) {
        let erster = PlingyReihenfolge.runde(1, saat: 20_261_103)[0]
        #expect(mac.kennung == UUID(uuidString: "A0E8E232-2F25-462E-A198-2F7C16DE3F47"))
        #expect(stand.saat == 20_261_103 && mac.runde == 1)
        #expect(stand.modus == erster && mac.modus == erster, "Der erste Modus der Runde beginnt, nicht \(mac.modus)")
        #expect(mac.reihenfolge.count == PlingyModus.spielbar.count
            && Set(mac.reihenfolge) == Set(PlingyModus.spielbar))
        let faktor = PlingyKurve.parameter(1).punkteFaktor
        #expect(mac.punkte == 480 + Int((Double(pingPunkte) * faktor).rounded()),
                "Die Punkte des Stands und die schon erspielten Ping-Punkte bleiben")
        #expect(mac.leben == 2)
        #expect(mac.perks == [PlingySchwarm.PerkStufe(perk: .wucht, stapel: 2)])
        #expect(mac.deck.map(\.rawValue) == ["funke", "splitter", "schild"])
        #expect(mac.waffen == [.stakkato, .streuschuss] && mac.aktuelleWaffe == .streuschuss)
        #expect(mac.staerkungen == [.leben: 1, .schaden: 2])
        #expect(mac.zustand == .laeuft && mac.wechsel == nil)
        // Keine Ping-Simulation: Der neue Modus ist frisch aufgebaut.
        #expect(stand.spiel == nil && stand.schwarm == nil && stand.duell == nil && stand.gewoelbe == nil
            && stand.turmwacht == nil && stand.kartenzug == nil)
        if let bestand = erster.bestandsModus {
            #expect(mac.spiel?.modus == bestand)
            #expect(mac.spiel?.punkte == 0 && mac.spiel?.leben == mac.leben)
        } else {
            #expect(mac.spiel == nil, "Keine Bestandssimulation läuft unter fremdem Modus weiter")
        }
        #expect(mac.schwarm != nil || mac.duell != nil || mac.gewoelbe != nil || mac.spiel != nil
            || mac.turmwacht != nil || mac.kartenzug != nil)
    }

    @Test func einEchterPingStandWirdFortgesetzt() throws {
        let roh = try objekt()
        #expect(roh["modus"] as? String == "ping")
        #expect((roh["spiel"] as? [String: Any])?["modus"] as? String == "ping", "Die Ping-Simulation reist mit")
        let geladen = try #require(PlingySpielstand(spielstand: Data(Self.pingStand.utf8)))
        var mac = PlingyDurchlauf(saat: 2)
        let fortgesetzt = mac.fortsetzen(geladen)
        #expect(fortgesetzt)
        pruefeFortgesetzt(mac, aus: geladen, pingPunkte: 35)
        #expect(mac.herzSplitter == 1)
        #expect(mac.rundeOhneVerlust == false)

        // Ein paar Sekunden weiter, vom Bot gespielt; der nächste Stand lädt ohne Vorstufe.
        for _ in 0 ..< 180 where mac.wechsel == nil { PlingyRundeBot.schritt(&mac) }
        let neu = try #require(mac.spielstand(geraet: .mac).daten)
        #expect(PlingySpielstand.ohnePing(neu) == neu, "Ein heutiger Stand geht unverändert durch die Vorstufe")
        #expect(PlingySpielstand(spielstand: neu) != nil)
    }

    /// Ein älterer Stand ohne die Felder aus #25 und ohne Simulation (aus dem Wechsel in den Ping).
    @Test func einPingStandOhneFelderAus25UndOhneSimulationWirdFortgesetzt() throws {
        var roh = try objekt()
        roh["herzSplitter"] = nil
        roh["rundeOhneVerlust"] = nil
        roh["spiel"] = nil
        let daten = try JSONSerialization.data(withJSONObject: roh)
        let geladen = try #require(PlingySpielstand(spielstand: daten))
        #expect(geladen.herzSplitter == nil && geladen.rundeOhneVerlust == nil)
        var mac = PlingyDurchlauf(saat: 3)
        let fortgesetzt = mac.fortsetzen(geladen)
        #expect(fortgesetzt)
        pruefeFortgesetzt(mac, aus: geladen, pingPunkte: 0)
        #expect(mac.herzSplitter == 0 && mac.rundeOhneVerlust == false, "Ältere Stände ohne #25-Felder")
    }

    /// Ein Ping-Stand mit unbrauchbarer Runde oder unplausiblen Punkten bleibt unlesbar, statt einen Modus zu erfinden
    /// oder beim Rechnen überzulaufen.
    @Test(arguments: [
        ("runde", 0), ("runde", PlingySpielstand.rundenGrenze + 1), ("punkte", -1), ("punkte", Int.max),
        ("spiel.punkte", -1), ("spiel.punkte", Int.max), ("spiel.punkte", PlingySpielstand.punkteGrenze + 1),
    ])
    func einPingStandMitUnplausiblenWertenWirdVerworfen(_ feld: String, _ wert: Int) throws {
        var roh = try objekt()
        if feld == "spiel.punkte" {
            var spiel = try #require(roh["spiel"] as? [String: Any])
            spiel["punkte"] = wert
            roh["spiel"] = spiel
        } else {
            roh[feld] = wert
        }
        let daten = try JSONSerialization.data(withJSONObject: roh)
        #expect(PlingySpielstand.ohnePing(daten) == daten)
        #expect(PlingySpielstand(spielstand: daten) == nil)
    }

    /// Jeder spielbare Modus setzt seinen Stand fort wie bisher: gleicher Modus, gleiche Simulation.
    @Test func einStandAusJedemSpielbarenModusWirdFortgesetzt() throws {
        for modus in PlingyModus.spielbar {
            var vorher = PlingyDurchlauf(saat: 20_261_103)
            vorher.starten()
            vorher.laborSpringe(zu: modus)
            vorher.laborSetzePunkte(120)
            for _ in 0 ..< 20 { vorher.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.eingabe(fuer: vorher)) }
            let stand = vorher.spielstand(geraet: .iPhone)
            #expect(stand.modus == modus)
            let daten = try #require(stand.daten, "\(modus)")
            let geladen = try #require(PlingySpielstand(spielstand: daten), "\(modus)")

            var mac = PlingyDurchlauf(saat: 4)
            let fortgesetzt = mac.fortsetzen(geladen)
            #expect(fortgesetzt, "\(modus)")
            #expect(mac.modus == modus, "\(modus) setzt sich fort")
            #expect(mac.kennung == stand.kennung && mac.punkte == stand.punkte && mac.leben == stand.durchlaufLeben)
            #expect(mac.spiel == geladen.spiel, "\(modus): Bestandssimulation bleibt")
            #expect(mac.schwarm == geladen.schwarm, "\(modus): Schwarm bleibt")
            #expect(mac.duell == geladen.duell, "\(modus): Duell bleibt")
            #expect(mac.gewoelbe == geladen.gewoelbe, "\(modus): Gewölbe bleibt")
        }
    }
}
