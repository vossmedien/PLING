import Foundation

extension PlingyGewoelbe {
    // MARK: Plausibilität des Spielstands

    /// Länger läuft kein Gewölbe (gut 30 Jahre): Zeit, Takte und Kennungen bleiben damit weit im Zahlenbereich,
    /// auch wo die Darstellung aus ihnen ein Blinken rechnet oder der Lauf Kennungen hochzählt.
    static let zeitMax = 1_000_000_000.0

    public var istPlausibel: Bool {
        (1 ... Self.stufeMax).contains(stufe)
            && endlich(zeit) && zeit >= 0 && zeit <= Self.zeitMax
            && endlich(punkte) && punkte >= 0 && punkte <= Self.punkteMax
            && endlich(besiegt) && besiegt >= 0 && besiegt <= Self.punkteMax
            && maxLeben >= 1
            && maxLeben <= Self.lebenStart + Self.staerkeMax + PlingySterne.Vorteil.startLeben.hoechsteStufe
            && leben >= 0 && leben <= maxLeben
            && raumlageStimmig
            && staerkungen.values.allSatisfy { $0 >= 0 && $0 <= Self.staerkeMax }
            && !waffen.isEmpty && waffen.count <= Waffe.allCases.count
            && waffen.contains(.stakkato) && waffen.contains(waffe)
            && raeume.allSatisfy(raumStimmig)
            && kugeln.count <= 80 && kugeln.allSatisfy(kugelStimmig)
            && feindschuesse.count <= 120 && feindschuesse.allSatisfy(feindschussStimmig)
            && minen.count <= 24 && minen.allSatisfy(mineStimmig)
            && endlich(spieler.x) && endlich(spieler.y)
            && spieler.x >= 0 && spieler.x <= Self.raumBreite
            && spieler.y >= 0 && spieler.y <= Self.raumHoehe
            && endlich(angriffBis) && angriffBis >= 0 && angriffBis <= Self.taktMax
            && endlich(unverwundbarBis) && unverwundbarBis >= 0
            && unverwundbarBis <= zeit + Self.unverwundbarDauer
            && naechsteKennung >= 1 && naechsteKennung <= Self.punkteMax
    }

    /// Der Gang: ein noch nicht gestarteter Lauf hat keinen und darf keinen haben; ein laufender oder beendeter
    /// braucht seinen vollständigen, stimmigen Gang und einen gültigen Raumindex.
    var raumlageStimmig: Bool {
        if zustand == .bereit {
            return raeume.isEmpty && raum == 0 && besiegt == 0
                && kugeln.isEmpty && feindschuesse.isEmpty
        }
        return raeume.indices.contains(raum) && raumstrukturStimmig
    }

    /// Jede Zahl im Stand muss endlich sein, und die Zähler und Geschosse müssen in einem Bereich liegen, in dem
    /// die Simulation nicht überläuft. Sonst wird der ganze Stand verworfen statt später im Spiel abzustürzen.
    func endlich(_ wert: Double) -> Bool { wert.isFinite }

    func endlich(_ wert: Int) -> Bool { wert >= -Self.punkteMax && wert <= Self.punkteMax }

    func raumStimmig(_ raum: Raum) -> Bool {
        guard (0 ... 2).contains(raum.spalte), (0 ... 2).contains(raum.reihe),
              raum.gegner.count <= 24, raum.funde.count <= 6,
              raum.saeulen.count <= 4, raum.stachelfelder.count <= 4 else { return false }
        for saeule in raum.saeulen {
            guard endlich(saeule.x), endlich(saeule.y), saeule.x >= 0, saeule.x <= Self.raumBreite,
                  saeule.y >= 0, saeule.y <= Self.raumHoehe else { return false }
        }
        for feld in raum.stachelfelder {
            guard endlich(feld.x), endlich(feld.y), endlich(feld.versatz),
                  feld.x >= 0, feld.x <= Self.raumBreite, feld.y >= 0, feld.y <= Self.raumHoehe,
                  feld.versatz >= 0, feld.versatz <= 2 * Self.stachelWechsel else { return false }
        }
        for gegner in raum.gegner {
            guard gegner.kennung >= 1,
                  gegner.leben >= 1, gegner.leben <= gegner.maxLeben, gegner.maxLeben <= 10_000,
                  gegner.halbmesser >= 1, gegner.halbmesser <= 40,
                  gegner.tempo >= 0, gegner.tempo <= 400,
                  gegner.punkte >= 0, gegner.punkte <= 100,
                  endlich(gegner.x), endlich(gegner.y), endlich(gegner.schussBis),
                  abs(gegner.schussBis) <= Self.zeitMax,
                  endlich(gegner.zielX ?? 0), endlich(gegner.zielY ?? 0),
                  abs(gegner.zielX ?? 0) <= Self.raumBreite + 20, abs(gegner.zielY ?? 0) <= Self.raumHoehe + 20,
                  (gegner.zielX == nil) == (gegner.zielY == nil), (gegner.herr ?? 1) >= 1,
                  gegner.schadensRest >= 0, gegner.schadensRest < 1,
                  gegner.x >= -20, gegner.x <= Self.raumBreite + 20,
                  gegner.y >= -20, gegner.y <= Self.raumHoehe + 20 else { return false }
        }
        for gegenstand in raum.funde {
            guard endlich(gegenstand.x), endlich(gegenstand.y),
                  gegenstand.x >= 0, gegenstand.x <= Self.raumBreite,
                  gegenstand.y >= 0, gegenstand.y <= Self.raumHoehe else { return false }
        }
        if let boss = raum.boss {
            guard boss.leben >= 1, boss.leben <= boss.maxLeben, boss.maxLeben <= 100_000,
                  boss.halbmesser >= 1, boss.halbmesser <= 60,
                  endlich(boss.x), endlich(boss.y), endlich(boss.schussBis), endlich(boss.phase),
                  abs(boss.schussBis) <= Self.zeitMax,
                  endlich(boss.taktBis), abs(boss.taktBis) <= 60, endlich(boss.zielX), endlich(boss.zielY),
                  abs(boss.zielX) <= Self.raumBreite + 20, abs(boss.zielY) <= Self.raumHoehe + 20,
                  boss.schadensRest >= 0, boss.schadensRest < 1,
                  boss.x >= -20, boss.x <= Self.raumBreite + 20,
                  boss.y >= -20, boss.y <= Self.raumHoehe + 20 else { return false }
        }
        return true
    }

    func kugelStimmig(_ kugel: Kugel) -> Bool {
        endlich(kugel.x) && endlich(kugel.y) && endlich(kugel.vx) && endlich(kugel.vy)
            && abs(kugel.x) <= Self.raumBreite + 40 && abs(kugel.y) <= Self.raumHoehe + 40
            && abs(kugel.vx) <= 2000 && abs(kugel.vy) <= 2000
            && kugel.schaden >= 0 && kugel.schaden <= 1000
            && kugel.restTreffer >= 0 && kugel.restTreffer <= 200
            && endlich(kugel.wendeBis) && abs(kugel.wendeBis) <= 100
            && endlich(kugel.bogenBis) && kugel.bogenBis >= 0 && kugel.bogenBis <= 10
            && kugel.abpraller >= 0 && kugel.abpraller <= 8
            && kugel.spruenge >= 0 && kugel.spruenge <= 8
            && kugel.getroffen.count <= 64
    }

    func mineStimmig(_ mine: Mine) -> Bool {
        endlich(mine.x) && endlich(mine.y) && endlich(mine.alter)
            && mine.x >= 0 && mine.x <= Self.raumBreite && mine.y >= 0 && mine.y <= Self.raumHoehe
            && mine.alter >= 0 && mine.alter <= Self.minenDauer + 1 && mine.leger >= 1
    }

    func feindschussStimmig(_ schuss: Feindschuss) -> Bool {
        endlich(schuss.x) && endlich(schuss.y) && endlich(schuss.vx) && endlich(schuss.vy)
            && abs(schuss.x) <= Self.raumBreite + 40 && abs(schuss.y) <= Self.raumHoehe + 40
            && abs(schuss.vx) <= 2000 && abs(schuss.vy) <= 2000
    }

    /// Vier bis sechs Räume als Gang: jeder normale Raum hat eine Tür zu seinem Nachbarn, nur der letzte Raum hat
    /// keine und trägt den Schlund. Ein Stand, der diese Form verletzt, wäre im Spiel nicht mehr spielbar.
    var raumstrukturStimmig: Bool {
        guard (4 ... 6).contains(raeume.count) else { return false }
        // Zuerst die Lage prüfen: erst dann ist der Schritt zum Nachbarn rechnerisch sicher.
        guard raeume.allSatisfy({ (0 ... 2).contains($0.spalte) && (0 ... 2).contains($0.reihe) }) else {
            return false
        }
        for index in raeume.indices {
            let raum = raeume[index]
            if index == raeume.count - 1 {
                guard raum.tuer == nil, raum.boss != nil || ergebnis == .gewonnen else { return false }
                continue
            }
            guard let tuer = raum.tuer, raum.boss == nil else { return false }
            let (dspalte, dreihe): (Int, Int) = switch tuer.seite {
            case .nord: (0, -1)
            case .ost: (1, 0)
            case .sued: (0, 1)
            case .west: (-1, 0)
            }
            let naechster = raeume[index + 1]
            guard naechster.spalte == raum.spalte + dspalte,
                  naechster.reihe == raum.reihe + dreihe else { return false }
        }
        return true
    }
}
