import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let schwarmVarianten: [PlingyLabor] = [
        PlingyLabor("schwarm") { v in
            v.laborModus(.schwarm)
            for _ in 0 ..< 300 {
                if let schwarm = v.lauf.schwarm, schwarm.zustand == .aufstieg { _ = v.lauf.schwarmPerkWaehlen(0) }
                else { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 120)) }
            }
        },
        /// Schwarm in Runde 2 mit drei Gaben dieses Durchgangs (mehr verschiedene gibt es nicht): die Gabenleiste im HUD.
        PlingyLabor("gaben") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: 2)
            v.lauf.laborSchwarmMitGaben([
                .init(perk: .wucht, stapel: 2), .init(perk: .takt, stapel: 2), .init(perk: .panzer, stapel: 1),
            ])
            v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 120))
        },
        /// Die Gabenwahl mit den Haken (Schwarm 2.0): ein Aufstieg auf Stufe 4, jede Karte trägt ihren Preis.
        PlingyLabor("haken") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: 3)
            v.lauf.laborSpringe(zu: .schwarm)
            v.lauf.laborSchwarm { $0.labAufstieg() }
        },
        /// Schwarm `--vor` Sekunden (Standard 5) vor dem Boss, dann `--schritte` Bilder vom Bot gespielt: Warnung,
        /// Banner und Auftritt des Bosses. Der Bot spielt live weiter.
        PlingyLabor("bossanflug", takt: .lebt) { v in
            v.laborModus(.schwarm)
            let vor = v.laborZahl("--vor") ?? 5
            v.lauf.laborSchwarm { $0.labKurzVorDemBoss(sekunden: vor) }
            // As at the start of a real run: the tone nodes are warm before the first hit.
            PlingyToene.shared.warmlaufen()
            for _ in 0 ..< Int(v.laborZahl("--schritte") ?? 0) {
                if let schwarm = v.lauf.schwarm, schwarm.zustand == .aufstieg { _ = v.lauf.schwarmPerkWaehlen(0) }
                else { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.eingabe(fuer: v.lauf)) }
            }
        },
        /// Die neuen Gegner (Konzept C.4) nebeneinander, je in ihrem Zustand: Spucker lädt, Jäger blinkt, Sprengling
        /// bläht sich auf, Spalter, Schirmer mit Ring, Elite-Kriecher mit weißem Rand. Stufe 5, damit alle frei sind.
        PlingyLabor("schwarmgegner") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: 4)
            v.lauf.laborSpringe(zu: .schwarm)
            v.lauf.laborSchwarm { $0.labGegnerschau() }
        },
        /// Die Horde: `--sekunden` (Standard 1,2) nach ihrem Beginn, vom Bot gespielt; Banner und blinkender Feldrand.
        PlingyLabor("horde") { v in
            v.laborModus(.schwarm)
            v.lauf.laborSchwarm { $0.labSpringe(zeit: PlingySchwarm.hordeAb - 0.05) }
            for _ in 0 ..< Int((v.laborZahl("--sekunden") ?? 1.2) * 60) { schwarmBotSchritt(v) }
        },
        /// Rauschschwarm in Phase 2: unter der Hälfte (Marke auf der Leiste), zwei Trabanten, dichterer Rundschuss.
        /// Das Banner kommt nur beim Wechsel im Spielschritt (Test `unterDerHaelfteBeginntPhaseZweiMitTrabanten`).
        PlingyLabor("phase2") { v in
            v.laborModus(.schwarm)
            v.lauf.laborSchwarm { $0.labKurzVorDemBoss() }
            for _ in 0 ..< 90 { schwarmBotSchritt(v) }
            v.lauf.laborSchwarm { $0.labZweitePhase() }
            for _ in 0 ..< 30 { schwarmBotSchritt(v) }
        },
        /// Die Brutmutter (ab Stufe 6, ungerader Seed) nach `--sekunden` (Standard 7) Kampf: Brut und Ring mit Lücke.
        PlingyLabor("brutmutter") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten(ab: 5)
            v.lauf.laborSpringe(zu: .schwarm)
            v.lauf.laborSchwarm { $0.labKurzVorDemBoss() }
            for _ in 0 ..< Int((v.laborZahl("--sekunden") ?? 7) * 60) { schwarmBotSchritt(v) }
        },
        /// Alle Gaben voll: Die Aufstiegswahl bietet „+1 Splitter“ oder „+50 Punkte“ (Konzept D.3).
        PlingyLabor("bonuswahl") { v in
            v.laborModus(.schwarm)
            v.lauf.laborSchwarm { $0.labAlleGabenVoll() }
            v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: 50, zielY: 120))
        },
        /// Die sechs Gaben der Bahn S2 (Konzept C.4) gehalten: Gabenleiste mit Kettenblitz, Orbit, Rückstoß,
        /// Splitterschuss, Zweiter Luft und Wagnis, dazu die Orbit-Funken, Gegner in Reichweite und die drei neuen Funde.
        PlingyLabor("neuegaben") { v in
            v.laborModus(.schwarm)
            v.lauf.laborSchwarm { $0.labNeueGaben() }
        },
        /// Nur die drei neuen Funde auf dem Feld: Bombe, Magnetkern und die Truhe des Elite-Gegners (Konzept C.4).
        PlingyLabor("neuefunde") { v in
            v.laborModus(.schwarm)
            v.lauf.laborSchwarm { $0.labNeueFunde() }
        },
    ] + PlingySchwarm.Ereignis.allCases.flatMap { art in
        [
            /// Schwarm 2.0: ein Ereignis in Wirkung, mit stehender Wand; `--anteil` 0 … 1 (Standard 0,3).
            PlingyLabor("ereignis-\(art.rawValue)") { v in
                v.laborModus(.schwarm)
                v.lauf.laborSchwarm { $0.labEreignis(art, anteil: v.laborZahl("--anteil") ?? 0.3) }
            },
            /// Dasselbe Ereignis in seiner Ankündigung, 0,6 s vor dem Beginn, mit der Einblendung wie im Spiel.
            PlingyLabor("ankuendigung-\(art.rawValue)") { v in
                v.laborModus(.schwarm)
                v.lauf.laborSchwarm { $0.labEreignis(art, anteil: -0.4) }
                v.lauf.laborEreignisAnkuendigen()
            },
        ]
    }

    /// Ein Bild des Schwarms mit dem Bot; eine offene Gabenwahl nimmt die erste Gabe.
    @MainActor
    private static func schwarmBotSchritt(_ v: PlingySpielView) {
        if let schwarm = v.lauf.schwarm, schwarm.zustand == .aufstieg { _ = v.lauf.schwarmPerkWaehlen(0) }
        else { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyRundeBot.eingabe(fuer: v.lauf)) }
    }
}

// MARK: HUD, Eingabe

extension PlingySpielView {
    var schwarmZielLeiste: some View { zielBalken }

    var schwarmNimmtTipp: Bool { false }
}

// MARK: Bild

extension PlingyModusBild {
    /// Schwarm: Arena mit Punkteraster, Gegner, Funde und der Rauschschwarm als Pixel-Art (`PlingyModusPixel`).
    /// Die HUD-Zone oben bleibt frei; der Weg zum Boss und dessen Leiste stehen knapp über dem Boden.
    func schwarm(_ schwarm: PlingySchwarm, deckung: CGFloat) {
        pixel(deckung).schwarm(schwarm)
    }

}

extension PlingyModusPixel {
    // MARK: Schwarm

    func schwarm(_ s: PlingySchwarm) {
        // The arena floor: a fixed dot grid, so motion reads against it.
        for y in stride(from: 6.0, to: 160, by: 10) {
            for x in stride(from: 5.0, to: 100, by: 10) {
                m.fuellen(x, y, 0.5, 0.5, farben.linie, deckung: deckung * 0.55)
            }
        }
        // Above the game's own glitch floor: the way to the boss, then the boss's bar with its name. The HUD zone
        // at the top stays free.
        if let boss = s.boss {
            m.text(boss.bossart.name, 50, 162.6, 2.0, farben.magenta, deckung: deckung)
            balken(5, 165.4, 90, anteil: Double(boss.leben) / Double(max(1, boss.maxLeben)), farbe: farben.magenta)
            if boss.bossart == .rauschschwarm {
                // The mark at half: below it the swarm turns to phase 2.
                m.fuellen(49.6, 164.6, 0.8, 3.2, farben.text, deckung: deckung * (boss.inZweiterPhase ? 0.4 : 0.9))
            }
        } else {
            balken(5, 165.4, 86, anteil: s.fortschritt, farbe: farben.cyan)
            muster(PlingyMuster.bossMarke, 94, 166.2, zelle: 1.1)
            ereignisName(s)
        }
        waende(s)

        for fund in s.funde.prefix(80) {
            switch fund.art {
            case .erfahrung: muster(PlingyMuster.erfahrung, fund.x, fund.y, zelle: 0.9)
            case .heilung: muster(PlingyMuster.heilung, fund.x, fund.y, zelle: 1.0)
            case .schild: muster(PlingyMuster.schild, fund.x, fund.y, zelle: 1.0)
            case .schub: muster(PlingyMuster.schub, fund.x, fund.y, zelle: 0.9)
            case .bombe: muster(PlingyMuster.bombe, fund.x, fund.y, zelle: 0.9)
            case .magnetkern: muster(PlingyMuster.magnetkern, fund.x, fund.y, zelle: 0.9)
            case .truhe: muster(PlingyMuster.truhe, fund.x, fund.y, zelle: 0.8)
            }
        }
        hordeRand(s)
        for roh in s.gegner.prefix(120) {
            // Rückstoß: der Gegner zuckt zwei Bilder (Konzept C.4); ruhig bleibt er stehen.
            let gegner = ruhig ? roh : PlingySchwarm.gezeichnet(roh)
            if gegner.istElite {
                // Elite: the same figure on a white plate, so the edge reads as a white rim.
                let h = gegner.halbmesser + 0.8
                m.fuellen(gegner.x - h, gegner.y - h, h * 2, h * 2, Color(hex: PlingFarbe.weiss.hex(dunkel: dunkel)),
                          deckung: deckung * 0.85)
            }
            switch gegner.art {
            case .kriecher:
                muster(PlingyMuster.kriecher[schritt], gegner.x, gegner.y, zelle: gegner.halbmesser * 2 / 6)
            case .sprinter:
                // Two fading ghosts behind it, away from Plingy: the sprint reads without a velocity field.
                let dx = s.spieler.x - gegner.x
                let dy = s.spieler.y - gegner.y
                let laenge = max(hypot(dx, dy), 0.001)
                let zelle = gegner.halbmesser * 2 / 6
                if !ruhig {
                    muster(PlingyMuster.sprinter, gegner.x - dx / laenge * 5, gegner.y - dy / laenge * 5,
                           zelle: zelle, deckung: 0.18)
                    muster(PlingyMuster.sprinter, gegner.x - dx / laenge * 2.6, gegner.y - dy / laenge * 2.6,
                           zelle: zelle, deckung: 0.35)
                }
                muster(PlingyMuster.sprinter, gegner.x, gegner.y, zelle: zelle)
            case .brocken:
                let angeschlagen = gegner.leben < gegner.maxLeben
                muster(angeschlagen ? PlingyMuster.brockenRiss : PlingyMuster.brocken, gegner.x, gegner.y,
                       zelle: gegner.halbmesser * 2 / 8)
            default:
                neuerGegner(gegner, in: s)
            }
        }
        for kugel in s.kugeln.prefix(120) {
            kugelZeichnen(kugel.x, kugel.y, kugel.vx, kugel.vy)
        }
        for schuss in s.feindschuesse.prefix(80) {
            muster(PlingyMuster.feindschuss, schuss.x, schuss.y, zelle: 0.8)
        }
        gabenSpuren(s)
        ereignisZeichen(s)
        if let boss = s.boss, boss.bossart == .brutmutter {
            let a = ruhig ? 1 : PlingySpiel.Uebergang.sanft(bossAuftritt)
            if a < 1 { auftrittsRing(boss.x, boss.y, anteil: a) }
            muster(PlingyMuster.brutmutter, boss.x, boss.y, zelle: 1.6 * (0.35 + 0.65 * a), deckung: CGFloat(0.3 + 0.7 * a))
        } else if let boss = s.boss {
            // The Rauschschwarm: a core and six small swarmers circling it on the boss's own angle. On arrival the
            // core grows out of noise and the swarmers spiral in from far out, instead of the boss just being there.
            let a = ruhig ? 1 : PlingySpiel.Uebergang.sanft(bossAuftritt)
            if a < 1 { auftrittsRing(boss.x, boss.y, anteil: a) }
            // Phase 2: the two satellites that catch Plingy's shots.
            for ort in s.trabantOrte(boss) {
                muster(PlingyMuster.trabant, ort.x, ort.y, zelle: 1.0)
            }
            muster(PlingyMuster.rauschKern, boss.x, boss.y, zelle: 2 * (0.35 + 0.65 * a), deckung: CGFloat(0.3 + 0.7 * a))
            for index in 0 ..< 6 {
                let winkel = boss.winkel + Double(index) * .pi / 3 + (1 - a) * 4
                let radius = 13 + (1 - a) * 46
                muster(PlingyMuster.rauschTrabant, boss.x + cos(winkel) * radius, boss.y + sin(winkel) * radius,
                       zelle: 1.2, deckung: CGFloat(a))
            }
        } else if s.zeit >= PlingySchwarm.bossAb - 4, s.ergebnis == nil {
            // The warning before the boss: where it will appear, a pulsing shadow and a closing ring.
            let naehe = (s.zeit - (PlingySchwarm.bossAb - 4)) / 4
            bossWarnung(PlingySchwarm.feldBreite / 2, s.bossart == .brutmutter ? 52 : 46, naehe: naehe)
        }

        dunkel(s)
        // The attack range as a fine ring of dots; calm mode keeps it, it carries information. In the dark it is the
        // edge of the light, the range Plingy can still hit in.
        let reichweite = s.wirksameReichweite
        for index in 0 ..< 48 {
            let winkel = Double(index) / 48 * 2 * .pi
            m.fuellen(s.spieler.x + cos(winkel) * reichweite - 0.3, s.spieler.y + sin(winkel) * reichweite - 0.3,
                      0.6, 0.6, farben.cyan, deckung: deckung * 0.22)
        }
        // Orbit: the sparks that circle Plingy and hit on contact (Konzept C.4).
        for ort in s.orbitOrte() {
            muster(PlingyMuster.orbit, ort.x, ort.y, zelle: 0.6)
        }
        if s.spieler.schild {
            m.fuellen(s.spieler.x - 7, s.spieler.y - 6, 14, 12, farben.cyan, deckung: deckung * 0.1)
        }
        let geschuetzt = s.zeit < s.spieler.unverwundbarBis
        let blinkt = geschuetzt && !ruhig && Int(s.zeit * 10) % 2 == 0
        let ziel = naechstes(s.gegner.map { ($0.x, $0.y) } + (s.boss.map { [($0.x, $0.y)] } ?? []),
                             zu: (s.spieler.x, s.spieler.y))
        plingy(s.spieler.x, s.spieler.y, zelle: 0.9, deckung: blinkt ? 0.35 : 1,
               links: ziel.map { $0.x < s.spieler.x } ?? false)
    }

    /// Die Spuren der Gaben aus Bahn S2 (Konzept C.4, Spalte Darstellung): Kettenblitz als Cyan-Linie zwischen den
    /// Zielen, Splitterschuss als Splitter 2 × 2 Weiß auf dem Weg zum Ziel, Zweite Luft als Cyan-Ring, der sich weitet.
    func gabenSpuren(_ s: PlingySchwarm) {
        let weiss = Color(hex: PlingFarbe.weiss.hex(dunkel: dunkel))
        for spur in (s.spuren ?? []).suffix(48) {
            let t = spur.fortschritt
            switch spur.art {
            case .kette:
                let laenge = hypot(spur.zielX - spur.x, spur.zielY - spur.y)
                let punkte = max(2, Int(laenge / 0.6))
                for index in 0 ... punkte {
                    let a = Double(index) / Double(punkte)
                    m.fuellen(spur.x + (spur.zielX - spur.x) * a - 0.3, spur.y + (spur.zielY - spur.y) * a - 0.3,
                              0.6, 0.6, farben.cyan, deckung: deckung * CGFloat(1 - t * 0.6))
                }
            case .splitter:
                m.fuellen(spur.x + (spur.zielX - spur.x) * t - 1, spur.y + (spur.zielY - spur.y) * t - 1, 2, 2,
                          weiss, deckung: deckung)
            case .welle:
                let radius = 3 + (PlingySchwarm.zweiteLuftRadius - 3) * (ruhig ? 1 : t)
                for index in 0 ..< 40 {
                    let winkel = Double(index) / 40 * 2 * .pi
                    m.fuellen(spur.x + cos(winkel) * radius - 0.4, spur.y + sin(winkel) * radius - 0.4, 0.8, 0.8,
                              farben.cyan, deckung: deckung * CGFloat(1 - t * 0.7))
                }
            }
        }
    }

    /// The new kinds of C.4, each with its tell: the Spitter's muzzle lights before a shot, the Hunter blinks before
    /// it leaps and leaves a trail while it runs, the Bomblet shows its blast ring, the Warden its shield ring.
    private func neuerGegner(_ g: PlingySchwarm.Gegner, in s: PlingySchwarm) {
        switch g.art {
        case .spucker:
            muster(s.spuckerLaedt(g) && (ruhig || Int(zeit * 12) % 2 == 0) ? PlingyMuster.spuckerLaedt
                   : PlingyMuster.spucker, g.x, g.y, zelle: g.halbmesser * 2 / 7)
        case .jaeger:
            let zelle = g.halbmesser * 2 / 7
            if g.tempo > 0, !ruhig, let winkel = g.richtung {
                for schritt in 1 ... 3 {
                    muster(PlingyMuster.jaeger, g.x - cos(winkel) * Double(schritt) * 2.4,
                           g.y - sin(winkel) * Double(schritt) * 2.4, zelle: zelle, deckung: 0.45 - 0.12 * CGFloat(schritt))
                }
            }
            let blinkt = s.jaegerBlinkt(g)
            if blinkt {
                // Calm mode: a steady white frame instead of blinking.
                let an = ruhig || Int(zeit * 16) % 2 == 0
                if an { m.fuellen(g.x - 4.5, g.y - 3.5, 9, 7, Color(hex: PlingFarbe.weiss.hex(dunkel: dunkel)),
                                  deckung: deckung * 0.7) }
            }
            muster(PlingyMuster.jaeger, g.x, g.y, zelle: zelle)
        case .spalter:
            muster(PlingyMuster.spalter, g.x, g.y, zelle: g.halbmesser * 2 / 9)
        case .sprengling:
            let scharf = g.zuendet ?? false
            ring(g.x, g.y, radius: PlingySchwarm.sprengRadius, farbe: farben.magenta,
                 staerke: scharf ? (ruhig ? 0.8 : 0.5 + 0.4 * sin(zeit * 30)) : 0.22)
            muster(PlingyMuster.sprengling, g.x, g.y, zelle: g.halbmesser * 2 / 7)
        case .schirmer:
            ring(g.x, g.y, radius: PlingySchwarm.schirmRadius, farbe: farben.linie, staerke: 0.7)
            muster(PlingyMuster.schirmer, g.x, g.y, zelle: g.halbmesser * 2 / 9)
        case .kriecher, .sprinter, .brocken:
            break
        }
    }

    /// A dotted ring; `luecke` (centre angle and width) leaves an arc open.
    private func ring(_ x: Double, _ y: Double, radius: Double, farbe: Color, staerke: Double,
                      luecke: (mitte: Double, breite: Double)? = nil) {
        let punkte = Int(radius * 2.4)
        for index in 0 ..< punkte {
            let winkel = Double(index) / Double(punkte) * 2 * .pi
            if let luecke, abs(remainder(winkel - luecke.mitte, 2 * .pi)) < luecke.breite / 2 { continue }
            m.fuellen(x + cos(winkel) * radius - 0.35, y + sin(winkel) * radius - 0.35, 0.7, 0.7, farbe,
                      deckung: deckung * CGFloat(max(0, min(1, staerke))))
        }
    }

    /// The horde: the field edge blinks magenta through warning and rush; calm mode keeps it steady and faint.
    private func hordeRand(_ s: PlingySchwarm) {
        guard let phase = s.hordephase, phase != .ruhe else { return }
        let an = ruhig ? 0.35 : (Int(zeit * 6) % 2 == 0 ? 0.8 : 0.25)
        let hoehe = 160.0
        m.fuellen(0, 0, 100, 1.2, farben.magenta, deckung: deckung * an)
        m.fuellen(0, hoehe - 1.2, 100, 1.2, farben.magenta, deckung: deckung * an)
        m.fuellen(0, 0, 1.2, hoehe, farben.magenta, deckung: deckung * an)
        m.fuellen(98.8, 0, 1.2, hoehe, farben.magenta, deckung: deckung * an)
    }

    // MARK: Schwarm 2.0: Ereignisse und Wände

    /// The running or announced event by name above the progress bar, so it reads without sound: blinking while it
    /// is announced (steady in calm mode), steady while it acts.
    private func ereignisName(_ s: PlingySchwarm) {
        if let aktiv = s.aktivesEreignis {
            m.text(aktiv.art.name, 50, 162.6, 2.0, farben.magenta, deckung: deckung)
        } else if let an = s.angekuendigtesEreignis {
            let sichtbar = ruhig || Int(zeit * 6) % 2 == 0
            m.text("! " + an.slot.art.name + " !", 50, 162.6, 2.0, farben.magenta, deckung: deckung * (sichtbar ? 1 : 0.35))
        }
    }

    /// Standing walls as steel bars with a dark core line; a wall about to appear shows its outline first.
    private func waende(_ s: PlingySchwarm) {
        for wand in s.kommendeWaende {
            let an = ruhig || Int(zeit * 8) % 2 == 0
            umriss(wand, farbe: farben.stahl, staerke: an ? 0.8 : 0.3)
        }
        for wand in s.stehendeWaende {
            let links = wand.x - wand.halbBreite, oben = wand.y - wand.halbHoehe
            m.fuellen(links, oben, wand.halbBreite * 2, wand.halbHoehe * 2, farben.stahl, deckung: deckung)
            if wand.waagrecht {
                m.fuellen(links + 1, wand.y - 0.3, wand.halbBreite * 2 - 2, 0.6, farben.stahlDunkel, deckung: deckung)
            } else {
                m.fuellen(wand.x - 0.3, oben + 1, 0.6, wand.halbHoehe * 2 - 2, farben.stahlDunkel, deckung: deckung)
            }
        }
    }

    private func umriss(_ wand: PlingySchwarm.Wand, farbe: Color, staerke: Double) {
        let links = wand.x - wand.halbBreite, rechts = wand.x + wand.halbBreite
        let oben = wand.y - wand.halbHoehe, unten = wand.y + wand.halbHoehe
        for x in stride(from: links, through: rechts, by: 1.6) {
            m.fuellen(x - 0.3, oben - 0.3, 0.6, 0.6, farbe, deckung: deckung * CGFloat(staerke))
            m.fuellen(x - 0.3, unten - 0.3, 0.6, 0.6, farbe, deckung: deckung * CGFloat(staerke))
        }
        for y in stride(from: oben, through: unten, by: 1.6) {
            m.fuellen(links - 0.3, y - 0.3, 0.6, 0.6, farbe, deckung: deckung * CGFloat(staerke))
            m.fuellen(rechts - 0.3, y - 0.3, 0.6, 0.6, farbe, deckung: deckung * CGFloat(staerke))
        }
    }

    /// The signs of an event in the field. Announcement: Einkreisen draws the ring where the crawlers will stand,
    /// Spurt arrows on the side edges, Splitter a crack through every enemy, Dunkel lets the light close in. While it
    /// acts: the crack stays on the enemies of a Splitter, the arrows of a Spurt stay faint.
    private func ereignisZeichen(_ s: PlingySchwarm) {
        let angekuendigt = s.angekuendigtesEreignis
        let art = angekuendigt?.slot.art ?? s.aktivesEreignis?.art
        guard let art else { return }
        let puls = ruhig ? 0.8 : 0.55 + 0.45 * sin(zeit * 14)
        let staerke = angekuendigt == nil ? 0.35 : puls
        switch art {
        case .einkreisen:
            guard angekuendigt != nil else { return }
            // The gap opens towards the field centre, as the ring will.
            let luecke = PlingySchwarm.einkreisLuecke(spieler: (s.spieler.x, s.spieler.y))
            ring(s.spieler.x, s.spieler.y, radius: PlingySchwarm.einkreisRadius, farbe: farben.magenta, staerke: staerke,
                 luecke: (luecke, PlingySchwarm.einkreisLueckeBreite(stufe: s.stufe)))
        case .spurt:
            for y in stride(from: 30.0, through: 130, by: 25) {
                muster(PlingyMuster.spurtRechts, 3.5, y, zelle: 1.0, deckung: CGFloat(staerke))
                muster(PlingyMuster.spurtLinks, 96.5, y, zelle: 1.0, deckung: CGFloat(staerke))
            }
        case .splitter:
            let weiss = Color(hex: PlingFarbe.weiss.hex(dunkel: dunkel))
            for g in s.gegner.prefix(120) where !(g.geteilt ?? false) && !(g.brut ?? false) {
                m.fuellen(g.x - 0.3, g.y - g.halbmesser, 0.6, g.halbmesser * 2, weiss,
                          deckung: deckung * CGFloat(angekuendigt == nil ? 0.7 : puls))
            }
        case .dunkel:
            break
        }
    }

    /// Dunkel: everything outside the light around Plingy goes dark. While it is announced the dark creeps in; while
    /// it acts only the cone stays lit (its edge is the range ring drawn on top). The HUD zone at the top only dims, so
    /// lives and score stay readable in the light scheme too (they are drawn in dark ink there); the bars stay lit.
    private func dunkel(_ s: PlingySchwarm) {
        let hudZone = 28.0
        let voll: Double
        if s.aktivesEreignis?.art == .dunkel {
            voll = 0.93
        } else if let an = s.angekuendigtesEreignis, an.slot.art == .dunkel {
            voll = 0.5 * an.anteil
        } else {
            return
        }
        let schwarz = Color(hex: 0x05060A)
        let r = PlingySchwarm.lichtRadius
        for zeile in 0 ..< 160 {
            let y = Double(zeile)
            let anteil = y < hudZone ? voll * 0.35 : voll
            let dy = y + 0.5 - s.spieler.y
            guard abs(dy) < r else {
                m.fuellen(0, y, 100, 1, schwarz, deckung: deckung * CGFloat(anteil))
                continue
            }
            let halb = (r * r - dy * dy).squareRoot()
            let links = max(0, s.spieler.x - halb), rechts = min(100, s.spieler.x + halb)
            if links > 0 { m.fuellen(0, y, links, 1, schwarz, deckung: deckung * CGFloat(anteil)) }
            if rechts < 100 { m.fuellen(rechts, y, 100 - rechts, 1, schwarz, deckung: deckung * CGFloat(anteil)) }
        }
    }

    /// The approach of a boss: a shadow on the spot that pulses faster and a ring that closes as it nears.
    private func bossWarnung(_ x: Double, _ y: Double, naehe: Double) {
        let n = max(0, min(1, naehe))
        let puls = ruhig ? 0.5 : 0.5 + 0.5 * sin(zeit * (5 + 9 * n))
        m.fuellen(x - 10, y - 6, 20, 12, farben.magenta, deckung: deckung * CGFloat(0.06 + 0.16 * n * puls))
        let radius = 10 + (1 - n) * 26
        for index in 0 ..< 24 {
            let winkel = Double(index) / 24 * 2 * .pi + (ruhig ? 0 : zeit * 0.8)
            m.fuellen(x + cos(winkel) * radius - 0.4, y + sin(winkel) * radius * 0.7 - 0.4, 0.8, 0.8, farben.magenta,
                      deckung: deckung * CGFloat(0.25 + 0.55 * n))
        }
    }

}

extension PlingyMuster {
    static let kriecher: [[String]] = [
        [".MMMM.", "MMMMMM", "MWMMWM", "MMMMMM", "M.MM.M", ".M..M."],
        [".MMMM.", "MMMMMM", "MWMMWM", "MMMMMM", ".MMMM.", "M.MM.M"],
    ]
    static let sprinter = ["..CC..", ".CCCC.", "CCWWCC", "CCCCCC", ".C..C.", "C....C"]
    static let brocken = ["..MMMM..", ".MFFFFM.", "MFFWFFFM", "MFWWFFFM",
                          "MFFFFFFM", "MFFFFFFM", ".MFFFFM.", "..MMMM.."]
    static let brockenRiss = ["..MMMM..", ".MFFFFM.", "MFFWFFFM", "MFWWFCFM",
                              "MFFFFCFM", "MFFFCFFM", ".MFFFFM.", "..MMMM.."]
    static let rauschKern = ["..MMM..", ".MMMMM.", "MMWMWMM", "MCMMMCM", "MMMMMMM", ".M.M.M.", "M.M.M.M"]
    static let rauschTrabant = ["M.M", ".M.", "M.M"]
    static let bossMarke = ["M.M", ".M.", "M.M"]
    static let spucker = ["..MMM..", ".MMMMM.", "MMWMWMM", "MMMMMMM", "MM.W.MM", ".MMMMM.", "..M.M.."]
    static let spuckerLaedt = ["..MMM..", ".MMMMM.", "MMWMWMM", "MMMMMMM", "MMWWWMM", ".MMWMM.", "..M.M.."]
    static let jaeger = ["M.....M", "MMMMMMM", "MWMMMWM", ".MMMMM.", "M.M.M.M"]
    static let spalter = ["..MM.MM..", ".MMM.MMM.", "MMWM.MWMM", "MMMM.MMMM", ".........",
                          "MMMM.MMMM", "MMMM.MMMM", ".MMM.MMM.", "..MM.MM.."]
    static let sprengling = ["...W...", "..MMM..", ".MMMMM.", "MMWMWMM", ".MMMMM.", "..MMM..", "...M..."]
    static let schirmer = ["..SSSSS..", ".SSSSSSS.", "SSMMMMMSS", "SSMWMWMSS", "SSMMMMMSS", "SSSMMMSSS",
                           ".SSSSSSS.", "..S.S.S..", "S.S...S.S"]
    static let trabant = [".M.M.", "MMMMM", ".MWM.", "MMMMM", ".M.M."]
    static let brutmutter = ["....SSSSSSS....", "..SSSMMMMMSSS..", ".SSMMMMMMMMMSS.", "SSMMMWMMMWMMMSS",
                             "SMMMMMMMMMMMMMS", "SMMMMMMMMMMMMMS", "SSMMMMWWWMMMMSS", ".SMMMMMMMMMMMS.",
                             ".SSMMMMMMMMMSS.", "..SSMMMMMMMSS..", "..M.SSSSSSS.M..", ".M..M..M..M..M.",
                             "M...M..M..M...M"]
    static let erfahrung = [".C.", "CWC", ".C."]
    static let heilung = [".W.", "WWW", ".W."]
    static let schild = ["CCC", "C.C", "CCC"]
    static let schub = ["M.M.", ".M.M", "M.M."]
    /// Bahn S2 (Konzept C.4): Bombe 5 × 5 Weiß, Magnetkern 5 × 5 Cyan-Hufeisen, Truhe 7 × 5 mit Cyan-Schloss.
    static let bombe = ["..W..", ".WWW.", "WWWWW", "WWWWW", ".WWW."]
    static let magnetkern = ["CC.CC", "CC.CC", "CC.CC", "CCCCC", "CCCCC"]
    static let truhe = ["LLLLLLL", "LFFFFFL", "LFFCFFL", "LFFCFFL", "LLLLLLL"]
    static let orbit = [".C.", "CWC", ".C."]
    /// Schwarm 2.0: Spurt-Pfeile an den Seitenrändern, zur Mitte gerichtet.
    static let spurtRechts = ["M...", ".M..", "..M.", ".M..", "M..."]
    static let spurtLinks = ["...M", "..M.", ".M..", "..M.", "...M"]
}
