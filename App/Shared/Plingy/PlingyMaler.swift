import MNCore
import SwiftUI

// MARK: - Schnittstelle der Modus-Ansichten
//
// Jeder Modus zeichnet sich als reine Funktion seines Simulationszustands in das gemeinsame 100 × 180-Feld:
// `(PlingyMaler, Zustand, deckung) -> Void`. Die Spielansicht (`PlingySpielView`) besitzt Uhr, Kamera, Wechsel,
// Effekte und HUD; eine Modus-Ansicht zeichnet nur ihre Figuren. `deckung` (0 … 1) ist die Kreuzblende des
// Moduswechsels und muss an jede Fläche weitergereicht werden, sonst springt das Bild in der Mitte des Wechsels.
// Bedienelemente außerhalb des Felds (Duell-Karten, Perk-Wahl) liefert `PlingyModusBedienung`.
//
// Jeder Modus zeichnet in seiner eigenen Datei `Plingy<Modus>Bild.swift`: die drei Bestandsmodi (Flug, Abwehr,
// Durchbruch) als Erweiterung von `PlingySpielView`, die drei neuen (Schwarm, Duell, Gewölbe) als
// Erweiterung von `PlingyModusPixel` nach dem Board in `docs/design/plingy-modi/`; `PlingyModusBild` reicht nur
// die Deckung des Moduswechsels weiter. Hier liegen der Pinsel, die Farben, die gemeinsamen Muster und das Brett
// unter allen Modi (Grund, Kamerafahrt, Effekte, Einblendungen).

/// Ein Pinsel für das Spielfeld in Feldeinheiten (100 × 180), pixelgenau gerundet. Eine Referenz statt des
/// werttypigen `GraphicsContext`: in verschachtelten Closures löst dieser sonst Swifts Exklusivitätsprüfung aus.
@MainActor
final class PlingyMaler {
    var ctx: GraphicsContext
    let feld: CGRect
    let u: CGFloat
    let skala: CGFloat

    init(ctx: GraphicsContext, feld: CGRect, skala: CGFloat) {
        self.ctx = ctx
        self.feld = feld
        self.u = feld.width / PlingySpiel.feldBreite
        self.skala = skala
    }

    func runden(_ wert: CGFloat) -> CGFloat { (wert * skala).rounded() / skala }

    func rechteck(_ x: Double, _ y: Double, _ breite: Double, _ hoehe: Double) -> CGRect {
        let x0 = runden(feld.minX + CGFloat(x) * u)
        let y0 = runden(feld.minY + CGFloat(y) * u)
        let x1 = runden(feld.minX + CGFloat(x + breite) * u)
        let y1 = runden(feld.minY + CGFloat(y + hoehe) * u)
        return CGRect(x: x0, y: y0, width: max(x1 - x0, 1 / skala), height: max(y1 - y0, 1 / skala))
    }

    func fuellen(_ x: Double, _ y: Double, _ breite: Double, _ hoehe: Double,
                 _ farbe: Color, deckung: CGFloat = 1) {
        ctx.fill(Path(rechteck(x, y, breite, hoehe)), with: .color(farbe.opacity(deckung)))
    }

    func text(_ inhalt: String, _ x: Double, _ y: Double, _ groesse: Double, _ farbe: Color,
              deckung: CGFloat = 1) {
        ctx.draw(Text(inhalt).font(.system(size: CGFloat(groesse) * u * 1.6, weight: .heavy, design: .monospaced))
            .foregroundStyle(farbe.opacity(deckung)),
                 at: CGPoint(x: feld.minX + CGFloat(x) * u, y: feld.minY + CGFloat(y) * u))
    }
}

/// Die Palette des Spiels, hell und dunkel.
struct PlingyFarben {
    let grund, flaeche, linie, text, sekundaer, cyan, magenta, aufAkzent, stahl, stahlDunkel: Color

    init(_ schema: ColorScheme) {
        let dunkel = schema == .dark
        grund = Color(hex: dunkel ? 0x0E0F14 : 0xF6F6F3)
        flaeche = Color(hex: dunkel ? 0x1B2027 : 0xE4E5E2)
        linie = Color(hex: dunkel ? 0x34484D : 0x9FA9AC)
        text = Color(hex: dunkel ? 0xF4F6F8 : 0x15171C)
        sekundaer = Color(hex: dunkel ? 0x9AA3AF : 0x5B6170)
        cyan = Color(hex: dunkel ? 0x3ED6C8 : 0x086F66)
        magenta = Color(hex: dunkel ? 0xFF4F9A : 0xB3245A)
        // Dark text on the bright dark-mode accent, white on the deep light-mode accent (both at least 4.5:1).
        aufAkzent = Color(hex: dunkel ? 0x0B0C10 : 0xFFFFFF)
        // Steel for the hard bricks: bright and intact, then darker as it cracks.
        stahl = Color(hex: dunkel ? 0xAAB6C2 : 0x6E7A85)
        stahlDunkel = Color(hex: dunkel ? 0x6B7885 : 0x3F4A54)
    }
}

/// Das Feldbild der drei neuen Modi. Jede Funktion zeichnet genau einen Zustand mit der übergebenen Deckung.
@MainActor
struct PlingyModusBild {
    let m: PlingyMaler
    let farben: PlingyFarben
    let dunkel: Bool
    /// „Bewegung reduzieren“/„Ruhige Darstellung“: kein Blinken, kein Pulsieren.
    let ruhig: Bool
    /// Die Effektuhr des Durchlaufs in Sekunden; sie läuft auch während des Wechsels weiter.
    let zeit: Double
    /// 0 beim Auftritt eines Bosses, 1 sobald er steht (`PlingyEffekte.bossAuftrittAnteil`).
    var bossAuftritt: Double = 1
    /// Die gewählte eigene Duellkarte (Angreifer), solange ein Ziel gesucht wird.
    var duellAuswahl: Int? = nil

    func pixel(_ deckung: CGFloat) -> PlingyModusPixel {
        PlingyModusPixel(m: m, farben: farben, dunkel: dunkel, ruhig: ruhig, zeit: zeit, deckung: deckung,
                         bossAuftritt: bossAuftritt, duellAuswahl: duellAuswahl)
    }
}

/// Pixel art of the modes Schwarm, Duell and Gewölbe, after the board in `docs/design/plingy-modi/`.
///
/// It paints with the game view's `Maler` on the same 100 × 180 field grid as Flug, Abwehr and Durchbruch. The
/// figures are cell patterns (`PlingyMuster`), so every sprite is plain data in the code, reproducible like
/// `PlingMark`, and no image files are involved. Calm mode freezes the walk frames and drops blinking and trails.
/// Each mode draws in its own file (PlingySchwarmBild.swift, PlingyDuellBild.swift, PlingyGewoelbeBild.swift);
/// the pieces they share are here.
@MainActor
struct PlingyModusPixel {
    let m: PlingyMaler
    let farben: PlingyFarben
    let dunkel: Bool
    let ruhig: Bool
    /// The mode's own clock in seconds; it picks walk frames and Plingy's rest frame.
    let zeit: Double
    let deckung: CGFloat
    /// 0 when a boss arrives, 1 once it stands: it materialises where it fights, so hits always land on what is drawn.
    var bossAuftritt: Double = 1
    /// The player's selected attacker on the duel table, while a target is being picked.
    var duellAuswahl: Int? = nil

    /// Two walk frames, 0.25 s each; calm mode stays on the first.
    var schritt: Int { ruhig ? 0 : Int(max(0, zeit) / 0.25) % 2 }

    // MARK: Shared pieces

    /// A bar: the track in the line colour, the filled share on top.
    func balken(_ x: Double, _ y: Double, _ breite: Double, anteil: Double, farbe: Color, hoehe: Double = 1.6) {
        m.fuellen(x, y, breite, hoehe, farben.linie, deckung: deckung)
        m.fuellen(x, y, breite * min(1, max(0, anteil)), hoehe, farbe, deckung: deckung)
    }

    /// The point nearest to `punkt`, or nil without any; Plingy turns towards it.
    func naechstes(_ punkte: [(Double, Double)], zu punkt: (Double, Double)) -> (x: Double, y: Double)? {
        punkte.min { hypot($0.0 - punkt.0, $0.1 - punkt.1) < hypot($1.0 - punkt.0, $1.1 - punkt.1) }
            .map { (x: $0.0, y: $0.1) }
    }

    /// Plingy's shot: a white pixel with a short cyan trail against its flight.
    func kugelZeichnen(_ x: Double, _ y: Double, _ vx: Double, _ vy: Double) {
        let laenge = max(hypot(vx, vy), 0.001)
        let rx = vx / laenge, ry = vy / laenge
        if !ruhig {
            m.fuellen(x - rx * 4 - 0.5, y - ry * 4 - 0.5, 1, 1, farben.cyan, deckung: deckung * 0.25)
            m.fuellen(x - rx * 2 - 0.6, y - ry * 2 - 0.6, 1.2, 1.2, farben.cyan, deckung: deckung * 0.5)
        }
        m.fuellen(x - 0.7, y - 0.7, 1.4, 1.4, farben.text, deckung: deckung)
    }

    /// Plingy's envelope centred on a point, the mark's own rest frames, mirrored when it faces left.
    func plingy(_ x: Double, _ y: Double, zelle: Double, deckung extra: CGFloat = 1, links: Bool = false) {
        let rahmen = ruhig ? PlingRahmen.ruheA : PlingAblauf.rahmen(zeit: zeit, plingSeit: nil)
        // The body spans cells 0…8 × 0…6; its centre is (4, 3).
        for z in rahmen.zellen {
            let spalte = links ? 8 - z.x : z.x
            m.fuellen(x + (Double(spalte) - 4.5) * zelle, y + (Double(z.y) - 3.5) * zelle, zelle, zelle,
                      Color(hex: z.farbe.hex(dunkel: dunkel)), deckung: deckung * extra * rahmen.deckung(z))
        }
    }

    /// A ring of pixels closing in on the boss's place while it materialises; it fades as the boss takes form.
    func auftrittsRing(_ x: Double, _ y: Double, anteil: Double) {
        let radius = 6 + (1 - anteil) * 30
        for index in 0 ..< 28 {
            let winkel = Double(index) / 28 * 2 * .pi
            m.fuellen(x + cos(winkel) * radius - 0.5, y + sin(winkel) * radius * 0.8 - 0.5, 1, 1,
                      index % 2 == 0 ? farben.magenta : farben.cyan, deckung: deckung * CGFloat(1 - anteil) * 0.9)
        }
    }

    /// Paints one cell pattern centred on a point. Letters pick the palette, lower case is a quarter strong.
    func muster(_ zeilen: [String], _ x: Double, _ y: Double, zelle: Double, deckung extra: CGFloat = 1,
                        akzent: Color? = nil) {
        let hoehe = Double(zeilen.count) * zelle
        let breite = Double(zeilen.first?.count ?? 0) * zelle
        for (reihe, zeile) in zeilen.enumerated() {
            for (spalte, zeichen) in zeile.enumerated() where zeichen != "." {
                guard let farbe = farbe(zeichen, akzent: akzent) else { continue }
                let schwach: CGFloat = zeichen.isLowercase ? 0.25 : 1
                m.fuellen(x - breite / 2 + Double(spalte) * zelle, y - hoehe / 2 + Double(reihe) * zelle, zelle, zelle,
                          farbe, deckung: deckung * extra * schwach)
            }
        }
    }

    func farbe(_ zeichen: Character, akzent: Color?) -> Color? {
        switch zeichen.uppercased() {
        case "W": Color(hex: PlingFarbe.weiss.hex(dunkel: dunkel))
        case "C": farben.cyan
        case "M": farben.magenta
        case "F": farben.flaeche
        case "L": farben.linie
        case "G": farben.grund
        case "S": farben.stahl
        case "A": akzent ?? farben.cyan
        default: nil
        }
    }
}

/// The board's cell patterns. One character is one cell: W white, C cyan, M magenta, F surface, L line, G ground,
/// S steel, A the side's accent; `.` is empty, lower case a quarter strong. Every row of a pattern has one width.
enum PlingyMuster {
    static let feindschuss = [".M.", "MMM", ".M."]
}

// MARK: - Das Brett unter allen Modi

extension PlingySpielView {
    // MARK: Drawing

    /// The shared pencil of every mode (`PlingyMaler`, above in this file).
    typealias Maler = PlingyMaler

    func zeichnen(_ ctx: inout GraphicsContext, feld: CGRect) {
        let m = Maler(ctx: ctx, feld: feld, skala: bildschirmSkala)
        let dunkel = farbschema == .dark
        ctx.clip(to: Path(feld))
        brettGrund(m, farbton: lauf.blick.farbton)

        // Calm mode (reduced motion) has no camera move: the cut is a short crossfade from the midpoint. The old
        // mode stays fully visible until then; fading it out earlier caused a 0 -> 1 jump at exactly p = 0.5.
        if imLauf {
            if let wechsel = lauf.wechsel {
                if !wechsel.umgeschaltet {
                    modusZeichnen(m, lauf, dunkel: dunkel, deckung: 1)
                } else {
                    let anteil = CGFloat(PlingySpiel.Uebergang.sanft((wechsel.fortschritt - 0.5) / 0.25))
                    if let alt = wechselAlt {
                        modusZeichnen(m, alt, dunkel: dunkel, deckung: 1 - anteil)
                    }
                    modusZeichnen(m, lauf, dunkel: dunkel, deckung: anteil)
                }
            } else {
                modusZeichnen(m, lauf, dunkel: dunkel, deckung: 1)
            }
            if let laufend = lauf.spiel { effekteZeichnen(m, laufend.effekte, zeit: laufend.effektZeit) }
            effekteZeichnen(m, lauf.effekte, zeit: lauf.effektZeit)
        }
    }

    /// The board under every mode: ground, the mode's faint tint and the floor strip behind the figures.
    func brettGrund(_ m: Maler, farbton: Double) {
        m.fuellen(0, 0, PlingySpiel.feldBreite, PlingySpiel.feldHoehe, farben.grund)
        if farbton > 0.01 {
            m.fuellen(0, 0, PlingySpiel.feldBreite, PlingySpiel.feldHoehe, farben.cyan, deckung: 0.035 * farbton)
        }
        let boden = PlingySpiel.feldHoehe - 9
        m.fuellen(0, boden, PlingySpiel.feldBreite, 9, farben.flaeche)
        m.fuellen(0, boden, PlingySpiel.feldBreite, 0.6, farben.linie)
        let balken: [(Double, Double, Color)] = [
            (6, 1.4, farben.cyan), (13, 0.8, farben.linie), (20, 2.4, farben.linie),
            (30, 0.8, farben.magenta), (38, 3.4, farben.linie), (52, 1.2, farben.cyan),
            (62, 2.6, farben.linie), (76, 1.0, farben.magenta), (84, 2.0, farben.linie),
        ]
        for (x, dicke, farbe) in balken {
            m.fuellen(x, boden + 3, 0.6 + dicke, 1.1, farbe, deckung: 0.85)
        }
    }

    // MARK: Camera move

    /// The phase of the running cut while the camera moves; nil outside a cut and in calm mode (crossfade instead).
    var kamerafahrt: Double? {
        guard !ruhig, imLauf, let wechsel = lauf.wechsel else { return nil }
        return wechsel.fortschritt
    }

    /// The camera move between two modes (`docs/design/plingy-uebergaenge/`): the grid floor, the old and the new
    /// board as their own layers with their own 3D pose, and the run's banners upright on top. The new board is the
    /// preview built at the start of the cut until the run itself switches at the midpoint (same state), so it is
    /// there from the first frame and does not change at the switch.
    @ViewBuilder
    func kamerafahrtEbenen(_ fortschritt: Double, feld: CGRect) -> some View {
        let kamera = PlingySpiel.Uebergang.kamera(fortschritt)
        let umgeschaltet = lauf.wechsel?.umgeschaltet ?? true
        let alt = umgeschaltet ? wechselAlt : lauf
        let neu = umgeschaltet ? lauf : wechselNeu
        Canvas { ctx, _ in signalbodenZeichnen(&ctx, feld: feld, fortschritt: fortschritt, deckung: kamera.boden) }
        if let alt {
            Canvas { ctx, _ in brettZeichnen(&ctx, feld: feld, alt, rand: kamera.boden) }
                .modifier(PlingyBrettPose(pose: kamera.alt, hoehe: feld.height))
        }
        if let neu {
            Canvas { ctx, _ in brettZeichnen(&ctx, feld: feld, neu, rand: kamera.boden) }
                .modifier(PlingyBrettPose(pose: kamera.neu, hoehe: feld.height))
        }
        Canvas { ctx, _ in
            let m = Maler(ctx: ctx, feld: feld, skala: bildschirmSkala)
            effekteZeichnen(m, lauf.effekte, zeit: lauf.effektZeit)
        }
    }

    /// One board of the camera move: opaque, with its own mode, tint and the classic mode's own effects.
    func brettZeichnen(_ ctx: inout GraphicsContext, feld: CGRect, _ l: PlingyDurchlauf, rand: Double) {
        let m = Maler(ctx: ctx, feld: feld, skala: bildschirmSkala)
        ctx.clip(to: Path(feld))
        brettGrund(m, farbton: l.modus.blick.farbton)
        modusZeichnen(m, l, dunkel: farbschema == .dark, deckung: 1)
        if let laufend = l.spiel { effekteZeichnen(m, laufend.effekte, zeit: laufend.effektZeit) }
        // The plate's edge: the board reads as a plate above the floor, not as a hole in it. It fades with the
        // floor, so the board at rest hands over to the normal field without a visible change.
        ctx.stroke(Path(feld.insetBy(dx: 1, dy: 1)), with: .color(farben.cyan.opacity(0.55 * rand)), lineWidth: 2)
    }

    /// The signal floor under the boards: lines towards a vanishing point and cross lines that run towards the
    /// camera while it moves, so the cut reads as a ride and not as a picture change.
    func signalbodenZeichnen(_ ctx: inout GraphicsContext, feld: CGRect, fortschritt: Double, deckung: Double) {
        guard deckung > 0.01 else { return }
        let horizont = feld.minY + feld.height * 0.24
        var pfad = Path()
        for i in -9 ... 9 {
            pfad.move(to: CGPoint(x: feld.midX + CGFloat(i) * feld.width * 0.015, y: horizont))
            pfad.addLine(to: CGPoint(x: feld.midX + CGFloat(i) * feld.width * 0.2, y: feld.maxY))
        }
        let lauf = (fortschritt * 4).truncatingRemainder(dividingBy: 1)
        for i in 0 ..< 14 {
            let tiefe = Double(i) + 1 - lauf
            let y = horizont + (feld.maxY - horizont) / CGFloat(1 + 0.45 * tiefe)
            pfad.move(to: CGPoint(x: feld.minX, y: y))
            pfad.addLine(to: CGPoint(x: feld.maxX, y: y))
        }
        ctx.stroke(pfad, with: .color(farben.cyan.opacity(0.32 * deckung)), lineWidth: 1)
        var horizontLinie = Path()
        horizontLinie.move(to: CGPoint(x: feld.minX, y: horizont))
        horizontLinie.addLine(to: CGPoint(x: feld.maxX, y: horizont))
        ctx.stroke(horizontLinie, with: .color(farben.magenta.opacity(0.5 * deckung)), lineWidth: 1.5)
    }

    /// One mode of a run at the given opacity: the three classic modes here, the three new ones in `PlingyModusBild`.
    func modusZeichnen(_ m: Maler, _ l: PlingyDurchlauf, dunkel: Bool, deckung: CGFloat) {
        let bild = PlingyModusBild(m: m, farben: farben, dunkel: dunkel, ruhig: ruhig, zeit: l.effektZeit,
                                   bossAuftritt: l.effekte.bossAuftrittAnteil,
                                   duellAuswahl: l.wechsel == nil ? duellAuswahl : nil)
        switch l.modus {
        case .flug: if let s = l.spiel { flugZeichnen(m, dunkel: dunkel, deckung: deckung, spiel: s) }
        case .abwehr: if let s = l.spiel { abwehrZeichnen(m, dunkel: dunkel, deckung: deckung, spiel: s) }
        case .durchbruch: if let s = l.spiel { durchbruchZeichnen(m, dunkel: dunkel, deckung: deckung, spiel: s) }
        case .schwarm: if let s = l.schwarm { bild.schwarm(s, deckung: deckung) }
        case .duell: if let d = l.duell { bild.duell(d, deckung: deckung) }
        case .gewoelbe: if let g = l.gewoelbe { bild.gewoelbe(g, deckung: deckung) }
        case .turmwacht: if let t = l.turmwacht { bild.turmwacht(t, deckung: deckung) }
        case .kartenzug: if let k = l.kartenzug { bild.kartenzug(k, deckung: deckung) }
        }
    }

    /// Effects of one owner: the classic mode's hits and the run's own cut (spark rain), each with its own clock.
    func effekteZeichnen(_ m: Maler, _ effekte: PlingyEffekte, zeit: Double) {
        // Hit flashes; calm mode shows a quiet outline instead of a flash.
        for blitz in effekte.blitze {
            let deckung = CGFloat(blitz.anteil)
            if ruhig {
                m.fuellen(blitz.x - blitz.breite / 2, blitz.y - blitz.hoehe / 2, blitz.breite, 0.5,
                          farben.text, deckung: 0.35 * deckung)
            } else {
                m.fuellen(blitz.x - blitz.breite / 2, blitz.y - blitz.hoehe / 2,
                          blitz.breite, blitz.hoehe,
                          blitz.magenta ? farben.magenta : farben.cyan, deckung: 0.85 * deckung)
                m.fuellen(blitz.x - blitz.breite / 2, blitz.y - blitz.hoehe / 2,
                          blitz.breite, 1.2, farben.text, deckung: 0.9 * deckung)
            }
        }
        // Splinters.
        for splitter in effekte.splitter {
            let groesse = splitter.gross ? 1.8 : 1.2
            m.fuellen(splitter.x - groesse / 2, splitter.y - groesse / 2, groesse, groesse,
                      splitter.magenta ? farben.magenta : farben.cyan,
                      deckung: CGFloat(splitter.anteil))
        }
        // Score and combo pop-ups.
        for popup in effekte.popups {
            let wert = popup.text.isEmpty ? "+\(popup.wert)" : popup.text
            m.text(wert, popup.x, popup.y, popup.text.isEmpty ? 4.2 : 3.4, farben.text,
                   deckung: CGFloat(popup.anteil))
        }
        if let einblendung = effekte.einblendung { einblendungZeichnen(m, einblendung, zeit: zeit) }
        // Spark rain of a mode cut, deterministic from the clock and the index.
        if effekte.funkenregen > 0, !ruhig {
            for index in 0 ..< 26 {
                let tempo = 0.55 + Double(index % 5) * 0.11
                let phase = (zeit * tempo + Double(index) * 0.37)
                    .truncatingRemainder(dividingBy: 1)
                let x = Double((index * 37 + 11) % 100)
                let y = phase * PlingySpiel.feldHoehe
                m.fuellen(x, y, 1.2, 2.4, index % 2 == 0 ? farben.cyan : farben.magenta,
                          deckung: 0.8 * CGFloat(effekte.funkenregen / max(0.001, effekte.funkenregenDauer)))
            }
        }
    }

    /// The banner of the run (boss warning, defeat, level, room, victory): a band that opens from the middle, the
    /// text growing in with its colour edges split apart and closing. Calm mode only fades it.
    func einblendungZeichnen(_ m: Maler, _ e: PlingyEffekte.Einblendung, zeit: Double) {
        let deckung = CGFloat(e.deckung)
        let auf = ruhig ? 1 : PlingySpiel.Uebergang.sanft(e.auftritt)
        let y = 78.0
        let band = 16 * (0.25 + 0.75 * auf)
        let farbe: Color = switch e.art {
        case .warnung, .niederlage: farben.magenta
        case .belohnung, .info: farben.cyan
        }
        // A warning pulses; everything else holds still once it is in.
        let puls: CGFloat = (e.art == .warnung && !ruhig) ? CGFloat(0.75 + 0.25 * sin(zeit * 14)) : 1
        m.fuellen(0, y - band / 2, PlingySpiel.feldBreite, band, farben.grund, deckung: 0.82 * deckung)
        m.fuellen(0, y - band / 2, PlingySpiel.feldBreite * auf, 0.8, farbe, deckung: deckung * puls)
        m.fuellen(PlingySpiel.feldBreite * (1 - auf), y + band / 2 - 0.8, PlingySpiel.feldBreite * auf, 0.8, farbe,
                  deckung: deckung * puls)
        // Monospaced: one character is about 0.96 × the size wide; a long text shrinks to fit 88 of the 100 units.
        let passend = min(e.art == .info ? 4.0 : 5.0, 88 / (0.96 * Double(max(1, e.text.count))))
        let groesse = passend * (0.85 + 0.15 * auf)
        if !ruhig, auf < 1 {
            let versatz = (1 - auf) * 2.4
            m.text(e.text, 50 - versatz, y, groesse, farben.magenta, deckung: 0.7 * deckung)
            m.text(e.text, 50 + versatz, y, groesse, farben.cyan, deckung: 0.7 * deckung)
        }
        m.text(e.text, 50, y, groesse, e.art == .info ? farben.text : farbe, deckung: deckung * puls)
    }

    // MARK: Figures

    /// Plingy as the paddle: a wide envelope lying flat, its trail two dashes beside it. Upright for the defence.
    func schlaeger(_ m: Maler, dunkel: Bool, x: Double, y: Double, breite: Double, hochkant: Bool,
                           deckung: CGFloat = 1) {
        let weiss = Color(hex: dunkel ? 0xF4F6FA : 0x111218)
        if hochkant {
            let hoehe = 10.0
            m.fuellen(x - 4, y - hoehe, 8, 1, weiss, deckung: deckung)
            m.fuellen(x - 4, y - 1, 8, 1, weiss, deckung: deckung)
            m.fuellen(x - 4, y - hoehe, 1, hoehe, weiss, deckung: deckung)
            m.fuellen(x + 3, y - hoehe, 1, hoehe, weiss, deckung: deckung)
            m.fuellen(x - 2, y - hoehe + 2, 4, 1, weiss, deckung: deckung)
            m.fuellen(x - 1.5, y + 1, 1, 3, farben.cyan, deckung: deckung)
            m.fuellen(x + 0.5, y + 1, 1, 2, farben.magenta, deckung: deckung)
        } else {
            let hoehe = 6.0
            m.fuellen(x - breite / 2, y, breite, 1, weiss, deckung: deckung)
            m.fuellen(x - breite / 2, y + hoehe - 1, breite, 1, weiss, deckung: deckung)
            m.fuellen(x - breite / 2, y, 1, hoehe, weiss, deckung: deckung)
            m.fuellen(x + breite / 2 - 1, y, 1, hoehe, weiss, deckung: deckung)
            m.fuellen(x - breite / 2 + 2, y + 2, breite - 4, 1, weiss, deckung: deckung)
            m.fuellen(x - breite / 2 - 5, y + 1, 4, 1.4, farben.cyan, deckung: deckung)
            m.fuellen(x - breite / 2 - 4, y + 4, 3, 1.4, farben.magenta, deckung: deckung)
        }
    }
}

/// The 3D pose of one board in the camera move: roll, scale, tilt back with perspective, and the vertical glide.
private struct PlingyBrettPose: ViewModifier {
    let pose: PlingySpiel.Uebergang.Pose
    let hoehe: CGFloat

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(pose.rolle))
            .scaleEffect(pose.skala)
            // Negative around x: the top edge leans away from the camera, so the board lies back.
            .rotation3DEffect(.degrees(-pose.neigung), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .offset(y: hoehe * CGFloat(pose.versatz))
    }
}
