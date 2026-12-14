import Foundation
import Testing
@testable import MNCore

/// Die Regeln der Abwehr: Schüsse, Feindschüsse und die Schussrate.
@Suite struct PlingyAbwehrTests {
    @Test func schussTrifftSpamPixel() {
        var spiel = PlingySpiel(saat: 21)
        spiel.starten()
        spiel.modus = .abwehr
        let vorher = spiel.punkte
        spiel.abwehr.gegner = [PlingySpiel.Gegner(x: 50, y: 100, breite: 8, hoehe: 6, magenta: true)]
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 100, vy: 0, feindlich: false)]
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.abwehr.gegner.isEmpty)
        #expect(spiel.punkte == vorher + 1)
    }

    @Test func einFeindschussTrifftPlingy() {
        var spiel = PlingySpiel(saat: 22)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 160, vy: 0, feindlich: true)]
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == 2)
    }

    @Test func dauertippUeberschreitetDieSchussrateNicht() {
        var spiel = PlingySpiel(saat: 31)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.abwehr.gegner = []
        var schuesse = 0
        var vorher = spiel.abwehr.geschosse.count
        // Eine Sekunde Dauerfeuer: höchstens drei Schüsse bei 0,5 s Intervall, nicht einer je Bild.
        for _ in 0 ..< 60 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true, zielX: 50))
            let jetzt = spiel.abwehr.geschosse.count
            if jetzt > vorher { schuesse += jetzt - vorher }
            vorher = jetzt
        }
        #expect(schuesse >= 2, "Das automatische Feuer bleibt erhalten; Schüsse: \(schuesse)")
        #expect(schuesse <= 3, "Dauerfeuer darf die Schussrate nicht erhöhen; Schüsse: \(schuesse)")
    }
}

/// Die Abwehr im Durchlauf: die Ankündigung des Rauschkönigs.
@Suite struct PlingyAbwehrDurchlaufTests {
    private func lauf(_ modus: PlingyModus) -> PlingyDurchlauf {
        var lauf = PlingyDurchlauf(saat: 31)
        lauf.starten()
        lauf.laborSpringe(zu: modus)
        return lauf
    }

    /// Der Rauschkönig wird bei vier Fünfteln des Abwehrziels angekündigt, bevor er kommt; das Banner trägt den
    /// Katalogschlüssel, nicht den übersetzten Text.
    @Test func derRauschkoenigWirdAngekuendigt() throws {
        let lauf = lauf(.abwehr)
        var vorher = try #require(lauf.spiel)
        let warnAb = PlingySpiel.schwelleAbwehr * 4 / 5
        vorher.abwehr.fortschritt = warnAb - 1
        var nachher = vorher
        nachher.abwehr.fortschritt = warnAb
        var effekte = PlingyEffekte()
        PlingyEffektSchicht.bestand(vorher: vorher, nachher: nachher, ereignisse: [], effekte: &effekte, ruhig: false)
        let banner = try #require(effekte.einblendung)
        #expect(banner.schluessel == "plingy.einblendung.naht" && banner.art == .warnung)
        #expect(banner.argumente == [.schluessel("plingy.einblendung.rauschkoenig")])
        #expect(banner.text(sprache: Locale(identifier: "de")) != banner.text(sprache: Locale(identifier: "en")))
        let daten = try JSONEncoder().encode(effekte)
        #expect(String(decoding: daten, as: UTF8.self).contains("plingy.einblendung.naht"))
        #expect(try JSONDecoder().decode(PlingyEffekte.self, from: daten).istPlausibel)
    }
}

/// Die neuen Gegner der Abwehr (Konzept C.2): Zickzack, Klotz, Zwilling und Störer.
@Suite struct PlingyAbwehrGegnerTests {
    typealias Gegner = PlingySpiel.Gegner

    /// Eine Abwehr ohne Nachschub; Plingy steht am linken Rand, seine Schüsse treffen nichts in der Mitte.
    private func abwehr(stufe: Int = 5, _ gegner: [Gegner]) -> PlingySpiel {
        var spiel = PlingySpiel(saat: 41)
        spiel.starten()
        spiel.springe(zu: .abwehr, stufe: stufe)
        spiel.abwehr.spawnBis = 1000
        spiel.abwehr.gegner = gegner
        return spiel
    }

    private func laufen(_ spiel: inout PlingySpiel, sekunden: Double, zielX: Double = 0) {
        for _ in 0 ..< Int((sekunden * 120).rounded()) {
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: zielX))
        }
    }

    /// Ein eigener Schuss genau im Gegner; ein Schritt, dann ist er verbraucht.
    private func beschiessen(_ spiel: inout PlingySpiel, x: Double, y: Double) {
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: x, y: y, vy: 0, feindlich: false)]
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
    }

    @Test func zickzackSpringtAlle09SekundenUm12Seitlich() throws {
        var spiel = abwehr([Gegner(art: .zickzack, x: 50, y: 20)])
        laufen(&spiel, sekunden: 0.85)
        #expect(try #require(spiel.abwehr.gegner.first).x == 50)
        laufen(&spiel, sekunden: 0.5)
        let gegner = try #require(spiel.abwehr.gegner.first)
        #expect(abs(abs(gegner.x - 50) - 12) < 1e-9, "x: \(gegner.x)")
        #expect(gegner.treffer == 1 && gegner.art.punkte == 2)
    }

    @Test func klotzBrauchtDreiTrefferUndFaelltLangsamer() throws {
        var spiel = abwehr(stufe: 3, [Gegner(art: .klotz, x: 50, y: 20)])
        laufen(&spiel, sekunden: 1)
        let tempo = PlingySpiel.abwehrFallTempo(stufe: 3)
        #expect(abs(try #require(spiel.abwehr.gegner.first).y - (20 + 0.6 * tempo)) < 0.01)
        let punkte = spiel.punkte
        for treffer in 1 ... 2 {
            beschiessen(&spiel, x: 50, y: spiel.abwehr.gegner[0].y)
            #expect(spiel.abwehr.gegner.first?.treffer == 3 - treffer)
            #expect(spiel.ereignisse.contains(.harterZiegel))
            #expect(spiel.punkte == punkte)
        }
        beschiessen(&spiel, x: 50, y: spiel.abwehr.gegner[0].y)
        #expect(spiel.abwehr.gegner.isEmpty)
        #expect(spiel.punkte == punkte + 3)
        #expect(spiel.abwehr.fortschritt == 1)
    }

    @Test func zwillingTeiltSichInZweiHaelften() {
        var spiel = abwehr(stufe: 4, [Gegner(art: .zwilling, x: 50, y: 80)])
        let punkte = spiel.punkte
        beschiessen(&spiel, x: 50, y: 80)
        let teile = spiel.abwehr.gegner
        #expect(teile.map(\.art) == [.teil, .teil])
        #expect(teile.map(\.x).sorted() == [40, 60])
        #expect(teile.allSatisfy { $0.treffer == 1 && $0.art.punkte == 1 })
        #expect(spiel.punkte == punkte + 1)
        beschiessen(&spiel, x: 40, y: teile[0].y)
        #expect(spiel.abwehr.gegner.count == 1 && spiel.punkte == punkte + 2)
        #expect(spiel.abwehr.fortschritt == 1, "Der Zwilling zählt einmal zum Ziel, seine Hälften nicht")
    }

    @Test func stoererBleibtObenStehenUndSchiesstAlleZweiSekunden() throws {
        var spiel = abwehr([Gegner(art: .stoerer, x: 50, y: 20)])
        laufen(&spiel, sekunden: 2)
        let stoerer = try #require(spiel.abwehr.gegner.first)
        #expect(stoerer.y == 60)
        #expect(!spiel.abwehr.geschosse.contains { $0.feindlich })
        laufen(&spiel, sekunden: 1.6)
        let schuesse = spiel.abwehr.geschosse.filter(\.feindlich)
        #expect(schuesse.count == 1)
        #expect(schuesse.first?.vy == 60 && schuesse.first?.x == 50)
        #expect(spiel.abwehr.gegner.first?.y == 60)
        beschiessen(&spiel, x: 50, y: 60)
        #expect(spiel.abwehr.gegner.first?.treffer == 1)
        beschiessen(&spiel, x: 50, y: 60)
        #expect(spiel.abwehr.gegner.isEmpty)
    }

    @Test func hoechstensEinStoererZugleich() {
        var abwehr = PlingySpiel.Abwehr()
        abwehr.erschienen = 10
        abwehr.gegner = [Gegner(art: .stoerer, x: 50, y: 60)]
        var zufall = PlingyZufall(saat: 7)
        let arten = (0 ..< 400).map { _ in abwehr.naechsteArt(stufe: 6, zufall: &zufall) }
        #expect(!arten.contains(.stoerer))
        #expect(Set(arten) == [.spam, .zickzack, .klotz, .zwilling])
    }

    /// Anteil nach C.2: auf Stufe 1 erst ab dem 6. Pixel und nur der Zickzack, ab Stufe 5 die Hälfte.
    @Test func sonderAnteilJeStufe() {
        var zufall = PlingyZufall(saat: 11)
        var abwehr = PlingySpiel.Abwehr()
        abwehr.erschienen = 4
        #expect((0 ..< 200).allSatisfy { _ in abwehr.naechsteArt(stufe: 1, zufall: &zufall) == .spam })
        func anteil(_ stufe: Int) -> (Double, Set<Gegner.Art>) {
            abwehr.erschienen = 5
            let arten = (0 ..< 4000).map { _ in abwehr.naechsteArt(stufe: stufe, zufall: &zufall) }
            return (Double(arten.filter { $0 != .spam }.count) / 4000, Set(arten).subtracting([.spam]))
        }
        let eins = anteil(1), drei = anteil(3), vier = anteil(4), fuenf = anteil(5)
        #expect(abs(eins.0 - 0.2) < 0.03 && eins.1 == [.zickzack])
        #expect(abs(drei.0 - 0.3) < 0.03 && drei.1 == [.zickzack, .klotz])
        #expect(abs(vier.0 - 0.4) < 0.03 && vier.1 == [.zickzack, .klotz, .zwilling])
        #expect(abs(fuenf.0 - 0.5) < 0.03 && fuenf.1 == Set(Gegner.Art.sonderArten))
    }

    /// Ausgleich nach A2 (Messung nach B mit 96 Seeds): schnelleres Fallen auf Stufe 1, längerer Rauschkönig,
    /// dichterer Schusstakt auf Stufe 6.
    @Test func ausgleichJeStufe() {
        #expect(PlingySpiel.abwehrFallTempo(stufe: 1) == 28 && PlingySpiel.abwehrFallTempo(stufe: 6) == 30.5)
        #expect(PlingySpiel.abwehrBossTreffer(stufe: 1) == 22 && PlingySpiel.abwehrBossTreffer(stufe: 6) == 52)
        #expect(PlingySpiel.abwehrBossTakt(stufe: 1) == 1.5 && PlingySpiel.abwehrBossTakt(stufe: 6) == 0.9)
        #expect(PlingySpiel.abwehrBossTakt(stufe: 5) > PlingySpiel.abwehrBossTakt(stufe: 6))
    }
}

/// Die Phasen des Rauschkönigs und sein Schwachpunkt (Konzept C.2, D.1).
@Suite struct PlingyAbwehrBossTests {
    /// Der Rauschkönig steht (Aufbau vorbei) mit `treffer` Treffern; Plingy steht links außer Reichweite.
    private func boss(stufe: Int, treffer: Int? = nil) throws -> PlingySpiel {
        var spiel = PlingySpiel(saat: 51)
        spiel.starten()
        spiel.springe(zu: .abwehr, stufe: stufe)
        spiel.labBoss()
        var boss = try #require(spiel.abwehr.boss)
        #expect(boss.maxTreffer == PlingySpiel.abwehrBossTreffer(stufe: stufe))
        boss.auftritt = 0
        if let treffer { boss.treffer = treffer }
        spiel.abwehr.boss = boss
        spiel.abwehr.geschosse = []
        return spiel
    }

    /// In festen Schritten, denn `schritt` kappt ein großes dt auf 0,1 s.
    private func laufen(_ spiel: inout PlingySpiel, sekunden: Double) {
        for _ in 0 ..< Int((sekunden * 120).rounded()) {
            spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        }
    }

    private func treffe(_ spiel: inout PlingySpiel, dx: Double = 8) throws {
        let boss = try #require(spiel.abwehr.boss)
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: boss.x + dx, y: boss.y, vy: 0, feindlich: false)]
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
    }

    @Test func phaseZweiUnterDerHaelfte() throws {
        var spiel = try boss(stufe: 1, treffer: 9)
        #expect(spiel.abwehr.boss?.phase == 1 && spiel.abwehr.boss?.phasen == 2)
        try treffe(&spiel)
        let boss = try #require(spiel.abwehr.boss)
        #expect(boss.phase == 2)
        #expect(spiel.ereignisse.contains(.bossPhase))
        #expect(spiel.abwehr.halt == 0.25)
        // Das Bild steht 0,25 s still, dann geht es weiter.
        laufen(&spiel, sekunden: 0.2)
        #expect(spiel.abwehr.boss?.winkel == boss.winkel)
        laufen(&spiel, sekunden: 0.1)
        #expect(spiel.abwehr.halt == 0)
        #expect(try #require(spiel.abwehr.boss).winkel > boss.winkel)
    }

    @Test func phaseZweiSchiesstSalvenRuftPixelUndWirdSchneller() throws {
        var spiel = try boss(stufe: 1, treffer: 8)
        spiel.abwehr.boss?.phase = 2
        spiel.abwehr.boss?.schussBis = PlingySpiel.festerSchritt / 2
        spiel.abwehr.boss?.rufBis = 0.1
        let winkel = try #require(spiel.abwehr.boss).winkel
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        #expect(spiel.abwehr.geschosse.filter(\.feindlich).count == 1)
        let schritt = try #require(spiel.abwehr.boss).winkel - winkel
        #expect(abs(schritt - PlingySpiel.festerSchritt * 0.9 * 1.4) < 1e-9)
        laufen(&spiel, sekunden: 0.25)
        #expect(spiel.abwehr.geschosse.filter(\.feindlich).count == 2, "Salve: zweiter Schuss nach 0,25 s")
        let boss = try #require(spiel.abwehr.boss)
        let gerufen = spiel.abwehr.gegner.filter { $0.art == .spam }
        #expect(gerufen.count == 2, "Phase 2 ruft zwei Spam-Pixel")
        #expect(gerufen.allSatisfy { abs(abs($0.x - boss.x) - 26) < 5 })
        #expect(spiel.leben == PlingySpiel.lebenStart)
    }

    @Test func phaseDreiErstAbStufeVierMitFaecher() throws {
        var eins = try boss(stufe: 1, treffer: 4)
        try treffe(&eins)
        #expect(eins.abwehr.boss?.phase == 2, "Stufe 1 hat keine dritte Phase")

        var spiel = try boss(stufe: 4)
        let maximum = try #require(spiel.abwehr.boss).maxTreffer
        #expect(spiel.abwehr.boss?.phasen == 3)
        spiel.abwehr.boss?.treffer = maximum / 5
        spiel.abwehr.boss?.phase = 2
        try treffe(&spiel)
        #expect(spiel.abwehr.boss?.phase == 3)
        #expect(spiel.ereignisse.contains(.bossPhase))
        spiel.abwehr.geschosse = []
        spiel.abwehr.halt = 0
        spiel.abwehr.boss?.schussBis = PlingySpiel.festerSchritt / 2
        spiel.abwehr.boss?.rufBis = 0
        spiel.schritt(dt: PlingySpiel.festerSchritt, eingabe: PlingyEingabe(zielX: 0))
        let faecher = spiel.abwehr.geschosse.filter(\.feindlich)
        #expect(faecher.count == 3)
        let winkel = faecher.map { ($0.vx, $0.vy) }.map { atan2($0.0, $0.1) * 180 / .pi }.sorted()
        #expect(zip(winkel, [-18.0, 0, 18]).allSatisfy { abs($0 - $1) < 1e-6 }, "\(winkel)")
        #expect(!spiel.abwehr.gegner.contains { $0.art == .spam }, "Phase 3 ruft keine Pixel")
    }

    @Test func einStoererGehtMitDemAuftrittDesRauschkoenigs() throws {
        var spiel = PlingySpiel(saat: 53)
        spiel.starten()
        spiel.springe(zu: .abwehr, stufe: 5)
        spiel.abwehr.gegner = [PlingySpiel.Gegner(art: .stoerer, x: 50, y: 60),
                               PlingySpiel.Gegner(art: .klotz, x: 20, y: 90)]
        spiel.labBoss()
        #expect(spiel.abwehr.gegner.map(\.art) == [.klotz])
    }

    @Test func phaseDreiVerwirftEineWartendeSalve() throws {
        var spiel = try boss(stufe: 4)
        let maximum = try #require(spiel.abwehr.boss).maxTreffer
        spiel.abwehr.boss?.treffer = maximum / 5
        spiel.abwehr.boss?.phase = 2
        spiel.abwehr.boss?.salveBis = 0.2
        try treffe(&spiel)
        #expect(spiel.abwehr.boss?.phase == 3 && spiel.abwehr.boss?.salveBis == -1)
    }

    @Test func dieKroneZaehltDoppelt() throws {
        var spiel = try boss(stufe: 1)
        let voll = try #require(spiel.abwehr.boss).treffer
        try treffe(&spiel, dx: 8)
        #expect(spiel.abwehr.boss?.treffer == voll - 1)
        #expect(spiel.abwehr.boss?.kroneBlitz == 0)
        try treffe(&spiel, dx: 1.5)
        #expect(spiel.abwehr.boss?.treffer == voll - 3)
        #expect((spiel.abwehr.boss?.kroneBlitz ?? 0) > 0, "Ein Kronentreffer blitzt weiß")
    }

    @Test func waehrendDesAufbausGibtEsKeineKrone() throws {
        var spiel = PlingySpiel(saat: 52)
        spiel.starten()
        spiel.springe(zu: .abwehr)
        spiel.labBoss()
        let boss = try #require(spiel.abwehr.boss)
        #expect(boss.auftritt > 0 && !boss.inKrone(x: boss.x))
        try treffe(&spiel, dx: 0)
        #expect(spiel.abwehr.boss?.treffer == boss.treffer - 1)
    }

    @Test func dieBossleisteKenntDieSchwellen() throws {
        let zwei = try #require(try boss(stufe: 1).abwehr.boss)
        let drei = try #require(try boss(stufe: 4).abwehr.boss)
        #expect(zwei.schwellen == [0.5])
        #expect(drei.schwellen == [0.5, 0.2])
        let deutsch = drei.leistenAnsage(sprache: Locale(identifier: "de"))
        #expect(deutsch.contains("50 %") && deutsch.contains("20 %") && deutsch.contains("1"))
        #expect(deutsch != drei.leistenAnsage(sprache: Locale(identifier: "en")))
    }
}

/// Banner, Stände und Laborzustände der neuen Inhalte.
@Suite struct PlingyAbwehrInhaltTests {
    @Test func neueArtUndNeuePhaseWerdenAngekuendigt() throws {
        var spiel = PlingySpiel(saat: 61)
        spiel.starten()
        spiel.springe(zu: .abwehr, stufe: 4)
        var nachher = spiel
        nachher.abwehr.gesehen = ["klotz"]
        var effekte = PlingyEffekte()
        PlingyAbwehrRegeln.effekteNachSchritt(vorher: spiel, nachher: nachher, effekte: &effekte, ruhig: false)
        #expect(effekte.einblendung?.schluessel == "plingy.gegner.klotz")

        spiel.labBoss()
        spiel.abwehr.boss?.auftritt = 0
        nachher = spiel
        nachher.abwehr.boss?.phase = 2
        effekte = PlingyEffekte()
        PlingyAbwehrRegeln.effekteNachSchritt(vorher: spiel, nachher: nachher, effekte: &effekte, ruhig: true)
        let banner = try #require(effekte.einblendung)
        #expect(banner.schluessel == "plingy.einblendung.phase" && banner.argumente == [.wert("2")])
        #expect(banner.text(sprache: Locale(identifier: "de")).contains("2"))
    }

    /// Ein Stand von vor A1 ohne die neuen Felder lädt mit Startwerten.
    @Test func alterStandLaedt() throws {
        let json = """
        {"x":50,"schussBis":0,"fortschritt":7,"spawnBis":0.5,
         "gegner":[{"x":1,"y":2,"breite":8,"hoehe":6,"magenta":true}],
         "geschosse":[{"x":1,"y":2,"vy":3,"feindlich":true}],
         "boss":{"x":50,"y":52,"breite":44,"hoehe":24,"treffer":5,"maxTreffer":18,"schussBis":1,"auftritt":0,"blitz":0}}
        """
        let abwehr = try JSONDecoder().decode(PlingySpiel.Abwehr.self, from: Data(json.utf8))
        #expect(abwehr.gegner.first?.art == .spam && abwehr.gegner.first?.treffer == 1)
        #expect(abwehr.geschosse.first?.vx == 0)
        #expect(abwehr.boss?.phase == 2 && abwehr.boss?.phasen == 2)
        #expect(abwehr.erschienen == 7 && abwehr.gesehen.isEmpty && abwehr.halt == 0)
        let neu = try JSONDecoder().decode(PlingySpiel.Abwehr.self, from: JSONEncoder().encode(abwehr))
        #expect(neu == abwehr)
    }

    @Test func laborZustaendeZeigenDieInhalte() throws {
        var spiel = PlingySpiel(saat: 62)
        spiel.starten()
        spiel.labAbwehrGegner()
        #expect(Set(spiel.abwehr.gegner.map(\.art)).isSuperset(of: PlingySpiel.Gegner.Art.sonderArten))
        for phase in [2, 3] {
            var boss = PlingySpiel(saat: 63)
            boss.starten()
            boss.labBossPhase(phase)
            #expect(boss.abwehr.boss?.phase == phase)
            #expect(boss.abwehr.boss?.auftritt == 0)
        }
    }
}
