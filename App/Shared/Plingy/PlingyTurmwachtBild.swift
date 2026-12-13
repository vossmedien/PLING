import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let turmwachtVarianten: [PlingyLabor] = [
        /// Aufbau: zwei Türme gesetzt, der dritte Platz wartet, Reichweiten sichtbar.
        PlingyLabor("turmwacht") { v in
            v.laborModus(.turmwacht)
            for _ in 0 ..< 2 { turmwachtBotSetzen(v) }
            for _ in 0 ..< 90 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        /// Die Welle nach `--sekunden` (Standard 4) mit den drei Türmen des Bots.
        PlingyLabor("turmwachtwelle") { v in
            turmwachtWelle(v, sekunden: v.laborZahl("--sekunden") ?? 4)
        },
        /// Der angekündigte Pfadschwenk: der neue Abschnitt gestrichelt, das Banner läuft.
        PlingyLabor("turmwachtschwenk") { v in
            turmwachtWelle(v, sekunden: PlingyTurmwacht.ankuendigungZeit + 0.6)
        },
        /// Der Rauschkönig auf dem Pfad, mit Leiste.
        PlingyLabor("turmwachtkoenig") { v in
            turmwachtWelle(v, sekunden: Double(PlingyTurmwacht.pixelAnzahl) * PlingyTurmwacht.spawnTakt + 4)
        },
    ]

    @MainActor
    private static func turmwachtBotSetzen(_ v: PlingySpielView) {
        guard let t = v.lauf.turmwacht, let wahl = PlingyTurmwacht.Bot.setzen(t) else { return }
        v.lauf.turmwachtArt(wahl.art)
        v.lauf.turmwachtSetzen(wahl.platz)
    }

    @MainActor
    private static func turmwachtWelle(_ v: PlingySpielView, sekunden: Double) {
        v.laborModus(.turmwacht)
        for _ in 0 ..< PlingyTurmwacht.turmGrenze { turmwachtBotSetzen(v) }
        v.lauf.turmwachtLos()
        for _ in 0 ..< Int(sekunden * 60) where v.lauf.modus == .turmwacht && v.lauf.wechsel == nil {
            v.lauf.schritt(dt: 1.0 / 60)
        }
    }
}

// MARK: HUD, Eingabe

extension PlingySpielView {
    var turmwachtZielLeiste: some View { zielBalken }

    /// Türme setzt man über die Platzknöpfe (`turmwachtPlaetze`); ein Tipp ins Feld wirkt sonst nicht.
    var turmwachtNimmtTipp: Bool { false }
}

// MARK: Bild

extension PlingyModusBild {
    /// Turmwacht: Pfad, Quelle und Postfach (Plingy), Turmplätze, Türme mit Reichweite, Pixel und der Rauschkönig.
    func turmwacht(_ t: PlingyTurmwacht, deckung: CGFloat) {
        pixel(deckung).turmwacht(t)
    }
}

extension PlingyModusPixel {
    // MARK: Turmwacht

    func turmwacht(_ t: PlingyTurmwacht) {
        for y in stride(from: 6.0, to: 170, by: 10) {
            for x in stride(from: 5.0, to: 100, by: 10) {
                m.fuellen(x, y, 0.5, 0.5, farben.linie, deckung: deckung * 0.45)
            }
        }
        // The path: a wide band with a dashed centre line.
        strecke(t.pfad, breite: 8, farbe: farben.flaeche, deckung: 1)
        strecke(t.pfad, breite: 0.5, farbe: farben.linie, deckung: 0.9, strich: [1.5, 2])
        if t.schwenkAngekuendigt, let s = t.schwenk {
            // The coming section blinks in magenta, the old corner is crossed out.
            let an = ruhig || Int(t.zeit * 4) % 2 == 0
            let neu = [t.pfad[s.ecke - 1], s.neu, t.pfad[s.ecke + 1]]
            strecke(neu, breite: 8, farbe: farben.magenta, deckung: an ? 0.35 : 0.18)
            strecke(neu, breite: 0.8, farbe: farben.magenta, deckung: 0.95, strich: [2, 2])
            muster(PlingyMuster.bossMarke, s.alt.x, s.alt.y, zelle: 1.6, akzent: farben.magenta)
        }
        let quelle = t.pfad[0]
        muster(PlingyMuster.turmQuelle, quelle.x, quelle.y + 2, zelle: 1.2)
        let postfach = t.postfach
        m.fuellen(postfach.x - 9, postfach.y - 7, 18, 14, farben.flaeche, deckung: deckung)
        plingy(postfach.x, postfach.y, zelle: 1.5)

        let setzbar = t.phase != .vorbei && t.freieTuerme > 0
        for (index, platz) in t.plaetze.enumerated() {
            if let turm = t.turm(auf: index) {
                turmZeichnen(turm, bei: platz, t: t)
            } else if setzbar {
                rahmen(platz.x - 4, platz.y - 4, 8, 8, t.phase == .aufbau ? farben.cyan : farben.linie)
            }
        }
        for p in t.pixel { spamPixel(p) }
        if let koenig = t.pixel.first(where: \.koenig) {
            balken(koenig.x - 9, koenig.y - 9, 18, anteil: Double(koenig.leben) / Double(max(1, koenig.maxLeben)),
                   farbe: farben.magenta, hoehe: 1.2)
        }
    }

    private func turmZeichnen(_ turm: PlingyTurmwacht.Turm, bei platz: PlingyTurmwacht.Punkt, t: PlingyTurmwacht) {
        let farbe: Color = switch turm.art {
        case .netz: farben.stahl
        case .funke: farben.cyan
        case .welle: farben.magenta
        }
        // The range: faint in the wave, clear while building.
        kreis(platz.x, platz.y, radius: turm.art.reichweite, farbe: farbe,
              deckung: t.phase == .aufbau ? 0.55 : 0.18, breite: t.phase == .aufbau ? 0.5 : 0.3)
        m.fuellen(platz.x - 4.5, platz.y - 4.5, 9, 9, farben.grund, deckung: deckung)
        muster(PlingyMuster.turm(turm.art), platz.x, platz.y, zelle: 1.4, akzent: farbe)
        switch turm.art {
        case .funke:
            if turm.puls > 0, let ziel = turm.ziel {
                strecke([platz, ziel], breite: 0.7, farbe: farben.text, deckung: 0.9)
            }
        case .welle:
            if turm.puls > 0 {
                let anteil = 1 - turm.puls / 0.35
                kreis(platz.x, platz.y, radius: turm.art.reichweite * anteil, farbe: farben.magenta,
                      deckung: 0.8 * (1 - anteil * 0.6), breite: 1)
            }
        case .netz:
            break
        }
    }

    private func spamPixel(_ p: PlingyTurmwacht.Pixel) {
        let blitz = p.treffer > 0 && !ruhig
        if p.koenig {
            muster(PlingyMuster.rauschKern, p.x, p.y, zelle: 1.3, deckung: blitz ? 0.6 : 1)
            return
        }
        let groesse = p.gepanzert ? 4.2 : 3.2
        if p.gepanzert { m.fuellen(p.x - groesse / 2, p.y - groesse / 2, groesse, groesse, farben.stahl, deckung: deckung) }
        let kern = p.gepanzert ? 2.4 : groesse
        m.fuellen(p.x - kern / 2, p.y - kern / 2, kern, kern, blitz ? farben.text : farben.magenta, deckung: deckung)
        if p.gebremst {
            m.fuellen(p.x - 2.6, p.y + 2, 1, 1, farben.cyan, deckung: deckung)
            m.fuellen(p.x + 1.6, p.y + 2, 1, 1, farben.cyan, deckung: deckung)
        }
    }

    // MARK: Lines and circles in field units

    private func punkt(_ p: PlingyTurmwacht.Punkt) -> CGPoint {
        CGPoint(x: m.feld.minX + CGFloat(p.x) * m.u, y: m.feld.minY + CGFloat(p.y) * m.u)
    }

    func strecke(_ punkte: [PlingyTurmwacht.Punkt], breite: Double, farbe: Color, deckung extra: CGFloat,
                 strich: [CGFloat] = []) {
        guard let erster = punkte.first else { return }
        var pfad = Path()
        pfad.move(to: punkt(erster))
        for p in punkte.dropFirst() { pfad.addLine(to: punkt(p)) }
        m.ctx.stroke(pfad, with: .color(farbe.opacity(deckung * extra)),
                     style: StrokeStyle(lineWidth: CGFloat(breite) * m.u, lineCap: .square, lineJoin: .miter,
                                        dash: strich.map { $0 * m.u }))
    }

    private func kreis(_ x: Double, _ y: Double, radius: Double, farbe: Color, deckung extra: CGFloat, breite: Double) {
        let mitte = punkt(PlingyTurmwacht.Punkt(x, y))
        let r = CGFloat(radius) * m.u
        m.ctx.stroke(Path(ellipseIn: CGRect(x: mitte.x - r, y: mitte.y - r, width: 2 * r, height: 2 * r)),
                     with: .color(farbe.opacity(deckung * extra)),
                     style: StrokeStyle(lineWidth: CGFloat(breite) * m.u, dash: [1.5 * m.u, 1.5 * m.u]))
    }

    private func rahmen(_ x: Double, _ y: Double, _ breite: Double, _ hoehe: Double, _ farbe: Color) {
        m.fuellen(x, y, breite, 0.6, farbe, deckung: deckung)
        m.fuellen(x, y + hoehe - 0.6, breite, 0.6, farbe, deckung: deckung)
        m.fuellen(x, y, 0.6, hoehe, farbe, deckung: deckung)
        m.fuellen(x + breite - 0.6, y, 0.6, hoehe, farbe, deckung: deckung)
    }
}

extension PlingyMuster {
    static let turmQuelle = ["M.M.M", ".MMM.", "MMWMM", ".MMM.", "M.M.M"]

    static func turm(_ art: PlingyTurmwacht.Turmart) -> [String] {
        switch art {
        case .netz: ["A.A.A", ".A.A.", "A.W.A", ".A.A.", "A.A.A"]
        case .funke: ["..A..", ".AWA.", "AWWWA", ".AWA.", "..A.."]
        case .welle: ["AAAAA", "A...A", "A.W.A", "A...A", "AAAAA"]
        }
    }
}
