import Foundation

/// Nur Labor und Tests: Zustände des Schwarms ohne Wartezeit, für Laborbilder und gezielte Prüfungen.
extension PlingySchwarm {
    /// Springt an diesen Zeitpunkt der Wellen (Welle und Wellenuhr passend), ohne Boss.
    public mutating func labSpringe(zeit ziel: Double) {
        guard zustand == .laeuft else { return }
        zeit = max(0, min(ziel, Self.bossAb - 0.01))
        welle = Int(zeit / Self.wellenDauer)
        wellenBis = Double(welle + 1) * Self.wellenDauer
        boss = nil
    }

    /// Je ein Gegner jeder neuen Art um Plingy, jeder in seinem kennzeichnenden Zustand: Der Spucker lädt, der Jäger
    /// blinkt vor dem Sprung, der Sprengling bläht sich auf, dazu Spalter, Schirmer und ein Elite-Kriecher.
    public mutating func labGegnerschau() {
        guard zustand == .laeuft else { return }
        labSpringe(zeit: 20)
        gegner = []
        spieler.x = Self.feldBreite / 2
        spieler.y = Self.feldHoehe / 2 + 20
        let orte: [(Gegnerart, Double, Double, Bool)] = [
            (.spucker, 50, 72, false), (.jaeger, 18, 92, false), (.spalter, 82, 92, false),
            (.sprengling, 62, 116, false), (.schirmer, 22, 136, false), (.kriecher, 80, 140, true),
        ]
        for (art, x, y, elite) in orte { spawne(art: art, x: x, y: y, elite: elite) }
        for index in gegner.indices {
            switch gegner[index].art {
            case .spucker: gegner[index].uhr = 0.3
            case .jaeger: gegner[index].uhr = Self.jaegerPause - 0.15
            case .sprengling:
                gegner[index].zuendet = true
                gegner[index].uhr = Self.sprengAufblaehen * 0.6
                gegner[index].halbmesser = 4 + (Self.sprengRadius - Self.kontaktRadius - 4) * 0.6
            default: break
            }
            gegner[index].tempo = 0
        }
    }

    /// Der Rauschschwarm knapp unter der Hälfte seines Lebens: Phase 2 mit zwei Trabanten.
    public mutating func labZweitePhase() {
        guard var aktuellerBoss = boss, aktuellerBoss.bossart == .rauschschwarm else { return }
        aktuellerBoss.leben = aktuellerBoss.maxLeben / 2 + 1
        boss = aktuellerBoss
        bossTreffer(2)
    }

    /// Drei Gaben voll (alle Plätze belegt) und genug Erfahrung: Der nächste Schritt öffnet die Bonuswahl.
    public mutating func labAlleGabenVoll() {
        guard zustand == .laeuft else { return }
        perks = [Perk.wucht, .takt, .panzer].map { PerkStufe(perk: $0, stapel: $0.stapelGrenze) }
        niveau = max(niveau, 1 + stapelSumme)
        erfahrung = Self.naechsteErfahrung(niveau: niveau)
    }

    /// Drei Gaben der Bahn S2 gehalten (Gabenleiste; mehr als drei verschiedene gibt es seit Schwarm 2.0 nicht), dazu
    /// die Wirkungen aller neuen Gaben im Bild: Funken auf der Orbit-Bahn, Kettenblitz-Linien, Splitter, Stoßwelle,
    /// Zucken und die drei neuen Funde auf dem Feld.
    public mutating func labNeueGaben() {
        guard zustand == .laeuft else { return }
        labSpringe(zeit: 25)
        perks = [
            PerkStufe(perk: .kettenblitz, stapel: 3), PerkStufe(perk: .orbit, stapel: 3),
            PerkStufe(perk: .wagnis, stapel: 1),
        ]
        niveau = max(niveau, 1 + stapelSumme)
        orbitBereit = Array(repeating: 0, count: orbitFunken)
        spieler.x = Self.feldBreite / 2
        spieler.y = Self.feldHoehe / 2 + 20
        // Der Autoangriff bleibt für das Standbild aus, damit die Gegner stehen bleiben.
        spieler.angriffBis = 9999
        spawnBis = 9999
        gegner = []
        spawne(art: .kriecher, x: spieler.x + Self.orbitRadius - 2, y: spieler.y)
        spawne(art: .sprinter, x: spieler.x - 20, y: spieler.y - 14)
        spawne(art: .brocken, x: spieler.x + 22, y: spieler.y - 16)
        spawne(art: .kriecher, x: spieler.x - 6, y: spieler.y + 30, elite: true)
        for index in gegner.indices { gegner[index].tempo = 0 }
        // Die Darstellung der Gaben (C.4) mitten im Lauf: Kettenblitz-Linien zwischen drei Zielen, Splitter auf dem
        // Weg, die Stoßwelle der Zweiten Luft halb geweitet, der Kriecher im Zucken des Rückstoßes.
        spur(.kette, von: (gegner[1].x, gegner[1].y), nach: (gegner[0].x, gegner[0].y))
        spur(.kette, von: (gegner[0].x, gegner[0].y), nach: (gegner[2].x, gegner[2].y))
        spur(.splitter, von: (gegner[2].x, gegner[2].y), nach: (gegner[2].x - 12, gegner[2].y - 16))
        spur(.splitter, von: (gegner[2].x, gegner[2].y), nach: (gegner[2].x + 4, gegner[2].y - 20))
        spur(.splitter, von: (gegner[2].x, gegner[2].y), nach: (gegner[2].x - 18, gegner[2].y + 2))
        spur(.welle, von: (spieler.x, spieler.y), nach: (spieler.x, spieler.y))
        spuren = spuren?.map { spur in
            var halb = spur
            halb.rest = spur.dauer * 0.5
            return halb
        }
        gegner[0].zucken = 1
        funde = [
            Fund(art: .bombe, x: 16, y: 96, menge: 1),
            Fund(art: .magnetkern, x: 84, y: 96, menge: 1),
            Fund(art: .truhe, x: 50, y: 150, menge: 1),
        ]
    }

    /// Nur die drei neuen Funde auf dem Feld, ohne Gaben: Bombe, Magnetkern und die Truhe des Elite-Gegners.
    public mutating func labNeueFunde() {
        guard zustand == .laeuft else { return }
        labSpringe(zeit: 25)
        spieler.x = Self.feldBreite / 2
        spieler.y = Self.feldHoehe / 2 + 20
        spieler.angriffBis = 9999
        spawnBis = 9999
        gegner = []
        spawne(art: .kriecher, x: 50, y: 70, elite: true)
        for index in gegner.indices { gegner[index].tempo = 0 }
        funde = [
            Fund(art: .bombe, x: 34, y: 104, menge: 1),
            Fund(art: .magnetkern, x: 66, y: 104, menge: 1),
            Fund(art: .truhe, x: 50, y: 128, menge: 1),
        ]
    }

    /// Eine offene Gabenwahl mitten in den Wellen (die Karten zeigen ihre Haken).
    public mutating func labAufstieg() {
        guard zustand == .laeuft else { return }
        labSpringe(zeit: 8)
        ereignisplan = []
        erfahrung = Self.naechsteErfahrung(niveau: niveau)
        aufstiegPruefen()
    }

    /// Schwarm 2.0: der Moment eines Ereignisses. `anteil` < 0 zeigt die Ankündigung (−1 = ihr Beginn, −0,1 = kurz vor
    /// dem Beginn), ≥ 0 die Wirkung (0 = Beginn, 1 = Ende). Plingy steht in der Mitte, ringsum ein paar Gegner, damit
    /// jedes Ereignis im Bild zu lesen ist; eine Wand steht. Seed und Plan bleiben, nur die Zeit springt.
    public mutating func labEreignis(_ art: Ereignis, anteil: Double) {
        guard zustand == .laeuft else { return }
        let ab = 10.0
        var plan = ereignisplan ?? []
        plan.removeAll { $0.art == art }
        plan = plan.filter { $0.bis <= ab - Self.ereignisAnkuendigung || $0.ankuendigungAb >= ab + Self.ereignisDauer }
        plan.append(Ereignisslot(art: art, ab: ab))
        ereignisplan = plan.sorted { $0.ab < $1.ab }
        let ziel = anteil < 0 ? ab + anteil * Self.ereignisAnkuendigung : ab + anteil * Self.ereignisDauer
        // Die Wirkung läuft ab ihrem Beginn wirklich ab (der Ring zieht sich zu); die Ankündigung ist ein Standbild.
        labSpringe(zeit: anteil < 0 ? ziel - 1.0 / 60 : ab - 1.0 / 60)
        waende = [Wand(x: 72, y: 70, halbBreite: 16, halbHoehe: Self.wandDicke, ab: 0, bis: 30),
                  Wand(x: 24, y: 104, halbBreite: Self.wandDicke, halbHoehe: 14, ab: ab + 0.5, bis: 30)]
        spieler.x = Self.feldBreite / 2
        spieler.y = Self.feldHoehe / 2 + 10
        spieler.angriffBis = 9999
        spawnBis = 9999
        gegner = []
        kugeln = []
        funde = []
        feindschuesse = []
        for (x, y) in [(20.0, 40.0), (80.0, 44.0), (30.0, 150.0), (78.0, 136.0), (50.0, 30.0)] {
            spawne(art: .kriecher, x: x, y: y)
        }
        if art == .spurt { for (x, y) in [(10.0, 70.0), (92.0, 112.0)] { spawne(art: .sprinter, x: x, y: y) } }
        spieler.unverwundbarBis = 9999
        // Der erste Schritt löst den Beginn aus (Ring beim Einkreisen), dann stehen alle Gegner für das Standbild.
        repeat { schritt(dt: 1.0 / 60) } while zeit < ziel - 1e-6 && zustand == .laeuft
        spieler.unverwundbarBis = 0
        if art == .splitter, anteil >= 0, let erster = gegner.first {
            besiegen([erster.kennung])
            funde = []
        }
        for index in gegner.indices { gegner[index].tempo = 0 }
    }
}
