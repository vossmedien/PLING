import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let durchbruchVarianten: [PlingyLabor] = [
        PlingyLabor("durchbruch") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.springe(zu: .durchbruch, punkte: 40) }
            for _ in 0 ..< 300 {
                v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: v.spiel.durchbruch.ballX))
            }
        },
        /// Durchbruch's brick faces (intact, cracked, badly damaged) with a hit flash, splinters and a combo.
        PlingyLabor("hart") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labDurchbruchZiegel() }
        },
        /// Few bricks left: the endgame speed-up and the aim help.
        PlingyLabor("endspurt") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labDurchbruchEndspurt() }
        },
        /// A packet at top speed, for the no-tunnelling proof.
        PlingyLabor("tempo") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labHochgeschwindigkeit() }
        },
        /// Many effects at once: splinters, flash, pop-ups and the boss flicker path.
        PlingyLabor("effekte") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labEffektSzene() }
        },
        /// The Kernziegel's last hit, followed by the slow-motion moment.
        PlingyLabor("letzter") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labLetzterZiegel() }
        },
        /// A seeded level-5 wall with all four kinds: Sprengziegel, Läufer, Sperrziegel and a Werfer about to throw.
        PlingyLabor("ziegelarten") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labDurchbruchArten() }
        },
        /// The Kernziegel over the last four bricks, with its shield row and the bar of its hits.
        PlingyLabor("kern") { v in
            v.laborModus(.durchbruch)
            v.lauf.laborSpiel { $0.labKernziegel() }
        },
    ]
}

// MARK: Bild, HUD, Eingabe

extension PlingySpielView {
    func durchbruchZeichnen(_ m: Maler, dunkel: Bool, deckung: CGFloat, spiel: PlingySpiel) {
        let durchbruch = spiel.durchbruch
        for index in durchbruch.ziegel.indices {
            ziegelZeichnen(m, durchbruch.ziegel[index], deckung: deckung, zeit: spiel.effektZeit,
                           gesperrt: durchbruch.istGesperrt(index), warnt: durchbruch.werferWarnt)
        }
        if let kern = durchbruch.kern { kernZeichnen(m, kern, deckung: deckung, zeit: spiel.effektZeit) }
        for paket in durchbruch.pakete {
            let y = vorschau(paket.y, 55)
            m.fuellen(paket.x - 2, y - 2, 4, 4, farben.magenta, deckung: deckung)
            m.fuellen(paket.x - 1, y - 1, 2, 2, farben.text, deckung: deckung * 0.6)
        }
        // A ball waiting for the serve lies still: no look-ahead, no trail.
        let liegt = spiel.durchbruch.aufschlag > 0
        let tempo = liegt ? 0 : spiel.durchbruch.tempoFaktor
        for ball in spiel.durchbruch.baelle {
            let ballX = vorschau(ball.x, ball.vx * tempo)
            let ballY = vorschau(ball.y, ball.vy * tempo)
            if !ruhig, !liegt {
                for index in 1 ... 3 {
                    m.fuellen(ballX - ball.vx * 0.004 * Double(index) - 1.2,
                              ballY - ball.vy * 0.004 * Double(index) - 1.2,
                              2.4, 2.4, farben.cyan, deckung: deckung * (0.24 / Double(index)))
                }
            }
            m.fuellen(ballX - 2, ballY - 2, 4, 4, farben.text, deckung: deckung)
            m.fuellen(ballX - 3, ballY - 2, 1, 4, farben.magenta, deckung: deckung)
            m.fuellen(ballX + 2, ballY - 2, 1, 4, farben.cyan, deckung: deckung)
            // C.3: der Glutball trägt eine Cyan-Spur, die Zeitlupe einen ruhigen Hof.
            if durchbruch.glutRest > 0 {
                m.fuellen(ballX - 1, ballY - ball.vy * 0.01 - 1, 2, 2, farben.cyan, deckung: deckung * 0.8)
            }
            if durchbruch.bremseRest > 0 {
                m.fuellen(ballX - 3.5, ballY - 3.5, 7, 7, farben.cyan, deckung: deckung * 0.18)
            }
        }
        for funke in spiel.durchbruch.funken {
            let y = vorschau(funke.y, 30)
            m.fuellen(funke.x - 1.4, y - 1.4, 2.8, 2.8, farben.cyan, deckung: deckung)
            m.fuellen(funke.x - 0.4, y + 1.2, 1.0, 1.0, farben.magenta, deckung: deckung * 0.8)
        }
        for powerUp in spiel.durchbruch.powerUps {
            powerUpZeichnen(m, powerUp, deckung: deckung)
        }
        schlaeger(m, dunkel: dunkel, x: durchbruch.x, y: 158,
                  breite: durchbruch.wirkBreite, hochkant: false, deckung: deckung)
        // C.3: zwei Cyan-Zellen an den Schlägerenden, solange der Laser läuft.
        if durchbruch.laserRest > 0 {
            let halb = durchbruch.wirkBreite / 2
            m.fuellen(durchbruch.x - halb, 156, 1.6, 3, farben.cyan, deckung: deckung)
            m.fuellen(durchbruch.x + halb - 1.6, 156, 1.6, 3, farben.cyan, deckung: deckung)
        }
        // C.3: der Magnetschläger trägt einen weißen Rand.
        if durchbruch.magnetRest > 0 {
            let halb = durchbruch.wirkBreite / 2
            m.fuellen(durchbruch.x - halb, 155.6, durchbruch.wirkBreite, 0.8, farben.text, deckung: deckung * 0.9)
        }
        // C.3: das Fangnetz liegt als Cyan-Linie am Boden, bis es auslöst.
        if durchbruch.fangnetz {
            m.fuellen(8, 174, 84, 0.8, farben.cyan, deckung: deckung * 0.8)
        }
        if durchbruch.schmalRest > 0 {
            // A Werfer's packet narrowed the paddle: magenta ends mark the lost width.
            let halb = durchbruch.wirkBreite / 2
            m.fuellen(durchbruch.x - halb - 1.2, 157, 1.2, 3, farben.magenta, deckung: deckung * 0.8)
            m.fuellen(durchbruch.x + halb, 157, 1.2, 3, farben.magenta, deckung: deckung * 0.8)
        }
        // C.3: die laufenden Items sind am Schläger und am Boden zu sehen.
        if durchbruch.laserRest > 0 {
            m.fuellen(durchbruch.x - durchbruch.wirkBreite / 2 - 1.4, 156, 1.4, 3, farben.cyan, deckung: deckung)
            m.fuellen(durchbruch.x + durchbruch.wirkBreite / 2, 156, 1.4, 3, farben.cyan, deckung: deckung)
        }
        if durchbruch.fangnetz {
            m.fuellen(4, 176, 92, 0.8, farben.cyan, deckung: deckung * 0.8)
        }
        if durchbruch.magnetRest > 0 {
            m.fuellen(durchbruch.x - durchbruch.wirkBreite / 2, 155, durchbruch.wirkBreite, 0.7, farben.text,
                      deckung: deckung)
        }
        if durchbruch.glutRest > 0 {
            for ball in durchbruch.baelle {
                let ballX = vorschau(ball.x, ball.vx * durchbruch.tempoFaktor)
                let ballY = vorschau(ball.y, ball.vy * durchbruch.tempoFaktor)
                m.fuellen(ballX - 4, ballY - 1, 2, 2, farben.cyan, deckung: deckung * 0.8)
            }
        }
        if durchbruch.bremseRest > 0 {
            m.fuellen(94, 172, 4, 4, farben.cyan, deckung: deckung)
            m.fuellen(95, 173, 1, 2, farben.grund, deckung: deckung)
        }
    }

    /// The Kernziegel: a steel frame around a magenta core that grows in while it builds up, flashes on a hit and
    /// announces its next shield row; the bar above the floor shows the hits it still takes.
    func kernZeichnen(_ m: Maler, _ kern: PlingySpiel.Kern, deckung: CGFloat, zeit: Double) {
        let breite = PlingySpiel.Kern.breite
        let hoehe = PlingySpiel.Kern.hoehe
        let wachsen = 1 - kern.aufbau / PlingySpiel.Kern.aufbauDauer
        let w = breite * wachsen
        let h = hoehe * wachsen
        let x = kern.x + (breite - w) / 2
        let y = kern.y + (hoehe - h) / 2
        m.fuellen(x, y, w, h, farben.stahl, deckung: deckung)
        m.fuellen(x + 1.4, y + 1.4, max(0, w - 2.8), max(0, h - 2.8), farben.stahlDunkel, deckung: deckung)
        let puls = ruhig ? 0.5 : 0.5 + 0.5 * sin(zeit * 6)
        m.fuellen(x + 4, y + 2.6, max(0, w - 8), max(0, h - 5.2), farben.magenta,
                  deckung: deckung * CGFloat(0.75 + 0.25 * puls))
        for (dx, dy) in [(0.4, 0.4), (w - 1.6, 0.4), (0.4, h - 1.6), (w - 1.6, h - 1.6)] where wachsen >= 1 {
            m.fuellen(x + dx, y + dy, 1.2, 1.2, farben.text, deckung: deckung * 0.8)
        }
        if kern.blitz > 0 { m.fuellen(x, y, w, h, farben.text, deckung: deckung * 0.7) }
        if kern.schildWarnt, ruhig || Int(zeit * 10) % 2 == 0 {
            m.fuellen(kern.x, kern.schildY + 1, breite, 1, farben.cyan, deckung: deckung * 0.6)
        }
        let anteil = Double(kern.treffer) / Double(max(1, kern.maxTreffer))
        m.fuellen(10, 172, 80, 1.6, farben.linie, deckung: deckung)
        m.fuellen(10, 172, 80 * anteil, 1.6, farben.magenta, deckung: deckung)
        m.fuellen(9, 171.4, 1, 2.8, farben.stahl, deckung: deckung)
        m.fuellen(90, 171.4, 1, 2.8, farben.stahl, deckung: deckung)
    }

    func ziegelZeichnen(_ m: Maler, _ ziegel: PlingySpiel.Ziegel, deckung: CGFloat, zeit: Double,
                        gesperrt: Bool = false, warnt: Bool = false) {
        switch ziegel.art {
        case .normal, .spreng:
            let farbe = (Int(ziegel.x) / 12) % 2 == 0 ? farben.magenta : farben.cyan
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farbe, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 0.8, farben.text, deckung: deckung * 0.35)
            if ziegel.art == .spreng {
                // Sprengziegel: a white cross.
                let mx = ziegel.x + ziegel.breite / 2
                let my = ziegel.y + ziegel.hoehe / 2
                m.fuellen(mx - 3, my - 0.5, 6, 1, farben.text, deckung: deckung)
                m.fuellen(mx - 0.5, my - 2.2, 1, 4.4, farben.text, deckung: deckung)
            }
        case .laeufer:
            // Läufer: a magenta frame and two walk frames.
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farben.magenta, deckung: deckung)
            m.fuellen(ziegel.x + 0.8, ziegel.y + 0.8, ziegel.breite - 1.6, ziegel.hoehe - 1.6, farben.flaeche,
                      deckung: deckung)
            let bild = ruhig ? 0 : Int(max(0, zeit) / 0.25) % 2
            for fuss in 0 ..< 3 {
                let fx = ziegel.x + 2 + Double(fuss) * (ziegel.breite - 5) / 2 + (bild == 0 ? 0 : 0.8)
                m.fuellen(fx, ziegel.y + ziegel.hoehe - 2, 1.2, 1.2, farben.cyan, deckung: deckung)
            }
            if ziegel.treffer < 2 {
                m.fuellen(ziegel.x + ziegel.breite * 0.45, ziegel.y + 1, 0.7, 3, farben.text, deckung: deckung * 0.6)
            }
        case .sperr:
            // Sperrziegel: steel with rivets as four cells; once free it loses its rivets and shows a crack.
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farben.stahl, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 1.0, farben.text, deckung: deckung * 0.5)
            if gesperrt {
                for (dx, dy) in [(0.8, 0.8), (ziegel.breite - 2, 0.8), (0.8, ziegel.hoehe - 2),
                                 (ziegel.breite - 2, ziegel.hoehe - 2)] {
                    m.fuellen(ziegel.x + dx, ziegel.y + dy, 1.2, 1.2, farben.stahlDunkel, deckung: deckung)
                }
            } else {
                m.fuellen(ziegel.x + ziegel.breite * 0.4, ziegel.y + 1, 0.7, 3.4, farben.magenta, deckung: deckung)
            }
        case .werfer:
            // Werfer: a dark muzzle at the bottom that blinks before a throw.
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farben.stahlDunkel, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 0.8, farben.magenta, deckung: deckung)
            let mx = ziegel.x + ziegel.breite / 2
            let blinkt = warnt && (ruhig || Int(zeit * 10) % 2 == 0)
            m.fuellen(mx - 1.8, ziegel.y + ziegel.hoehe - 2.2, 3.6, 2.2, blinkt ? farben.magenta : farben.grund,
                      deckung: deckung)
            for index in 0 ..< max(0, ziegel.treffer) {
                m.fuellen(ziegel.x + 1 + Double(index) * 1.5, ziegel.y + 1.4, 1, 1, farben.cyan, deckung: deckung)
            }
        case .kernschild:
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farben.stahl, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 0.8, farben.cyan, deckung: deckung)
        case .glitch:
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, farben.flaeche, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 1.2, farben.magenta, deckung: deckung)
            m.fuellen(ziegel.x + 1, ziegel.y + 2.2, ziegel.breite - 2, 0.8, farben.cyan, deckung: deckung)
            let puls = ruhig ? 0.5 : 0.5 + 0.5 * sin(zeit * 8 + ziegel.x)
            m.fuellen(ziegel.x + ziegel.breite / 2 - 1.2, ziegel.y + 1.5, 2.4, 2.4, farben.text,
                      deckung: deckung * CGFloat(0.45 + 0.55 * puls))
        case .hart:
            // Intact → cracked → badly damaged: each state has its own face and its own number of pips.
            let rest = ziegel.treffer
            let basis = rest >= 3 ? farben.stahl : (rest == 2 ? farben.stahlDunkel : farben.flaeche)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, ziegel.hoehe, basis, deckung: deckung)
            m.fuellen(ziegel.x, ziegel.y, ziegel.breite, 1.0, farben.text, deckung: deckung * 0.55)
            m.fuellen(ziegel.x, ziegel.y + ziegel.hoehe - 0.8, ziegel.breite, 0.8, farben.magenta,
                      deckung: deckung * 0.55)
            if rest >= 3 {
                for (dx, dy) in [(2.2, 2.0), (ziegel.breite - 3.2, 2.0), (ziegel.breite / 2 - 0.6, 3.4)] {
                    m.fuellen(ziegel.x + dx, ziegel.y + dy, 1.2, 1.2, farben.text, deckung: deckung * 0.7)
                }
            } else if rest == 2 {
                m.fuellen(ziegel.x + ziegel.breite * 0.32, ziegel.y + 1.2, 0.7, 2.6, farben.text,
                          deckung: deckung * 0.7)
                m.fuellen(ziegel.x + ziegel.breite * 0.40, ziegel.y + 3.0, 0.7, 1.6, farben.text,
                          deckung: deckung * 0.55)
            } else {
                m.fuellen(ziegel.x + ziegel.breite * 0.18, ziegel.y + 0.9, 0.7, 3.6, farben.text,
                          deckung: deckung * 0.7)
                m.fuellen(ziegel.x + ziegel.breite * 0.52, ziegel.y + 0.7, 0.7, 3.8, farben.text,
                          deckung: deckung * 0.65)
                m.fuellen(ziegel.x + ziegel.breite - 3.4, ziegel.y + ziegel.hoehe - 2.2, 2.2, 1.6,
                          farben.flaeche, deckung: deckung)
            }
            for index in 0 ..< max(0, rest) {
                m.fuellen(ziegel.x + ziegel.breite - 1.4 - Double(index) * 1.5, ziegel.y + 1.1,
                          1.0, 1.0, farben.cyan, deckung: deckung)
            }
        }
    }

    func powerUpZeichnen(_ m: Maler, _ powerUp: PlingySpiel.PowerUp, deckung: CGFloat) {
        let y = vorschau(powerUp.y, 34)
        m.fuellen(powerUp.x - 4, y - 3, 8, 6, farben.text, deckung: deckung)
        m.fuellen(powerUp.x - 4, y - 3, 8, 1.2, farben.cyan, deckung: deckung)
        switch powerUp.art {
        case .mehrfachball:
            m.fuellen(powerUp.x - 2.6, y - 1.2, 1.6, 1.6, farben.magenta, deckung: deckung)
            m.fuellen(powerUp.x - 0.2, y - 1.2, 1.6, 1.6, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x + 2.0, y - 1.2, 1.6, 1.6, farben.magenta, deckung: deckung)
        case .durchschlag:
            m.fuellen(powerUp.x - 2.6, y - 0.4, 4.6, 0.8, farben.magenta, deckung: deckung)
            m.fuellen(powerUp.x + 0.8, y - 1.8, 1.2, 1.4, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x + 0.8, y + 0.6, 1.2, 1.4, farben.cyan, deckung: deckung)
        case .breitband:
            m.fuellen(powerUp.x - 2.8, y - 0.8, 5.6, 1.6, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x - 2.8, y + 1.4, 5.6, 0.8, farben.magenta, deckung: deckung)
        case .laser:
            // Laser: zwei Cyan-Striche an den Schlägerenden (C.3).
            m.fuellen(powerUp.x - 2.6, y - 0.5, 2.6, 1.0, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x, y - 0.5, 2.6, 1.0, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x - 0.4, y + 1.2, 0.8, 1.4, farben.text, deckung: deckung)
        case .fangnetz:
            // Fangnetz: eine Cyan-Linie am Boden.
            m.fuellen(powerUp.x - 2.8, y + 0.6, 5.6, 0.8, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x - 2.8, y + 1.6, 5.6, 0.6, farben.text, deckung: deckung * 0.7)
        case .magnet:
            // Magnetschläger: ein weißer Ring über dem Schläger.
            m.fuellen(powerUp.x - 2.6, y - 1.4, 5.2, 0.8, farben.text, deckung: deckung)
            m.fuellen(powerUp.x - 2.6, y + 0.6, 0.8, 1.8, farben.text, deckung: deckung)
            m.fuellen(powerUp.x + 1.8, y + 0.6, 0.8, 1.8, farben.text, deckung: deckung)
        case .glutball:
            // Glutball: ein weißer Ball mit Cyan-Spur.
            m.fuellen(powerUp.x - 1.6, y - 1.6, 3.2, 3.2, farben.text, deckung: deckung)
            m.fuellen(powerUp.x - 2.8, y + 1.6, 5.6, 0.6, farben.cyan, deckung: deckung)
        case .zeitlupe:
            // Zeitlupe: eine kleine Cyan-Uhr.
            m.fuellen(powerUp.x - 2.2, y - 2.2, 4.4, 4.4, farben.cyan, deckung: deckung)
            m.fuellen(powerUp.x - 0.5, y - 1.2, 1.0, 2.2, farben.grund, deckung: deckung)
            m.fuellen(powerUp.x - 0.5, y - 0.4, 1.8, 1.0, farben.grund, deckung: deckung)
        }
    }

    /// The goal bar and, from two hits in a row, the combo under it.
    @ViewBuilder
    var durchbruchZielLeiste: some View {
        zielBalken
        if spiel.durchbruch.kombo >= 2 {
            Text("×\(spiel.durchbruch.kombo)")
                .font(.system(.caption, design: .monospaced).weight(.heavy))
                .foregroundStyle(farben.cyan)
                .modifier(PlingyVersatz(aktiv: !ruhig))
                .accessibilityLabel(PlingyText.format("plingy.ansage.kombo", "\(spiel.durchbruch.kombo)"))
        }
    }

    /// Der Tipp geht als Teil der ganzen Eingabe an den Kern (U5): Er schlägt ein Paket auf, das nach einem
    /// Lebensverlust auf dem Schläger liegt. Eine Trefferpause beendet er nicht (`PlingyDurchlaufRegeln.tippWirkt`).
    var durchbruchNimmtTipp: Bool { true }
}
