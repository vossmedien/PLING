import CoreGraphics

/// Placement of a message's reaction badge on the bubble's lower edge. One source for Mac, iPhone and the lab:
/// the badge's visible top sits `ueberlappung` points inside the bubble, the rest hangs below it; a row with a badge
/// keeps at least `bodenAbstand` points below the bubble so the badge cannot cover the next message.
public enum ReaktionsAbzeichenLayout {
    /// The visible badge overlaps the bubble edge by these points.
    public static let ueberlappung: CGFloat = 3
    /// Sideways beyond the bubble edge.
    public static let seitenVersatz: CGFloat = 4
    /// Invisible hit room below the visible badge on iPhone; with the visible height it reaches the 44 pt target.
    public static let trefferUntenIPhone: CGFloat = 20

    /// Bottom-aligned offset for a badge of `gesamtHoehe` (visible part plus any hit room below).
    /// The visible top lands exactly `ueberlappung` points inside the bubble.
    public static func versatzY(gesamtHoehe: CGFloat) -> CGFloat {
        max(0, gesamtHoehe - ueberlappung)
    }

    /// How far the badge reaches below the bubble edge (visible part plus hit room).
    public static func ueberhang(gesamtHoehe: CGFloat) -> CGFloat {
        max(0, gesamtHoehe - ueberlappung)
    }

    /// The row's fixed bottom room. It must cover the badge's overhang so nothing reaches the next message.
    public static func bodenAbstand(trefferUnten: CGFloat) -> CGFloat {
        // The compact visual is 24 pt, plus the invisible hit strip; the badge hangs its height minus the overlap.
        max(24, 24 + trefferUnten)
    }

    /// Whether a row's bottom room keeps a badge of this height clear of the next message.
    public static func passtInBoden(gesamtHoehe: CGFloat, bodenAbstand: CGFloat) -> Bool {
        ueberhang(gesamtHoehe: gesamtHoehe) <= bodenAbstand
    }
}
