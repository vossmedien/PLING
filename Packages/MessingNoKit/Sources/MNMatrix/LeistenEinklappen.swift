import CoreGraphics
import Foundation
import Observation

/// Whether a list is at its top, and how far it is scrolled. The content insets are part of it: on the iPhone the
/// list starts below the navigation bar, so the raw offset alone would never look like "top".
public struct ScrollLage: Equatable, Sendable {
    public var offset: CGFloat
    public var oben: Bool

    public init(offset: CGFloat, oben: Bool) {
        self.offset = offset
        self.oben = oben
    }
}

/// Folds the service and filter rows away while a list is read downwards and brings them back on the way up.
///
/// Hysteresis: folding needs a real downward travel and a minimum offset, unfolding needs a real upward travel or a
/// return near the top. A short list's few points therefore never fold the rows, and a settle after a refresh does
/// not make them flicker.
@MainActor @Observable
public final class LeistenEinklappen {
    public private(set) var eingeklappt: Bool
    @ObservationIgnored private var letzter: CGFloat?
    /// Travel below this never folds the rows: a list shorter than this has nothing to win.
    @ObservationIgnored public static let schwelle: CGFloat = 28
    /// A direction change smaller than this is a settle, not a scroll.
    @ObservationIgnored public static let richtung: CGFloat = 10

    #if DEBUG
    /// Lab only: the rows start folded and stay folded, so the collapsed state can be photographed without scrolling.
    public nonisolated(unsafe) static var labStartEingeklappt = false
    #endif

    public init(eingeklappt: Bool = false) {
        self.eingeklappt = eingeklappt
        #if DEBUG
        if Self.labStartEingeklappt { self.eingeklappt = true }
        #endif
    }

    public func aktualisiere(_ lage: ScrollLage) {
        #if DEBUG
        if Self.labStartEingeklappt { eingeklappt = true; return }
        #endif
        if lage.oben {
            aufklappen()
            letzter = lage.offset
            return
        }
        guard let letzter else {
            self.letzter = lage.offset
            return
        }
        self.letzter = lage.offset
        let delta = lage.offset - letzter
        if eingeklappt {
            // Back on the way up, or near enough to the top that the rows belong on screen again.
            if delta < -Self.richtung || lage.offset < Self.schwelle / 2 { eingeklappt = false }
        } else if delta > Self.richtung, lage.offset > Self.schwelle {
            eingeklappt = true
        }
    }

    /// Shows the rows again and forgets the last position. A view that replaces the list (an error, a service that is
    /// not connected, an empty result) has no scroll left to report, so it must not leave them folded with no way back.
    public func aufklappen() {
        eingeklappt = false
        letzter = nil
    }

}
