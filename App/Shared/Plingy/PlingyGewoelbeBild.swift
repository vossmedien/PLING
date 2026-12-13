import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let gewoelbeVarianten: [PlingyLabor] = [
        PlingyLabor("gewoelbe") { v in
            v.laborModus(.gewoelbe)
            // `--staerkungen N`: N life boosts.
            for _ in 0 ..< Int(v.laborZahl("--staerkungen") ?? 0) { v.lauf.laborGewoelbeStaerkung(.leben) }
            for _ in 0 ..< 300 { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 60, zielY: 90)) }
        },
        /// Die fünf neuen Gegner (Konzept C.6) nebeneinander, je in ihrem Zustand: Hüpfer im Sprung mit Landeschatten,
        /// Turm kurz vor dem Schuss, Minenleger mit Minen, Teiler, Beschwörer mit gerufenem Krabbler.
        PlingyLabor("gewoelbegegner") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labGegnerschau() }
            gewoelbeSchritte(v, 4)
        },
        /// Vier Säulen: Sie halten Bewegung und Geschosse auf, die Gegner laufen um die Kanten.
        PlingyLabor("saeulen") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labHindernisse(stachelfelder: false) }
            gewoelbeSchritte(v, 6)
        },
        /// Zwei Stachelfelder zwischen den Säulen: das obere scharf, das untere in der Warnung vor dem Scharfwerden.
        PlingyLabor("stachelfelder") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labHindernisse(stachelfelder: true) }
            gewoelbeSchritte(v, 6)
        },
        /// Die Waffenwahl (Konzept D.1): Ein Truhe-Raum, Plingy steht auf einer gefundenen Waffe, darüber liegen
        /// die zwei Knöpfe „NEHMEN“ und „BEHALTEN“.
        PlingyLabor("waffenwahl") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labWaffenwahl() }
        },
        /// Die Raumkarte mit allen vier Typen: Kampf, Elite, Truhe und Ruhe; der letzte Raum ist der Bossraum.
        PlingyLabor("raumkarte") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labRaumtypen() }
            gewoelbeSchritte(v, 2)
        },
        /// Der Schlund in Phase 2 (unter der Hälfte, Marke auf der Leiste) im Sprung: sein Schatten mit dem Ring der
        /// Stoßwelle liegt am Landeplatz. `--sekunden` (Standard 0,65) nach dem Unterschreiten der Hälfte.
        PlingyLabor("schlund2") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild {
                $0.labZumBoss(.schlund)
                $0.labZweitePhase()
            }
            gewoelbeSchritte(v, Int((v.laborZahl("--sekunden") ?? 0.65) * 60))
        },
        /// Der Hüter mit seinen vier kreisenden Schildplatten in der Warnung vor dem Stoß. `--sekunden` (Standard
        /// 2,45) nach dem Betreten; mit 3,6 ist er nach dem Stoß offen.
        PlingyLabor("hueter") { v in
            v.laborModus(.gewoelbe)
            v.lauf.laborGewoelbeBild { $0.labZumBoss(.hueter) }
            gewoelbeSchritte(v, Int((v.laborZahl("--sekunden") ?? 2.45) * 60))
        },
    ]

    /// Lets the picture's state run for some frames while Plingy stands: enemies, shots and bosses take their pose.
    @MainActor private static func gewoelbeSchritte(_ v: PlingySpielView, _ anzahl: Int) {
        let steht = PlingyGewoelbe.Feld.feld(x: v.lauf.gewoelbe?.spieler.x ?? 60, y: v.lauf.gewoelbe?.spieler.y ?? 60)
        for _ in 0 ..< max(0, anzahl) {
            v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: steht.x, zielY: steht.y))
        }
    }
}

// MARK: HUD, Eingabe

extension PlingySpielView {
    var gewoelbeZielLeiste: some View { zielBalken }

    var gewoelbeNimmtTipp: Bool { false }
}

// MARK: Bild

extension PlingyModusBild {
    /// Gewölbe: Raum mit Mauern und Türen, Gegner, Funde und der Schlund, alles über `PlingyGewoelbe.Feld`, dieselbe
    /// Abbildung, mit der Durchlauf und Bot die Eingabe umrechnen. Darunter Bossleiste und Raumkarte über dem Boden.
    func gewoelbe(_ gewoelbe: PlingyGewoelbe, deckung: CGFloat) {
        pixel(deckung).gewoelbe(gewoelbe)
    }

}

extension PlingyModusPixel {
    // MARK: Gewölbe

    func gewoelbe(_ g: PlingyGewoelbe) {
        let raum = PlingyGewoelbe.Feld.self
        let s = raum.skala
        // Floor: 10-unit plates, barely lighter than the ground.
        for ry in stride(from: 0.0, to: PlingyGewoelbe.raumHoehe, by: 10) {
            for rx in stride(from: 0.0, to: PlingyGewoelbe.raumBreite, by: 10) where Int((rx + ry) / 10) % 2 == 0 {
                let p = raum.feld(x: rx, y: ry)
                m.fuellen(p.x, p.y, 10 * s, 10 * s, farben.flaeche, deckung: deckung * 0.35)
            }
        }
        // Walls with brick joints, then the doors cut into them.
        let links = raum.links, oben = raum.oben, breite = raum.breite, hoehe = raum.hoehe
        let mauer = raum.mauer * s
        for (x, y, b, h) in [(links, oben, breite, mauer), (links, oben + hoehe - mauer, breite, mauer),
                             (links, oben, mauer, hoehe), (links + breite - mauer, oben, mauer, hoehe)] {
            m.fuellen(x, y, b, h, farben.flaeche, deckung: deckung)
        }
        for x in stride(from: links, to: links + breite, by: 6) {
            m.fuellen(x, oben + mauer / 2, 0.4, mauer / 2, farben.linie, deckung: deckung)
            m.fuellen(x + 3, oben, 0.4, mauer / 2, farben.linie, deckung: deckung)
            m.fuellen(x, oben + hoehe - mauer, 0.4, mauer / 2, farben.linie, deckung: deckung)
            m.fuellen(x + 3, oben + hoehe - mauer / 2, 0.4, mauer / 2, farben.linie, deckung: deckung)
        }
        m.fuellen(links + mauer, oben + mauer, breite - 2 * mauer, 0.5, farben.linie, deckung: deckung)
        m.fuellen(links + mauer, oben + hoehe - mauer - 0.5, breite - 2 * mauer, 0.5, farben.linie, deckung: deckung)
        m.fuellen(links + mauer, oben + mauer, 0.5, hoehe - 2 * mauer, farben.linie, deckung: deckung)
        m.fuellen(links + breite - mauer - 0.5, oben + mauer, 0.5, hoehe - 2 * mauer, farben.linie, deckung: deckung)

        let aktuell = g.aktuellerRaum
        if let tuer = aktuell?.tuer {
            tuerZeichnen(tuer, mauer: mauer)
        }
        for stachelfeld in (aktuell?.stachelfelder ?? []).prefix(8) { stachelfeldZeichnen(stachelfeld, zeit: g.zeit) }
        for saeule in (aktuell?.saeulen ?? []).prefix(8) { saeuleZeichnen(saeule) }
        for mine in g.minen.prefix(24) { mineZeichnen(mine) }

        for fund in (aktuell?.funde ?? []).prefix(40) {
            let p = raum.feld(x: fund.x, y: fund.y)
            switch fund.fund {
            case .waffe:
                m.fuellen(p.x - 3, p.y + 2, 6, 1.2, farben.linie, deckung: deckung)
                muster(PlingyMuster.waffe, p.x, p.y - 1, zelle: 0.9)
            case .staerkung:
                muster(PlingyMuster.staerkung, p.x, p.y, zelle: 0.9)
            }
        }
        // Landing shadows first, so the hopper and everything else stand on top of them.
        for gegner in (aktuell?.gegner ?? []).prefix(80) {
            guard let zielX = gegner.zielX, let zielY = gegner.zielY else { continue }
            let p = raum.feld(x: zielX, y: zielY)
            muster(PlingyMuster.landeschatten, p.x, p.y, zelle: gegner.halbmesser * 2 * s / 7)
        }
        for gegner in (aktuell?.gegner ?? []).prefix(80) { gegnerZeichnen(gegner, spieler: g.spieler) }
        if let boss = aktuell?.boss { bossZeichnen(boss) }
        for kugel in g.kugeln.prefix(80) {
            kugelZeichnen(kugel, raum: raum)
        }
        for schuss in g.feindschuesse.prefix(80) {
            let p = raum.feld(x: schuss.x, y: schuss.y)
            muster(PlingyMuster.feindschuss, p.x, p.y, zelle: 0.8)
        }
        let p = raum.feld(x: g.spieler.x, y: g.spieler.y)
        let blinkt = !g.verwundbar && !ruhig && Int(g.zeit * 10) % 2 == 0
        let ziele = (aktuell?.gegner ?? []).map { ($0.x, $0.y) } + (aktuell?.boss.map { [($0.x, $0.y)] } ?? [])
        let ziel = naechstes(ziele, zu: (g.spieler.x, g.spieler.y))
        plingy(p.x, p.y, zelle: 0.8, deckung: blinkt ? 0.35 : 1, links: ziel.map { $0.x < g.spieler.x } ?? false)

        // The room map above the floor strip: cleared rooms in line, the current one cyan, the boss room magenta.
        let anzahl = g.raeume.count
        let start = 50 - (Double(anzahl) * 11 - 4) / 2
        for index in 0 ..< anzahl {
            let farbe: Color = index == g.raum ? farben.cyan
                : (g.raeume[index].istBossraum ? farben.magenta : farben.linie)
            let blass = index > g.raum && !g.raeume[index].istBossraum
            m.fuellen(start + Double(index) * 11, 161.5, 7, 4.5, farbe, deckung: deckung * (blass ? 0.5 : 1))
            // Die Raumkarte zeigt den Typ: Elite mit Krone, Truhe mit Deckel, Ruhe mit Kreuz (Konzept D.1).
            if !g.raeume[index].istBossraum {
                raumtypZeichnen(g.raeume[index].typ, x: start + Double(index) * 11, y: 161.5,
                                 aktuell: index == g.raum)
            }
            if index < anzahl - 1 {
                m.fuellen(start + Double(index) * 11 + 7, 163.5, 4, 0.6, farben.linie, deckung: deckung)
            }
        }
    }

    /// Die Geschosse der neuen Waffen (Konzept C.6): das Sägeblatt als Zellmuster, der Mörser mit Schatten am Ziel,
    /// der Zielsucher als kleines Cyan-Geschoss mit Spur, der Funkenbogen als heller Funke.
    private func kugelZeichnen(_ kugel: PlingyGewoelbe.Kugel, raum: PlingyGewoelbe.Feld.Type) {
        let p = raum.feld(x: kugel.x, y: kugel.y)
        switch kugel.waffe {
        case .moerser:
            let z = raum.feld(x: kugel.zielX, y: kugel.zielY)
            m.fuellen(z.x - 4.5, z.y - 4.5, 9, 9, farben.magenta, deckung: deckung * 0.25)
            m.fuellen(p.x - 1.5, p.y - 1.5, 3, 3, farben.text, deckung: deckung)
        case .saegeblatt:
            muster(PlingyMuster.saegeblatt[schritt], p.x, p.y, zelle: 1.1)
        case .zielsucher:
            m.fuellen(p.x - 4, p.y - 0.4, 4, 0.8, farben.cyan, deckung: deckung * 0.4)
            m.fuellen(p.x - 1.2, p.y - 1.2, 2.4, 2.4, farben.cyan, deckung: deckung)
        case .funkenbogen:
            m.fuellen(p.x - 0.8, p.y - 0.8, 1.6, 1.6, farben.cyan, deckung: deckung)
        case .stakkato, .streuschuss, .durchschlag, .bumerang:
            kugelZeichnen(p.x, p.y, kugel.vx, kugel.vy)
        }
    }

    private func gegnerZeichnen(_ gegner: PlingyGewoelbe.Gegner, spieler: PlingyGewoelbe.Spieler) {
        let raum = PlingyGewoelbe.Feld.self
        let s = raum.skala
        let p = raum.feld(x: gegner.x, y: gegner.y)
        let breite = gegner.halbmesser * 2 * s
        switch gegner.art {
        case .krabbler: muster(PlingyMuster.krabbler[schritt], p.x, p.y, zelle: breite / 7)
        case .speier: muster(PlingyMuster.speier, p.x, p.y, zelle: breite / 5)
        case .waechter:
            let angeschlagen = gegner.leben < gegner.maxLeben
            muster(angeschlagen ? PlingyMuster.waechterRiss : PlingyMuster.waechter, p.x, p.y, zelle: breite / 7)
        case .huepfer:
            // In the leap it stretches its legs; its shadow already lies where it will land.
            muster(PlingyMuster.huepfer[gegner.zielX == nil ? 0 : 1], p.x, p.y, zelle: breite / 7)
        case .turm:
            muster(PlingyMuster.turm, p.x, p.y, zelle: breite / 7)
            // The barrel snaps to one of eight directions; its muzzle blinks white before the shot.
            let stufe = (atan2(spieler.y - gegner.y, spieler.x - gegner.x) / (.pi / 4)).rounded()
            let rx = cos(stufe * .pi / 4), ry = sin(stufe * .pi / 4)
            let zelle = breite / 7
            let rohr = max(abs(rx), abs(ry))
            for glied in 1 ... 3 {
                let x = p.x + rx / rohr * Double(glied) * zelle, y = p.y + ry / rohr * Double(glied) * zelle
                let warnt = gegner.schussBis < PlingyGewoelbe.turmWarnung
                    && (ruhig || Int(gegner.schussBis * 12) % 2 == 0)
                m.fuellen(x - zelle / 2, y - zelle / 2, zelle, zelle,
                          glied == 3 ? (warnt ? farben.text : farben.magenta) : farben.stahl, deckung: deckung)
            }
        case .minenleger: muster(PlingyMuster.minenleger[schritt], p.x, p.y, zelle: breite / 7)
        case .teiler: muster(PlingyMuster.teiler, p.x, p.y, zelle: breite / 9)
        case .beschwoerer:
            // The staff lights up shortly before it calls the next crawler.
            let ruft = gegner.schussBis < 0.5 && (ruhig || Int(gegner.schussBis * 12) % 2 == 0)
            muster(PlingyMuster.beschwoerer[ruft ? 1 : 0], p.x, p.y, zelle: breite / 7)
        }
    }

    /// A pillar: a steel block with a line border and a lighter top edge.
    private func saeuleZeichnen(_ saeule: PlingyGewoelbe.Saeule) {
        let raum = PlingyGewoelbe.Feld.self
        let halb = PlingyGewoelbe.saeuleHalb * raum.skala
        let p = raum.feld(x: saeule.x, y: saeule.y)
        m.fuellen(p.x - halb, p.y - halb, halb * 2, halb * 2, farben.linie, deckung: deckung)
        m.fuellen(p.x - halb + 0.6, p.y - halb + 0.6, halb * 2 - 1.2, halb * 2 - 1.2, farben.stahl, deckung: deckung)
        m.fuellen(p.x - halb + 0.6, p.y - halb + 0.6, halb * 2 - 1.2, 0.8, farben.text, deckung: deckung * 0.35)
        m.fuellen(p.x - halb + 2, p.y + halb - 2.2, halb * 2 - 4, 0.5, farben.linie, deckung: deckung)
    }

    /// A spike field: a marked plate while harmless, blinking in its last half second, magenta spikes while armed.
    private func stachelfeldZeichnen(_ stachelfeld: PlingyGewoelbe.Stachelfeld, zeit: Double) {
        let raum = PlingyGewoelbe.Feld.self
        let halb = PlingyGewoelbe.stachelHalb * raum.skala
        let p = raum.feld(x: stachelfeld.x, y: stachelfeld.y)
        let scharf = stachelfeld.scharf(zeit)
        let warnt = stachelfeld.warnt(zeit)
        m.fuellen(p.x - halb, p.y - halb, halb * 2, halb * 2, farben.flaeche, deckung: deckung)
        for (x, y, b, h) in [(p.x - halb, p.y - halb, halb * 2, 0.4), (p.x - halb, p.y + halb - 0.4, halb * 2, 0.4),
                             (p.x - halb, p.y - halb, 0.4, halb * 2), (p.x + halb - 0.4, p.y - halb, 0.4, halb * 2)] {
            m.fuellen(x, y, b, h, scharf ? farben.magenta : farben.linie, deckung: deckung)
        }
        let blink = ruhig || Int(zeit * 8) % 2 == 0
        let zelle = halb * 2 / 7
        for reihe in 0 ..< 3 {
            for spalte in 0 ..< 3 {
                let x = p.x - halb + zelle * (1 + 2 * Double(spalte)), y = p.y - halb + zelle * (1 + 2 * Double(reihe))
                if scharf {
                    m.fuellen(x, y, zelle, zelle, farben.magenta, deckung: deckung)
                    m.fuellen(x + zelle * 0.3, y + zelle * 0.3, zelle * 0.4, zelle * 0.4, farben.text, deckung: deckung)
                } else if warnt {
                    m.fuellen(x + zelle * 0.2, y + zelle * 0.2, zelle * 0.6, zelle * 0.6, farben.magenta,
                              deckung: deckung * (blink ? 0.9 : 0.3))
                } else {
                    m.fuellen(x + zelle * 0.3, y + zelle * 0.3, zelle * 0.4, zelle * 0.4, farben.linie, deckung: deckung)
                }
            }
        }
    }

    /// A mine: grey while it arms, then blinking magenta with the dots of its trigger radius.
    private func mineZeichnen(_ mine: PlingyGewoelbe.Mine) {
        let raum = PlingyGewoelbe.Feld.self
        let p = raum.feld(x: mine.x, y: mine.y)
        guard mine.scharf else {
            muster(PlingyMuster.mineRuht, p.x, p.y, zelle: 0.9)
            return
        }
        let hell = ruhig || Int(mine.alter * 6) % 2 == 0
        muster(PlingyMuster.mine[hell ? 0 : 1], p.x, p.y, zelle: 0.9)
        let radius = PlingyGewoelbe.minenRadius * raum.skala
        for index in 0 ..< 12 {
            let winkel = Double(index) / 12 * 2 * .pi
            m.fuellen(p.x + cos(winkel) * radius - 0.3, p.y + sin(winkel) * radius - 0.3, 0.6, 0.6, farben.magenta,
                      deckung: deckung * 0.45)
        }
    }

    private func bossZeichnen(_ boss: PlingyGewoelbe.Boss) {
        let raum = PlingyGewoelbe.Feld.self
        let s = raum.skala
        let p = raum.feld(x: boss.x, y: boss.y)
        let a = ruhig ? 1 : PlingySpiel.Uebergang.sanft(bossAuftritt)
        if a < 1 { auftrittsRing(p.x, p.y, anteil: a) }
        let groesse = boss.halbmesser * 2 * s * (0.35 + 0.65 * a)
        let sichtbar = CGFloat(0.3 + 0.7 * a)
        switch boss.art {
        case .schlund:
            if boss.takt == .sprung {
                // Its shadow with the ring of the shock wave lies where it will land.
                let q = raum.feld(x: boss.zielX, y: boss.zielY)
                muster(PlingyMuster.landeschatten, q.x, q.y, zelle: boss.halbmesser * 2 * s / 7)
                let radius = PlingyGewoelbe.schlundStosswelle * s
                for index in 0 ..< 24 {
                    let winkel = Double(index) / 24 * 2 * .pi
                    m.fuellen(q.x + cos(winkel) * radius - 0.4, q.y + sin(winkel) * radius - 0.4, 0.8, 0.8,
                              index % 2 == 0 ? farben.magenta : farben.linie, deckung: deckung)
                }
            }
            // Der Schlund: its teeth close every other walk frame; in the leap it is drawn lifted and paler.
            let flug = boss.takt == .sprung
            muster(PlingyMuster.schlund[schritt], p.x, p.y - (flug ? 2 : 0), zelle: groesse / 14,
                   deckung: sichtbar * (flug ? 0.7 : 1))
        case .hueter:
            if boss.takt == .warnung || boss.takt == .stoss {
                // The thrust's lane: a dashed magenta line from the Hüter in the direction it has fixed.
                let blink = ruhig || boss.takt == .stoss || Int(boss.taktBis * 14) % 2 == 0
                for glied in stride(from: boss.halbmesser + 4, to: 90.0, by: 6) {
                    let q = raum.feld(x: boss.x + boss.zielX * glied, y: boss.y + boss.zielY * glied)
                    guard q.x > raum.links + 4, q.x < raum.links + raum.breite - 4,
                          q.y > raum.oben + 4, q.y < raum.oben + raum.hoehe - 4 else { break }
                    m.fuellen(q.x - 0.7, q.y - 0.7, 1.4, 1.4, farben.magenta, deckung: deckung * (blink ? 1 : 0.35))
                }
            }
            muster(boss.takt == .offen ? PlingyMuster.hueterOffen : PlingyMuster.hueter, p.x, p.y, zelle: groesse / 11,
                   deckung: sichtbar)
            for platte in boss.platten {
                let q = raum.feld(x: platte.x, y: platte.y)
                muster(PlingyMuster.schildplatte, q.x, q.y, zelle: PlingyGewoelbe.hueterPlattenHalb * 2 * s / 4,
                       deckung: sichtbar)
            }
        }
        // Its bar right under the room, clear of the HUD and of the room map; the Schlund's carries the mark of
        // its second phase at one half.
        m.text(boss.art.name, 50, 153.6, 2.2, farben.magenta, deckung: deckung)
        balken(20, 156.4, 60, anteil: Double(boss.leben) / Double(max(1, boss.maxLeben)), farbe: farben.magenta,
               hoehe: 1.6)
        if boss.art == .schlund { m.fuellen(49.7, 155.6, 0.6, 3.2, farben.text, deckung: deckung) }
    }

    /// Das Zeichen eines Raumtyps in der Raumkarte: Krone für Elite, Deckel für Truhe, Kreuz für Ruhe.
    private func raumtypZeichnen(_ typ: PlingyGewoelbe.Raumtyp, x: Double, y: Double, aktuell: Bool) {
        let ton = aktuell ? farben.grund : farben.text
        switch typ {
        case .kampf:
            break
        case .elite:
            for nummer in 0 ..< 3 {
                m.fuellen(x + 1.4 + Double(nummer) * 1.6, y + 0.8, 1.2, 1.2, ton, deckung: deckung)
            }
        case .truhe:
            m.fuellen(x + 2.2, y + 1.1, 2.6, 0.5, ton, deckung: deckung)
            m.fuellen(x + 2.2, y + 1.9, 2.6, 1.3, ton, deckung: deckung)
        case .ruhe:
            m.fuellen(x + 3.0, y + 0.7, 1.0, 3.1, ton, deckung: deckung)
            m.fuellen(x + 2.0, y + 1.7, 3.0, 1.0, ton, deckung: deckung)
        }
    }

    private func tuerZeichnen(_ tuer: PlingyGewoelbe.Tuer, mauer: Double) {
        let raum = PlingyGewoelbe.Feld.self
        let mitte = raum.feld(x: tuer.mitte.x, y: tuer.mitte.y)
        let halb = raum.tuerBreite / 2 * raum.skala
        let waagrecht = tuer.seite == .nord || tuer.seite == .sued
        let (x, y, b, h) = waagrecht
            ? (mitte.x - halb, mitte.y - mauer / 2, halb * 2, mauer)
            : (mitte.x - mauer / 2, mitte.y - halb, mauer, halb * 2)
        m.fuellen(x, y, b, h, farben.grund, deckung: deckung)
        if tuer.offen {
            // Open: a cyan sill on the room side and a pulsing light.
            let puls = ruhig ? 1.0 : 0.7 + 0.3 * sin(zeit * 5)
            m.fuellen(x, y, b, h, farben.cyan, deckung: deckung * 0.18 * puls)
            switch tuer.seite {
            case .nord: m.fuellen(x, y + h - 0.6, b, 0.6, farben.cyan, deckung: deckung)
            case .sued: m.fuellen(x, y, b, 0.6, farben.cyan, deckung: deckung)
            case .ost: m.fuellen(x, y, 0.6, h, farben.cyan, deckung: deckung)
            case .west: m.fuellen(x + b - 0.6, y, 0.6, h, farben.cyan, deckung: deckung)
            }
        } else if waagrecht {
            m.fuellen(x, y + h * 0.2, b, 0.8, farben.magenta, deckung: deckung)
            m.fuellen(x, y + h * 0.65, b, 0.8, farben.magenta, deckung: deckung)
        } else {
            m.fuellen(x + b * 0.2, y, 0.8, h, farben.magenta, deckung: deckung)
            m.fuellen(x + b * 0.65, y, 0.8, h, farben.magenta, deckung: deckung)
        }
    }

}

extension PlingyMuster {
    static let krabbler: [[String]] = [
        ["M.....M", ".MMMMM.", "MMWMWMM", ".MMMMM.", "M.M.M.M"],
        [".M...M.", ".MMMMM.", "MMWMWMM", ".MMMMM.", ".M.M.M."],
    ]
    static let speier = ["LLLLL", "LCCCL", "LCMCL", "LMMML", "LLLLL"]
    static let waechter = ["SSSSSSS", "SLLLLLS", "SLMMMLS", "SLLLLLS", "SLLLLLS", "SLLLLLS", "SSSSSSS"]
    static let waechterRiss = ["SSSSSSS", "SLLLLLS", "SLMMMLS", "SLLLCLS", "SLLCLLS", "SLCLLLS", "SSSSSSS"]
    static let schlund: [[String]] = [
        ["MMMMMMMMMMMMMM", "MWGWGWGWGWGWGM", "MGGGGGGGGGGGGM", "MGGGGGCCGGGGGM", "MGGGGGGGGGGGGM", "MWGWGWGWGWGWGM",
         "MMMMMMMMMMMMMM"],
        ["MMMMMMMMMMMMMM", "MWWWWWWWWWWWWM", "MGWGWGWGWGWGGM", "MGGGGGCCGGGGGM", "MGWGWGWGWGWGGM", "MWWWWWWWWWWWWM",
         "MMMMMMMMMMMMMM"],
    ]
    static let landeschatten = [".LLLLL.", "LLLLLLL", ".LLLLL."]
    static let huepfer: [[String]] = [
        ["..MMM..", ".MWMWM.", ".MMMMM.", "MM...MM", "M.....M"],
        ["..MMM..", ".MWMWM.", ".MMMMM.", ".M...M.", ".M...M."],
    ]
    static let turm = ["SSSSSSS", "SLLLLLS", "SLSSSLS", "SLSMSLS", "SLSSSLS", "SLLLLLS", "SSSSSSS"]
    static let minenleger: [[String]] = [
        [".MMMMM.", "MMWMWMM", "MMMMMMM", ".M.M.M.", "..LLL.."],
        [".MMMMM.", "MMWMWMM", "MMMMMMM", "M.M.M.M", "..LLL.."],
    ]
    static let mineRuht = [".L.", "LLL", ".L."]
    static let mine: [[String]] = [["MMM", "MWM", "MMM"], [".M.", "MMM", ".M."]]
    static let teiler = ["MMMM.MMMM", "MWMM.MMWM", "MMMM.MMMM", "MMMM.MMMM", "MMMM.MMMM", "M.MM.MM.M", "M..M.M..M"]
    /// The white staff; its head turns cyan while it calls.
    static let beschwoerer: [[String]] = [
        ["W..MMM.", "W.MMMMM", "W.MWMWM", "W.MMMMM", "WMMMMMM", "W.MMMMM", "W.MMMMM", "W.M.M.M", "W......"],
        ["C..MMM.", "C.MMMMM", "W.MWMWM", "W.MMMMM", "WMMMMMM", "W.MMMMM", "W.MMMMM", "W.M.M.M", "W......"],
    ]
    static let hueter = ["...SSSSS...", "..SLLLLLS..", ".SLSSSSSLS.", "SLSSMMMSSLS", "SLSMMMMMSLS", "SLSMMWMMSLS",
                         "SLSMMMMMSLS", "SLSSMMMSSLS", ".SLSSSSSLS.", "..SLLLLLS..", "...SSSSS..."]
    static let hueterOffen = ["...SSSSS...", "..SLLLLLS..", ".SLMMMMMLS.", "SLMMMMMMMLS", "SLMMWWWMMLS", "SLMMWWWMMLS",
                              "SLMMWWWMMLS", "SLMMMMMMMLS", ".SLMMMMMLS.", "..SLLLLLS..", "...SSSSS..."]
    static let schildplatte = ["SSSS", "SLLS", "SLLS", "SSSS"]
    static let waffe = ["....W", "...W.", "CCW..", ".C...", "L.L.."]
    static let staerkung = [".C.C.", "CCCCC", ".CCC.", "..C.."]
    static let saegeblatt: [[String]] = [
        ["..W..", ".WWW.", "WWCWW", ".WWW.", "..W.."],
        [".W.W.", "W...W", ".WCW.", "W...W", ".W.W."],
    ]
}
