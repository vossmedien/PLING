import MNMatrix
import Observation
import os
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One color token with its dark and light value.
nonisolated struct GlitchFarbwert: Sendable, Hashable {
    let dunkel: UInt32
    let hell: UInt32
}

/// The single source of all color values (docs/DESIGN.md). Dark values are fixed by the „Mischung“ design.
/// Light values are darkened where needed so every text pair reaches 4.5:1 (see GlitchKontrast).
nonisolated enum GlitchPalette {
    static let grund = GlitchFarbwert(dunkel: 0x0B0C10, hell: 0xECECE7)
    static let flaeche = GlitchFarbwert(dunkel: 0x111318, hell: 0xF6F6F3)
    static let liste = GlitchFarbwert(dunkel: 0x181B22, hell: 0xFFFFFF)
    static let feld = GlitchFarbwert(dunkel: 0x21252E, hell: 0xFFFFFF)
    static let feldHover = GlitchFarbwert(dunkel: 0x2C3240, hell: 0xE9E9E3)
    static let linie = GlitchFarbwert(dunkel: 0x262A33, hell: 0xE3E3DE)
    static let blase = GlitchFarbwert(dunkel: 0x232731, hell: 0xF0F0EC)
    static let eigeneBlase = GlitchFarbwert(dunkel: 0x1E4E4A, hell: 0xD7F3EF)
    static let text = GlitchFarbwert(dunkel: 0xECEEF2, hell: 0x15171C)
    static let sekundaer = GlitchFarbwert(dunkel: 0x9AA1AE, hell: 0x5B6170)
    static let metaEigen = GlitchFarbwert(dunkel: 0xC9DBD9, hell: 0x3D5552)
    static let cyan = GlitchFarbwert(dunkel: 0x3ED6C8, hell: 0x086F66)
    static let cyanHover = GlitchFarbwert(dunkel: 0x7FE9DF, hell: 0x0A5F58)
    static let lime = GlitchFarbwert(dunkel: 0xA8C93A, hell: 0x56700A)
    static let magenta = GlitchFarbwert(dunkel: 0xE8467C, hell: 0xB3245A)
    static let auswahl = GlitchFarbwert(dunkel: 0x1C2B30, hell: 0xE3F4F1)
    static let hover = GlitchFarbwert(dunkel: 0x1F232B, hell: 0xF1F1EC)
    static let fehler = GlitchFarbwert(dunkel: 0xFF6B5E, hell: 0xB42C20)
    /// Text on cyan, magenta, lime and on `text`-colored fills.
    static let aufAkzent = GlitchFarbwert(dunkel: 0x0B0C10, hell: 0xFFFFFF)
}

/// All color values of one theme. Every theme fills every field, so a new one cannot forget a token.
nonisolated struct ThemeFarbsatz: Sendable, Hashable {
    var grund, flaeche, liste, feld, feldHover, linie, blase, eigeneBlase: GlitchFarbwert
    var text, sekundaer, metaEigen, cyan, cyanHover, lime, magenta: GlitchFarbwert
    var auswahl, hover, fehler, aufAkzent: GlitchFarbwert
}

/// One selectable look. `effekte: false` silences every glitch effect at the single gate `RuhigeDarstellung.istAktiv`.
nonisolated struct ThemeDefinition: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let beschreibung: String
    let effekte: Bool
    let farben: ThemeFarbsatz
    /// Own header bar color with light text on it; nil keeps the list surface (`Theme.kopf` = `bgSurface`).
    var kopf: GlitchFarbwert? = nil
    /// A quiet dot pattern on the chat ground (`ThemeChatMuster`), colored per appearance.
    var chatMuster: GlitchFarbwert? = nil
    /// System font for headings instead of the monospaced Glitch writing (`.themeWurzel()` sets it once).
    var systemSchrift = false
}

/// The list of themes. A new theme is one entry here, see docs/DESIGN.md.
nonisolated enum ThemeKatalog {
    static let glitch: ThemeDefinition = {
        typealias P = GlitchPalette
        return ThemeDefinition(
            id: "glitch", name: "Glitch", beschreibung: "Standard, mit Effekten", effekte: true,
            farben: ThemeFarbsatz(
                grund: P.grund, flaeche: P.flaeche, liste: P.liste, feld: P.feld, feldHover: P.feldHover, linie: P.linie,
                blase: P.blase, eigeneBlase: P.eigeneBlase, text: P.text, sekundaer: P.sekundaer, metaEigen: P.metaEigen,
                cyan: P.cyan, cyanHover: P.cyanHover, lime: P.lime, magenta: P.magenta, auswahl: P.auswahl, hover: P.hover,
                fehler: P.fehler, aufAkzent: P.aufAkzent))
    }()

    static let schlicht = ThemeDefinition(
        id: "schlicht", name: "Schlicht", beschreibung: "Ruhig, ohne Effekte", effekte: false,
        farben: ThemeFarbsatz(
            grund: .init(dunkel: 0x111214, hell: 0xEDEEF0), flaeche: .init(dunkel: 0x17181B, hell: 0xF7F7F8),
            liste: .init(dunkel: 0x1E2023, hell: 0xFFFFFF), feld: .init(dunkel: 0x26282C, hell: 0xFFFFFF),
            feldHover: .init(dunkel: 0x303338, hell: 0xE8E9EC), linie: .init(dunkel: 0x2F3136, hell: 0xE0E1E5),
            blase: .init(dunkel: 0x27292E, hell: 0xF0F1F3), eigeneBlase: .init(dunkel: 0x1F3A5F, hell: 0xDCE9FB),
            text: .init(dunkel: 0xECEDEF, hell: 0x17181B), sekundaer: .init(dunkel: 0xA3A7AF, hell: 0x5A5F69),
            metaEigen: .init(dunkel: 0xC6D3E4, hell: 0x3F5069), cyan: .init(dunkel: 0x6CB0FF, hell: 0x0B5FC2),
            cyanHover: .init(dunkel: 0x9CCBFF, hell: 0x0A4FA3), lime: .init(dunkel: 0x7FCB7A, hell: 0x2E6B2A),
            magenta: .init(dunkel: 0xFF7A90, hell: 0xB3203F), auswahl: .init(dunkel: 0x1F2C3D, hell: 0xE3EDFB),
            hover: .init(dunkel: 0x24262A, hell: 0xF0F1F3), fehler: .init(dunkel: 0xFF7B72, hell: 0xB42C20),
            aufAkzent: .init(dunkel: 0x0E1012, hell: 0xFFFFFF)))

    static let bernstein = ThemeDefinition(
        id: "bernstein", name: "Bernstein", beschreibung: "Warm, ohne Effekte", effekte: false,
        farben: ThemeFarbsatz(
            grund: .init(dunkel: 0x120E09, hell: 0xEFE6D6), flaeche: .init(dunkel: 0x191410, hell: 0xF8F2E6),
            liste: .init(dunkel: 0x211B15, hell: 0xFFFBF3), feld: .init(dunkel: 0x2B241C, hell: 0xFFFDF8),
            feldHover: .init(dunkel: 0x372E24, hell: 0xEDE3D1), linie: .init(dunkel: 0x332A20, hell: 0xE2D7C3),
            blase: .init(dunkel: 0x2C251D, hell: 0xF3EADB), eigeneBlase: .init(dunkel: 0x4A3413, hell: 0xF8E3BF),
            text: .init(dunkel: 0xF2E9DC, hell: 0x221A10), sekundaer: .init(dunkel: 0xB3A592, hell: 0x665A49),
            metaEigen: .init(dunkel: 0xE3D2B8, hell: 0x5A4A2E), cyan: .init(dunkel: 0xF2A93B, hell: 0x8A4F00),
            cyanHover: .init(dunkel: 0xF8C674, hell: 0x733F00), lime: .init(dunkel: 0xB8C25A, hell: 0x50620F),
            magenta: .init(dunkel: 0xFF8560, hell: 0xA8341A), auswahl: .init(dunkel: 0x332717, hell: 0xF6E6CB),
            hover: .init(dunkel: 0x272017, hell: 0xF2E9DA), fehler: .init(dunkel: 0xFF7B6B, hell: 0xA62B1E),
            aufAkzent: .init(dunkel: 0x160F06, hell: 0xFFFFFF)))

    /// The general look of a green messenger: green own bubbles, white or grey incoming ones, a calm paper ground, a
    /// green header and the system font. No brand name, logo or asset of any messenger (docs/design/thema-klassisch/).
    static let klassisch = ThemeDefinition(
        id: "klassisch", name: "Klassisch", beschreibung: "Grüne Blasen, ruhig, ohne Effekte", effekte: false,
        farben: ThemeFarbsatz(
            grund: .init(dunkel: 0x111B21, hell: 0xF0F2F5), flaeche: .init(dunkel: 0x0B141A, hell: 0xEFEAE2),
            liste: .init(dunkel: 0x111B21, hell: 0xFFFFFF), feld: .init(dunkel: 0x202C33, hell: 0xFFFFFF),
            feldHover: .init(dunkel: 0x25323A, hell: 0xE9EDEF), linie: .init(dunkel: 0x222D34, hell: 0xE1E4E6),
            blase: .init(dunkel: 0x202C33, hell: 0xFFFFFF), eigeneBlase: .init(dunkel: 0x005446, hell: 0xD9FDD3),
            text: .init(dunkel: 0xE9EDEF, hell: 0x111B21), sekundaer: .init(dunkel: 0xB0BDC3, hell: 0x54656F),
            metaEigen: .init(dunkel: 0xB7D7CF, hell: 0x3D5C45), cyan: .init(dunkel: 0x5FE0BE, hell: 0x00715C),
            cyanHover: .init(dunkel: 0x8BEBD2, hell: 0x005E4C), lime: .init(dunkel: 0x3FCB7A, hell: 0x1C6E3A),
            magenta: .init(dunkel: 0x25D366, hell: 0x0A7A45), auswahl: .init(dunkel: 0x22313A, hell: 0xF0F2F5),
            hover: .init(dunkel: 0x1A262D, hell: 0xF5F6F6), fehler: .init(dunkel: 0xFF8A95, hell: 0xB3261E),
            aufAkzent: .init(dunkel: 0x0B141A, hell: 0xFFFFFF)),
        kopf: .init(dunkel: 0x103A33, hell: 0x0A5246), chatMuster: .init(dunkel: 0x17232A, hell: 0xDCD4C6),
        systemSchrift: true)

    static let alle = [glitch, schlicht, bernstein, klassisch]

    /// An unknown or missing id means the standard look.
    static func theme(id: String?) -> ThemeDefinition { alle.first { $0.id == id } ?? glitch }
}

/// Values of the glass look. Rail, window and list surfaces turn translucent; text colors move away from them, because
/// a translucent surface may sit on anything from black to white. `GlitchKontrast.paare` proves that for every theme.
nonisolated enum GlassVorgaben {
    static let textAnteil = 0.6
    static let deckungDunkel = 0.76
    static let deckungHell = 0.64
    /// Backgrounds the contrast test puts behind a translucent surface.
    static let hintergruende: [UInt32] = [0x000000, 0x404040, 0x808080, 0xC0C0C0, 0xFFFFFF]
}

nonisolated extension GlitchFarbwert {
    /// Moves a text color away from its surface: towards white in dark, towards black in light appearance.
    func angehoben(_ anteil: Double) -> GlitchFarbwert {
        GlitchFarbwert(dunkel: GlitchKontrast.mischen(dunkel, 0xFFFFFF, anteil: anteil), hell: GlitchKontrast.mischen(hell, 0x000000, anteil: anteil))
    }

    /// This value as a translucent surface over `hintergrund`.
    func ueber(_ hintergrund: UInt32) -> GlitchFarbwert {
        GlitchFarbwert(dunkel: GlitchKontrast.mischen(dunkel, hintergrund, anteil: 1 - GlassVorgaben.deckungDunkel),
                       hell: GlitchKontrast.mischen(hell, hintergrund, anteil: 1 - GlassVorgaben.deckungHell))
    }
}

nonisolated extension ThemeFarbsatz {
    /// The same theme with the raised text colors of the glass look.
    var alsGlass: ThemeFarbsatz {
        let anteil = GlassVorgaben.textAnteil
        var satz = self
        for pfad: WritableKeyPath<ThemeFarbsatz, GlitchFarbwert> in [\.text, \.sekundaer, \.metaEigen, \.cyan, \.cyanHover, \.lime, \.magenta, \.fehler] {
            satz[keyPath: pfad] = self[keyPath: pfad].angehoben(anteil)
        }
        return satz
    }
}

/// The tokens of one theme, built once per choice.
nonisolated struct ThemeFarben: Sendable {
    let bgBase, bgRail, bgSurface, bgElevated, fieldHover, textPrimary, textSecondary, metaOwn: Color
    let cyan, cyanHover, magenta, lime, bubbleOwn, bubbleOther, line, selection, hover, error, onAccent: Color
    let kopf: Color
    let chatMuster: Color?

    init(_ theme: ThemeDefinition, glass: Bool) {
        let satz = glass ? theme.farben.alsGlass : theme.farben
        let flaeche = { (wert: GlitchFarbwert) in
            glass ? Color.dynamisch(wert, deckungDunkel: GlassVorgaben.deckungDunkel, deckungHell: GlassVorgaben.deckungHell) : .dynamisch(wert)
        }
        bgBase = flaeche(satz.flaeche)
        bgRail = flaeche(satz.grund)
        bgSurface = flaeche(satz.liste)
        bgElevated = .dynamisch(satz.feld)
        fieldHover = .dynamisch(satz.feldHover)
        textPrimary = .dynamisch(satz.text)
        textSecondary = .dynamisch(satz.sekundaer)
        metaOwn = .dynamisch(satz.metaEigen)
        cyan = .dynamisch(satz.cyan)
        cyanHover = .dynamisch(satz.cyanHover)
        magenta = .dynamisch(satz.magenta)
        lime = .dynamisch(satz.lime)
        bubbleOwn = .dynamisch(satz.eigeneBlase)
        bubbleOther = .dynamisch(satz.blase)
        line = .dynamisch(satz.linie)
        selection = .dynamisch(satz.auswahl)
        hover = .dynamisch(satz.hover)
        error = .dynamisch(satz.fehler)
        onAccent = .dynamisch(satz.aufAkzent)
        kopf = theme.kopf.map { Color.dynamisch($0) } ?? bgSurface
        chatMuster = theme.chatMuster.map { Color.dynamisch($0) }
    }
}

/// The user's choice of look. The theme id travels between the user's devices over the settings sync
/// (`SettingsSync.themeKey`); glass stays per device. It never touches chats or preferences.
/// Views depend on it through Observation: a change runs `body` again and keeps identity, `@State`, scroll position and
/// drafts. It is `nonisolated` with a lock because tokens are read in Canvas closures and off the main actor.
nonisolated final class ThemeStand: Observable, @unchecked Sendable {
    struct Zustand: Sendable {
        var theme: ThemeDefinition
        var glassWunsch: Bool
        var transparenzReduziert = false
        var glassAktiv: Bool { glassWunsch && !transparenzReduziert }
        var farben: ThemeFarben
    }

    static let shared = ThemeStand()
    static let themeSchluessel = "messingno.theme"
    static let glassSchluessel = "messingno.glass"

    private let registrar = ObservationRegistrar()
    private let speicher: UserDefaults
    private let stand: OSAllocatedUnfairLock<Zustand>
    private var beobachter: NSObjectProtocol?

    init(speicher: UserDefaults = .standard) {
        self.speicher = speicher
        let theme = ThemeKatalog.theme(id: speicher.string(forKey: Self.themeSchluessel))
        let glass = speicher.bool(forKey: Self.glassSchluessel)
        stand = OSAllocatedUnfairLock(initialState: Zustand(theme: theme, glassWunsch: glass, farben: ThemeFarben(theme, glass: glass)))
        // The settings sync writes the other device's choice into the store; the look follows it at once.
        // Ceiling: this fires on every write to the store and costs one string read each; a dedicated callback from
        // the sync would avoid that if the store ever gets busy.
        beobachter = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: speicher,
                                                            queue: nil) { [weak self] _ in
            // Synchronous for a write on the main thread (the sync's), so the next frame already shows the new look.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.gespeicherteWahlUebernehmen() }
            } else {
                DispatchQueue.main.async { self?.gespeicherteWahlUebernehmen() }
            }
        }
    }

    deinit {
        if let beobachter { NotificationCenter.default.removeObserver(beobachter) }
    }

    /// Takes over a theme id that reached the store from elsewhere (the other device). An equal id does nothing.
    @MainActor func gespeicherteWahlUebernehmen(ruhig: RuhigeDarstellung = .shared) {
        let gespeichert = ThemeKatalog.theme(id: speicher.string(forKey: Self.themeSchluessel))
        guard gespeichert.id != theme.id else { return }
        aendern { $0.theme = gespeichert }
        ruhig.themeGeaendert(effekte: gespeichert.effekte)
    }

    var zustand: Zustand {
        registrar.access(self, keyPath: \.zustand)
        return stand.withLock { $0 }
    }

    var farben: ThemeFarben { zustand.farben }
    var theme: ThemeDefinition { zustand.theme }
    var glassWunsch: Bool { zustand.glassWunsch }
    var glassAktiv: Bool { zustand.glassAktiv }
    var glassGesperrt: Bool { zustand.transparenzReduziert }

    @MainActor func waehlen(_ theme: ThemeDefinition, ruhig: RuhigeDarstellung = .shared) {
        // State first: the store's change notification then finds the same id and does nothing.
        aendern { $0.theme = theme }
        speicher.set(theme.id, forKey: Self.themeSchluessel)
        ruhig.themeGeaendert(effekte: theme.effekte)
    }

    @MainActor func glassSetzen(_ wert: Bool) {
        guard !glassGesperrt else { return }
        speicher.set(wert, forKey: Self.glassSchluessel)
        aendern { $0.glassWunsch = wert }
    }

    /// „Transparenz reduzieren“ of the system; it wins over the stored wish and leaves it in place.
    @MainActor func transparenzGeaendert(reduziert: Bool) {
        guard reduziert != glassGesperrt else { return }
        aendern { $0.transparenzReduziert = reduziert }
    }

    private func aendern(_ schritt: @Sendable (inout Zustand) -> Void) {
        registrar.withMutation(of: self, keyPath: \.zustand) {
            stand.withLock { zustand in
                schritt(&zustand)
                zustand.farben = ThemeFarben(zustand.theme, glass: zustand.glassAktiv)
            }
        }
    }
}

/// Design tokens used by the views. Every token resolves for light and dark appearance and follows `ThemeStand`.
enum Theme {
    nonisolated static var bgBase: Color { ThemeStand.shared.farben.bgBase }
    nonisolated static var bgRail: Color { ThemeStand.shared.farben.bgRail }
    nonisolated static var bgSurface: Color { ThemeStand.shared.farben.bgSurface }
    nonisolated static var bgElevated: Color { ThemeStand.shared.farben.bgElevated }
    nonisolated static var fieldHover: Color { ThemeStand.shared.farben.fieldHover }
    nonisolated static var textPrimary: Color { ThemeStand.shared.farben.textPrimary }
    nonisolated static var textSecondary: Color { ThemeStand.shared.farben.textSecondary }
    /// Metadata inside the own bubble; `textSecondary` misses 4.5:1 there.
    nonisolated static var metaOwn: Color { ThemeStand.shared.farben.metaOwn }
    nonisolated static var cyan: Color { ThemeStand.shared.farben.cyan }
    nonisolated static var cyanHover: Color { ThemeStand.shared.farben.cyanHover }
    nonisolated static var magenta: Color { ThemeStand.shared.farben.magenta }
    nonisolated static var lime: Color { ThemeStand.shared.farben.lime }
    nonisolated static var bubbleOwn: Color { ThemeStand.shared.farben.bubbleOwn }
    nonisolated static var bubbleOther: Color { ThemeStand.shared.farben.bubbleOther }
    nonisolated static var line: Color { ThemeStand.shared.farben.line }
    nonisolated static var selection: Color { ThemeStand.shared.farben.selection }
    nonisolated static var hover: Color { ThemeStand.shared.farben.hover }
    nonisolated static var error: Color { ThemeStand.shared.farben.error }
    /// Text on cyan, magenta and lime fills.
    nonisolated static var onAccent: Color { ThemeStand.shared.farben.onAccent }
    /// Header bar of lists and chats: the theme's own color (`.themeKopfInhalt()`), else the list surface.
    nonisolated static var kopf: Color { ThemeStand.shared.farben.kopf }

    static let railWidth: CGFloat = 68
    static let tileSize: CGFloat = 44
    /// A rail row: the tile plus one caption line. One height for every row keeps the drag pitch uniform
    /// (`RailRaster` states it once for the rail, its drag arithmetic and the iPhone row).
    static var railRowHeight: CGFloat { RailRaster.zeilenhoehe }
    static let tileRadius: CGFloat = 12
}

extension Color {
    /// The closure stays @Sendable: SwiftUI's async renderer resolves colors off the main actor.
    nonisolated static func dynamisch(_ wert: GlitchFarbwert, deckungDunkel: CGFloat = 1, deckungHell: CGFloat = 1) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { @Sendable appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(hex: wert.dunkel).withAlphaComponent(deckungDunkel) : NSColor(hex: wert.hell).withAlphaComponent(deckungHell)
        })
        #else
        Color(uiColor: UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(hex: wert.dunkel).withAlphaComponent(deckungDunkel) : UIColor(hex: wert.hell).withAlphaComponent(deckungHell)
        })
        #endif
    }
}

#if os(macOS)
extension NSColor {
    nonisolated convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}
#else
extension UIColor {
    nonisolated convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}
#endif

extension Color {
    /// Parses "RRGGBB" (service tints from the catalog).
    init(hexString: String) {
        self.init(hex: UInt32(hexString, radix: 16) ?? 0x6B7280)
    }

    /// White or black, whichever is readable on the tint "RRGGBB".
    static func glyphe(aufDienstfarbe hexString: String) -> Color {
        GlitchKontrast.weissAufDienstfarbe(UInt32(hexString, radix: 16) ?? 0x6B7280) ? .white : .black
    }
}

/// WCAG contrast ratio and the text pairs the design system allows.
nonisolated enum GlitchKontrast {
    struct Paar: Sendable {
        let name: String
        let text: GlitchFarbwert
        let grund: GlitchFarbwert
    }

    static let minimum = 4.5

    static func leuchtdichte(_ hex: UInt32) -> Double {
        let kanal = { (wert: UInt32) -> Double in
            let c = Double(wert & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * kanal(hex >> 16) + 0.7152 * kanal(hex >> 8) + 0.0722 * kanal(hex)
    }

    static func verhaeltnis(_ a: UInt32, _ b: UInt32) -> Double {
        let hell = max(leuchtdichte(a), leuchtdichte(b))
        let dunkel = min(leuchtdichte(a), leuchtdichte(b))
        return (hell + 0.05) / (dunkel + 0.05)
    }

    /// Whether a glyph on a service tint stays white. Otherwise black reaches 4.5:1, because a tint on which
    /// white misses it is bright enough. Brand logos stay white: logotypes are exempt and keep their look.
    static func weissAufDienstfarbe(_ hex: UInt32) -> Bool { verhaeltnis(0xFFFFFF, hex) >= minimum }

    /// `anteil` of `b` mixed into `a`, per channel.
    static func mischen(_ a: UInt32, _ b: UInt32, anteil: Double) -> UInt32 {
        let kanal = { (schiebung: UInt32) -> UInt32 in
            let x = Double((a >> schiebung) & 0xFF), y = Double((b >> schiebung) & 0xFF)
            return UInt32((x * (1 - anteil) + y * anteil).rounded()) << schiebung
        }
        return kanal(16) | kanal(8) | kanal(0)
    }

    /// All allowed combinations of all themes, with and without glass. A pair missing here must not be used for text:
    /// `sekundaer` never sits on `eigeneBlase`, `magenta` is text only on rail, base and list.
    static let paare: [Paar] = ThemeKatalog.alle.flatMap { theme in
        paare(theme.farben, name: theme.name) + glassPaare(theme.farben.alsGlass, name: "\(theme.name) Glass")
            + kopfPaare(theme)
    }

    /// An own header bar shows the dark appearance's text and accent on it in both appearances (`.themeKopfInhalt()`).
    static func kopfPaare(_ theme: ThemeDefinition) -> [Paar] {
        guard let kopf = theme.kopf else { return [] }
        let p = theme.farben
        let dunkel = { (wert: GlitchFarbwert) in GlitchFarbwert(dunkel: wert.dunkel, hell: wert.dunkel) }
        return [("Text", p.text), ("Sekundär", p.sekundaer)].map {
            Paar(name: "\(theme.name): \($0.0) auf Kopfleiste", text: dunkel($0.1), grund: kopf)
        }
    }

    /// Surfaces that stay opaque under glass, with every text color that may sit on them.
    private static func deckendeFlaechen(_ p: ThemeFarbsatz) -> [(String, GlitchFarbwert)] {
        [("Feld", p.feld), ("Feld-Hover", p.feldHover), ("Blase", p.blase), ("Auswahl", p.auswahl), ("Hover", p.hover)]
    }

    private static func textPaare(_ p: ThemeFarbsatz, name: String, flaeche: String, grund: GlitchFarbwert) -> [Paar] {
        [("Text", p.text), ("Sekundär", p.sekundaer), ("Cyan", p.cyan), ("Lime", p.lime), ("Fehler", p.fehler)].map {
            Paar(name: "\(name): \($0.0) auf \(flaeche)", text: $0.1, grund: grund)
        }
    }

    private static func festePaare(_ p: ThemeFarbsatz, name: String) -> [Paar] {
        deckendeFlaechen(p).flatMap { textPaare(p, name: name, flaeche: $0.0, grund: $0.1) } + [
            Paar(name: "\(name): Text auf eigener Blase", text: p.text, grund: p.eigeneBlase),
            Paar(name: "\(name): Meta eigen auf eigener Blase", text: p.metaEigen, grund: p.eigeneBlase),
            Paar(name: "\(name): Cyan auf eigener Blase", text: p.cyan, grund: p.eigeneBlase),
            Paar(name: "\(name): Auf Akzent: Cyan", text: p.aufAkzent, grund: p.cyan),
            Paar(name: "\(name): Auf Akzent: Cyan-Hover", text: p.aufAkzent, grund: p.cyanHover),
            Paar(name: "\(name): Auf Akzent: Magenta", text: p.aufAkzent, grund: p.magenta),
            Paar(name: "\(name): Auf Akzent: Lime", text: p.aufAkzent, grund: p.lime),
            Paar(name: "\(name): Auf Akzent: Text", text: p.aufAkzent, grund: p.text),
        ]
    }

    private static func durchscheinendePaare(_ p: ThemeFarbsatz, name: String, flaeche: String, grund: GlitchFarbwert) -> [Paar] {
        textPaare(p, name: name, flaeche: flaeche, grund: grund) + [Paar(name: "\(name): Magenta auf \(flaeche)", text: p.magenta, grund: grund)]
    }

    static func paare(_ p: ThemeFarbsatz, name: String) -> [Paar] {
        let flaechen = [("Grund", p.grund), ("Fläche", p.flaeche), ("Liste", p.liste)]
        return flaechen.flatMap { durchscheinendePaare(p, name: name, flaeche: $0.0, grund: $0.1) } + festePaare(p, name: name)
    }

    /// Rail, base and list over each background from black to white; the rest stays opaque.
    static func glassPaare(_ p: ThemeFarbsatz, name: String) -> [Paar] {
        let flaechen = [("Grund", p.grund), ("Fläche", p.flaeche), ("Liste", p.liste)]
        let ueberHintergrund = GlassVorgaben.hintergruende.flatMap { hintergrund in
            flaechen.flatMap { eintrag in
                durchscheinendePaare(p, name: name, flaeche: "\(eintrag.0) über \(String(hintergrund, radix: 16))", grund: eintrag.1.ueber(hintergrund))
            }
        }
        return ueberHintergrund + festePaare(p, name: name)
    }
}
