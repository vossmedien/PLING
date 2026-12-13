import CoreGraphics
import Foundation

/// The shape and surface of one chat bubble in one theme. Colors are per appearance, so every theme carries its own
/// incoming and outgoing look instead of one fixed light-blue/pink pair.
nonisolated struct Blasenstil: Sendable, Hashable {
    /// The solid fill. No gradient: a flat surface fits the pixel style, and the pointed corner carries the same color.
    var fuellung: GlitchFarbwert
    /// Border color; nil draws none.
    var rand: GlitchFarbwert?
    var randBreite: CGFloat
    /// Corner radius in calm mode; the glitch form uses its steps around it.
    var ecken: CGFloat
    /// Only the last bubble of a sender run gets a pointed corner instead of a rounded one.
    var spitze: Bool
    /// Chat and sender accents tint the fill and edge. Off for a plain messenger look: one color per side.
    var akzente = true
    /// A soft drop under the bubble, so a white bubble stands on a light ground.
    var schatten = false
}

/// One theme's two bubble styles. The values are deliberately plain: a test checks their text contrast for dark and
/// light appearance (GlitchKontrast), so a new theme cannot ship unreadable bubbles.
nonisolated enum Blasenstile {
    static func fuer(theme id: String) -> (eigen: Blasenstil, fremd: Blasenstil) {
        switch id {
        case "schlicht":
            return (
                eigen: Blasenstil(fuellung: .init(dunkel: 0x1F3A5F, hell: 0xDCE9FB),
                                  rand: nil, randBreite: 0, ecken: 16, spitze: true),
                fremd: Blasenstil(fuellung: .init(dunkel: 0x27292E, hell: 0xF0F1F3),
                                  rand: nil, randBreite: 0, ecken: 16, spitze: true)
            )
        case "bernstein":
            return (
                eigen: Blasenstil(fuellung: .init(dunkel: 0x4A3413, hell: 0xF8E3BF),
                                  rand: .init(dunkel: 0x8A6224, hell: 0xD8B77A),
                                  randBreite: 1, ecken: 12, spitze: true),
                fremd: Blasenstil(fuellung: .init(dunkel: 0x2C251D, hell: 0xF3EADB),
                                  rand: .init(dunkel: 0x4A3C2B, hell: 0xE2D3BA),
                                  randBreite: 1, ecken: 12, spitze: true)
            )
        case "klassisch":
            return (
                eigen: Blasenstil(fuellung: .init(dunkel: 0x005446, hell: 0xD9FDD3),
                                  rand: nil, randBreite: 0, ecken: 8, spitze: true, akzente: false, schatten: true),
                fremd: Blasenstil(fuellung: .init(dunkel: 0x202C33, hell: 0xFFFFFF),
                                  rand: nil, randBreite: 0, ecken: 8, spitze: true, akzente: false, schatten: true)
            )
        default:
            // Glitch: neon edge on dark slate, a deep teal gradient for own messages.
            return (
                eigen: Blasenstil(fuellung: .init(dunkel: 0x1E4E4A, hell: 0xD7F3EF),
                                  rand: .init(dunkel: 0x3ED6C8, hell: 0x0B7A70),
                                  randBreite: 1, ecken: 9, spitze: true),
                fremd: Blasenstil(fuellung: .init(dunkel: 0x232731, hell: 0xF0F0EC),
                                  rand: .init(dunkel: 0x39434F, hell: 0xD9D9D3),
                                  randBreite: 1, ecken: 9, spitze: true)
            )
        }
    }
}

/// A stable accent per chat and per sender. The index comes from an FNV-1a hash of the id, so Mac and iPhone show the
/// same colour for the same room without storing anything; the palette itself carries a dark and a light value.
nonisolated enum ChatAkzent {
    /// Eight tinted accents; every value reaches 4.5:1 as text on its theme background (see BlasenkontrastTests).
    static let palette: [GlitchFarbwert] = [
        .init(dunkel: 0x5BD8C8, hell: 0x0B6B62),
        .init(dunkel: 0x86B4FF, hell: 0x1F4FA8),
        .init(dunkel: 0xBBA3FF, hell: 0x5B3E9E),
        .init(dunkel: 0xFF93B4, hell: 0xA32A56),
        .init(dunkel: 0xF0C265, hell: 0x7A5200),
        .init(dunkel: 0x9ED77C, hell: 0x2E6B2A),
        .init(dunkel: 0xFF9A8A, hell: 0xA62B1E),
        .init(dunkel: 0x6FD8E8, hell: 0x0A5F66),
    ]

    /// FNV-1a over the UTF-8 bytes: small, deterministic and identical on every platform and process.
    static func index(fuer id: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(palette.count))
    }

    static func farbe(fuer id: String) -> GlitchFarbwert { palette[index(fuer: id)] }

    /// A trace of the accent in the fill: enough to tell chats apart, small enough to keep the text contrast.
    static func getoent(_ flaeche: GlitchFarbwert, akzent: GlitchFarbwert, anteil: Double = 0.07) -> GlitchFarbwert {
        GlitchFarbwert(dunkel: GlitchKontrast.mischen(flaeche.dunkel, akzent.dunkel, anteil: anteil),
                       hell: GlitchKontrast.mischen(flaeche.hell, akzent.hell, anteil: anteil))
    }

    /// A visible but quiet edge: the accent blended into the border, never a full neon line.
    static func kante(_ rand: GlitchFarbwert, akzent: GlitchFarbwert, anteil: Double = 0.55) -> GlitchFarbwert {
        GlitchFarbwert(dunkel: GlitchKontrast.mischen(rand.dunkel, akzent.dunkel, anteil: anteil),
                       hell: GlitchKontrast.mischen(rand.hell, akzent.hell, anteil: anteil))
    }
}

/// Messages that need a different bubble type: an emoji-only line grows without a bubble, a link-only line gets the
/// link mark. Pure checks, so both apps and the tests agree.
nonisolated enum Nachrichtenart {
    /// True for one to three grapheme clusters that are all emoji (no letters, no digits, no punctuation).
    static func nurEmoji(_ text: String) -> Bool {
        let zeichen = text.filter { !$0.isWhitespace }
        guard !zeichen.isEmpty, zeichen.count <= 8 else { return false }
        var anzahl = 0
        for skalar in zeichen.unicodeScalars {
            // Digits, # and * are emoji components (keycap) but no emoji-only message on their own.
            if ("0"..."9").contains(Character(String(skalar))) || skalar == "#" || skalar == "*" { return false }
            if skalar.properties.isEmojiPresentation || skalar.properties.isEmojiModifier
                || skalar.properties.isEmojiModifierBase || skalar == "\u{200D}" || skalar == "\u{FE0F}" { continue }
            if skalar.properties.isEmoji { continue }
            if skalar.value == 0x20E3 { continue } // keycap
            return false
        }
        anzahl = zeichen.count
        return anzahl <= 3
    }

    /// A line that is only one web address: no sentence around it. A line break counts like a space: a link with
    /// text below it is a sentence, not a link bubble.
    static func nurLink(_ text: String) -> Bool {
        let klein = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard klein.hasPrefix("http://") || klein.hasPrefix("https://") else { return false }
        return !klein.contains(where: \.isWhitespace)
    }
}
