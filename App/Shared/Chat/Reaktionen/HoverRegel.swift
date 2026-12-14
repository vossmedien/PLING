import MNMatrix
import SwiftUI

/// The one hover rule of a message row on every platform with a pointer. It feeds the pointer into `Zeilenauswahl`
/// and wakes exactly at the machine's next deadline; the timing itself never sleeps in a view, and Mac and iPad run
/// the same code instead of two copies.
///
/// The first bar waits `Zeit.ersteVerzoegerung`, a neighbour opens immediately while a bar is out, and a leave gets
/// `Zeit.gnadenzeit`. Touch never produces a hover event, so an iPhone keeps its long press alone.
struct HoverRegelModifier: ViewModifier {
    let zeile: String
    let conversation: ConversationModel
    /// One timer per row, always aimed at `Zeilenauswahl.naechsteFrist`.
    @State private var wecker: Task<Void, Never>?

    private static var jetzt: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                #if DEBUG
                if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
                    print("hover.zeiger \(zeile) \(inside) t=\(Int(Self.jetzt * 1000))")
                }
                #endif
                if inside {
                    conversation.zeilenauswahl.zeigerBetritt(zeile, jetzt: Self.jetzt)
                } else {
                    conversation.zeilenauswahl.zeigerVerlaesst(zeile, jetzt: Self.jetzt)
                }
                plane()
            }
            .onDisappear {
                wecker?.cancel()
                conversation.zeilenauswahl.zeileEntfernt(zeile)
            }
    }

    @MainActor
    private func plane() {
        wecker?.cancel()
        guard let frist = conversation.zeilenauswahl.naechsteFrist else { return }
        let warten = max(0, frist - Self.jetzt)
        wecker = Task { @MainActor in
            try? await Task.sleep(for: .seconds(warten))
            guard !Task.isCancelled else { return }
            // No animation across the switch: the old bar must be gone before the new one appears, so two bars
            // are never on screen together (measured by the lab's `gleichzeitig`/`max`).
            _ = conversation.zeilenauswahl.takt(Self.jetzt)
            plane()
        }
    }
}

/// The bar itself keeps the pointer alive while it rests on it, and hides after the machine's grace when the pointer
/// leaves it (also when it left the row's own tracking area, e.g. a card wider than its bubble).
struct HoverLeisteHalter<Inhalt: View>: View {
    let zeile: String
    let conversation: ConversationModel
    @ViewBuilder var inhalt: Inhalt
    @State private var wecker: Task<Void, Never>?

    private static var jetzt: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        inhalt
            .contentShape(Rectangle())
            .onHover { inside in
                #if DEBUG
                if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
                    print("hover.leisteZeiger \(zeile) \(inside) t=\(Int(Self.jetzt * 1000))")
                }
                #endif
                wecker?.cancel()
                if inside {
                    conversation.zeilenauswahl.leisteZeigen(zeile, jetzt: Self.jetzt)
                } else {
                    // Leaving the bar is not necessarily leaving the row: moving back onto the same bubble sends no
                    // new enter, so the machine keeps the bar while the row still holds the pointer (H1).
                    conversation.zeilenauswahl.leisteVerlaesst(zeile, jetzt: Self.jetzt)
                    guard conversation.zeilenauswahl.verbergenAb != nil else { return }
                    let gnade = conversation.zeilenauswahl.zeit.gnadenzeit
                    wecker = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(gnade))
                        guard !Task.isCancelled else { return }
                        _ = conversation.zeilenauswahl.takt(Self.jetzt)
                    }
                }
            }
    }
}

/// Where the floating bar sits relative to the bubble. Above needs a multi-line bubble; a short bubble would be
/// covered completely, so the bar goes above it — the only edge case left is a one-line bubble scrolled to the very
/// top of the viewport, where its bar is partly cut by the scroll view. The iPhone's pointer path uses it; the Mac places by `Leistenort`.
enum Leistenlage: Equatable {
    case oben
    case innen

    /// The bar's width; a narrower foreign bubble would push it past the window edge.
    static let breite: CGFloat = 224
    /// The bar's height plus the small gap above it.
    static let anhebung: CGFloat = 34
    /// A bubble lower than this has no room to give its first line away (the bar is 30 pt high).
    static let kurz: CGFloat = 72

    static func lage(bubbleHoehe: CGFloat) -> Leistenlage {
        bubbleHoehe > 0 && bubbleHoehe < kurz ? .oben : .innen
    }
}

/// Mac: where the hover controls of a row sit so they never lie on text, neither the bubble's own nor a
/// neighbour's, and text stays selectable under the pointer (#29). With room in the row the whole bar hangs beside
/// the bubble at its top (own bubbles to the left, incoming ones to the right). Without that room a small button
/// takes its place at the bubble's free top corner and opens the reaction menu on a click: as far beside the bubble
/// as the row allows, the rest over the corner, where a bubble only has padding.
enum Leistenort: Equatable {
    case seitlich
    case knopf

    /// The bar's width.
    static let breite = Leistenlage.breite
    /// Gap between the bubble's edge and the bar beside it.
    static let abstand: CGFloat = 6
    /// Diameter of the corner button and its gap to the bubble when it fits beside it.
    static let knopfMass: CGFloat = 18
    static let knopfAbstand: CGFloat = 4
    /// How far the corner button may reach into the bubble from above: a text bubble's vertical padding.
    static let knopfInnen: CGFloat = 8

    static func ort(blasenBreite: CGFloat, zeilenBreite: CGFloat) -> Leistenort {
        blasenBreite > 0 && zeilenBreite - blasenBreite >= breite + abstand ? .seitlich : .knopf
    }

    /// Horizontal shift of the bar beside the bubble, from the bubble edge it hangs on.
    static func seitenVersatz(eigen: Bool) -> CGFloat {
        eigen ? -(breite + abstand) : breite + abstand
    }

    /// Shift of the corner button from the bubble's free top corner. Fully beside the bubble it sits at its top
    /// edge. Otherwise it stands above the edge and reaches only `knopfInnen` into the bubble, which is padding; the
    /// part above lies in the gap between rows and the padding of the bubble above (4 + 8 pt at least).
    static func knopfVersatz(blasenBreite: CGFloat, zeilenBreite: CGFloat, eigen: Bool) -> CGSize {
        let ganz = knopfMass + knopfAbstand
        let aussen = max(0, min(zeilenBreite - blasenBreite, ganz))
        return CGSize(width: eigen ? -aussen : aussen, height: aussen >= ganz ? 2 : -(knopfMass - knopfInnen))
    }
}
