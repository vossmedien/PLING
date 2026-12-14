import Foundation

/// Which row of the open chat shows its reaction bar. The pointer and the keyboard focus are the only inputs, the
/// active row is the only output: every row reads `aktiv`, so two bars can never appear at once.
///
/// The hover timing lives here, as data and arithmetic, not in the view: the first bar waits
/// `Zeit.ersteVerzoegerung`, a neighbour opens immediately while a bar is already out, and a leave hides it only
/// after `Zeit.gnadenzeit`. A test drives the clock itself, so the rules are checked without sleeping.
public struct Zeilenauswahl: Equatable, Sendable {
    /// The timing rules of the hover bar. The view asks `naechsteFrist` when its timer has to run next.
    public struct Zeit: Equatable, Sendable {
        /// A row the pointer only crosses (scrolling, a quick move) must not build a bar.
        public var ersteVerzoegerung: TimeInterval
        /// Moving from the bubble onto its bar leaves the bubble's tracking area for a moment.
        public var gnadenzeit: TimeInterval

        public init(ersteVerzoegerung: TimeInterval = 0.35, gnadenzeit: TimeInterval = 0.18) {
            self.ersteVerzoegerung = ersteVerzoegerung
            self.gnadenzeit = gnadenzeit
        }

        public static let standard = Zeit()
    }

    /// The row the pointer physically rests on, set at once on enter. It decides whether a focus came from a click:
    /// a click always lands on the row under the pointer, a keyboard traversal does not.
    public private(set) var zeiger: String?
    /// The row whose bar is out after the short hover delay (rows scrolling under the pointer must not build one).
    public private(set) var hover: String?
    /// The row the keyboard focused, nil without keyboard focus.
    public private(set) var fokus: String?
    /// The row whose bar itself holds the pointer. Kept apart from `zeiger`: moving from the bar back onto its own
    /// bubble produces no new enter event, so clearing `zeiger` there made a resting pointer hide the bar (H1).
    public private(set) var leisteUnterZeiger: String?

    public let zeit: Zeit
    /// Absolute clock seconds (monotonic) at which `takt` may show or hide the bar; nil while nothing waits.
    public private(set) var zeigenAb: TimeInterval?
    public private(set) var verbergenAb: TimeInterval?

    public init(zeit: Zeit = .standard) {
        self.zeit = zeit
    }

    /// The one row whose bar is visible. Hover wins while the pointer rests on a row; afterwards the keyboard row
    /// comes back, so a focus never leaves two bars behind.
    public var aktiv: String? { hover ?? fokus }

    /// The next moment the view has to call `takt`; nil when nothing is pending.
    public var naechsteFrist: TimeInterval? {
        switch (zeigenAb, verbergenAb) {
        case let (zeigen?, verbergen?): min(zeigen, verbergen)
        case let (zeigen?, nil): zeigen
        case let (nil, verbergen?): verbergen
        case (nil, nil): nil
        }
    }

    /// The pointer entered the row at `jetzt`. A bar that is already out follows the pointer at once, so moving to a
    /// neighbour never waits again; the first bar waits `ersteVerzoegerung`.
    public mutating func zeigerBetritt(_ zeile: String, jetzt: TimeInterval) {
        zeiger = zeile
        verbergenAb = nil
        if let offen = hover {
            // A control that holds the pointer keeps its row: the corner button reaches into the row above, and
            // that row's enter must not take the button away from under the pointer (#29).
            if offen != zeile, leisteUnterZeiger != offen { hover = zeile }
            zeigenAb = nil
            return
        }
        zeigenAb = jetzt + zeit.ersteVerzoegerung
    }

    /// The pointer left the row at `jetzt`. Only the row the pointer really left is touched: with fast movement the
    /// new row may already have won. A bar that is out gets `gnadenzeit` before it disappears — unless its own bar
    /// still holds the pointer, which keeps it without a new delay.
    public mutating func zeigerVerlaesst(_ zeile: String, jetzt: TimeInterval) {
        if zeiger == zeile {
            zeiger = nil
            zeigenAb = nil
        }
        if hover == zeile, zeiger == nil, leisteUnterZeiger != zeile {
            verbergenAb = jetzt + zeit.gnadenzeit
        }
    }

    /// Applies every deadline that has passed. Returns whether the visible bar changed, so the caller animates once.
    @discardableResult
    public mutating func takt(_ jetzt: TimeInterval) -> Bool {
        let vorher = aktiv
        if let frist = zeigenAb, jetzt >= frist {
            zeigenAb = nil
            if let zeile = zeiger { hover = zeile }
        }
        if let frist = verbergenAb, jetzt >= frist {
            verbergenAb = nil
            // A bar hides only when neither the row nor its own bar holds the pointer; a pointer that moved on
            // already switched it.
            if zeiger == nil, leisteUnterZeiger == nil { hover = nil }
        }
        return aktiv != vorher
    }

    /// The reader scrolls: rows sliding under a resting pointer keep no bar. Keyboard focus stays where it was put,
    /// because that is a deliberate position and its bar scrolls along with the row.
    public mutating func gescrollt() {
        zeiger = nil
        zeigenAb = nil
        hover = nil
        verbergenAb = nil
        leisteUnterZeiger = nil
    }

    /// A focus that lands on the row under the pointer is a click: its bar already comes from hover, and keeping it
    /// would leave a bar behind after the pointer leaves. A focus elsewhere is a keyboard traversal and opens the bar.
    public mutating func fokusSetzen(_ zeile: String) {
        if zeiger != zeile { fokus = zeile }
    }

    /// Same race as the pointer: a focus that moved on must not be cleared by the row it left.
    public mutating func fokusVerlieren(_ zeile: String) {
        if fokus == zeile { fokus = nil }
    }

    /// A row left the timeline and must not keep either bar.
    public mutating func zeileEntfernt(_ zeile: String) {
        if zeiger == zeile {
            zeiger = nil
            zeigenAb = nil
        }
        if hover == zeile {
            hover = nil
            verbergenAb = nil
        }
        if leisteUnterZeiger == zeile { leisteUnterZeiger = nil }
        if fokus == zeile { fokus = nil }
    }

    /// The bar itself took the pointer (moving from the bubble onto its own bar): keep it out, no new delay.
    public mutating func leisteZeigen(_ zeile: String, jetzt: TimeInterval) {
        leisteUnterZeiger = zeile
        zeigenAb = nil
        verbergenAb = nil
        hover = zeile
    }

    /// The pointer left the bar. If the row still holds it (the bar sits inside the row and moving back onto the
    /// bubble sends no new enter), the bar stays with no delay; only a real leave starts the grace (H1).
    public mutating func leisteVerlaesst(_ zeile: String, jetzt: TimeInterval) {
        if leisteUnterZeiger == zeile { leisteUnterZeiger = nil }
        if zeiger == zeile { return }
        // The pointer went on into another row while the control held it: that row takes over now (#29).
        if let naechste = zeiger, hover == zeile {
            hover = naechste
            verbergenAb = nil
            return
        }
        if hover == zeile { verbergenAb = jetzt + zeit.gnadenzeit }
    }
}
