import Foundation

extension PlingySchwarm {
    // MARK: Spieler

    mutating func spielerSchritt(dt: Double, zielX: Double?, zielY: Double?) {
        var x = zielX.map { min(max($0, Self.spielerHalb), Self.feldBreite - Self.spielerHalb) }
        var y = zielY.map { min(max($0, Self.spielerHalb), Self.feldHoehe - Self.spielerHalb) }
        // Ohne eigene Achsenangabe bleibt die Achse stehen.
        if x == nil { x = spieler.x }
        if y == nil { y = spieler.y }
        guard let x, let y else { return }
        let dx = x - spieler.x
        let dy = y - spieler.y
        let abstand = hypot(dx, dy)
        let schritt = min(abstand, tempo * dt)
        if abstand > 0.0001 {
            spieler.x += dx / abstand * schritt
            spieler.y += dy / abstand * schritt
        }
        spieler.x = min(max(spieler.x, Self.spielerHalb), Self.feldBreite - Self.spielerHalb)
        spieler.y = min(max(spieler.y, Self.spielerHalb), Self.feldHoehe - Self.spielerHalb)
        // Stehende Wände halten Plingy auf; er gleitet an ihnen entlang (Schwarm 2.0).
        for wand in stehendeWaende {
            _ = Self.ausWand(&spieler.x, &spieler.y, radius: Self.spielerHalb, wand: wand)
        }
        if spieler.schubBis <= zeit { spieler.schubBis = 0 }
    }

    // MARK: Angriff

    mutating func angriff(dt: Double) {
        spieler.angriffBis -= dt
        guard spieler.angriffBis <= 0 else { return }
        guard let ziel = naechstesZiel() else {
            spieler.angriffBis = min(0, spieler.angriffBis)
            return
        }
        let takt = spieler.schubBis > zeit ? max(0.16, takt * 0.7) : takt
        spieler.angriffBis = takt
        let dx = ziel.x - spieler.x
        let dy = ziel.y - spieler.y
        let basis = atan2(dy, dx)
        for index in 0 ..< schussAnzahl {
            let versatz = (Double(index) - Double(schussAnzahl - 1) / 2) * Self.schussStreuung
            let winkel = basis + versatz
                kugeln.append(Kugel(x: spieler.x, y: spieler.y,
                                    vx: cos(winkel) * kugeltempo, vy: sin(winkel) * kugeltempo,
                                    schaden: schaden, restTreffer: 1 + durchschlag))
        }
    }

    /// Nächstes Ziel in Reichweite (im Ereignis Dunkel nur im Lichtkegel): ein sehr naher Gegner zuerst, sonst der Boss (er ist das Ziel des Modus), sonst der
    /// nächste Gegner. Ohne die Boss-Vorrangregel schoss der Bot im Bosskampf dauerhaft auf die Brut und der Kampf zog
    /// sich (Pechsträhne bis über 55 s in einem von 24 Seeds).
    func naechstesZiel() -> (x: Double, y: Double)? {
        var bestes: (x: Double, y: Double, entfernung: Double)?
        let reichweite = wirksameReichweite
        for gegner in gegner {
            let entfernung = hypot(gegner.x - spieler.x, gegner.y - spieler.y) - gegner.halbmesser
            if entfernung < reichweite, bestes == nil || entfernung < (bestes?.entfernung ?? .infinity) {
                bestes = (gegner.x, gegner.y, entfernung)
            }
        }
        if let boss {
            let dx = boss.x - spieler.x
            let dy = boss.y - spieler.y
            let abstand = max(0.001, hypot(dx, dy))
            let entfernung = abstand - Self.bossMasse(boss.bossart).kontakt
            if entfernung < reichweite, (bestes?.entfernung ?? .infinity) > 18 {
                // Vorhalten: Der Schuss ist so lange unterwegs, wie er für den Abstand braucht.
                let flug = abstand / kugeltempo
                return (boss.x + (boss.vx ?? 0) * flug, boss.y + (boss.vy ?? 0) * flug)
            }
        }
        return bestes.map { ($0.0, $0.1) }
    }

    // MARK: Kugeln

    mutating func kugelnSchritt(dt: Double) {
        for index in kugeln.indices {
            kugeln[index].x += kugeln[index].vx * dt
            kugeln[index].y += kugeln[index].vy * dt
        }

        var toteGegner = Set<Int>()
        var erledigteKugeln = Set<Int>()
        let schirme = gegner.filter { $0.art == .schirmer }.map { (x: $0.x, y: $0.y, kennung: $0.kennung) }
        for kugelIndex in kugeln.indices {
            var getroffen = Set<Int>()
            var weiter = true
            while weiter, kugeln[kugelIndex].restTreffer > 0 {
                let kugel = kugeln[kugelIndex]
                guard let trefferIndex = gegner.indices.first(where: { index in
                    !getroffen.contains(gegner[index].kennung) && !toteGegner.contains(gegner[index].kennung)
                        && hypot(kugel.x - gegner[index].x, kugel.y - gegner[index].y)
                        <= gegner[index].halbmesser + 1.5
                }) else { break }
                getroffen.insert(gegner[trefferIndex].kennung)
                kugeln[kugelIndex].restTreffer -= 1
                // A warden that already fell in this frame no longer shields.
                let wirksam = schirme.filter { !toteGegner.contains($0.kennung) }
                let trefferSchaden = geschirmt(gegner[trefferIndex], schirme: wirksam)
                    ? max(1, kugeln[kugelIndex].schaden / 2) : kugeln[kugelIndex].schaden
                gegner[trefferIndex].leben -= trefferSchaden
                if gegner[trefferIndex].leben <= 0 { toteGegner.insert(gegner[trefferIndex].kennung) }
                if gegner[trefferIndex].leben > 0 { rueckstossAnwenden(trefferIndex) }
                if kettenblitzSpruenge > 0 {
                    kettenblitz(von: trefferIndex, schaden: trefferSchaden, bereits: getroffen, tote: &toteGegner)
                }
                weiter = kugeln[kugelIndex].restTreffer > 0
            }
            if kugeln[kugelIndex].restTreffer <= 0
                || kugeln[kugelIndex].x < -10 || kugeln[kugelIndex].x > Self.feldBreite + 10
                || kugeln[kugelIndex].y < -10 || kugeln[kugelIndex].y > Self.feldHoehe + 10 {
                erledigteKugeln.insert(kugelIndex)
            }
        }

        // Treffer an Trabanten, dann am Boss.
        for kugelIndex in kugeln.indices where !erledigteKugeln.contains(kugelIndex) {
            guard let aktuellerBoss = boss else { break }
            let kugel = kugeln[kugelIndex]
            if trabantFaengt(kugel: kugel) {
                erledigteKugeln.insert(kugelIndex)
                continue
            }
            let masse = Self.bossMasse(aktuellerBoss.bossart)
            if abs(kugel.x - aktuellerBoss.x) < masse.halbX, abs(kugel.y - aktuellerBoss.y) < masse.halbY {
                erledigteKugeln.insert(kugelIndex)
                bossTreffer(kugel.schaden)
            }
        }

        besiegen(toteGegner)
        kugeln = kugeln.enumerated().filter { !erledigteKugeln.contains($0.offset) }.map(\.element)
    }

    /// Liegt ein Gegner im Schirm eines Schirmers (nicht des eigenen)? Dann nimmt er nur halben Schaden.
    func geschirmt(_ ziel: Gegner, schirme: [(x: Double, y: Double, kennung: Int)]) -> Bool {
        schirme.contains { $0.kennung != ziel.kennung && hypot($0.x - ziel.x, $0.y - ziel.y) <= Self.schirmRadius }
    }

    /// Besiegte Gegner zählen, lassen Funde fallen und wirken nach: Der Spalter zerfällt in drei Kriecher, der
    /// Sprengling explodiert und trifft Gegner im Umkreis, die dann ebenfalls fallen können.
    mutating func besiegen(_ tote: Set<Int>) {
        guard !tote.isEmpty else { return }
        var warteschlange = gegner.filter { tote.contains($0.kennung) }
        gegner.removeAll { tote.contains($0.kennung) }
        var nachkommen: [Gegner] = []
        while !warteschlange.isEmpty {
            let gefallener = warteschlange.removeFirst()
            besiegt += 1
            punkte += gefallener.punkte
            tropfen(bei: gefallener)
            if aktivesEreignis?.art == .splitter { nachkommen += splitterTeile(von: gefallener) }
            switch gefallener.art {
            case .spalter:
                nachkommen += spalterKinder(von: gefallener)
            case .sprengling:
                // The blast is damage like a shot: a living warden halves it nearby.
                let schirme = gegner.filter { $0.art == .schirmer }.map { (x: $0.x, y: $0.y, kennung: $0.kennung) }
                for index in gegner.indices
                where hypot(gegner[index].x - gefallener.x, gegner[index].y - gefallener.y) <= Self.sprengRadius {
                    gegner[index].leben -= geschirmt(gegner[index], schirme: schirme)
                        ? max(1, Self.sprengSchaden / 2) : Self.sprengSchaden
                }
                warteschlange += gegner.filter { $0.leben <= 0 }
                gegner.removeAll { $0.leben <= 0 }
            default:
                break
            }
            // Splitter only fly from the enemies this hit killed, not from their own victims.
            if tote.contains(gefallener.kennung), splitterschussSplitter > 0 {
                splitterTreffer(von: gefallener)
                warteschlange += gegner.filter { $0.leben <= 0 }
                gegner.removeAll { $0.leben <= 0 }
            }
        }
        gegner += nachkommen
    }

    mutating func tropfen(bei gegner: Gegner) {
        guard !(gegner.brut ?? false), !(gegner.geteilt ?? false) else { return }
        let schwer = [.brocken, .spalter, .schirmer].contains(gegner.art)
        funde.append(Fund(art: .erfahrung, x: gegner.x, y: gegner.y,
                          menge: (schwer ? 3 : 1) * (gegner.istElite ? 4 : 1)))
        if gegner.istElite {
            // Der Elite lässt sicher die Truhe fallen: sofortige Gabenwahl ohne Erfahrung (Konzept C.4).
            funde.append(Fund(art: .truhe, x: gegner.x + 3, y: gegner.y, menge: 1))
            return
        }
        let chance = (schwer ? 0.35 : 0.07) * itemFaktor
        guard zufall.doppel() < chance else { return }
        let wurf = zufall.doppel()
        let art: Fundart = wurf < Self.heilAnteil ? .heilung
            : wurf < 0.30 ? .bombe
            : wurf < 0.48 ? .magnetkern
            : wurf < 0.72 ? .schild : .schub
        funde.append(Fund(art: art, x: gegner.x + 3, y: gegner.y, menge: 1))
    }

    // MARK: Funde

    mutating func fundeSchritt(dt: Double) {
        var eingesammelt = Set<Int>()
        // Der Magnetkern zieht für 6 s alles an, auch über das ganze Feld (Konzept C.4).
        let kern = magnetkernAktiv
        let anziehung = kern ? Self.feldBreite + Self.feldHoehe : magnet
        for index in funde.indices {
            let dx = spieler.x - funde[index].x
            let dy = spieler.y - funde[index].y
            let abstand = hypot(dx, dy)
            if abstand < anziehung, abstand > 0.001 {
                let tempo = kern ? 140.0 : 40 + 30 * (1 - abstand / anziehung)
                funde[index].x += dx / abstand * tempo * dt
                funde[index].y += dy / abstand * tempo * dt
            }
            if hypot(spieler.x - funde[index].x, spieler.y - funde[index].y) < 7 {
                einsammeln(funde[index])
                eingesammelt.insert(index)
            }
        }
        funde = funde.enumerated().filter { !eingesammelt.contains($0.offset) }.map(\.element)
    }

    mutating func einsammeln(_ fund: Fund) {
        switch fund.art {
        case .erfahrung: erfahrung += fund.menge
        case .heilung: leben = min(maxLeben, leben + 1)
        case .schild: spieler.schild = true
        case .schub: spieler.schubBis = zeit + Self.schubDauer
        case .bombe: bombeZuenden()
        case .magnetkern: magnetkernNehmen()
        case .truhe: truheOeffnen()
        }
    }
}
