import CoreGraphics

/// The brand glyph inside a service tile. Whole point sizes keep a small glyph on the pixel grid; a fractional
/// frame resamples its curves, which reads as a stepped edge on a 24 pt tile.
nonisolated enum DienstKachel {
    static func glyphGroesse(fuer kachel: CGFloat) -> CGFloat {
        max(1, (kachel * 2 / 3).rounded())
    }
}

/// Measurements of the notification service rows. The page and the visual check use them, a test pins them.
nonisolated enum MitteilungsDarstellung {
    /// A 24 pt tile leaves the brand glyph too small for its curves on a control row.
    static let symbolGroesse: CGFloat = 26
    static let symbolAbstand: CGFloat = 8

    #if os(macOS)
    /// The label starts behind the system's disclosure chevron; its slot plus symbol and gap puts the name here.
    static let unterzeilenEinzug: CGFloat = 12 + symbolGroesse + symbolAbstand
    /// Inside a `DisclosureGroup` label the switch ends 4 pt before a content row's switch.
    static let schalterVersatz: CGFloat = -4
    #else
    /// The chevron sits in its own leading button, wide enough to touch comfortably.
    static let chevronSlot: CGFloat = 32
    static let unterzeilenEinzug: CGFloat = chevronSlot + symbolGroesse + symbolAbstand
    #endif
}
