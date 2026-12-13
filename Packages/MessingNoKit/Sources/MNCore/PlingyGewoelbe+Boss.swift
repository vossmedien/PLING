import Foundation

/// Die Bosse des Gewölbes (Konzept C.6). Der Schlund läuft auf Plingy zu und schießt einen Fächer; unter der Hälfte
/// seiner Leben beginnt Phase 2: breiterer Fächer und Sprünge an eine Raumseite mit Stoßwelle. Der Hüter (ab Stufe 6,
/// je Seed im Wechsel mit dem Schlund) trägt vier kreisende Schildplatten, stößt vor und ist danach kurz offen.
extension PlingyGewoelbe.Boss {
    /// Schlund unter der Hälfte seiner Leben, in der Sturmrunde von Anfang an.
    public var phaseZwei: Bool { art == .schlund && (sturm == true || leben * 2 < maxLeben) }

    /// Die Schildplatten des Hüters stehen, außer in der offenen Zeit nach dem Stoß.
    public var schildeStehen: Bool { art == .hueter && takt != .offen }

    /// Die Mittelpunkte der vier Schildplatten; leer, wenn keine stehen.
    public var platten: [(x: Double, y: Double)] {
        guard schildeStehen else { return [] }
        let start = phase / PlingyGewoelbe.hueterUmlauf * 2 * .pi
        return (0 ..< 4).map { nummer in
            let winkel = start + Double(nummer) * .pi / 2
            return (x + cos(winkel) * PlingyGewoelbe.hueterPlattenRadius,
                    y + sin(winkel) * PlingyGewoelbe.hueterPlattenRadius)
        }
    }

    /// Fängt eine der Platten ein Geschoss an dieser Stelle ab?
    func plattenFangen(x kugelX: Double, y kugelY: Double) -> Bool {
        platten.contains {
            hypot($0.x - kugelX, $0.y - kugelY) <= PlingyGewoelbe.hueterPlattenHalb + PlingyGewoelbe.kugelRadius
        }
    }
}

extension PlingyGewoelbe {
    // MARK: Regeln

    /// Der Hüter kommt ab dieser Stufe vor.
    public static let hueterAbStufe = 6
    /// Schlund, Phase 2: Geschosse im Fächer, Takt der Sprünge, Dauer des Landeschattens, Radius der Stoßwelle.
    public static let schlundFaecher = 5
    public static let schlundFaecherZwei = 7
    public static let schlundSprungTakt = 5.0
    public static let schlundSchatten = 0.6
    public static let schlundStosswelle = 18.0
    /// So lange nach einer Landung schießt der Schlund nicht.
    public static let schlundAtem = 0.9
    /// Der Winkel zwischen zwei Geschossen des Fächers und ihr Tempo. Zwischen zwei Geschossen bleibt ab 35
    /// Einheiten Abstand eine Lücke für Plingy, und der Fächer ist langsam genug, um ihm seitlich zu entkommen:
    /// mit engerem, schnellerem Fächer (0,22 und 48) war der 7er-Fächer aus einer Ecke nicht zu überstehen.
    static let schlundFaecherWinkel = 0.3
    static let schlundSchussTempo = 36.0
    /// Hüter: Radius und Umlaufzeit der Platten, halbe Breite einer Platte, Stoß alle `hueterStossTakt` Sekunden mit
    /// `hueterStossTempo`, davor die Warnung, danach die offene Zeit ohne Schilde.
    public static let hueterPlattenRadius = 14.0
    public static let hueterUmlauf = 3.0
    public static let hueterPlattenHalb = 5.5
    public static let hueterStossTakt = 4.0
    public static let hueterStossTempo = 90.0
    public static let hueterWarnung = 0.5
    /// X1: 1,8 s statt 1,2 s offen. Der Kampf gegen den Hüter dauerte für den Bot 25,6 s (Schlund 21,7 s) und hob
    /// den Durchgang auf Stufe 10 auf 50,0 s; B.1 verlangt dort höchstens 48 s.
    public static let hueterOffen = 1.8
    /// So lange dauert ein Stoß höchstens; an der Mauer endet er früher.
    static let hueterStossDauer = 0.7

    /// So schnell läuft der Schlund auf Plingy zu.
    static func schlundTempo(_ faktor: Double) -> Double {
        min(26, 11 * faktor)
    }

    /// So lange liegt zwischen zwei Fächern des Schlunds.
    static func schlundSchussTakt(_ faktor: Double) -> Double {
        max(1.0, 3.0 - 0.5 * (faktor - 1))
    }

    /// Die Leben eines Bosses auf dem Schwierigkeitsfaktor. Der Schlund hält auf jeder Stufe fast gleich viel aus:
    /// sein Kampf dauert für den Bot rund 19 s, damit Phase 2 Raum hat und der Durchgang 40 bis 50 s dauert
    /// (Konzept B.1). Schwerer wird er durch Tempo und Schusstakt. Der Hüter folgt Konzept C.6.
    static func bossLeben(_ art: Bossart, faktor: Double) -> Int {
        switch art {
        case .schlund: Int(136 + 2 * faktor)
        case .hueter: max(24, Int(30 * faktor))
        }
    }

    static func neuerBoss(_ art: Bossart, faktor: Double) -> Boss {
        let leben = bossLeben(art, faktor: faktor)
        var boss = Boss(x: raumBreite / 2, y: 42, leben: leben, maxLeben: leben)
        boss.art = art
        if art == .hueter {
            boss.halbmesser = 8
            // Beim Hüter zählt `schussBis` bis zur nächsten Stoßwarnung. Die erste kommt nach einer Atempause, damit
            // niemand im Türrahmen getroffen wird.
            boss.schussBis = 2.2
        }
        return boss
    }

    /// Die vier Landeplätze des Schlunds: je einer vor jeder Raumseite.
    static let schlundPlaetze: [(x: Double, y: Double)] = [
        (raumBreite / 2, 24), (raumBreite - 24, raumHoehe / 2), (raumBreite / 2, raumHoehe - 24), (24, raumHoehe / 2),
    ]

    // MARK: Schritt

    mutating func bossSchritt(_ boss: inout Boss, dt: Double) {
        boss.phase += dt
        switch boss.art {
        case .schlund: schlundSchritt(&boss, dt: dt)
        case .hueter: hueterSchritt(&boss, dt: dt)
        }
    }

    private mutating func schlundSchritt(_ boss: inout Boss, dt: Double) {
        if boss.takt == .sprung {
            // Im Sprung: er fliegt auf seinen Schatten zu und trifft erst mit der Stoßwelle der Landung.
            boss.taktBis -= dt
            if boss.taktBis <= 0 {
                boss.x = boss.zielX
                boss.y = boss.zielY
                boss.takt = .ruhe
                boss.taktBis = Self.schlundSprungTakt - Self.schlundSchatten
                // Nach der Landung braucht er einen Atemzug, bevor er wieder schießt: aus der Nähe wäre der Fächer
                // nicht mehr zu lesen.
                boss.schussBis = max(boss.schussBis, Self.schlundAtem)
                if verwundbar, hypot(spieler.x - boss.x, spieler.y - boss.y) < Self.schlundStosswelle { verletzen() }
            } else {
                let anteil = min(1, dt / max(dt, boss.taktBis + dt))
                boss.x += (boss.zielX - boss.x) * anteil
                boss.y += (boss.zielY - boss.y) * anteil
            }
            return
        }

        let dx = spieler.x - boss.x
        let dy = spieler.y - boss.y
        let abstand = max(0.001, hypot(dx, dy))
        let tempo = Self.schlundTempo(faktor)
        boss.x += dx / abstand * tempo * dt
        boss.y += dy / abstand * tempo * dt
        boss.schussBis -= dt
        if boss.schussBis <= 0 {
            let basis = atan2(dy, dx)
            let anzahl = boss.phaseZwei ? Self.schlundFaecherZwei : Self.schlundFaecher
            for nummer in 0 ..< anzahl {
                let winkel = basis + (Double(nummer) - Double(anzahl - 1) / 2) * Self.schlundFaecherWinkel
                feindschuesse.append(Feindschuss(x: boss.x + cos(winkel) * boss.halbmesser,
                                                 y: boss.y + sin(winkel) * boss.halbmesser,
                                                 vx: cos(winkel) * Self.schlundSchussTempo,
                                                 vy: sin(winkel) * Self.schlundSchussTempo))
            }
            boss.schussBis = Self.schlundSchussTakt(faktor)
        }
        if verwundbar, abstand < boss.halbmesser + Self.spielerHalb { verletzen() }

        guard boss.phaseZwei else { return }
        // Phase 2: der erste Sprung nach einer kurzen Ansage, danach alle `schlundSprungTakt` Sekunden.
        if boss.taktBis < 0 { boss.taktBis = 1.5 }
        boss.taktBis -= dt
        guard boss.taktBis <= 0 else { return }
        var platz = Int(zufall.naechste() % UInt64(Self.schlundPlaetze.count))
        if hypot(Self.schlundPlaetze[platz].x - boss.x, Self.schlundPlaetze[platz].y - boss.y) < 20 {
            platz = (platz + 1) % Self.schlundPlaetze.count
        }
        boss.zielX = Self.schlundPlaetze[platz].x
        boss.zielY = Self.schlundPlaetze[platz].y
        boss.takt = .sprung
        boss.taktBis = Self.schlundSchatten
    }

    private mutating func hueterSchritt(_ boss: inout Boss, dt: Double) {
        let dx = spieler.x - boss.x
        let dy = spieler.y - boss.y
        let abstand = max(0.001, hypot(dx, dy))
        boss.taktBis -= dt
        boss.schussBis -= dt
        switch boss.takt {
        case .ruhe, .sprung:
            // Er rückt langsam nach, die Platten kreisen.
            let tempo = min(18, 8 * faktor)
            boss.x += dx / abstand * tempo * dt
            boss.y += dy / abstand * tempo * dt
            if boss.schussBis <= 0 {
                // Von Warnung zu Warnung vergehen `hueterStossTakt` Sekunden, wie lang der Stoß auch war.
                boss.schussBis = Self.hueterStossTakt
                boss.takt = .warnung
                boss.taktBis = Self.hueterWarnung
                boss.zielX = dx / abstand
                boss.zielY = dy / abstand
            }
        case .warnung:
            if boss.taktBis <= 0 {
                boss.takt = .stoss
                boss.taktBis = Self.hueterStossDauer
            }
        case .stoss:
            let grenze = Self.rand + 1 + boss.halbmesser
            let neuX = boss.x + boss.zielX * Self.hueterStossTempo * dt
            let neuY = boss.y + boss.zielY * Self.hueterStossTempo * dt
            boss.x = min(max(neuX, grenze), Self.raumBreite - grenze)
            boss.y = min(max(neuY, grenze), Self.raumHoehe - grenze)
            let anDerMauer = boss.x != neuX || boss.y != neuY
            if anDerMauer || boss.taktBis <= 0 {
                boss.takt = .offen
                boss.taktBis = Self.hueterOffen
            }
        case .offen:
            if boss.taktBis <= 0 { boss.takt = .ruhe }
        }
        if verwundbar, hypot(spieler.x - boss.x, spieler.y - boss.y) < boss.halbmesser + Self.spielerHalb {
            verletzen()
        }
    }
}
