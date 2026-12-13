import Foundation

/// The one collision rule of the game: a moving circle against a static rectangle, swept along the path it travels in
/// one step. Flug's columns, Durchbruch's walls, paddle and bricks, the Rauschkönig and every shot use this
/// function, so no ball and no shot can pass through a body between two frames.
///
/// The rectangle is expanded by the circle's radius (a Minkowski sum); a ray/slab test then yields the entry time. The
/// axis that decides the entry is the normal: a face hit reflects one axis, a corner hit reflects both. The caller
/// places the body at the contact point and pushes it a hair out, so the next step starts outside the body.
public nonisolated enum PlingyKollision {
    /// An axis-aligned body in field units: `x`/`y` is the top-left corner, y grows downwards.
    public struct Rechteck: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var breite: Double
        public var hoehe: Double

        public init(x: Double, y: Double, breite: Double, hoehe: Double) {
            self.x = x
            self.y = y
            self.breite = breite
            self.hoehe = hoehe
        }

        public var minX: Double { x }
        public var maxX: Double { x + breite }
        public var minY: Double { y }
        public var maxY: Double { y + hoehe }
        public var mitteX: Double { x + breite / 2 }
        public var mitteY: Double { y + hoehe / 2 }
    }

    /// The first contact of a swept circle: entry time in 0 … 1, the normal that decides the reflection and the
    /// circle's centre at the contact. A corner contact carries both normal components.
    public struct Treffer: Sendable, Equatable {
        public var zeit: Double
        public var normalX: Double
        public var normalY: Double
        public var x: Double
        public var y: Double

        public init(zeit: Double, normalX: Double, normalY: Double, x: Double, y: Double) {
            self.zeit = zeit
            self.normalX = normalX
            self.normalY = normalY
            self.x = x
            self.y = y
        }

        public var ecke: Bool { normalX != 0 && normalY != 0 }
    }

    /// How far the body is pushed past the contact: a hair, so the next slab test starts outside.
    public static let herausTiefe = 0.03

    /// Sweeps a circle of `radius` from (`x`, `y`) along (`dx`, `dy`) against `rechteck`.
    /// Returns the first contact inside this step or `nil`.
    public static func sweep(x: Double, y: Double, radius: Double,
                             dx: Double, dy: Double,
                             gegen rechteck: Rechteck) -> Treffer? {
        let r = max(0, radius)
        let minX = rechteck.minX - r
        let maxX = rechteck.maxX + r
        let minY = rechteck.minY - r
        let maxY = rechteck.maxY + r

        // Already overlapping at the start: report a contact at once and push out along the shortest axis.
        if x >= minX, x <= maxX, y >= minY, y <= maxY {
            let links = x - minX
            let rechts = maxX - x
            let oben = y - minY
            let unten = maxY - y
            let kleinste = min(links, rechts, oben, unten)
            if kleinste == links {
                return Treffer(zeit: 0, normalX: -1, normalY: 0, x: x, y: y)
            } else if kleinste == rechts {
                return Treffer(zeit: 0, normalX: 1, normalY: 0, x: x, y: y)
            } else if kleinste == oben {
                return Treffer(zeit: 0, normalX: 0, normalY: -1, x: x, y: y)
            } else {
                return Treffer(zeit: 0, normalX: 0, normalY: 1, x: x, y: y)
            }
        }

        var eintrittX = -Double.infinity
        var austrittX = Double.infinity
        if dx == 0 {
            guard x >= minX, x <= maxX else { return nil }
        } else {
            let t1 = (minX - x) / dx
            let t2 = (maxX - x) / dx
            eintrittX = min(t1, t2)
            austrittX = max(t1, t2)
        }

        var eintrittY = -Double.infinity
        var austrittY = Double.infinity
        if dy == 0 {
            guard y >= minY, y <= maxY else { return nil }
        } else {
            let t1 = (minY - y) / dy
            let t2 = (maxY - y) / dy
            eintrittY = min(t1, t2)
            austrittY = max(t1, t2)
        }

        let eintritt = max(eintrittX, eintrittY)
        let austritt = min(austrittX, austrittY)
        guard eintritt <= austritt, austritt >= 0, eintritt >= 0, eintritt <= 1 else { return nil }

        let kontaktX = x + dx * eintritt
        let kontaktY = y + dy * eintritt
        // Which axis opened the contact? An (almost) equal entry time is a corner.
        let unterschied = abs(eintrittX - eintrittY)
        let ecke = unterschied <= 1e-9
        if ecke {
            return Treffer(zeit: eintritt,
                           normalX: dx == 0 ? 0 : (dx > 0 ? -1 : 1),
                           normalY: dy == 0 ? 0 : (dy > 0 ? -1 : 1),
                           x: kontaktX, y: kontaktY)
        }
        if eintrittX > eintrittY {
            return Treffer(zeit: eintritt, normalX: dx > 0 ? -1 : 1, normalY: 0, x: kontaktX, y: kontaktY)
        }
        return Treffer(zeit: eintritt, normalX: 0, normalY: dy > 0 ? -1 : 1, x: kontaktX, y: kontaktY)
    }

    /// The nearest contact among many bodies: index and hit. Used for bricks and walls in one sweep.
    public static func ersterTreffer(x: Double, y: Double, radius: Double,
                                     dx: Double, dy: Double,
                                     gegen koerper: [Rechteck]) -> (index: Int, treffer: Treffer)? {
        var best: (index: Int, treffer: Treffer)?
        for (index, koerper) in koerper.enumerated() {
            guard let treffer = sweep(x: x, y: y, radius: radius, dx: dx, dy: dy, gegen: koerper) else { continue }
            if let bisher = best, bisher.treffer.zeit <= treffer.zeit { continue }
            best = (index, treffer)
        }
        return best
    }

    /// Pushes an overlapping circle out of a body along the shortest axis. Returns `nil` while it does not overlap.
    public static func herausschieben(x: Double, y: Double, radius: Double,
                                      gegen rechteck: Rechteck) -> Treffer? {
        guard let treffer = sweep(x: x, y: y, radius: radius, dx: 0, dy: 0, gegen: rechteck),
              treffer.zeit == 0 else { return nil }
        let r = max(0, radius)
        let minX = rechteck.minX - r
        let maxX = rechteck.maxX + r
        let minY = rechteck.minY - r
        let maxY = rechteck.maxY + r
        var neuesX = x
        var neuesY = y
        if treffer.normalX < 0 { neuesX = minX - herausTiefe }
        if treffer.normalX > 0 { neuesX = maxX + herausTiefe }
        if treffer.normalY < 0 { neuesY = minY - herausTiefe }
        if treffer.normalY > 0 { neuesY = maxY + herausTiefe }
        return Treffer(zeit: 0, normalX: treffer.normalX, normalY: treffer.normalY, x: neuesX, y: neuesY)
    }

    /// Collision response of a velocity: mirror the axes the normal names. A corner mirrors both.
    public static func spiegele(_ geschwindigkeit: (x: Double, y: Double), _ normal: (x: Double, y: Double))
        -> (x: Double, y: Double) {
        (normal.x == 0 ? geschwindigkeit.x : -geschwindigkeit.x,
         normal.y == 0 ? geschwindigkeit.y : -geschwindigkeit.y)
    }
}
