import Foundation

public extension PlingyGewoelbe {
    /// Where the 120 × 120 room sits on the 100 × 180 game field, and the one mapping between the two.
    ///
    /// The room is drawn square (uniform scale) below the HUD, from y = 50 to y = 150, instead of being stretched over
    /// the whole field: a stretched room made vertical walks 1.5 times faster than horizontal ones and put the north
    /// door under the HUD. Input (`PlingyDurchlauf`), the bot and the drawing all go through this type, so the picture
    /// and the touch point cannot drift apart.
    nonisolated enum Feld {
        public static let links = 0.0
        public static let oben = 50.0
        public static let breite = PlingySpiel.feldBreite
        /// Field units per room unit, the same on both axes.
        public static var skala: Double { breite / PlingyGewoelbe.raumBreite }
        public static var hoehe: Double { PlingyGewoelbe.raumHoehe * skala }
        /// The wall thickness and the door opening in room units, for the drawing.
        public static let mauer = PlingyGewoelbe.rand
        public static let tuerBreite = PlingyGewoelbe.tuerRadius * 2

        /// A room point on the field.
        public static func feld(x: Double, y: Double) -> (x: Double, y: Double) { (feldX(x), feldY(y)) }
        public static func feldX(_ x: Double) -> Double { links + x * skala }
        public static func feldY(_ y: Double) -> Double { oben + y * skala }

        /// A field coordinate (touch, mouse, bot target) in room units; points outside the room land outside it and
        /// the simulation clamps them to its walls as before.
        public static func raumX(_ x: Double) -> Double { (x - links) / skala }
        public static func raumY(_ y: Double) -> Double { (y - oben) / skala }
    }
}
