import CoreText
import os
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Schriftkanäle

/// The writing of the Pling design: the app's monospaced rest font plus three clearly different system designs.
/// No bundled font is needed; the design already names system mono for headings and SF for reading text.
nonisolated enum GlitchSchrift: String, CaseIterable, Sendable {
    /// Rest: the monospaced writing of the design.
    case mono
    /// Grotesque: SF Pro, the app's reading face.
    case grotesk
    /// Serif: New York.
    case serif
    /// Rounded: SF Rounded, the softer counterpart.
    case rund

    /// The fonts a jump may take. `mono` is the rest and never a jump target.
    static let springend: [GlitchSchrift] = [.grotesk, .serif, .rund]

    var istRuhe: Bool { self == .mono }

    /// SwiftUI font of one channel. Every design keeps the same point size; the fixed cells of the line absorb the
    /// different widths, so a jump can never reflow the title.
    func schrift(groesse: CGFloat, gewicht: Font.Weight) -> Font {
        switch self {
        case .mono: .system(size: groesse, weight: gewicht, design: .monospaced)
        case .grotesk: .system(size: groesse, weight: .semibold, design: .default).width(.condensed)
        case .serif: .system(size: groesse, weight: .semibold, design: .serif)
        case .rund: .system(size: groesse, weight: .semibold, design: .rounded)
        }
    }
}

/// One frame of the title: the characters to draw and the font of each of them. The frame never touches the source
/// text; only this display value changes. Positions are the fixed cells of the rest font, so the layout stays put.
nonisolated struct GlitchSchriftBild: Sendable, Equatable {
    /// What is drawn: the title, or the noise of a scramble.
    var anzeige: String
    /// One channel per character of the title.
    var schriften: [GlitchSchrift]

    static func ruhe(_ text: String) -> GlitchSchriftBild {
        GlitchSchriftBild(anzeige: text, schriften: Array(repeating: .mono, count: text.count))
    }
}

/// The frames of a font jump: in every step one to three letters change their writing, the next step picks others
/// and another font. The run ends by itself (`ruhe: nil`), the plain title is back after about a third of a second.
nonisolated enum GlitchSchriftAblauf {
    static func bilder(_ text: String, zufall: () -> Double) -> [GlitchSchriftBild] {
        let zeichen = Array(text)
        let stellen = zeichen.indices.filter { !zeichen[$0].isWhitespace }
        guard !stellen.isEmpty else { return [] }
        let hoechstens = min(GlitchVorgaben.schriftHoechstens, stellen.count)
        var bilder: [GlitchSchriftBild] = []
        for schritt in 0 ..< GlitchVorgaben.schriftSchritte {
            var schriften = Array(repeating: GlitchSchrift.mono, count: zeichen.count)
            // At least two letters: at 15 pt a single glyph is too easy to miss.
            let anzahl = hoechstens < 2 ? hoechstens : 2 + min(hoechstens - 2, Int(zufall() * Double(hoechstens - 1)))
            var frei = stellen
            for sprung in 0 ..< anzahl where !frei.isEmpty {
                let index = min(frei.count - 1, Int(zufall() * Double(frei.count)))
                let stelle = frei.remove(at: index)
                // Cycled, not random: one run shows every jump font, whatever the seed.
                schriften[stelle] = GlitchSchrift.springend[(schritt + sprung) % GlitchSchrift.springend.count]
            }
            bilder.append(GlitchSchriftBild(anzeige: text, schriften: schriften))
        }
        return bilder
    }

    static func springen(_ text: String, zufall: () -> Double) -> GlitchAblauf<GlitchSchriftBild?> {
        let schritte = bilder(text, zufall: zufall).map { Optional($0) }
        return GlitchAblauf(dauer: GlitchVorgaben.schriftBildDauer * Double(schritte.count), bilder: schritte, ruhe: nil)
    }
}

/// When the next jump comes and whether the run scrambles instead. Uneven gaps, mostly short, sometimes a long calm.
nonisolated enum GlitchSchriftRegie {
    static func warten(_ zufall: GlitchZufall) -> Double {
        let art = zufall.naechste()
        for stufe in GlitchVorgaben.schriftAbstaende where art < stufe.bis {
            return zufall.bereich(stufe.von.lowerBound, stufe.von.upperBound)
        }
        let letzte = GlitchVorgaben.schriftAbstaende[GlitchVorgaben.schriftAbstaende.count - 1].von
        return zufall.bereich(letzte.lowerBound, letzte.upperBound)
    }

    static func scrambelt(_ zufall: GlitchZufall) -> Bool {
        zufall.naechste() < GlitchVorgaben.schriftScrambleAnteil
    }
}

// MARK: - Maße

/// What a frame shows and what VoiceOver reads, decided in one place: the drawn characters may be noise of a scramble,
/// the label stays the clear title. The test drives a real scramble frame through this value, so a body that ever
/// starts labelling the frame fails.
nonisolated struct GlitchSchriftZugang: Equatable {
    /// The characters drawn this frame.
    let anzeige: String
    /// What VoiceOver reads: always the clear title, never `anzeige`.
    let beschriftung: String

    init(text: String, bild: GlitchSchriftBild?) {
        anzeige = bild?.anzeige ?? text
        beschriftung = text
    }
}

/// The fixed cells of the title. Measured from the rest font, so every other font draws inside the same cell and the
/// title's box never changes. The rest text is monospaced, so one advance is the width of every character.
///
/// Measured once per size and cached: the cells are read in every body of every frame and ghost layer. The width is
/// the glyph advance straight from Core Text, never string drawing (`size(withAttributes:)`): that path builds and
/// copies an attribute dictionary in the typesetter and aborted the Mac app with an `NSInvalidArgumentException`
/// (#57). A measurement that fails or is not a positive finite number falls back to the design's proportions.
nonisolated enum GlitchSchriftMass {
    struct Mass: Equatable, Sendable {
        let breite: CGFloat
        let hoehe: CGFloat
    }

    /// The advance of SF Mono is about 0.62 em, its line about 1.2 em.
    static let rueckfallBreite: CGFloat = 0.62
    static let rueckfallHoehe: CGFloat = 1.2

    private static let ablage = OSAllocatedUnfairLock(initialState: [CGFloat: Mass]())

    static func zellBreite(groesse: CGFloat) -> CGFloat { mass(groesse: groesse).breite }

    static func zeilenHoehe(groesse: CGFloat) -> CGFloat { mass(groesse: groesse).hoehe }

    static func mass(groesse: CGFloat) -> Mass {
        // A broken size is measured (and falls back) but never stored: NaN never finds its own key again.
        guard groesse.isFinite, groesse > 0 else { return messen(groesse: groesse) }
        // Keyed by the hundredth of a point, so a computed size cannot grow the store without end.
        let schluessel = (groesse * 100).rounded() / 100
        if let bekannt = ablage.withLock({ $0[schluessel] }) { return bekannt }
        // Measured outside the lock; two first callers may both measure and store the same value.
        let neu = messen(groesse: schluessel)
        ablage.withLock { $0[schluessel] = neu }
        return neu
    }

    /// How many sizes are stored; for tests.
    static var gespeicherteGroessen: Int { ablage.withLock { $0.count } }

    /// A usable width or height: the measurement if it is a positive finite number, else the fallback in em.
    static func geprueft(_ gemessen: CGFloat?, groesse: CGFloat, rueckfall: CGFloat) -> CGFloat {
        if let gemessen, gemessen.isFinite, gemessen > 0 { return gemessen }
        let sicher = groesse.isFinite && groesse > 0 ? groesse : 15
        return ceil(sicher * rueckfall * 100) / 100
    }

    private static func messen(groesse: CGFloat) -> Mass {
        #if os(macOS)
        let schrift = NSFont.monospacedSystemFont(ofSize: groesse, weight: .medium)
        let hoehe = ceil(schrift.ascender - schrift.descender + schrift.leading)
        #else
        let schrift = UIFont.monospacedSystemFont(ofSize: groesse, weight: .medium)
        let hoehe = ceil(schrift.lineHeight)
        #endif
        return Mass(breite: geprueft(vorschub(schrift as CTFont), groesse: groesse, rueckfall: rueckfallBreite),
                    hoehe: geprueft(hoehe, groesse: groesse, rueckfall: rueckfallHoehe))
    }

    /// The horizontal advance of „M“, read from the font's glyph table; nil if the font has no such glyph.
    static func vorschub(_ schrift: CTFont) -> CGFloat? {
        var zeichen: [UniChar] = Array("M".utf16)
        var glyphen = [CGGlyph](repeating: 0, count: zeichen.count)
        guard CTFontGetGlyphsForCharacters(schrift, &zeichen, &glyphen, zeichen.count) else { return nil }
        var vorschub = CGSize.zero
        CTFontGetAdvancesForGlyphs(schrift, .horizontal, &glyphen, &vorschub, glyphen.count)
        return vorschub.width
    }
}

// MARK: - Umgebung

private struct GlitchSchriftSelbstSchluessel: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False in a lab picture: then only the frame the lab triggers is drawn, never a self-triggered run.
    var glitchSchriftSelbst: Bool {
        get { self[GlitchSchriftSelbstSchluessel.self] }
        set { self[GlitchSchriftSelbstSchluessel.self] = newValue }
    }
}

// MARK: - Zeile

/// One line of fixed cells. The source layout stays the monospaced title; a cell only changes its glyph, never its
/// place. A wider design is scaled down inside its cell instead of pushing its neighbours away.
struct GlitchSchriftZeile: View {
    let anzeige: String
    let schriften: [GlitchSchrift]
    let groesse: CGFloat
    let gewicht: Font.Weight
    /// The colour ghosts of a rift draw the same line in their own colour.
    var farbe: Color = Theme.textPrimary

    private var zellBreite: CGFloat { GlitchSchriftMass.zellBreite(groesse: groesse) }
    private var zeilenHoehe: CGFloat { GlitchSchriftMass.zeilenHoehe(groesse: groesse) }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(anzeige.enumerated()), id: \.offset) { index, zeichen in
                Text(String(zeichen))
                    .font(kanal(index).schrift(groesse: groesse, gewicht: gewicht))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .frame(width: zellBreite, height: zeilenHoehe)
            }
        }
        .fixedSize()
        .foregroundStyle(farbe)
        .accessibilityHidden(true)
    }

    private func kanal(_ index: Int) -> GlitchSchrift {
        schriften.indices.contains(index) ? schriften[index] : .mono
    }
}

// MARK: - Titel

/// „Wähle einen Chat.“ in the writing of the design, with the app's own glitch language: letters jump into other
/// fonts, the shared rift tears the line and moves its colour ghosts, and a scramble run now and then changes the
/// writing itself. The source text keeps the layout and is the only thing VoiceOver reads; every effect frame is an
/// overlay and hidden from it. Calm mode, a theme without effects and „Bewegung reduzieren“ leave the still title.
struct GlitchSchriftTitel: View {
    static let text = "Wähle einen Chat."

    var text: String = GlitchSchriftTitel.text
    var groesse: CGFloat = 15
    var gewicht: Font.Weight = .medium

    @Environment(\.glitchStill) private var still
    @Environment(\.glitchSchriftSelbst) private var selbstAktiv
    @GlitchFensterAktiv private var fensterAktiv
    /// The run plan lives in a reference: the clock's closures see its current state, not a stale struct copy.
    @State private var ablauf = GlitchSchriftTakt()

    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }
    /// No plan in a still subtree, in calm mode, in an inactive window or in a lab picture without self-triggering.
    private var bereit: Bool { !ruhig && !still && fensterAktiv && selbstAktiv }
    private var zellBreite: CGFloat { GlitchSchriftMass.zellBreite(groesse: groesse) }
    private var zeilenHoehe: CGFloat { GlitchSchriftMass.zeilenHoehe(groesse: groesse) }

    var body: some View {
        let system = GlitchSystem.shared
        let bild = still ? nil : system.schriftBild
        let riss = still ? 0 : system.rissTitelVersatz
        let kanal = still ? 0 : system.rissKanalVersatz
        let rissBild = GlitchTitelBild(riss: riss, kanal: kanal, hoehe: zeilenHoehe)
        let bewegt = bild != nil || rissBild != .ruhe
        let schriften = bild?.schriften ?? Array(repeating: GlitchSchrift.mono, count: text.count)
        let zugang = GlitchSchriftZugang(text: text, bild: bild)

        ZStack(alignment: .topLeading) {
            ruheText
                .opacity(bewegt ? 0 : 1)
            if !ruhig, bewegt {
                if rissBild == .ruhe {
                    GlitchSchriftZeile(anzeige: zugang.anzeige, schriften: schriften,
                                       groesse: groesse, gewicht: gewicht)
                } else {
                    GlitchSchriftRiss(anzeige: zugang.anzeige, schriften: schriften, bild: rissBild,
                                      groesse: groesse, gewicht: gewicht)
                }
            }
        }
        .frame(width: zellBreite * CGFloat(text.count), height: zeilenHoehe, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zugang.beschriftung)
        .accessibilityAddTraits(.isHeader)
        .onAppear { ablauf.setzen(bereit: bereit, text: text) }
        // Ends every plan, retry and wait for a living window: nothing may call back into a view that is gone.
        .onDisappear { ablauf.beenden() }
        .onChange(of: bereit) { _, neu in ablauf.setzen(bereit: neu, text: text) }
    }

    /// The source text: the rest writing, the only readable layer between the frames.
    private var ruheText: some View {
        Text(text)
            .font(.system(size: groesse, weight: gewicht, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(Theme.textPrimary)
            .frame(width: zellBreite * CGFloat(text.count), height: zeilenHoehe, alignment: .leading)
    }
}

/// The empty state's runs: a pause, a run, the next pause. Holds the plan, the retry and the wait for a living window,
/// and `beenden` takes all of them back.
@MainActor final class GlitchSchriftTakt {
    private let system: GlitchSystem
    private var text = GlitchSchriftTitel.text
    private var plan: Int?
    private var wartet: Int?
    private(set) var darfLaufen = false

    init(system: GlitchSystem = .shared) {
        self.system = system
    }

    /// True while a pause or retry is planned or a wait for a living window is open; for tests.
    var istAktiv: Bool { plan != nil || wartet != nil }

    func setzen(bereit: Bool, text: String) {
        self.text = text
        darfLaufen = bereit
        neuPlanen()
    }

    func beenden() {
        darfLaufen = false
        abbrechen()
    }

    private func neuPlanen() {
        abbrechen()
        guard darfLaufen else { return }
        plan = system.takt.planen(in: GlitchSchriftRegie.warten(GlitchSystemZufall())) { [weak self] in
            self?.plan = nil
            self?.faellig()
        }
    }

    private func abbrechen() {
        if let plan { system.takt.stornieren(plan) }
        plan = nil
        if let wartet { system.belebungStornieren(wartet) }
        wartet = nil
    }

    private func faellig() {
        guard darfLaufen else { return }
        // An active window can still be hidden, minimised or covered: then nothing runs and no timer waits until one
        // is on screen again, which plans a fresh pause.
        guard system.takt.hatLebendige else {
            wartet = system.sobaldLebendig { [weak self] in
                self?.wartet = nil
                self?.neuPlanen()
            }
            return
        }
        // The mirror already includes an active window; a captured `fensterAktiv` could be the old copy.
        let gelaufen = system.schriftAbspielen(text, scramble: GlitchSchriftRegie.scrambelt(GlitchSystemZufall()),
                                               fensterLebendig: true)
        if gelaufen {
            neuPlanen()
        } else {
            // The shared lock of a rift is running: retry once it is free instead of skipping the beat.
            plan = system.takt.planen(in: 0.4) { [weak self] in
                self?.plan = nil
                self?.faellig()
            }
        }
    }
}

/// One torn frame of the font line: the lower half moves, both halves carry the colour ghosts of the shared rift.
/// The structure is the headline's (`GlitchTitelRiss`); only its line is made of fixed cells.
struct GlitchSchriftRiss: View {
    let anzeige: String
    let schriften: [GlitchSchrift]
    let bild: GlitchTitelBild
    let groesse: CGFloat
    let gewicht: Font.Weight

    var body: some View {
        ZStack(alignment: .topLeading) {
            haelfte(oben: true, geist: Theme.cyan, geistVersatz: -bild.geist)
            haelfte(oben: false, geist: Theme.magenta, geistVersatz: bild.geist)
                .offset(x: bild.versatz)
        }
        .accessibilityHidden(true)
    }

    /// The ghost is a coloured copy behind the line, as in `GlitchTitelRiss`: it moves instead of being redrawn.
    private func haelfte(oben: Bool, geist: Color, geistVersatz: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            GlitchSchriftZeile(anzeige: anzeige, schriften: schriften, groesse: groesse, gewicht: gewicht, farbe: geist)
                .offset(x: geistVersatz)
            GlitchSchriftZeile(anzeige: anzeige, schriften: schriften, groesse: groesse, gewicht: gewicht)
        }
        .clipShape(GlitchTitelHaelfte(oben: oben))
    }
}
