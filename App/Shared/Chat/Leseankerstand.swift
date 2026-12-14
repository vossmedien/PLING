import MNCore
import SwiftUI

/// The frames of the laid-out chat rows for the shared anchor rule (`Leseanker`), and the platform's way to scroll.
/// One per open chat: rows report through `.leseankerZeile`, the platform adapter (`LesepositionHalten` on the Mac,
/// `LesepositionHaltenPhone` on the iPhone) supplies the visible top and applies the correction.
///
/// Every report is measured at once, inside the same layout pass, so the correction lands before the frame is drawn.
/// Frames are in content coordinates (`raum`), so the reader's own scrolling never reports anything; the adapter
/// measures on scrolling itself to keep the anchor on the row the reader sees.
@MainActor
final class Leseankerstand {
    /// Coordinate space on the scrolled content's root: content coordinates of the scroll view.
    static let raum = "chat.leseanker"

    private(set) var rahmen: [String: Leseanker.Rahmen] = [:]
    private var regel = Leseanker()
    /// The reader holds the position (`ChatEnde.haelt`); set by the adapter on each view update.
    var haelt = false
    /// Top of the visible area in content coordinates, nil while the adapter has no scroll view yet.
    var sichtOben: () -> CGFloat? = { nil }
    /// Moves the offset by the amount, kept inside the scrollable range (`Leseanker.versatz`).
    var verschiebe: (CGFloat) -> Void = { _ in }
    /// How far the content's end lies below the visible area, read from the native scroll view; nil without one.
    var sichtUnten: () -> CGFloat? = { nil }
    /// Called on every native scroll of the clip or scroll view, also one SwiftUI's geometry did not report.
    var gerollt: () -> Void = {}

    #if DEBUG
    /// Lab only: the open chat's stand, so the Mac lab can read where a row stands on screen.
    static weak var labor: Leseankerstand?
    var anker: String? { regel.zeile }
    #endif

    /// Which probe reported a row last. A row whose view is rebuilt under the same id (a picture finishing, a key
    /// arriving) lays out the new probe before the old one disappears; the old one must not remove the new frame.
    private var melder: [String: UUID] = [:]

    func melde(_ zeile: String, _ neu: CGRect, von sonde: UUID) {
        #if DEBUG
        // The chat on screen reports last; a warm-up chat rendered once before must not stay the lab's stand.
        Self.labor = self
        #endif
        rahmen[zeile] = Leseanker.Rahmen(oben: neu.minY, unten: neu.maxY)
        melder[zeile] = sonde
        messen()
        nachDurchgangWaehlen()
    }

    private var wahlAngesetzt = false

    /// After a jump the rows report one by one, and the first one became the anchor even below the visible area. The
    /// choice is made again in the next main-actor turn, from the rows reported by then; a row that reports later asks
    /// for another one. Nothing tells that a layout pass is complete (#107).
    private func nachDurchgangWaehlen() {
        guard !wahlAngesetzt else { return }
        wahlAngesetzt = true
        Task { [weak self] in
            guard let self else { return }
            wahlAngesetzt = false
            if let oben = sichtOben() { regel.waehle(rahmen, sichtOben: oben) }
        }
    }

    func verschwunden(_ zeile: String, von sonde: UUID) {
        guard melder[zeile] == sonde else { return }
        rahmen[zeile] = nil
        melder[zeile] = nil
    }

    /// Set while the adapter scrolls by a correction: its own scroll notification must not pick a new anchor from rows
    /// that have not reported their new frames yet.
    private var verschiebt = false

    func messen() {
        guard !verschiebt, let oben = sichtOben() else { return }
        var haelt = haelt
        #if DEBUG
        // Lab only: the state before the shared rule (no correction for growth in place), as the red baseline.
        if ProcessInfo.processInfo.environment["MN_DEBUG_ANKER_AUS"] == "1" { haelt = false }
        #endif
        let korrektur = regel.messe(rahmen, sichtOben: oben, haelt: haelt)
        guard korrektur != 0 else { return }
        verschiebt = true
        verschiebe(korrektur)
        verschiebt = false
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_ANKER"] == "1" {
            print("labor.anker korrektur=\(Int(korrektur.rounded())) zeile=\(regel.zeile ?? "-")")
        }
        #endif
    }
}

extension View {
    /// Reports this row's frame in content coordinates to the chat's anchor (`Leseankerstand`).
    func leseankerZeile(_ zeile: String, _ stand: Leseankerstand) -> some View {
        modifier(LeseankerSonde(zeile: zeile, stand: stand))
    }
}

private struct LeseankerSonde: ViewModifier {
    let zeile: String
    let stand: Leseankerstand
    @State private var kennung = UUID()
    @State private var zuletzt: CGRect?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Leseankerstand.raum)) } action: { neu in
                zuletzt = neu
                stand.melde(zeile, neu, von: kennung)
            }
            // A lazy stack keeps the row's state when it scrolls back in, and an unchanged frame reports nothing
            // again: the row brings its last frame back itself.
            .onAppear { if let zuletzt { stand.melde(zeile, zuletzt, von: kennung) } }
            .onDisappear { stand.verschwunden(zeile, von: kennung) }
    }
}
