import Foundation

/// Nur Labor und Tests: feste Zustände für die Laborbilder der Bahn G1 (Gegner, Säulen, Stachelfelder, Bosse).
/// Nichts davon erreicht ein Spieler; die Regeln selbst stehen in den übrigen Gewölbe-Dateien.
extension PlingyGewoelbe {
    private mutating func labGegner(_ art: Gegnerart, _ x: Double, _ y: Double, takt: Double = 1.0) -> Gegner {
        let gegner = Self.neuerGegner(art, x: x, y: y, faktor: faktor, kennung: naechsteKennung, takt: takt)
        naechsteKennung += 1
        return gegner
    }

    /// Die fünf neuen Gegner nebeneinander, je in ihrem Zustand: Hüpfer im Sprung mit Landeschatten, Turm kurz vor
    /// dem Schuss, Minenleger mit einer scharfen und einer frischen Mine, Teiler, Beschwörer mit gerufenem Krabbler.
    public mutating func labGegnerschau() {
        guard zustand == .laeuft, raeume.indices.contains(raum), !raeume[raum].istBossraum else { return }
        kugeln = []
        feindschuesse = []
        spieler = Spieler()
        unverwundbarBis = 0
        var huepfer = labGegner(.huepfer, 34, 72, takt: 0.2)
        huepfer.zielX = 48
        huepfer.zielY = 66
        let turm = labGegner(.turm, 92, 30, takt: 0.3)
        let leger = labGegner(.minenleger, 98, 82, takt: 1.6)
        let teiler = labGegner(.teiler, 60, 24)
        let beschwoerer = labGegner(.beschwoerer, 22, 30, takt: 3.0)
        var gerufen = labGegner(.krabbler, 34, 36)
        gerufen.herr = beschwoerer.kennung
        gerufen.punkte = 0
        raeume[raum].gegner = [huepfer, turm, leger, teiler, beschwoerer, gerufen]
        raeume[raum].saeulen = [Saeule(x: 88, y: 92)]
        raeume[raum].stachelfelder = []
        raeume[raum].funde = []
        minen = [Mine(x: 84, y: 72, alter: 2.0, leger: leger.kennung),
                 Mine(x: 104, y: 98, alter: 0.2, leger: leger.kennung)]
    }

    /// Ein Raum mit vier Säulen: ein Speier hinter einer Säule, sein Schuss davor, zwei Krabbler auf dem Weg um die
    /// Kanten. Mit `stachelfelder` kommen zwei Felder dazu, eines scharf und eines in der Warnung.
    public mutating func labHindernisse(stachelfelder: Bool) {
        guard zustand == .laeuft, raeume.indices.contains(raum), !raeume[raum].istBossraum else { return }
        kugeln = []
        feindschuesse = [Feindschuss(x: 44, y: 44, vx: 34, vy: 34)]
        minen = []
        spieler = Spieler()
        unverwundbarBis = 0
        raeume[raum].saeulen = [Saeule(x: 32, y: 32), Saeule(x: 90, y: 30), Saeule(x: 88, y: 90), Saeule(x: 30, y: 88)]
        raeume[raum].gegner = [labGegner(.speier, 20, 20, takt: 2.0), labGegner(.krabbler, 104, 16),
                               labGegner(.krabbler, 22, 104), labGegner(.waechter, 104, 104)]
        raeume[raum].funde = []
        raeume[raum].stachelfelder = []
        guard stachelfelder else { return }
        // Der Versatz legt die Stelle im Zyklus fest: das erste Feld ist scharf, das zweite warnt gerade.
        let jetzt = zeit
        let versaetze = [1.3, 0.7].map { lage -> Double in
            let wert = (lage - jetzt).truncatingRemainder(dividingBy: 2 * Self.stachelWechsel)
            return wert < 0 ? wert + 2 * Self.stachelWechsel : wert
        }
        raeume[raum].stachelfelder = [Stachelfeld(x: 60, y: 30, versatz: versaetze[0]),
                                      Stachelfeld(x: 60, y: 92, versatz: versaetze[1])]
    }

    /// Springt in den Bossraum und stellt dort den gewünschten Boss auf.
    public mutating func labZumBoss(_ art: Bossart) {
        guard zustand == .laeuft, !raeume.isEmpty else { return }
        for index in raeume.indices.dropLast() {
            raeume[index].gegner = []
            raeume[index].besucht = true
            raeume[index].tuer?.offen = true
        }
        raum = raeume.count - 1
        raeume[raum].besucht = true
        raeume[raum].boss = Self.neuerBoss(art, faktor: faktor)
        if rundenwerte?.sturm == true { raeume[raum].boss?.sturm = true }
        gemerkteBossart = art
        spieler = Spieler()
        spieler.y = 84
        kugeln = []
        feindschuesse = []
        minen = []
        unverwundbarBis = 0
    }

    /// Bringt den Schlund unter die Hälfte seiner Leben, kurz vor den 7er-Fächer und seinen ersten Sprung.
    public mutating func labZweitePhase() {
        guard raeume.indices.contains(raum), var boss = raeume[raum].boss, boss.art == .schlund else { return }
        boss.leben = max(1, boss.maxLeben * 2 / 5)
        boss.takt = .ruhe
        boss.schussBis = 0.2
        boss.taktBis = 0.3
        raeume[raum].boss = boss
    }

    /// Nur Labor: ein Truhe-Raum, in dem Plingy auf einer gefundenen Waffe steht. Der nächste Bildschritt nimmt sie
    /// auf, und die Waffenwahl „NEHMEN / BEHALTEN“ steht.
    public mutating func labWaffenwahl() {
        guard zustand == .laeuft, raeume.indices.contains(raum), !raeume[raum].istBossraum else { return }
        kugeln = []
        feindschuesse = []
        minen = []
        raeume[raum].typ = .truhe
        raeume[raum].gegner = []
        raeume[raum].funde = [Gegenstand(fund: .waffe(.funkenbogen), x: spieler.x, y: spieler.y)]
        fundeSchritt()
    }

    /// Nur Labor: eine Raumkarte mit allen vier Raumtypen (Kampf, Elite, Truhe, Ruhe), der letzte Raum ist der Boss.
    public mutating func labRaumtypen() {
        guard zustand == .laeuft, !raeume.isEmpty else { return }
        let typen: [Raumtyp] = [.kampf, .elite, .truhe, .ruhe, .kampf, .kampf]
        for index in raeume.indices {
            raeume[index].typ = index == raeume.count - 1 ? .kampf : typen[index % typen.count]
            raeume[index].besucht = index <= raum
            if index <= raum { raeume[index].gegner = [] }
        }
        kugeln = []
        feindschuesse = []
        minen = []
    }
}
