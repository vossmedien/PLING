import CoreGraphics
import Foundation

/// One discrete state of a continuous effect: an offset of its layer and an opacity.
nonisolated struct GlitchSchritt: Sendable, Hashable {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var alpha: CGFloat = 1
}

/// A looping effect made of equally long steps (CSS `steps(1)`). Pure function of the time.
nonisolated struct GlitchSpur: Sendable, Hashable {
    let name: String
    let periode: Double
    let schritte: [GlitchSchritt]

    var schrittDauer: Double { periode / Double(schritte.count) }
    /// Nominal rate of the design: steps per period.
    var spruengeProSekunde: Double { Double(schritte.count) / periode }

    func index(bei t: Double) -> Int {
        let phase = t.truncatingRemainder(dividingBy: periode)
        return min(schritte.count - 1, Int((phase + 1e-9) / schrittDauer))
    }

    func zustand(bei t: Double) -> GlitchSchritt { schritte[index(bei: t)] }

    /// The next time after `t` at which the visible state really changes. Equal neighbors do not wake the clock.
    func naechsterSprung(nach t: Double) -> Double? {
        guard Set(schritte).count > 1 else { return nil }
        let aktuell = zustand(bei: t)
        var kandidat = (floor((t + 1e-9) / schrittDauer) + 1) * schrittDauer
        while zustand(bei: kandidat) == aktuell { kandidat += schrittDauer }
        return kandidat
    }

    /// The same rhythm with wider steps. The strength setting uses it, the tests keep the baseline lengths.
    func skaliert(_ faktor: CGFloat) -> GlitchSpur {
        guard faktor != 1 else { return self }
        return GlitchSpur(name: name, periode: periode,
                          schritte: schritte.map { GlitchSchritt(dx: $0.dx * faktor, dy: $0.dy * faktor, alpha: $0.alpha) })
    }
}

/// A short one-shot effect: values held for equal slices of `dauer`, then back to rest.
nonisolated struct GlitchAblauf<Wert: Sendable>: Sendable {
    let dauer: Double
    let bilder: [Wert]
    let ruhe: Wert

    var bildDauer: Double { dauer / Double(bilder.count) }
}

/// One frame of the headline, in points. Both values are 0 outside a rift, so nothing but the plain text is drawn.
nonisolated struct GlitchTitelBild: Sendable, Equatable {
    /// Offset of the lower half.
    var versatz: CGFloat = 0
    /// Distance of the color ghosts from the glyphs.
    var geist: CGFloat = 0

    static let ruhe = GlitchTitelBild()

    /// True when neither frame of the rift moves the headline.
    static func istRuhe(riss: CGFloat, kanal: CGFloat) -> Bool { riss == 0 && kanal == 0 }

    /// `riss` and `kanal` are the rift's current offsets; `hoehe` is the height of the title.
    init(riss: CGFloat, kanal: CGFloat, hoehe: CGFloat) {
        guard !Self.istRuhe(riss: riss, kanal: kanal) else { return }
        let anteil = GlitchVorgaben.titelRissAnteil(hoehe: hoehe)
        versatz = riss * anteil
        // Every rift shows its ghosts. A channel drift pushes them further out, on either side.
        geist = (kanal + (kanal < 0 ? -1 : 1) * GlitchVorgaben.titelGeist) * anteil
    }

    private init() {}
}

/// What an effect may do to the screen at most. Used by the photosensitivity tests.
nonisolated struct GlitchEffektGrenze: Sendable {
    let name: String
    /// Share of the window's area the effect covers at most.
    let flaechenAnteil: Double
    /// Strongest opacity of the changing pixels.
    let alpha: Double
}

/// All numbers of the „Mischung“ design in one place.
nonisolated enum GlitchVorgaben {
    // MARK: Ereignisse

    static let sperre = 0.9
    static let jitterDauer = 0.14
    static let rissBlockDauer = 0.22
    static let rissLinienDauer = 0.2
    static let ankunftDauer = 0.28
    static let scrambleSchritte = 5
    static let scrambleTakt = 0.066
    static let selbstRissMinimum = 1.1
    static let selbstRissMaximum = 13.0
    /// Gaps of the self-triggered rift: 40 % short, 45 % medium, 15 % a long calm. About one rift in 4.3 s.
    static let selbstAbstaende: [(bis: Double, von: ClosedRange<Double>)] = [
        (0.4, 1.1 ... 2.6), (0.85, 2.6 ... 6.5), (1, 6.5 ... 13),
    ]
    /// Strength of one rift. Scales offsets and the number of pieces.
    static let staerkeBereich: ClosedRange<CGFloat> = 0.7 ... 1.8
    /// Above 1 most rifts stay near the lower end.
    static let staerkeSchiefe = 2.4
    /// Weight factor of the last but one variant; the last one has weight 0.
    static let vorletzteGewicht = 0.35
    /// Picks that must pass after a big event before the next one.
    static let lawineAbstand = 8
    /// No visible step of a rift is shorter.
    static let kuerzesterSchritt = 0.08
    /// The self-triggered rift waits this long after the last keystroke.
    static let tippenRuhe = 2.0
    /// A burst is a short run of hard rifts, followed by a long calm. This share of the waits starts one.
    static let ausbruchAnteil = 0.3
    /// Gap inside a burst. Above the shared lock, below the calm gaps.
    static let ausbruchAbstand: ClosedRange<Double> = 1.1 ... 2.4
    /// Rifts in one burst, including the one that opens it.
    static let ausbruchZusatz = 1 ... 3
    /// No new burst while a long list moved this recently.
    static let scrollRuhe = 0.7

    static let gewichtChatwechsel = 0.7
    static let gewichtDruck = 0.3
    static let gewichtSenden = 0.8
    static let gewichtHover = 0.06

    // MARK: Leerzustand

    /// Gaps between the font jumps of „Wähle einen Chat.“: 60 % short, 28 % medium, 12 % a long calm.
    static let schriftAbstaende: [(bis: Double, von: ClosedRange<Double>)] = [
        (0.6, 1.2 ... 2.4), (0.88, 2.4 ... 4.6), (1, 5.2 ... 9.0),
    ]
    /// Steps of one jump run. Four steps of 90 ms keep the writing readable after a third of a second.
    static let schriftSchritte = 4
    static let schriftBildDauer = 0.09
    /// Most letters that change their font in one step.
    static let schriftHoechstens = 3
    /// Share of the runs that scramble the whole line instead of jumping single letters.
    static let schriftScrambleAnteil = 0.28

    // MARK: Darstellung

    /// Strength of the design's default (`staerke` 70).
    static let staerke: CGFloat = 1.05
    /// Line height from which a headline tears in full; a 26 pt monospaced headline has about this.
    static let titelVolleHoehe: CGFloat = 30
    /// Distance of the headline's color ghosts in every rift, before the channel drift and the title's share.
    static let titelGeist: CGFloat = 3

    /// Strength of the headline tear, quadratic in its height. `titelRissAnteil` keeps at least half of the offset.
    static func titelStaerke(hoehe: CGFloat) -> CGFloat {
        staerke * min(1, pow(max(hoehe, 0) / titelVolleHoehe, 2))
    }

    /// Static offset of the color edges behind bubbles.
    static var kantenVersatz: CGFloat { 3 * staerke }
    /// Start offset of the arrival effect.
    static let ankunftVersatz: CGFloat = 22
    static let rissBalkenHoehe: CGFloat = 14
    /// Column of the edge mass that lies on the chat list's edge. The mass is 56 pt wide; this is its 16 pt grid start.
    static let kanteListenkante: CGFloat = 16
    /// How far the edge mass reaches into the chat. Keep it below `chatInhaltAbstand`.
    static let kanteBreiteChat: CGFloat = 16
    /// Distance of the first chat content from the list's edge: the 9 pt divider plus the smallest inset, 14 pt.
    static let chatInhaltAbstand: CGFloat = 23
    static let lichtbandHoehe: CGFloat = 160
    static let lichtbandAlpha = 0.035
    static let lichtbandPeriode = 11.0
    /// The sweep is barely visible; a low rate keeps the window server idle.
    static let lichtbandBilderProSekunde: Float = 12
    static let scanlineAlpha = 0.07
    /// Expected share of the list rows a rift marks.
    static let zeilenAnteil = 0.35
    /// Share of the bubbles whose edges swing during a channel drift, and how far.
    static let kanalAnteil = 0.85
    static let kanalFaktor: CGFloat = 1.4
    /// Share of the photo strips that drop out.
    static let ausfallAnteil = 0.3
    /// Band above and below the content where no safe area exists, as on the Mac.
    static let randZone: CGFloat = 5
    /// Share of a rift's headline offsets a title of this height gets. Small titles tear less, but still visibly.
    static func titelRissAnteil(hoehe: CGFloat) -> CGFloat { min(1, max(0.5, titelStaerke(hoehe: hoehe) / staerke)) }

    // MARK: Dauereffekte

    static let drift1 = GlitchSpur(name: "Kacheldrift 3,2 s", periode: 3.2, schritte: [
        GlitchSchritt(), GlitchSchritt(dx: 8), GlitchSchritt(dx: -8, dy: 8), GlitchSchritt(),
    ])
    static let drift2 = GlitchSpur(name: "Kacheldrift 4,4 s", periode: 4.4, schritte: [
        GlitchSchritt(), GlitchSchritt(dy: -8), GlitchSchritt(), GlitchSchritt(dx: -16),
    ])
    static let blenden = GlitchSpur(name: "Kachelblenden 2,8 s", periode: 2.8, schritte: [
        GlitchSchritt(), GlitchSchritt(alpha: 0.2),
    ])
    static let streifen = GlitchSpur(name: "Fotostreifen 3,6 s", periode: 3.6, schritte: [
        GlitchSchritt(), GlitchSchritt(dx: 16), GlitchSchritt(dx: -24),
    ])
    static let streifenLang = GlitchSpur(name: "Fotostreifen und Schlieren 5,2 s", periode: 5.2, schritte: [
        GlitchSchritt(), GlitchSchritt(dx: -24), GlitchSchritt(dx: 16),
    ])
    static let cursor = GlitchSpur(name: "Cursor 2 s", periode: 2, schritte: [
        GlitchSchritt(), GlitchSchritt(alpha: 0),
    ])
    static let rauschen = GlitchSpur(name: "Verschlüsselungsrauschen 1,6 s", periode: 1.6, schritte: [
        GlitchSchritt(), GlitchSchritt(alpha: 0.25),
    ])

    static let alleSpuren = [drift1, drift2, blenden, streifen, streifenLang, cursor, rauschen]

    // MARK: Abläufe

    /// Offsets of the press and send jitter.
    static let jitter = GlitchAblauf(dauer: jitterDauer,
                                     bilder: [CGSize(width: -2, height: 1), CGSize(width: 2, height: -1)], ruhe: .zero)

    /// Remaining offset factor of the arrival effect: `steps(4)` from 1 to 0.
    static let ankunft = GlitchAblauf<CGFloat>(dauer: ankunftDauer, bilder: [1, 0.75, 0.5, 0.25], ruhe: 0)

    /// Blocks: a share of the random offset per step.
    static let rissBlock = GlitchAblauf<CGFloat>(dauer: rissBlockDauer, bilder: [1, -0.5], ruhe: 0)
    /// Headline: absolute offset of the lower half.
    static let rissTitel = GlitchAblauf<CGFloat>(dauer: rissLinienDauer, bilder: [16, -10], ruhe: 0)
    /// Rift bars: horizontal offset; the bars are hidden at rest.
    static let rissBalken = GlitchAblauf<CGFloat?>(dauer: rissLinienDauer, bilder: [-18, 12], ruhe: nil)

    // MARK: Grenzen

    /// Share of a 1280 × 800 window, the largest area of each effect.
    static let grenzen: [GlitchEffektGrenze] = [
        GlitchEffektGrenze(name: "Kacheldrift", flaechenAnteil: 0.06, alpha: 1),
        GlitchEffektGrenze(name: "Kachelblenden", flaechenAnteil: 0.02, alpha: 0.8),
        GlitchEffektGrenze(name: "Fotostreifen und Schlieren", flaechenAnteil: 0.07, alpha: 1),
        GlitchEffektGrenze(name: "Lichtband", flaechenAnteil: 0.2, alpha: lichtbandAlpha),
        GlitchEffektGrenze(name: "Cursor", flaechenAnteil: 0.0001, alpha: 1),
        GlitchEffektGrenze(name: "Rauschen", flaechenAnteil: 0.01, alpha: 0.75),
        GlitchEffektGrenze(name: "Rissbalken", flaechenAnteil: 0.04, alpha: 1),
        GlitchEffektGrenze(name: "Störstücke je Variante", flaechenAnteil: 0.2, alpha: 1),
        // A 15 pt line of 17 cells is about 2 900 pt², the tear and its ghosts stay under 6 000 pt².
        GlitchEffektGrenze(name: "Schriftwechsel im Leerzustand", flaechenAnteil: 0.01, alpha: 1),
    ]

    /// Largest share of the window a fully visible effect may cover (WCAG flash area).
    static let flaechenGrenze = 0.25
    /// A change below this opacity counts as no flash (WCAG: 10 % relative luminance).
    static let blitzAlphaGrenze = 0.1
}
