import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let abwehrVarianten: [PlingyLabor] = [
        PlingyLabor("abwehr") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel { $0.labAbwehrSzene() }
        },
        PlingyLabor("abwehr-gegner") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel { $0.labAbwehrGegner() }
        },
        PlingyLabor("boss") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel {
                $0.springe(zu: .abwehr, punkte: 30)
                $0.labBoss()
            }
            for _ in 0 ..< 40 {
                v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: v.autopilotAbwehr(v.spiel)))
            }
        },
        PlingyLabor("boss-phase2") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel { $0.labBossPhase(2) }
        },
        PlingyLabor("boss-phase3") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel { $0.labBossPhase(3) }
        },
        PlingyLabor("abwehr-items") { v in
            v.laborModus(.abwehr)
            v.lauf.laborSpiel { $0.labAbwehrItems() }
        },
    ]
}

// MARK: Muster

/// The defence's figures (Konzept C.2), one cell per character as in `PlingyMuster`.
enum PlingyAbwehrMuster {
    static let zickzack = ["MMMMM", "...M.", "..M..", ".M...", "MMMMM"]
    /// The Klotz intact, with one crack and with two; the crack is a gap in the steel.
    static let klotz = [
        ["SSSSSSSSS", "SSSSSSSSS", "SSSMMMSSS", "SSSMMMSSS", "SSSMMMSSS", "SSSSSSSSS", "SSSSSSSSS"],
        ["SS.SSSSSS", "SSS.SSSSS", "SSSMMMSSS", "SSSMMMSSS", "SSSMMMSSS", "SSSSSSSSS", "SSSSSSSSS"],
        ["SS.SSSSSS", "SSS.SSSSS", "SSSM.MSSS", "SSSMMMSSS", "SSSMMMSSS", "SSSSSS.SS", "SSSSS.SSS"],
    ]
    static let zwilling = ["MMM.MMM", "MWM.MWM", "MMM.MMM", "MMM.MMM", ".M...M."]
    static let teil = ["MMM", "MWM", "MMM"]
    /// The Störer's body; its white muzzle is drawn on its own, so it can warn before a shot.
    static let stoerer = [".MMMMM.", "MMCMCMM", "MMMMMMM", "MMMMMMM", ".MM.MM."]
    static let krone = ["M.M.M", "MMMMM"]
    /// Das Zeichen eines Items auf seinem Fund (C.2); „W“ ist ein gesetzter Pixel.
    static func item(_ item: PlingySpiel.Abwehr.Item) -> [String] {
        switch item {
        case .doppelschuss: ["W.W", "W.W", "W.W"]
        case .schnellfeuer: ["..W", ".W.", "W.."]
        case .schild: [".W.", "WWW", ".W."]
        case .rauschloescher: ["W.W", ".W.", "W.W"]
        case .durchschuss: ["W..", "WWW", "W.."]
        }
    }
}

// MARK: Bild, HUD, Eingabe

extension PlingySpielView {
    func abwehrZeichnen(_ m: Maler, dunkel: Bool, deckung: CGFloat, spiel: PlingySpiel) {
        // The hold after a phase change freezes the picture: no interpolation between steps then.
        let bewegt = spiel.abwehr.halt > 0 ? 0.0 : 1.0
        let pixel = PlingyModusPixel(m: m, farben: farben, dunkel: dunkel, ruhig: ruhig, zeit: spiel.effektZeit,
                                     deckung: deckung)
        for fund in spiel.abwehr.hilfen.funde {
            // Ein Fund ist eine kleine Kiste mit dem Zeichen seines Items (C.2); sie blinkt, damit sie im Flug auffällt.
            let x = fund.x
            let y = vorschau(fund.y, PlingySpiel.Abwehr.fundTempo * bewegt)
            let farbe = itemFarbe(fund.item)
            let an = ruhig || Int(spiel.effektZeit * 6) % 2 == 0
            m.fuellen(x - 3.4, y - 3.4, 6.8, 6.8, farben.flaeche, deckung: deckung)
            m.fuellen(x - 3.8, y - 3.8, 7.6, 0.9, farbe, deckung: deckung * (an ? 1 : 0.45))
            m.fuellen(x - 3.8, y + 2.9, 7.6, 0.9, farbe, deckung: deckung * (an ? 1 : 0.45))
            for (zeile, text) in PlingyAbwehrMuster.item(fund.item).enumerated() {
                for (spalte, zeichen) in Array(text).enumerated() where zeichen == "W" {
                    m.fuellen(x - 2.4 + Double(spalte) * 1.7, y - 2.4 + Double(zeile) * 1.7, 1.4, 1.4,
                              farbe, deckung: deckung)
                }
            }
        }
        for schuss in spiel.abwehr.geschosse {
            // Fan shots travel sideways too; the shot leans with its flight.
            let x = vorschau(schuss.x, schuss.vx * bewegt)
            let y = vorschau(schuss.y, schuss.vy * bewegt)
            let neigung = schuss.vx / max(1, abs(schuss.vy)) * 3
            let farbe = schuss.feindlich ? farben.magenta : farben.cyan
            m.fuellen(x - 0.9, y - 3, 1.8, 6, farbe, deckung: deckung)
            m.fuellen(x - 0.5 - neigung, y - 5 * (schuss.vy < 0 ? 1 : -0.2), 1.0, 1.5, farbe, deckung: deckung * 0.6)
        }
        let fallTempo = PlingySpiel.abwehrFallTempo(stufe: spiel.stufe)
        for gegner in spiel.abwehr.gegner {
            gegnerZeichnen(m, pixel, gegner, fallTempo: fallTempo * bewegt, deckung: deckung, zeit: spiel.effektZeit)
        }
        if let boss = spiel.abwehr.boss {
            bossZeichnen(m, pixel, boss, deckung: deckung, zeit: spiel.effektZeit)
        }
        if spiel.abwehr.hilfen.schild {
            // Das Schild steht als Bogen vor dem Aufsatz; es hält genau einen Treffer ab (C.2).
            let px = spiel.abwehr.x
            for (index, punkt) in [(-8.0, 154.0), (-5.0, 151.0), (0.0, 150.0), (5.0, 151.0), (8.0, 154.0)]
                .enumerated() {
                let breite = index == 2 ? 3.2 : 2.6
                m.fuellen(px + punkt.0 - breite / 2, punkt.1, breite, 2.2, farben.cyan, deckung: deckung * 0.9)
            }
        }
        schlaeger(m, dunkel: dunkel, x: spiel.abwehr.x, y: 160, breite: 14, hochkant: true, deckung: deckung)
    }

    private func gegnerZeichnen(_ m: Maler, _ pixel: PlingyModusPixel, _ gegner: PlingySpiel.Gegner, fallTempo: Double,
                                deckung: CGFloat, zeit: Double) {
        let steht = gegner.art == .stoerer && gegner.y >= 60
        let y = steht ? gegner.y : vorschau(gegner.y, fallTempo * gegner.art.tempo)
        let x = gegner.x
        switch gegner.art {
        case .spam:
            // Die Pixel der Sturmwelle (D.1) tragen einen weißen Rand, damit die V-Form lesbar bleibt.
            let farbe = gegner.welle ? farben.text : (gegner.magenta ? farben.magenta : farben.cyan)
            m.fuellen(x - gegner.breite / 2, y - gegner.hoehe / 2, gegner.breite, gegner.hoehe,
                      farbe, deckung: deckung)
            m.fuellen(x - gegner.breite / 2, y - gegner.hoehe / 2, gegner.breite, 1,
                      gegner.welle ? farben.magenta : farben.linie, deckung: deckung)
        case .zickzack:
            // A trail of two cells against its side step (none in calm mode).
            let richtung = gegner.zielX - x
            if !ruhig, abs(richtung) > 0.5 {
                let r = richtung > 0 ? -1.0 : 1.0
                pixel.muster(PlingyAbwehrMuster.zickzack, x + r * 2.4, y - 1, zelle: 1.2, deckung: 0.35)
                pixel.muster(PlingyAbwehrMuster.zickzack, x + r * 1.2, y - 0.5, zelle: 1.2, deckung: 0.6)
            }
            pixel.muster(PlingyAbwehrMuster.zickzack, x, y, zelle: 1.2)
        case .klotz:
            let risse = min(2, max(0, gegner.art.treffer - gegner.treffer))
            pixel.muster(PlingyAbwehrMuster.klotz[risse], x, y, zelle: gegner.breite / 9)
        case .zwilling:
            pixel.muster(PlingyAbwehrMuster.zwilling, x, y, zelle: gegner.breite / 7)
        case .teil:
            pixel.muster(PlingyAbwehrMuster.teil, x, y, zelle: gegner.breite / 3)
        case .stoerer:
            pixel.muster(PlingyAbwehrMuster.stoerer, x, y, zelle: gegner.breite / 7)
            // The muzzle warns half a second before the shot: it blinks, in calm mode it lights up steady and wide.
            let warnt = steht && gegner.takt < 0.5
            let an = !warnt || ruhig || Int(zeit * 12) % 2 == 0
            let breite = warnt ? 2.4 : 1.2
            m.fuellen(x - breite / 2, y + gegner.hoehe / 2 - 0.4, breite, warnt ? 2.4 : 1.2, farben.text,
                      deckung: deckung * (an ? 1 : 0.3))
        }
    }

    /// Das Zeichen im Fund nennt die Hilfe (Konzept C.2).
    private func itemMarke(_ m: Maler, _ item: PlingySpiel.Abwehr.Item, x: Double, y: Double, deckung: CGFloat) {
        let farbe = item == .schild || item == .doppelschuss ? farben.cyan : farben.text
        switch item {
        case .doppelschuss:
            m.fuellen(x - 1.2, y - 1.8, 1.0, 3.6, farbe, deckung: deckung)
            m.fuellen(x + 0.2, y - 1.8, 1.0, 3.6, farbe, deckung: deckung)
        case .schnellfeuer:
            for dx in [-1.4, 0.0] { m.fuellen(x + dx, y - 1.6, 1.0, 3.2, farbe, deckung: deckung) }
        case .schild:
            m.fuellen(x - 1.4, y - 1.4, 2.8, 2.8, farbe, deckung: deckung * 0.85)
            m.fuellen(x - 2.0, y - 2.0, 4.0, 0.8, farbe, deckung: deckung)
        case .rauschloescher:
            m.fuellen(x - 1.8, y - 0.5, 3.6, 1.0, farbe, deckung: deckung)
        case .durchschuss:
            m.fuellen(x - 0.5, y - 1.8, 1.0, 3.6, farbe, deckung: deckung)
            m.fuellen(x - 1.8, y - 1.8, 0.9, 0.9, farbe, deckung: deckung)
            m.fuellen(x + 1.0, y - 1.8, 0.9, 0.9, farbe, deckung: deckung)
        }
    }

    private func bossZeichnen(_ m: Maler, _ pixel: PlingyModusPixel, _ boss: PlingySpiel.Boss, deckung: CGFloat,
                              zeit: Double) {
        // The build-up: the block scales and fades in, and damage makes it flicker.
        let aufbau = boss.aufbau
        let wackeln = (boss.blitz > 0 && !ruhig) ? (Int(zeit * 60) % 2 == 0 ? 1.5 : -1.5) : 0
        let skala = boss.skala(ruhig: ruhig)
        let breite = boss.breite * skala
        let hoehe = boss.hoehe * skala
        let x = boss.x + wackeln
        let tempo = boss.phase >= 2 ? farben.text : farben.magenta
        m.fuellen(x - breite / 2, boss.y - hoehe / 2, breite, hoehe, farben.flaeche, deckung: deckung * aufbau)
        m.fuellen(x - breite / 2, boss.y - hoehe / 2, breite, 1.6, farben.magenta, deckung: deckung * aufbau)
        m.fuellen(x - breite / 2, boss.y + hoehe / 2 - 1.6, breite, 1.6, farben.magenta, deckung: deckung * aufbau)
        for (dx, dy) in [(-12.0, -2.0), (12.0, -2.0), (-6.0, 6.0), (6.0, 6.0)] {
            m.fuellen(x + dx * skala - 2.5 * skala, boss.y + dy * skala - 2.5 * skala, 5 * skala, 5 * skala,
                      farben.magenta, deckung: deckung * aufbau)
        }
        m.fuellen(x - 14 * skala, boss.y - 2, 28 * skala, 3, farben.cyan, deckung: deckung * aufbau)
        // From phase 2 on his eyes burn white: he is faster now.
        if boss.phase >= 2 {
            for dx in [-12.0, 12.0] { m.fuellen(x + dx - 1, boss.y - 3, 2, 2, tempo, deckung: deckung * aufbau) }
        }
        guard boss.auftritt <= 0 else { return }
        // The crown is the weak spot: the middle four units, marked as a column and topped by the crown itself.
        // Phase 2 makes it blink, phase 3 burns it white, a hit in it flashes white.
        let halb = PlingySpiel.Boss.kroneHalb
        m.fuellen(x - halb, boss.y - hoehe / 2 + 1.6, halb * 2, hoehe - 3.2, farben.text, deckung: deckung * 0.12)
        let weiss = boss.kroneBlitz > 0 || boss.phase >= 3
            || (boss.phase == 2 && !ruhig && Int(zeit * 4) % 2 == 0)
        let krone = weiss ? PlingyAbwehrMuster.krone.map { $0.replacingOccurrences(of: "M", with: "W") }
            : PlingyAbwehrMuster.krone
        pixel.muster(krone, x, boss.y - hoehe / 2 - 0.8, zelle: halb * 2 / 5,
                     deckung: boss.phase == 2 && ruhig ? 0.7 : 1)
        if boss.kroneBlitz > 0 {
            m.fuellen(x - halb - 1, boss.y - hoehe / 2 - 3, halb * 2 + 2, 4, farben.text, deckung: deckung * 0.35)
        }
    }

    private func itemFarbe(_ item: PlingySpiel.Abwehr.Item) -> Color {
        switch item {
        case .doppelschuss: farben.cyan
        case .schnellfeuer: farben.magenta
        case .schild: farben.text
        case .rauschloescher: farben.sekundaer
        case .durchschuss: farben.cyan
        }
    }

    func autopilotAbwehr(_ spiel: PlingySpiel) -> Double {
        if let boss = spiel.abwehr.boss { return boss.x }
        return spiel.abwehr.gegner.min { $0.y > $1.y }?.x ?? 50
    }

    /// The goal bar; while the Rauschkönig stands, his bar follows with marks where his phases begin (Konzept D.1).
    @ViewBuilder
    var abwehrZielLeiste: some View {
        zielBalken
        if let boss = lauf.spiel?.abwehr.boss, boss.auftritt <= 0 {
            bossLeiste(boss)
        }
    }

    private func bossLeiste(_ boss: PlingySpiel.Boss) -> some View {
        let anteil = CGFloat(max(0, boss.treffer)) / CGFloat(max(1, boss.maxTreffer))
        return ZStack(alignment: .leading) {
            Rectangle().fill(farben.linie).frame(width: 64, height: 3)
            Rectangle().fill(farben.magenta).frame(width: 64 * anteil, height: 3)
            ForEach(boss.schwellen, id: \.self) { schwelle in
                // A mark stands out until its phase has begun.
                Rectangle().fill(anteil < CGFloat(schwelle) ? farben.sekundaer : farben.text)
                    .frame(width: 1.5, height: 7)
                    .offset(x: 64 * CGFloat(schwelle) - 0.75)
            }
        }
        .frame(height: 7)
        .padding(.vertical, 1)
        .accessibilityElement()
        .accessibilityLabel(boss.leistenAnsage())
        .accessibilityValue("\(Int((anteil * 100).rounded())) %")
    }

    /// A tap fires the extra shot.
    var abwehrNimmtTipp: Bool { true }
}
