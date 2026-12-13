import Foundation

/// The one input layer of every Plingy mode that moves a figure: held keys (arrows/WASD) and the touch stick become a
/// wish direction, and a short, explicit acceleration and braking turn that wish into the figure's velocity.
///
/// Before, a held key only moved the figure through the system's key repeat (first 4 or 6 units, a pause of
/// 225–375 ms, then jerky steps) and Schwarm/Gewölbe walked at full speed towards a target point that ran ahead of
/// them, so they kept sliding after a release. Now the figure starts within one frame, reaches its top speed in
/// `anlaufZeit` and stops within `bremsZeit`; the numbers are in `plingy-spielgefuehl.ergebnis.md`.
///
/// Pure value type, no UI: the view feeds key states and the stick, calls `schritt` once per frame and hands the
/// resulting position on as the mode's target (`PlingyEingabe.zielX/zielY`).
public nonisolated struct PlingySteuerung: Sendable, Equatable {
    /// Time from rest to top speed with a held key or a full stick.
    public static let anlaufZeit = 0.06
    /// Time from top speed to rest after the release (also when reversing, the part down to zero).
    public static let bremsZeit = 0.045
    /// Fraction of the stick radius that counts as no input, so a resting thumb does not creep.
    public static let totzone = 0.18
    /// Stick radius in points: a drag this far from the touch-down point is full deflection.
    public static let stickRadius = 44.0

    public var links = false
    public var rechts = false
    public var oben = false
    public var unten = false
    /// The stick's deflection, already through the dead zone (length 0 … 1), or nil without a touch.
    public var stick: (x: Double, y: Double)? {
        get { stickWert.map { ($0.x, $0.y) } }
        set { stickWert = newValue.map { Vektor(x: $0.x, y: $0.y) } }
    }

    public private(set) var vx = 0.0
    public private(set) var vy = 0.0

    private var stickWert: Vektor?

    private struct Vektor: Sendable, Equatable {
        var x: Double
        var y: Double
    }

    public init() {}

    /// The wished direction, length 0 … 1: the stick wins over the keys; two keys at once give a true diagonal.
    public var wunsch: (x: Double, y: Double) {
        if let stickWert { return (stickWert.x, stickWert.y) }
        let x = (rechts ? 1.0 : 0) - (links ? 1.0 : 0)
        let y = (unten ? 1.0 : 0) - (oben ? 1.0 : 0)
        let laenge = hypot(x, y)
        return laenge > 1 ? (x / laenge, y / laenge) : (x, y)
    }

    /// True while there is a wish or the figure is still braking: only then does the layer steer the mode.
    public var aktiv: Bool {
        let w = wunsch
        return w.x != 0 || w.y != 0 || vx != 0 || vy != 0
    }

    /// Advances the velocity by one frame towards `wunsch × hoechstTempo` and returns it (field units per second).
    /// Accelerating uses `anlaufZeit`; slowing down, stopping and the first half of a reversal use `bremsZeit`.
    @discardableResult
    public mutating func schritt(dt: Double, hoechstTempo: Double) -> (vx: Double, vy: Double) {
        guard dt > 0, hoechstTempo > 0 else { return (vx, vy) }
        let w = wunsch
        let zielX = w.x * hoechstTempo
        let zielY = w.y * hoechstTempo
        let dx = zielX - vx
        let dy = zielY - vy
        let abstand = hypot(dx, dy)
        guard abstand > 1e-9 else { return (vx, vy) }
        // Braking whenever the target is slower than now or points against the motion.
        let bremst = hypot(zielX, zielY) < hypot(vx, vy) || zielX * vx + zielY * vy < 0
        let rate = hoechstTempo / (bremst ? Self.bremsZeit : Self.anlaufZeit)
        let schritt = min(abstand, rate * dt)
        vx += dx / abstand * schritt
        vy += dy / abstand * schritt
        if abs(vx) < 1e-6 { vx = 0 }
        if abs(vy) < 1e-6 { vy = 0 }
        return (vx, vy)
    }

    /// A wall stops the figure on that axis: no stored speed pushes into it and none delays the way back.
    public mutating func anschlag(x: Bool, y: Bool) {
        if x { vx = 0 }
        if y { vy = 0 }
    }

    /// Everything released (mode change, pause, focus lost): no key stays stuck down.
    public mutating func loslassen() {
        links = false
        rechts = false
        oben = false
        unten = false
        stickWert = nil
        vx = 0
        vy = 0
    }

    /// The stick's direction for a drag of `dx`, `dy` points from the touch-down point: nothing inside the dead zone,
    /// then linear up to full deflection at `stickRadius`, never longer than 1.
    public static func stickRichtung(dx: Double, dy: Double, radius: Double = stickRadius) -> (x: Double, y: Double) {
        let laenge = hypot(dx, dy)
        let tot = totzone * radius
        guard laenge > tot, radius > tot else { return (0, 0) }
        let anteil = min(1, (laenge - tot) / (radius - tot))
        return (dx / laenge * anteil, dy / laenge * anteil)
    }
}
