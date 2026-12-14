import SwiftUI

// MARK: - Umgebung

private struct GlitchStillSchluessel: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside an active input field: no effect runs in this subtree.
    var glitchStill: Bool {
        get { self[GlitchStillSchluessel.self] }
        set { self[GlitchStillSchluessel.self] = newValue }
    }
}

/// Whether the window of a view is active. Every event hands this to `GlitchSystem`.
@propertyWrapper
struct GlitchFensterAktiv: DynamicProperty {
    #if os(macOS)
    @Environment(\.controlActiveState) private var zustand
    var wrappedValue: Bool { zustand != .inactive || GlitchFensterWaechter.aktivUnterstellen }
    #else
    @Environment(\.scenePhase) private var phase
    var wrappedValue: Bool { phase == .active }
    #endif

    init() {}
}

// MARK: - Form

/// The stepped corners of the design. With `ruhig` a plain rounded rectangle.
nonisolated struct GlitchForm: Shape {
    var stufe: CGFloat = 4
    var gespiegelt = false
    var ruhig = false
    /// Corner radius in calm mode. Small tiles need less, or they turn into circles.
    var rundung: CGFloat = 10

    func path(in r: CGRect) -> Path {
        guard !ruhig else { return RoundedRectangle(cornerRadius: rundung, style: .continuous).path(in: r) }
        let s = stufe, w = r.width, h = r.height
        let punkte: [CGPoint] = gespiegelt
            ? [(0, 0), (w - 2 * s, 0), (w - 2 * s, s), (w - s, s), (w - s, 2 * s), (w, 2 * s), (w, h), (2 * s, h), (2 * s, h - s), (s, h - s), (s, h - 2 * s), (0, h - 2 * s)].map(CGPoint.init)
            : [(0, 2 * s), (s, 2 * s), (s, s), (2 * s, s), (2 * s, 0), (w, 0), (w, h - 2 * s), (w - s, h - 2 * s), (w - s, h - s), (w - 2 * s, h - s), (w - 2 * s, h), (0, h)].map(CGPoint.init)
        var pfad = Path()
        pfad.addLines(punkte.map { CGPoint(x: $0.x + r.minX, y: $0.y + r.minY) })
        pfad.closeSubpath()
        return pfad
    }
}

extension GlitchForm {
    /// Tile of any size: step and calm radius scale with it.
    @MainActor static func kachel(_ groesse: CGFloat = Theme.tileSize) -> GlitchForm {
        GlitchForm(stufe: max(2, (groesse / 11).rounded()), ruhig: RuhigeDarstellung.shared.istAktiv, rundung: groesse * 0.27)
    }
}

// MARK: - Versatz ohne Trefferflächen

/// Moves only the pixels. Layout stays and the hit area stays where the layout put it: the shape outside the offset
/// takes the touches for the whole block. SwiftUI moves the hit area of a control together with its pixels, so this
/// belongs inside the label, never on the `Button` itself; GlitchTrefferTests checks the hit target and the pressed style.
///
/// One structure at rest and in a rift. A branch between „no offset“ and „offset“ gave the block a new identity at the
/// start and the end of every rift, so SwiftUI built and drew it anew twice per rift (a whole rail tile, a bubble edge).
/// Measured in the lab (Scripts/leerlauf-glitch-labor.sh scene): the inbox list keeps its 524 layers at rest, the open
/// chat goes from 921 to 975. A plain `.offset` instead would cost the chat 1269 layers.
private struct GlitchSichtversatz: ViewModifier {
    let versatz: CGSize

    func body(content: Content) -> some View {
        content
            .visualEffect { inhalt, _ in inhalt.offset(versatz) }
            .contentShape(Rectangle())
    }
}

extension View {
    /// Visual offset that never changes layout or the hit area. Apply it inside a button's label, not on the button.
    func glitchSichtversatz(_ versatz: CGSize) -> some View { modifier(GlitchSichtversatz(versatz: versatz)) }

    /// Static offset of a block from the design (rail tiles); gone in calm mode. Inside the label as well.
    func glitchVersatz(x: CGFloat) -> some View { modifier(GlitchRuheversatz(x: x)) }

    /// Shifts the block during a rift. `anteil` is the expected share of all blocks. Inside the label as well;
    /// never on bubbles, message text or inputs.
    func glitchBlock(id: String, anteil: Double = 0.25) -> some View { modifier(GlitchBlock(id: id, anteil: anteil)) }

    /// Plays the jitter whenever `ausloeser` changes. Gate it before with `GlitchSystem.gesendet(fensterLebendig:)`.
    func glitchJitter<Wert: Equatable>(bei ausloeser: Wert) -> some View { modifier(GlitchJitter(ausloeser: ausloeser)) }

    /// Wrap an input field: no effect runs inside it and typing pauses the self-triggered rift.
    func glitchEingabefeld(fokus: Bool, text: String) -> some View { modifier(GlitchEingabefeld(fokus: fokus, text: text)) }

    /// Window root: the accent, which macOS otherwise takes from the system, and no events in an inactive window.
    func glitchWurzel() -> some View { modifier(GlitchWurzel()) }

    /// Long lists: no new burst starts while the list moves.
    func glitchScrollwaechter() -> some View {
        onScrollPhaseChange { _, phase in GlitchSystem.shared.scrollt(phase != .idle) }
    }
}

private struct GlitchWurzel: ViewModifier {
    @GlitchFensterAktiv private var fensterAktiv

    func body(content: Content) -> some View {
        content
            .tint(Theme.cyan)
            .environment(\.glitchStill, !fensterAktiv)
            .overlay { GlitchRahmenStoerung(still: !fensterAktiv) }
    }
}

private struct GlitchRuheversatz: ViewModifier {
    let x: CGFloat

    func body(content: Content) -> some View {
        content.glitchSichtversatz(CGSize(width: RuhigeDarstellung.shared.istAktiv ? 0 : x, height: 0))
    }
}

private struct GlitchBlock: ViewModifier {
    let id: String
    let anteil: Double
    @Environment(\.glitchStill) private var still

    func body(content: Content) -> some View {
        let dx = GlitchSystem.shared.rissVersatz(fuer: id, anteil: anteil, still: still)
        content.glitchSichtversatz(CGSize(width: dx, height: 0))
    }
}

private struct GlitchJitter<Wert: Equatable>: ViewModifier {
    let ausloeser: Wert
    @Environment(\.glitchStill) private var still
    @State private var versatz: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .glitchSichtversatz(versatz)
            .onChange(of: ausloeser) { _, _ in
                guard !still, !RuhigeDarstellung.shared.istAktiv else { return }
                GlitchSystem.shared.abspielen(GlitchVorgaben.jitter) { versatz = $0 }
            }
    }
}

/// Button style with the press jitter (weight 0.3).
struct GlitchDruckStil: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Inhalt(konfiguration: configuration) }

    private struct Inhalt: View {
        let konfiguration: Configuration
        @Environment(\.glitchStill) private var still
        @GlitchFensterAktiv private var fensterAktiv
        @State private var versatz: CGSize = .zero

        var body: some View {
            konfiguration.label
                .glitchSichtversatz(versatz)
                .onChange(of: konfiguration.isPressed) { _, gedrueckt in
                    guard gedrueckt, !still, GlitchSystem.shared.ausloesen(.druck, fensterLebendig: fensterAktiv) else { return }
                    GlitchSystem.shared.abspielen(GlitchVorgaben.jitter) { versatz = $0 }
                }
        }
    }
}

private struct GlitchEingabefeld: ViewModifier {
    let fokus: Bool
    let text: String
    @GlitchFensterAktiv private var fensterAktiv
    @State private var feld = UUID()

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.glitchStill) { $0 = $0 || fokus }
            .onAppear { GlitchSystem.shared.eingabeFokus(fokus, feld: feld, fensterLebendig: fensterAktiv) }
            .onChange(of: fokus) { _, neu in GlitchSystem.shared.eingabeFokus(neu, feld: feld, fensterLebendig: fensterAktiv) }
            .onChange(of: text) { _, _ in if fokus { GlitchSystem.shared.tippenNotiert() } }
            .onDisappear { GlitchSystem.shared.eingabeFokus(false, feld: feld) }
    }
}

// MARK: - Farbkanten

/// Bubble background with the cyan and magenta edges. Text stays in the bubble above it and never moves.
/// Set `ankunft` for a message that `GlitchSystem.gesendet(fensterLebendig:)` allowed; the edges then fly in once.
struct GlitchBlasenHintergrund: View {
    /// Stable id of the message; decides whether a rift shifts these edges.
    let id: String
    let eigen: Bool
    var ankunft = false
    var ausblenden = false
    /// Room id for the per-chat accent on incoming bubbles (nothing stored, same colour on both apps).
    var raumID: String? = nil
    /// Sender id for the per-person edge in groups.
    var absenderID: String? = nil
    /// Last bubble of a sender run: one pointed corner instead of a rounded one.
    var spitze = false
    /// A message type with its own surface (media, emoji-only): frame only, no fill.
    var nurRahmen = false
    /// Emoji-only lines stand without any bubble: no fill, no border, no edges.
    var ohneBlase = false
    @Environment(\.glitchStill) private var still
    @Environment(\.accessibilityReduceTransparency) private var transparenzReduziert
    @Environment(\.colorSchemeContrast) private var kontrast
    @State private var ankunftsAnteil: CGFloat = 0
    @State private var lauf: Int?

    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }

    private var kantenVersatz: CGFloat {
        // The chosen level widens the permanent channel split on every bubble edge.
        let basis = GlitchVorgaben.kantenVersatz * GlitchStaerkeStand.shared.faktor
        return basis + (GlitchVorgaben.ankunftVersatz - basis) * ankunftsAnteil
    }

    /// Theme style plus this chat's accent (incoming) and this sender's edge. Reduced transparency and increased
    /// contrast give the bubble a firmer border; no size changes either way.
    private var stil: Blasenstil {
        var s = eigen ? Blasenstile.fuer(theme: ThemeStand.shared.theme.id).eigen
                      : Blasenstile.fuer(theme: ThemeStand.shared.theme.id).fremd
        if s.akzente, !eigen, let raumID {
            let akzent = ChatAkzent.farbe(fuer: raumID)
            s.fuellung = ChatAkzent.getoent(s.fuellung, akzent: akzent)
            if let rand = s.rand { s.rand = ChatAkzent.kante(rand, akzent: akzent) }
        }
        if s.akzente, !eigen, let absenderID {
            // In groups the sender keeps their own colour on the edge; the chat accent stays in the fill.
            let person = ChatAkzent.farbe(fuer: absenderID)
            s.rand = ChatAkzent.kante(s.rand ?? ThemeStand.shared.theme.farben.linie, akzent: person, anteil: 0.6)
            s.randBreite = max(s.randBreite, 1)
        }
        if transparenzReduziert || kontrast == .increased {
            s.rand = s.rand ?? ThemeStand.shared.theme.farben.linie
            s.randBreite = max(1.4, s.randBreite + 0.6)
        }
        return s
    }

    var body: some View {
        if ohneBlase {
            Color.clear
        } else {
        let form = GlitchForm(stufe: 6, gespiegelt: eigen, ruhig: ruhig, rundung: stil.ecken)
        ZStack {
            if !nurRahmen {
                form.fill(Color.dynamisch(stil.fuellung))
                    .shadow(color: .black.opacity(stil.schatten ? 0.13 : 0), radius: 0.5, x: 0, y: 1)
            }
            if let rand = stil.rand, stil.randBreite > 0 {
                form.stroke(Color.dynamisch(rand), lineWidth: stil.randBreite)
            }
        }
        .overlay(alignment: eigen ? .bottomTrailing : .bottomLeading) {
            if spitze, !nurRahmen {
                Blasenspitze(eigen: eigen)
                    .fill(Color.dynamisch(stil.fuellung))
                    .frame(width: 9, height: 7)
                    .offset(x: eigen ? -1 : 1, y: 0)
                    .accessibilityHidden(true)
            }
        }
        .background {
            if !ruhig, !ausblenden {
                Kanten(id: id, form: form, kantenVersatz: kantenVersatz, still: still)
            }
        }
        .onAppear(perform: ankunftStarten)
        .onChange(of: ankunft) { _, _ in ankunftStarten() }
        .onDisappear { if let lauf { GlitchSystem.shared.stoppen(lauf) } }
        }
    }

    /// A small pointed corner at the bubble's own side: the last bubble of a run carries it, the ones above stay
    /// rounded. It lives inside the bubble's bounds, so the row never changes size.
    private nonisolated struct Blasenspitze: Shape {
        let eigen: Bool

        func path(in r: CGRect) -> Path {
            var pfad = Path()
            if eigen {
                pfad.move(to: CGPoint(x: r.maxX, y: r.minY))
                pfad.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                pfad.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            } else {
                pfad.move(to: CGPoint(x: r.minX, y: r.minY))
                pfad.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                pfad.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            }
            pfad.closeSubpath()
            return pfad
        }
    }

    /// Its own view: a rift then evaluates the edges alone, not the bubble.
    private struct Kanten: View {
        let id: String
        let form: GlitchForm
        let kantenVersatz: CGFloat
        let still: Bool

        var body: some View {
            let system = GlitchSystem.shared
            let cyan = -kantenVersatz + system.kantenVersatz(fuer: id + ".c", still: still)
            let magenta = kantenVersatz + system.kantenVersatz(fuer: id + ".m", still: still)
            ZStack {
                form.fill(Theme.cyan).glitchSichtversatz(CGSize(width: cyan, height: 0))
                form.fill(Theme.magenta).glitchSichtversatz(CGSize(width: magenta, height: 0))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func ankunftStarten() {
        guard ankunft, !ruhig, !still, lauf == nil, GlitchSystem.shared.ankunftBeanspruchen(id) else { return }
        lauf = GlitchSystem.shared.abspielen(GlitchVorgaben.ankunft) { wert in
            ankunftsAnteil = wert
            if wert == 0 { lauf = nil }
        }
    }
}

/// Row background of the chat list: rows move in a rift, name and preview text do not. The active row stays,
/// because its text is only readable on its own fill.
struct GlitchZeilenHintergrund: View {
    let id: String
    var aktiv = false
    var fuellung: Color = Theme.bgSurface

    var body: some View {
        let ruhig = RuhigeDarstellung.shared.istAktiv
        let form = GlitchForm(stufe: 6, ruhig: ruhig)
        form.fill(fuellung)
            .background {
                if aktiv, !ruhig {
                    ZStack {
                        form.fill(Theme.magenta).glitchSichtversatz(CGSize(width: 3, height: 2))
                        form.fill(Theme.cyan).glitchSichtversatz(CGSize(width: -3, height: -2))
                    }
                    .allowsHitTesting(false)
                }
            }
            .glitchBlock(id: id, anteil: aktiv ? 0 : 0.25)
            .overlay { if !ruhig { GlitchZeilenStoerung(id: id, aktiv: aktiv) } }
    }
}

// MARK: - Überschrift

nonisolated struct GlitchTitelHaelfte: Shape {
    let oben: Bool

    func path(in r: CGRect) -> Path {
        let rand = r.height * 0.2, rahmen = r.insetBy(dx: -r.width * 0.2, dy: -rand)
        let schnitt = r.minY + r.height * 0.54
        return Path(oben ? CGRect(x: rahmen.minX, y: rahmen.minY, width: rahmen.width, height: schnitt - rahmen.minY)
                         : CGRect(x: rahmen.minX, y: schnitt, width: rahmen.width, height: rahmen.maxY - schnitt))
    }
}

/// Headline that tears only during a rift. Between rifts it is the plain text and nothing else: the two halves and
/// their color ghosts exist only for the frames of a rift. Chat names only, never message text.
struct GlitchTitel: View {
    let text: String
    @Environment(\.glitchStill) private var still

    init(_ text: String) { self.text = text }

    var body: some View {
        if RuhigeDarstellung.shared.istAktiv {
            Text(text).foregroundStyle(Theme.textPrimary).accessibilityAddTraits(.isHeader)
        } else {
            let riss = GlitchSystem.shared.rissTitelVersatz(still: still)
            let kanal = GlitchSystem.shared.rissKanalVersatz(still: still)
            let ruhe = GlitchTitelBild.istRuhe(riss: riss, kanal: kanal)
            Text(text)
                .foregroundStyle(Theme.textPrimary)
                .opacity(ruhe ? 1 : 0)
                .overlay {
                    if !ruhe {
                        // Small titles tear less: the same points would tear them apart.
                        GeometryReader { geometrie in
                            GlitchTitelRiss(text: text, bild: GlitchTitelBild(riss: riss, kanal: kanal, hoehe: geometrie.size.height))
                        }
                        .allowsHitTesting(false)
                    }
                }
                // The hidden text takes no touches, and the torn half must not carry them away.
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// One frame of a torn headline: the upper half stays, the lower one moves, each with a color ghost.
/// The ghost is a coloured copy of the glyphs behind them, the picture of a shadow with radius 0. A shadow is drawn
/// anew whenever its offset changes, on every step of a rift; a copy keeps its drawn layer and only moves.
struct GlitchTitelRiss: View {
    let text: String
    let bild: GlitchTitelBild

    var body: some View {
        ZStack(alignment: .topLeading) {
            Haelfte(text: text, oben: true, geist: Theme.cyan, geistVersatz: -bild.geist)
            Haelfte(text: text, oben: false, geist: Theme.magenta, geistVersatz: bild.geist)
                .offset(x: bild.versatz)
        }
    }

    private struct Haelfte: View {
        let text: String
        let oben: Bool
        let geist: Color
        let geistVersatz: CGFloat

        var body: some View {
            ZStack(alignment: .topLeading) {
                Text(text).foregroundStyle(geist).offset(x: geistVersatz)
                Text(text).foregroundStyle(Theme.textPrimary)
            }
            .clipShape(GlitchTitelHaelfte(oben: oben))
        }
    }
}

// MARK: - Kopfband

/// The glitch dressing of a list or chat head: scanlines behind it, the tile mass in its top right corner and the
/// broken line at its lower edge. One component for the inbox and the chat on both platforms, so the look cannot
/// drift apart.
///
/// Two shapes: as its own strip above a list or chat (`alsStreifen`) the calm look takes no room at all — an empty
/// strip would be ornament too. As a background of a header it keeps the surface and a plain separating line, which
/// every screen needs with or without effects; only the scanlines, tiles and the broken seam go away.
struct GlitchKopfband: View {
    /// Space kept free on the left, so a narrow head keeps its title readable.
    var freiLinks: CGFloat = 140
    var samen: UInt32 = 405
    var teile = 22
    /// Own 17-pt strip above a list instead of the background of a header.
    var alsStreifen = false

    var body: some View {
        if RuhigeDarstellung.shared.istAktiv {
            if alsStreifen {
                Color.clear.frame(height: 0)
            } else {
                ZStack(alignment: .bottom) {
                    // A theme's own header color; the list surface for every other theme (`Theme.kopf`).
                    Theme.kopf
                    Rectangle().fill(Theme.line).frame(height: 2)
                }
            }
        } else {
            ZStack { Theme.bgSurface; GlitchScanlines() }
                .overlay { GlitchKopfKacheln(freiLinks: freiLinks) }
                .clipped()
                .overlay(alignment: .bottom) { GlitchBruchlinie(samen: samen, teile: teile) }
                .frame(height: alsStreifen ? 17 : nil)
        }
    }
}

// MARK: - Kopfkacheln

/// The header's tile mass for any width. On narrow headers `freiLinks` keeps the title readable.
/// Use it as `.overlay { GlitchKopfKacheln(freiLinks: 140) }` on the view that clips the header area.
struct GlitchKopfKacheln: View {
    var freiLinks: CGFloat = 0

    var body: some View {
        Color.clear
            .overlay(alignment: .topTrailing) { GlitchKachelebene(.kopf) }
            .mask {
                HStack(spacing: 0) {
                    Color.clear.frame(width: freiLinks)
                    Rectangle()
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Trennkante

/// The tile edge between chat list and chat, in two parts, so that it never covers anything readable.
/// `.liste` goes behind the list's rows, `.chat` over the divider, offset by its width; it ends before the chat content.
/// Both parts show the same mass and so run in step.
struct GlitchKantenKacheln: View {
    enum Seite { case liste, chat }

    let seite: Seite

    var body: some View {
        let kante = GlitchVorgaben.kanteListenkante
        GlitchKachelebene(.kante, spalten: seite == .liste ? 0 ..< kante : kante ..< kante + GlitchVorgaben.kanteBreiteChat)
    }
}

// MARK: - Risslinien

/// The rift bars. Put this in the background of the message timeline: they run behind the bubbles.
struct GlitchRissLinien: View {
    @Environment(\.glitchStill) private var still

    var body: some View {
        GeometryReader { geometrie in
            if !RuhigeDarstellung.shared.istAktiv { GlitchStoerEbene(orte: [.flaeche], still: still) }
            if let riss = GlitchSystem.shared.riss(still: still), let x = GlitchSystem.shared.rissBalkenVersatz {
                ForEach(Array(riss.balkenHoehen.enumerated()), id: \.offset) { _, anteil in
                    Balken()
                        .frame(width: geometrie.size.width + 48, height: GlitchVorgaben.rissBalkenHoehe)
                        .offset(x: x - 24, y: geometrie.size.height * anteil)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Balken: View {
        var body: some View {
            Canvas(rendersAsynchronously: false) { ctx, groesse in
                ctx.fill(Path(CGRect(x: 0, y: 0, width: groesse.width, height: 2)), with: .color(Theme.cyan))
                var karo = Path()
                var x: CGFloat = 0
                while x < groesse.width {
                    let oben = Int(x / 4) % 2 == 0
                    karo.addRect(CGRect(x: x, y: oben ? 5 : 9, width: 4, height: 4))
                    x += 4
                }
                ctx.fill(Path(CGRect(x: 0, y: 5, width: groesse.width, height: 8)), with: .color(Theme.bgRail))
                ctx.fill(karo, with: .color(Theme.magenta))
                ctx.fill(Path(CGRect(x: 0, y: 13, width: groesse.width, height: 1)), with: .color(Theme.textPrimary))
            }
        }
    }
}

extension View {
    /// Free-standing chat text keeps its contrast: rift bars run behind this ground, not through the glyphs.
    func glitchTextGrund(markiert: Bool = false) -> some View {
        background(markiert ? Theme.cyan.opacity(0.14) : .clear).background(Theme.bgBase)
    }
}

// MARK: - Statische Textur

/// Scanlines on rail and headers, behind the text. Drawn once; no timer.
struct GlitchScanlines: View {
    var body: some View {
        if !RuhigeDarstellung.shared.istAktiv {
            Canvas(rendersAsynchronously: false) { ctx, groesse in
                var pfad = Path()
                var y: CGFloat = 0
                while y < groesse.height {
                    pfad.addRect(CGRect(x: 0, y: y, width: groesse.width, height: 1))
                    y += 3
                }
                ctx.fill(pfad, with: .color(Theme.cyan.opacity(GlitchVorgaben.scanlineAlpha)))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A separator broken into offset pieces; a plain line in calm mode.
struct GlitchBruchlinie: View {
    var samen: UInt32 = 77
    var teile = 16
    @Environment(\.glitchStill) private var still

    var body: some View {
        Group {
            if RuhigeDarstellung.shared.istAktiv {
                Rectangle().fill(Theme.line).frame(height: 2)
            } else {
                let stuecke = GlitchKachelGenerator.bruchlinie(samen: samen, teile: teile)
                let riss = GlitchSystem.shared.rissKopfVersatz(still: still)
                Canvas(rendersAsynchronously: false) { ctx, groesse in
                    let summe = stuecke.reduce(0) { $0 + $1.wachstum }
                    var x: CGFloat = 0
                    for (index, stueck) in stuecke.enumerated() {
                        let breite = groesse.width * stueck.wachstum / summe
                        // In a torn header every third piece stays, the others part ways.
                        let dx = riss * CGFloat(index % 3 - 1)
                        ctx.fill(Path(CGRect(x: x + dx, y: stueck.dy, width: breite, height: 2)), with: .color(Self.farbe(stueck.ton)))
                        x += breite
                    }
                }
            }
        }
        .frame(height: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func farbe(_ ton: GlitchKachel.Ton) -> Color {
        switch ton {
        case .cyan: Theme.cyan
        case .magenta: Theme.magenta
        case .lime: Theme.lime
        default: Theme.line
        }
    }
}

/// Blinking cursor of the status bar.
struct GlitchCursor: View {
    var body: some View {
        if RuhigeDarstellung.shared.istAktiv {
            Color.clear.frame(width: 6, height: 11)
        } else {
            GlitchEbenenView(schluessel: "cursor") { dunkel in
                [GlitchEbene(farbe: GlitchTextur.farbe(.cyan, dunkel: dunkel), rahmen: CGRect(x: 0, y: 0, width: 6, height: 11),
                             spur: GlitchVorgaben.cursor)]
            }
            .frame(width: 6, height: 11)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Thin streaks behind the timeline. They never lie above text.
struct GlitchSchlieren: View {
    var body: some View {
        if !RuhigeDarstellung.shared.istAktiv {
            GeometryReader { geometrie in
                let groesse = geometrie.size
                GlitchEbenenView(schluessel: "schlieren.\(Int(groesse.width)).\(Int(groesse.height))", beschneiden: true) { dunkel in
                    Self.ebenen(groesse, dunkel: dunkel)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private static func ebenen(_ g: CGSize, dunkel: Bool) -> [GlitchEbene] {
        let werte: [(x: CGFloat, y: CGFloat, b: CGFloat, h: CGFloat, ton: GlitchKachel.Ton, links: Bool, spur: GlitchSpur?)] = [
            (0, 0.18, 0.38, 3, .cyan, true, nil),
            (0.54, 0.37, 0.46, 3, .magenta, false, GlitchVorgaben.streifenLang),
            (0, 0.64, 0.30, 2, .magenta, true, nil),
            (0.66, 0.83, 0.34, 3, .cyan, false, GlitchVorgaben.streifenLang),
        ]
        return werte.map { wert in
            let breite = max(1, Int(g.width * wert.b))
            let rahmen = CGRect(x: g.width * wert.x, y: g.height * wert.y, width: CGFloat(breite), height: wert.h)
            return GlitchEbene(bild: verlauf(breite: breite, farbe: GlitchTextur.farbe(wert.ton, dunkel: dunkel), links: wert.links),
                               rahmen: rahmen, spur: wert.spur)
        }
    }

    private static func verlauf(breite: Int, farbe: CGColor, links: Bool) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: breite, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let verlauf = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [farbe, farbe.copy(alpha: 0)!] as CFArray, locations: [0, 1])
        else { return nil }
        ctx.drawLinearGradient(verlauf, start: CGPoint(x: links ? 0 : CGFloat(breite), y: 0), end: CGPoint(x: links ? CGFloat(breite) : 0, y: 0), options: [])
        return ctx.makeImage()
    }
}

/// A picture cut into offset strips. Plain picture in calm mode. Pictures only, never text.
struct GlitchFotostreifen: View {
    let bild: CGImage
    var streifen = 11
    @Environment(\.glitchStill) private var still

    /// Static offsets of the design. They reach past the frame on purpose; the row keeps its layout.
    private static let versatz: [CGFloat] = [0, 12, -8, 34, -22, 6, 58, -40, 14, -6, 26]

    var body: some View {
        let ruhig = RuhigeDarstellung.shared.istAktiv
        GeometryReader { geometrie in
            let groesse = geometrie.size
            GlitchEbenenView(schluessel: "foto.\(ObjectIdentifier(bild)).\(Int(groesse.width)).\(Int(groesse.height)).\(ruhig)",
                             rissVersaetze: rissVersaetze, rissAusfaelle: rissAusfaelle) { _ in
                ebenen(groesse, ruhig: ruhig)
            }
        }
        .allowsHitTesting(false)
    }

    private var rissVersaetze: [CGFloat] {
        (0 ..< streifen).map { GlitchSystem.shared.rissVersatz(fuer: "streifen.\($0)", anteil: 0.3, faktor: 2, still: still) }
    }

    private var rissAusfaelle: Set<Int> {
        Set((0 ..< streifen).filter { GlitchSystem.shared.rissAusfall(fuer: "streifen.\($0)", still: still) })
    }

    private func ebenen(_ g: CGSize, ruhig: Bool) -> [GlitchEbene] {
        let teile = ruhig ? 1 : streifen
        // Aspect fill: crop the longer side of the picture.
        let bildSeite = CGFloat(bild.width) / CGFloat(bild.height), rahmenSeite = g.width / max(1, g.height)
        let breite = bildSeite > rahmenSeite ? rahmenSeite / bildSeite : 1
        let hoehe = bildSeite > rahmenSeite ? 1 : bildSeite / rahmenSeite
        return (0 ..< teile).map { index in
            let streifenHoehe = g.height / CGFloat(teile), anteil = hoehe / CGFloat(teile)
            let nummer = index + 1
            // contentsRect counts from the bottom on macOS and from the top on iOS.
            #if os(macOS)
            let zeile = CGFloat(teile - 1 - index)
            #else
            let zeile = CGFloat(index)
            #endif
            let spur: GlitchSpur? = ruhig ? nil : nummer % 4 == 0 ? GlitchVorgaben.streifenLang : nummer % 3 == 0 ? GlitchVorgaben.streifen : nil
            return GlitchEbene(bild: bild, rahmen: CGRect(x: 0, y: streifenHoehe * CGFloat(index), width: g.width, height: streifenHoehe),
                               ausschnitt: CGRect(x: (1 - breite) / 2, y: (1 - hoehe) / 2 + anteil * zeile, width: breite, height: anteil),
                               spur: spur, grundVersatz: ruhig ? 0 : Self.versatz[index % Self.versatz.count])
        }
    }
}
