import SwiftUI

/// The Pling mark: the Plingy pixel envelope from `pling-design/Pling.dc.html`.
///
/// The geometry is the template's 20 × 14 cell grid (viewBox −6 −6 20 14), the frames and keyframes are the
/// template's, not an interpretation: rest alternates every 0.3 s (the envelope bobs by one pixel, the trail
/// flickers cyan/magenta), a pling opens the flap for one 2.4 s run with the cyan letter strip and the two spark
/// frames. Every cell is painted on a whole-pixel raster, so the mark never turns into antialiased mush.
///
/// The brand colours are the template's own (`#3FE6F2`/`#FF4FA3`/`#F4F6FA` on dark, the light set on light ground).
nonisolated enum PlingFarbe: Sendable, Hashable {
    case weiss, cyan, magenta

    /// The brand value of one cell in the dark or the light set (same numbers as the app icon proofs).
    func hex(dunkel: Bool) -> UInt32 {
        switch self {
        case .weiss: dunkel ? 0xF4F6FA : 0x111218
        case .cyan: dunkel ? 0x3FE6F2 : 0x0097A7
        case .magenta: dunkel ? 0xFF4FA3 : 0xD3197A
        }
    }
}

nonisolated struct PlingZelle: Sendable, Hashable {
    let x: Int
    let y: Int
    let farbe: PlingFarbe
}

/// One of the template's four stills. The cell counts are fixed and covered by `PlingMarkTests`.
nonisolated enum PlingBild: Int, CaseIterable, Sendable {
    case ruheA = 1
    case ruheB = 2
    case klappeAuf = 3
    case plingFunken = 4

    static let rasterBreite = 20
    static let rasterHoehe = 14

    /// Envelope outline: top and bottom row, left and right edge.
    static let koerper: [(Int, Int)] = {
        var zellen: [(Int, Int)] = []
        for x in 0...8 { zellen.append((x, 0)); zellen.append((x, 6)) }
        for y in 1...5 { zellen.append((0, y)); zellen.append((8, y)) }
        return zellen
    }()

    static let klappeZu: [(Int, Int)] = [(1, 1), (7, 1), (2, 2), (6, 2), (3, 3), (4, 3), (5, 3)]
    static let klappeOffen: [(Int, Int)] = [(1, -1), (7, -1), (2, -2), (6, -2), (3, -3), (4, -3), (5, -3)]
    /// The cyan letter strip of the open flap.
    static let briefstreifen: [(Int, Int)] = [(2, 1), (3, 1), (4, 1), (5, 1), (6, 1)]
    static let spurCyan: [(Int, Int)] = [(-5, 2), (-4, 2), (-3, 2), (-2, 2)]
    static let spurMagenta: [(Int, Int)] = [(-4, 4), (-3, 4), (-2, 4)]
    static let funke1: [(Int, Int)] = [(10, -3), (12, -1)]
    static let funke2Cyan: [(Int, Int)] = [(11, -5), (13, -3), (10, -1)]
    static let funke2Magenta: [(Int, Int)] = [(12, -4)]

    /// All spark cells; the short stretch before the first spark hides them.
    static let funken: [(Int, Int)] = funke1 + funke2Cyan + funke2Magenta

    /// The still exactly as the template draws it, without the dimming of the second trail.
    var zellen: [PlingZelle] {
        switch self {
        case .ruheA, .ruheB:
            return Self.koerper.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.klappeZu.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.spurCyan.map { PlingZelle(x: $0.0, y: $0.1, farbe: .cyan) }
                + Self.spurMagenta.map { PlingZelle(x: $0.0, y: $0.1, farbe: .magenta) }
        case .klappeAuf:
            return Self.koerper.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.klappeOffen.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.briefstreifen.map { PlingZelle(x: $0.0, y: $0.1, farbe: .cyan) }
                + Self.spurCyan.map { PlingZelle(x: $0.0, y: $0.1, farbe: .cyan) }
                + Self.funke1.map { PlingZelle(x: $0.0, y: $0.1, farbe: .magenta) }
        case .plingFunken:
            return Self.koerper.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.klappeOffen.map { PlingZelle(x: $0.0, y: $0.1, farbe: .weiss) }
                + Self.briefstreifen.map { PlingZelle(x: $0.0, y: $0.1, farbe: .cyan) }
                + Self.spurMagenta.map { PlingZelle(x: $0.0, y: $0.1, farbe: .magenta) }
                + Self.funke2Cyan.map { PlingZelle(x: $0.0, y: $0.1, farbe: .cyan) }
                + Self.funke2Magenta.map { PlingZelle(x: $0.0, y: $0.1, farbe: .magenta) }
        }
    }
}

/// One drawn frame: the cells plus the template's dimming and the one-pixel bob.
nonisolated struct PlingRahmen: Sendable, Equatable {
    var bild: PlingBild
    /// Opacity of the two trail strips: 1, 0.25 (the template's second frame) or 0 (the open frames carry one trail).
    var spurCyan: CGFloat = 1
    var spurMagenta: CGFloat = 1
    /// 0 or −1 cells: the template's `pl-bob`, applied to the white envelope only.
    var versatz: Int = 0
    /// Between flap and first spark the template has no separate still: the flap is open, no spark shows.
    var ohneFunken = false

    static let ruheA = PlingRahmen(bild: .ruheA, spurCyan: 1, spurMagenta: 0.25, versatz: 0)
    static let ruheB = PlingRahmen(bild: .ruheB, spurCyan: 0.25, spurMagenta: 1, versatz: -1)

    /// All cells of this frame; the bob moves the white envelope, the trail stays where the template puts it.
    var zellen: [PlingZelle] {
        bild.zellen.compactMap { zelle in
            if ohneFunken, PlingBild.funken.contains(where: { $0.0 == zelle.x && $0.1 == zelle.y }) { return nil }
            let y = zelle.farbe == .weiss ? zelle.y + versatz : zelle.y
            return PlingZelle(x: zelle.x, y: y, farbe: zelle.farbe)
        }
    }

    /// Opacity of one cell; 0 hides a trail strip the open frames leave out.
    func deckung(_ zelle: PlingZelle) -> CGFloat {
        if zelle.farbe == .cyan, PlingBild.spurCyan.contains(where: { $0.0 == zelle.x && $0.1 == zelle.y }) { return spurCyan }
        if zelle.farbe == .magenta, PlingBild.spurMagenta.contains(where: { $0.0 == zelle.x && $0.1 == zelle.y }) { return spurMagenta }
        return 1
    }
}

/// The template's keyframes as pure values, so the animation and its test read the same numbers.
nonisolated enum PlingAblauf {
    /// `pl-bob` / `pl-trail-a` / `pl-trail-b`: 0.3 s per step, 0.6 s per bob.
    static let ruheTakt: TimeInterval = 0.3
    /// `pl-open` / `pl-closed` / `pl-spark-*`: one run is 2.4 s.
    static let dauer: TimeInterval = 2.4
    static let klappeAufAb = 0.62
    static let funke1Ab = 0.64
    static let funke2Ab = 0.72
    static let funke2Bis = 0.84
    static let klappeZuAb = 0.90

    /// The rest loop's frame for a step count: the two stills alternate.
    static func ruhe(schritt: Int) -> PlingRahmen { schritt.isMultiple(of: 2) ? .ruheA : .ruheB }

    /// The frame at `zeit`; `plingSeit` is nil in rest, otherwise the seconds since the pling started.
    static func rahmen(zeit: TimeInterval, plingSeit: TimeInterval?) -> PlingRahmen {
        let ruheIndex = Int(zeit / ruheTakt) % 2
        let ruhe = Self.ruhe(schritt: ruheIndex)
        guard let plingSeit, plingSeit < dauer, plingSeit >= 0 else { return ruhe }
        let anteil = plingSeit / dauer
        guard anteil >= klappeAufAb, anteil < klappeZuAb else { return ruhe }
        // The stills 3 and 4 carry one trail each, exactly as the template draws them.
        if anteil >= funke2Ab, anteil < funke2Bis { return PlingRahmen(bild: .plingFunken) }
        if anteil >= funke1Ab, anteil < funke2Ab { return PlingRahmen(bild: .klappeAuf) }
        // Between flap and first spark the template has no still: flap open, no spark, the trail keeps flickering.
        return PlingRahmen(bild: .klappeAuf, spurCyan: ruheIndex == 0 ? 1 : 0.25,
                           spurMagenta: ruheIndex == 1 ? 1 : 0.25, versatz: 0, ohneFunken: true)
    }
}

/// Throttle for the one-time pling: at most one per three seconds.
nonisolated struct PlingDrossel: Sendable {
    static let abstand: TimeInterval = 3
    private var letzter: Date?

    /// `true` once per window and records the moment; further calls inside the window stay `false`.
    mutating func erlaubt(jetzt: Date) -> Bool {
        if let letzter, jetzt.timeIntervalSince(letzter) < Self.abstand { return false }
        letzter = jetzt
        return true
    }
}

/// One pling for the whole app: the sidebar mark and the Dock read the same trigger.
@MainActor @Observable
final class PlingSignal {
    static let shared = PlingSignal()
    private(set) var zaehler = 0
    @ObservationIgnored private var drossel = PlingDrossel()

    /// Starts one pling if the throttle allows it. Returns whether it started.
    @discardableResult
    func neueNachricht(jetzt: Date = Date()) -> Bool {
        guard drossel.erlaubt(jetzt: jetzt) else { return false }
        zaehler += 1
        return true
    }
}

/// The animated mark. `pling` is a trigger counter: each increase plays one `.pling`, an unchanged value leaves the
/// mark in its rest loop. Reduced motion and the app's calm mode freeze it on the first still.
struct PlingMark: View {
    /// Width in points; the height follows the template's 20 × 14 grid.
    var breite: CGFloat = 30
    var pling: Int = 0

    @Environment(\.accessibilityReduceMotion) private var bewegungReduziert
    @Environment(\.colorScheme) private var farbschema
    @Environment(\.displayScale) private var bildschirmSkala

    private var still: Bool { bewegungReduziert || RuhigeDarstellung.shared.istAktiv }

    // The rest loop runs on the render server (`PlingRuheSchleife`), not in a `TimelineView`: the periodic
    // timeline kept the hosting window laying out on every display frame (about 240 passes per second, 24–38 %
    // CPU of the idle Mac app, Build 1342), although its frame changes only every 0.3 s. The 2.4 s pling
    // had a timeline as well, about 100 window layouts per incoming message in front; it now runs on the render server
    // as well (`PlingRuheSchleife.plingAnimation`).
    var body: some View {
        Group {
            if still {
                zeichnung(PlingRahmen.ruheA)
            } else {
                PlingRuheSchleife(bilder: PlingRuheBilder(breite: breite, dunkel: farbschema == .dark, skala: bildschirmSkala),
                                  pling: pling)
                    .frame(width: breite, height: PlingRaster.hoehe(breite: breite))
            }
        }
        .frame(width: breite)
        .accessibilityElement()
        .accessibilityLabel("Pling")
    }

    private func zeichnung(_ rahmen: PlingRahmen) -> some View {
        PlingRaster(rahmen: rahmen, breite: breite)
    }
}

/// Which brand colours a raster uses. `.automatisch` follows the interface appearance; the icon proofs state
/// the variant explicitly, so "hell" and "dunkel" look the same in any window.
nonisolated enum PlingFarbsatz: Sendable { case automatisch, dunkel, hell }

/// The cells of one frame on a whole-pixel raster. Used by the animated mark, the lab's stills and the Dock.
struct PlingRaster: View {
    var rahmen: PlingRahmen
    var breite: CGFloat
    var farbsatz: PlingFarbsatz = .automatisch

    @Environment(\.colorScheme) private var farbschema
    @Environment(\.displayScale) private var bildschirmSkala

    private var hoehe: CGFloat { Self.hoehe(breite: breite) }

    static func hoehe(breite: CGFloat) -> CGFloat {
        (breite * CGFloat(PlingBild.rasterHoehe) / CGFloat(PlingBild.rasterBreite)).rounded()
    }

    var body: some View {
        Canvas { context, size in
            let zellBreite = size.width / CGFloat(PlingBild.rasterBreite)
            let zellHoehe = size.height / CGFloat(PlingBild.rasterHoehe)
            for zelle in rahmen.zellen {
                let deckung = rahmen.deckung(zelle)
                guard deckung > 0 else { continue }
                let x0 = runden(CGFloat(zelle.x + 6) * zellBreite)
                let x1 = runden(CGFloat(zelle.x + 7) * zellBreite)
                let y0 = runden(CGFloat(zelle.y + 6) * zellHoehe)
                let y1 = runden(CGFloat(zelle.y + 7) * zellHoehe)
                let rechteck = CGRect(x: x0, y: y0, width: max(x1 - x0, 1 / bildschirmSkala),
                                      height: max(y1 - y0, 1 / bildschirmSkala))
                context.fill(Path(rechteck), with: .color(farbe(zelle.farbe).opacity(deckung)))
            }
        }
        .frame(width: breite, height: hoehe)
        .fixedSize()
    }

    /// Whole device pixels: a cell edge that lands between two pixels would blur the mark.
    private func runden(_ wert: CGFloat) -> CGFloat { (wert * bildschirmSkala).rounded() / bildschirmSkala }

    private func farbe(_ farbe: PlingFarbe) -> Color {
        let dunkel = switch farbsatz {
        case .dunkel: true
        case .hell: false
        case .automatisch: farbschema == .dark
        }
        return Color(hex: farbe.hex(dunkel: dunkel))
    }
}

#Preview("Ruhe") {
    PlingMark(breite: 160).padding().background(Color(hex: 0x0E0F14))
}

#Preview("Pling") {
    PlingMark(breite: 160, pling: 1).padding().background(Color(hex: 0x0E0F14))
}

/// Unread badge with monospaced "pixel" digits.
struct UnreadBadge: View {
    let count: Int
    /// Smaller contained tiles get a smaller badge, so it does not swallow the picture.
    var groesse: CGFloat = 18

    private var form: GlitchForm { GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv) }

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: groesse < 18 ? 8 : 10, weight: .heavy, design: .monospaced))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, groesse < 18 ? 3 : 4)
            .frame(minWidth: groesse, minHeight: groesse)
            .background(form.fill(Theme.magenta))
            .overlay(form.stroke(Theme.bgRail, lineWidth: 2))
            .accessibilityLabel("\(count) ungelesen")
    }
}

/// Empty inbox: the mark in rest plus the line the design names for it. Shared by both platforms and the lab,
/// so the visible empty state and its proof are the same view.
struct PlingLeerzustand: View {
    var text = "Ruhe. Kein Pling offen."
    var hinweis: String? = nil

    var body: some View {
        VStack(spacing: 12) {
            PlingMark(breite: 88)
                .accessibilityHidden(true)
            GlitchTitel(text)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textPrimary)
            if let hinweis {
                Text(hinweis)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

