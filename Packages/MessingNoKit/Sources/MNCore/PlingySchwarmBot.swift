import Foundation

extension PlingySchwarm {
    // MARK: Bot

    /// Eine einfache, deterministische Spielweise: weicht Gegnern aus, sammelt in sicheren Momenten Funde ein, umkreist
    /// den Boss in Schussweite, prüft jeden Zug kurz voraus auf Schüsse und Gegner und nimmt die stärkste angebotene
    /// Gabe. Sie belegt, dass jede Stufe gewinnbar bleibt.
    public nonisolated enum Bot {
        public static let perkReihenfolge: [Perk] = [
            .wucht, .takt, .kettenblitz, .splitterschuss, .orbit, .durchschlag, .panzer,
            .reichweite, .buendel, .rueckstoss, .schritt, .zweiteLuft, .magnet, .wagnis,
        ]
        /// Abstand zum Boss, solange er kreist und schießt (in Schussweite).
        public static let kreisRadius = 40.0
        /// Größerer Abstand, solange der Boss auf Plingy stürzt.
        public static let sturzAbstand = 52.0

        /// Richtung weg von nahen Gegnern; null, wenn keiner nah ist.
        static func gegnerAusweichen(_ spiel: PlingySchwarm, radius: Double) -> (Double, Double) {
            let sp = spiel.spieler
            var abX = 0.0
            var abY = 0.0
            for gegner in spiel.gegner {
                let dx = sp.x - gegner.x
                let dy = sp.y - gegner.y
                let abstand = max(4, hypot(dx, dy))
                if abstand < radius + gegner.halbmesser {
                    abX += dx / abstand
                    abY += dy / abstand
                }
            }
            let laenge = hypot(abX, abY)
            return laenge < 0.001 ? (0, 0) : (abX / laenge, abY / laenge)
        }

        /// Vorausschau: prüft die Wunschrichtung, das Stehenbleiben und 16 Richtungen für einen kurzen Moment gegen
        /// den Flug der Feindschüsse, den Boss und die Gegner. Bleibt die Wunschrichtung frei, gilt das Ziel weiter,
        /// sonst die freieste Richtung nahe am Ziel.
        static let vorausSchau = 0.7
        static let sicherAbstand = 5.0
        /// Im Bosskampf geht der Bot näher heran (Schwarm 2.0): Mit schwachen Gaben trifft er sonst nur, wenn der Boss
        /// stürzt, und der Kampf zieht sich über eine Minute.
        static let sicherAbstandBoss = 2.5

        static func sichererZiel(_ spiel: PlingySchwarm, zielX: Double, zielY: Double) -> (Double, Double) {
            let sp = spiel.spieler
            let wunschX = zielX - sp.x
            let wunschY = zielY - sp.y
            let wunschLaenge = hypot(wunschX, wunschY)
            var richtungen: [(Double, Double)] = [(0, 0)]
            if wunschLaenge > 0.001 { richtungen.insert((wunschX / wunschLaenge, wunschY / wunschLaenge), at: 0) }
            for index in 0 ..< 16 {
                let winkel = Double(index) * .pi / 8
                richtungen.append((cos(winkel), sin(winkel)))
            }
            let sicher = spiel.boss == nil ? sicherAbstand : sicherAbstandBoss
            var bestes = (zielX, zielY)
            var besteWertung = -Double.infinity
            for (nummer, richtung) in richtungen.enumerated() {
                let frei = freiraum(spiel, richtung: richtung)
                if nummer == 0, frei >= sicher { return (zielX, zielY) }
                let endX = sp.x + richtung.0 * spiel.tempo * vorausSchau
                let endY = sp.y + richtung.1 * spiel.tempo * vorausSchau
                let wertung = min(frei, sicher) * 10 - hypot(endX - zielX, endY - zielY) * 0.2
                if wertung > besteWertung {
                    besteWertung = wertung
                    bestes = (sp.x + richtung.0 * 22, sp.y + richtung.1 * 22)
                }
            }
            return bestes
        }

        /// Kleinster Abstand zu Schuss, Boss oder Gegner, während Plingy in diese Richtung zieht ((0, 0) = stehen).
        static func freiraum(_ spiel: PlingySchwarm, richtung: (Double, Double)) -> Double {
            let sp = spiel.spieler
            let rand = PlingySchwarm.spielerHalb
            var frei = Double.infinity
            var t = 0.0
            // Eine Wand im Weg hält Plingy auf (Schwarm 2.0): Er bleibt dort stehen, wo er anstößt, und die Gegner
            // kommen weiter auf ihn zu.
            var (x, y) = (sp.x, sp.y)
            var blockiert = false
            while t < vorausSchau {
                t += 1.0 / 30
                let nx = min(max(sp.x + richtung.0 * spiel.tempo * t, rand), PlingySchwarm.feldBreite - rand)
                let ny = min(max(sp.y + richtung.1 * spiel.tempo * t, rand), PlingySchwarm.feldHoehe - rand)
                if !blockiert, spiel.inWand(nx, ny, rand: rand * 0.9) { blockiert = true }
                if !blockiert { (x, y) = (nx, ny) }
                for schuss in spiel.feindschuesse {
                    frei = min(frei, hypot(schuss.x + schuss.vx * t - x, schuss.y + schuss.vy * t - y) - 5)
                }
                if let boss = spiel.boss {
                    frei = min(frei, hypot(boss.x - x, boss.y - y) - PlingySchwarm.bossMasse(boss.bossart).kontakt)
                }
                for gegner in spiel.gegner {
                    let dx = sp.x - gegner.x
                    let dy = sp.y - gegner.y
                    let abstand = max(0.001, hypot(dx, dy))
                    guard abstand < 60 else { continue }
                    let gx = gegner.x + dx / abstand * gegner.tempo * t
                    let gy = gegner.y + dy / abstand * gegner.tempo * t
                    // A swelling Sprengling counts with its full blast radius.
                    let halb = gegner.zuendet == true ? PlingySchwarm.sprengRadius - PlingySchwarm.kontaktRadius
                        : gegner.halbmesser
                    frei = min(frei, hypot(gx - x, gy - y) - PlingySchwarm.kontaktRadius - halb)
                }
            }
            return frei
        }

        public static func eingabe(fuer spiel: PlingySchwarm) -> SchwarmEingabe {
            if spiel.bietetBonus { return SchwarmEingabe(perkWahl: 0) }
            if spiel.zustand == .aufstieg {
                let index = spiel.wahl.enumerated().min { rang($0.element) < rang($1.element) }?.offset ?? 0
                return SchwarmEingabe(perkWahl: index)
            }
            guard spiel.zustand == .laeuft else { return SchwarmEingabe() }
            let sp = spiel.spieler
            var zielX: Double
            var zielY: Double
            if let boss = spiel.boss {
                // Abstand halten (beim Sturz weiter weg), seitlich zum offenen Feld ausweichen und Brut wie
                // Schüssen fernbleiben.
                let dx = sp.x - boss.x
                let dy = sp.y - boss.y
                let abstand = max(0.001, hypot(dx, dy))
                // Nie weiter weg, als Plingy trifft: Haken wie Taktgeber oder Kettenblitz kürzen die Reichweite.
                let schussweite = spiel.wirksameReichweite + PlingySchwarm.bossMasse(boss.bossart).kontakt - 4
                let wunsch = min(spiel.bossStuerzt(boss) ? sturzAbstand : kreisRadius, schussweite)
                var seitX = -dy / abstand
                var seitY = dx / abstand
                let mitteX = PlingySchwarm.feldBreite / 2 - sp.x, mitteY = PlingySchwarm.feldHoehe / 2 + 20 - sp.y
                if seitX * mitteX + seitY * mitteY < 0 {
                    seitX = -seitX
                    seitY = -seitY
                }
                let (abX, abY) = gegnerAusweichen(spiel, radius: 16)
                let radial = min(22, max(-22, (wunsch - abstand) * 1.5))
                zielX = sp.x + dx / abstand * radial + seitX * 14 + abX * 22
                zielY = sp.y + dy / abstand * radial + seitY * 14 + abY * 22
            } else {
                let naechsterGegner = spiel.gegner.map { hypot($0.x - sp.x, $0.y - sp.y) }.min() ?? .infinity
                let naechsterFund = spiel.funde.min {
                    hypot($0.x - sp.x, $0.y - sp.y) < hypot($1.x - sp.x, $1.y - sp.y)
                }
                if let fund = naechsterFund, hypot(fund.x - sp.x, fund.y - sp.y) < 40, naechsterGegner > 16 {
                    zielX = fund.x
                    zielY = fund.y
                } else {
                    var abX = 0.0
                    var abY = 0.0
                    for gegner in spiel.gegner {
                        let dx = sp.x - gegner.x
                        let dy = sp.y - gegner.y
                        let abstand = max(6, hypot(dx, dy))
                        if abstand < 34 {
                            abX += dx / abstand
                            abY += dy / abstand
                        }
                    }
                    if abX != 0 || abY != 0 {
                        // Fleeing into a corner ends in a trap: walls push back once Plingy is near them.
                        let rand = 28.0
                        let breite = PlingySchwarm.feldBreite, hoehe = PlingySchwarm.feldHoehe
                        abX += max(0, rand - sp.x) / rand * 1.5 - max(0, sp.x - (breite - rand)) / rand * 1.5
                        abY += max(0, rand - sp.y) / rand * 1.5 - max(0, sp.y - (hoehe - rand)) / rand * 1.5
                    }
                    if abX == 0, abY == 0 {
                        zielX = PlingySchwarm.feldBreite / 2
                        zielY = PlingySchwarm.feldHoehe - 60
                    } else {
                        let laenge = max(0.001, hypot(abX, abY))
                        zielX = sp.x + abX / laenge * 22
                        zielY = sp.y + abY / laenge * 22
                    }
                }
            }
            // Den Rand meiden: dort gibt es keinen Ausweg mehr.
            zielX = min(max(zielX, 10), PlingySchwarm.feldBreite - 10)
            zielY = min(max(zielY, 10), PlingySchwarm.feldHoehe - 10)
            (zielX, zielY) = sichererZiel(spiel, zielX: zielX, zielY: zielY)
            return SchwarmEingabe(zielX: zielX, zielY: zielY)
        }

        static func rang(_ perk: Perk) -> Int {
            perkReihenfolge.firstIndex(of: perk) ?? perkReihenfolge.count
        }

        /// Spielt einen Lauf bis zum Ende und liefert das Ergebnis.
        @discardableResult
        public static func spiele(_ spiel: inout PlingySchwarm, maxSchritte: Int = 60 * 400) -> PlingySchwarm.Ergebnis? {
            var schritte = 0
            while spiel.zustand != .vorbei, schritte < maxSchritte {
                spiel.schritt(dt: 1.0 / 60, eingabe: eingabe(fuer: spiel))
                schritte += 1
            }
            return spiel.ergebnis
        }
    }
}
