import CoreGraphics

/// Whether the newest message is really in sight.
///
/// `contentSize - visibleRect.maxY` is the part of the chat that lies below the really visible area. `visibleRect`
/// already excludes the composer, the keyboard and other insets, and it changes when a row grows (glitch frame,
/// media, reply). The old check compared `contentOffset + containerSize` with the content size, which counted the
/// bottom padding, the sentinel and inset differences and could keep the jump button visible while the newest row
/// already sat above the input field.
public enum ChatSichtbarkeit {
    /// The bottom padding (12 pt) and the one-point sentinel may stay below the last row; still "visible".
    public static let toleranz: CGFloat = 16

    public static func neuesteSichtbar(unten: CGFloat, toleranz: CGFloat = ChatSichtbarkeit.toleranz) -> Bool {
        unten <= toleranz
    }

    /// How far the newest row must lie below the visible area before the jump button may show. A nudge of a few
    /// points is no reading up; the button popping in for it made the chat look jumpy (3.11.2026).
    public static let knopfAbstand: CGFloat = 120
    /// The button also waits this long once the condition holds, so a short scroll or a growing row never flashes it.
    public static let knopfVerzoegerung: Duration = .milliseconds(600)

    /// The jump button shows only when the newest row is well out of sight and the chat is not about to follow it.
    public static func sprungKnopfZeigen(unten: CGFloat, folgt: Bool, nutzerRollt: Bool,
                                         abstand: CGFloat = ChatSichtbarkeit.knopfAbstand) -> Bool {
        unten > abstand && !(folgt && !nutzerRollt)
    }

    /// Whether the sentinel above the oldest row may load an older page. Normally only while the reader scrolls up:
    /// a lazy stack lays the sentinel out at open, and without the gate it paged through the whole history. A chat
    /// whose loaded rows do not fill the visible area cannot be scrolled at all, so it also pages by itself until the
    /// rows fill it or the start of the history is reached. Before that (7.11.2026) a chat with a few rows and older
    /// messages on the server stayed at those rows for good.
    public static func aelterLaden(nutzerRollt: Bool, inhalt: CGFloat, sichtbar: CGFloat) -> Bool {
        nutzerRollt || (sichtbar > 0 && inhalt <= sichtbar)
    }

    /// The sentinel's gate: the reader's scroll always pages; a chat that does not fill the area pages by itself
    /// unless its last page failed (offline it would page again at once forever). Only that failure stops it, not
    /// any other error text in the chat (a failed send, an upload, a poll; review W1).
    public static func sentinelLaedt(nutzerRollt: Bool, ungefuellt: Bool, seiteGescheitert: Bool) -> Bool {
        nutzerRollt || (ungefuellt && !seiteGescheitert)
    }
}

/// Whether a chat follows its newest message, decided from the scroll position alone.
///
/// The follow ends as soon as the reader moves away from the end, by wheel, trackpad, scroller, keys or a jump to an
/// older message, whether or not the system reports a scroll phase. The earlier rule decided at the end of a gesture
/// and counted half a screen as "at the end": a reader who scrolled up a little kept the follow, and the next picture,
/// row measurement or incoming message pulled the chat back down. A message arriving during the gesture also turned
/// its end into `.animating`, so the gesture was not seen at all (lab, 3.11.2026). Moving back to the end follows again.
public struct ChatFolgen: Equatable, Sendable {
    /// One scroll geometry: offset of the visible area, content height and the part of the content below the really
    /// visible area (`contentSize.height - visibleRect.maxY`).
    public struct Lage: Equatable, Sendable {
        public var versatz: CGFloat
        public var inhalt: CGFloat
        public var unten: CGFloat

        public init(versatz: CGFloat, inhalt: CGFloat, unten: CGFloat) {
            self.versatz = versatz
            self.inhalt = inhalt
            self.unten = unten
        }
    }

    /// Smaller movements are rounding of the layout, not the reader.
    public static let ruhe: CGFloat = 0.5

    private enum Zustand: Equatable, Sendable {
        case folgt
        /// An upward move away from the end that the same sample does not explain. Nothing is pulled; the next sample
        /// decides. Replacing rows (two sent pictures becoming one album) moved the offset up one sample before the
        /// content reported the matching shrink (lab, 3.11.2026); that must not end the follow.
        case ausgesetzt
        case frei
    }

    private var zustand: Zustand
    private var letzte: Lage?

    public var folgt: Bool { zustand == .folgt }
    /// The reader holds the position: neither following nor waiting for the next sample to decide (`Leseanker`).
    public var haelt: Bool { zustand == .frei }

    public init(folgt: Bool) { zustand = folgt ? .folgt : .frei }

    /// Takes the next geometry and says whether the chat must be brought to its end now.
    ///
    /// Upward movement counts only where the content does not explain it: when content above shrinks, the scroll view
    /// moves the offset up by the same amount without the reader. A stretch past the end that springs back ends at the
    /// end, so it never stops the follow. Own `scrollTo` calls to the end move down; a correction after one that lands
    /// at the end again is no departure either. Moving back to the end starts the follow again, the same way only when
    /// arriving content does not explain the movement.
    public mutating func lage(_ neu: Lage, toleranz: CGFloat = ChatSichtbarkeit.toleranz) -> Bool {
        defer { letzte = neu }
        guard let alt = letzte else { return folgt && neu.unten > toleranz }
        let weg = neu.versatz - alt.versatz
        let wachstum = neu.inhalt - alt.inhalt
        let amEnde = neu.unten <= toleranz
        switch zustand {
        case .folgt:
            // A lazy row can shrink under the viewport, then the next slice arrives as the offset
            // snaps back. Discount only the part that was past the old end (#92).
            let rueckfederung = min(max(0, -alt.unten), max(0, alt.versatz))
            if weg + rueckfederung < min(0, wachstum) - Self.ruhe, !amEnde { zustand = .ausgesetzt }
        case .ausgesetzt:
            // Back at the end: it was the layout. Content still settling (shrinking): wait. Anything else: the reader.
            if amEnde { zustand = .folgt } else if wachstum >= -Self.ruhe { zustand = .frei }
        case .frei:
            // Only the reader's own way down counts: while a chat opens at its marker, the scroll view moves down by
            // exactly the content that arrives, and that must not start the follow.
            if weg > max(0, wachstum) + Self.ruhe, amEnde { zustand = .folgt }
            // The reader stood at the end and content arrived below while the view stayed put: a message, a picture.
            // Whoever sees the end follows it, also when the end was reached without a move the rule above sees: a
            // chat that opened at its marker with everything in sight, or a way down whose last step only measured
            // rows (3.11.2026: the new message stayed below the composer and only the button showed it).
            else if alt.unten <= toleranz, wachstum > Self.ruhe, abs(weg) <= Self.ruhe { zustand = .folgt }
        }
        return folgt && !amEnde
    }

    /// The chat opens at its end, the reader sent a message or pressed the jump button: follow from here.
    public mutating func ansEnde() { zustand = .folgt }

    /// An older page is about to load: the reader reached the top of the loaded history. Its rows land above with an
    /// offset correction that can add up with the reader's own move into one geometry where the offset grew, e.g.
    /// `(2400, 3000, 0)` to `(2700, 5400, 2100)`, so the move alone cannot end the follow there (review, 3.11.2026).
    public mutating func aeltereSeite(unten: CGFloat, toleranz: CGFloat = ChatSichtbarkeit.toleranz) {
        if unten > toleranz { zustand = .frei }
    }

    /// The chat opens at the read marker or a found message, or the lab places it above: the reader decides.
    public mutating func loslassen() { zustand = .frei }
}

/// One anchor rule for Mac and iPhone: while the reader holds the position (`ChatFolgen.haelt`), the topmost visible
/// row keeps its place on screen. A reaction, a picture, a decryption or an edit above it moves it down in the content;
/// the rule answers by how much the offset must follow, so the text under the reader moves by 0 pt. Growth below the
/// anchor moves nothing (the scroll views keep their offset on size changes, `defaultScrollAnchor(nil, for:
/// .sizeChanges)`), and an older page that lands above is the same case as any other growth above.
///
/// Before (audit S10, 4.11.2026) the Mac only made up for older pages and the iPhone kept the distance to the end, so
/// growth above moved the text on the Mac and growth below moved it on the iPhone.
///
/// Frames are in content coordinates (top of the scrolled content = 0), so the reader's own scrolling never changes
/// them; only layout does. The scroll views report only the rows they laid out.
public struct Leseanker: Equatable, Sendable {
    public struct Rahmen: Equatable, Sendable {
        public var oben: CGFloat
        public var unten: CGFloat

        public init(oben: CGFloat, unten: CGFloat) {
            self.oben = oben
            self.unten = unten
        }
    }

    /// The row the reader's position hangs on, and where it stood at the last measurement.
    public private(set) var zeile: String?
    private var oben: CGFloat = 0
    /// The visible top the anchor was chosen for, moved along with every correction.
    private var sicht: CGFloat?

    public init() {}

    /// Takes the laid-out rows and the top of the visible area (both in content coordinates) after a layout change or
    /// a scroll. Returns how far the offset must move down (negative: up) so the anchor row stands where it stood;
    /// 0 while the chat follows its end, when the anchor left the laid-out rows, or when nothing above it changed.
    ///
    /// The anchor is the first row that starts inside the visible area, so a row cut off at the top that grows (a
    /// picture, a reaction) counts as growth above the read text; only when no row starts inside (one tall row fills
    /// the area) it is the row that reaches into it. It is chosen anew only when the reader moved the visible area or
    /// the row left the layout: the rows report their new frames one by one in a layout pass, and a choice made from
    /// a row still carrying its old frame was corrected a second time (Mac lab, 7.11.2026: 51 pt growth moved the
    /// text 51 pt up).
    public mutating func messe(_ rahmen: [String: Rahmen], sichtOben: CGFloat, haelt: Bool) -> CGFloat {
        if let zeile, let jetzt = rahmen[zeile], let sicht, abs(sichtOben - sicht) <= ChatFolgen.ruhe {
            let weg = jetzt.oben - oben
            oben = jetzt.oben
            guard haelt, abs(weg) > ChatFolgen.ruhe else { return 0 }
            self.sicht = sichtOben + weg
            return weg
        }
        waehle(rahmen, sichtOben: sichtOben)
        return 0
    }

    /// Chooses the anchor from the rows reported so far. `messe` does it on the reader's scroll; the stand repeats it
    /// after new reports: after a jump none of the new rows is known yet, and `messe` alone kept whichever reported
    /// first, also one below the visible area. Growth between the read text and that row then moved the text up by the
    /// same amount (#107).
    public mutating func waehle(_ rahmen: [String: Rahmen], sichtOben: CGFloat) {
        // Ties on the same top (a zero-height marker) go to the smaller id, so the choice never depends on dictionary order.
        func oberste(_ bedingung: (Rahmen) -> Bool) -> (key: String, value: Rahmen)? {
            rahmen.filter { bedingung($0.value) }.min { ($0.value.oben, $0.key) < ($1.value.oben, $1.key) }
        }
        let neu = oberste { $0.oben >= sichtOben - ChatFolgen.ruhe } ?? oberste { $0.unten > sichtOben }
        zeile = neu?.key
        oben = neu?.value.oben ?? 0
        sicht = sichtOben
    }

    /// The offset after a correction, kept inside the scrollable range: never above the start and never past the end,
    /// where adding a page's height would leave an empty surface below the newest message (7.11.2026, Mac lab).
    public static func versatz(_ versatz: CGFloat, plus korrektur: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        min(max(minimum, versatz + korrektur), max(minimum, maximum))
    }
}
