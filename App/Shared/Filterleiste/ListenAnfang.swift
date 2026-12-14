import CoreGraphics

/// What the iPhone list observer does with one report of its list (issue #63). A pure rule, so it has a test without
/// a simulator; `ListenBeobachter.Sonde` applies it.
nonisolated enum ListenAnfang: Equatable {
    /// The list stood at its top and the top moved up under it: move the list to its new top.
    case folgen(anfang: CGFloat)
    /// Report the position. `anfang` is the top inset to remember while the list stands at its top, else nil.
    case melden(oben: Bool, anfang: CGFloat?)

    /// `inset` is the list's current top inset, `offset` its vertical offset, `gefuehrt` whether a finger moves it
    /// (drag or momentum), `alt` the top inset it had when it last stood at its top.
    static func entscheiden(inset: CGFloat, offset: CGFloat, gefuehrt: Bool, alt: CGFloat?) -> ListenAnfang {
        if let alt, inset > alt, offset + alt <= 1 {
            // The service and filter rows unfolded and the inset grew under a list that stood at its top.
            if !gefuehrt { return .folgen(anfang: inset) }
            // A finger still rests on it: it keeps counting as at its top (rows are not held) and follows once the
            // finger lets go. Dropping the old top here left it "away from the top" for good when the finger lifted
            // without momentum, because nothing reports a list at rest.
            return .melden(oben: true, anfang: alt)
        }
        let oben = offset + inset <= 1
        return .melden(oben: oben, anfang: oben ? inset : nil)
    }
}
