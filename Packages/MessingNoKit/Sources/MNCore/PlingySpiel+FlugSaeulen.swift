import Foundation

// MARK: - Säulen, Hindernisse, Stördrohne

extension PlingySpiel {
    /// A column. `lueckeMitte` is the gap's resting centre; a pendulum column swings around it (`mitte`).
    public nonisolated struct Saeule: Sendable, Equatable, Codable {
        public var x: Double
        public var lueckeMitte: Double
        public var luecke: Double
        public var breite: Double
        public var funke: Bool
        public var funkeGenommen: Bool
        public var passiert: Bool
        /// Pendelsäule: amplitude and period of the swinging gap (0: still); `alter` is the column's clock.
        public var pendel = 0.0
        public var periode = 0.0
        public var alter = 0.0
        /// Doppeltor: 1 for the first and 2 for the second column of a pair, else 0.
        public var tor = 0
        /// Flaute: a field in the gap where a flap lifts less.
        public var flaute = false
        /// F2: the item in this column's gap; a column carries a spark or an item, never both.
        public var item: FlugItem?
        public var itemGenommen = false
        /// Der Magnet verschiebt den Funken aus der Lückenmitte zu Plingy hin.
        public var funkeVersatzX = 0.0
        public var funkeVersatzY = 0.0

        public init(x: Double, lueckeMitte: Double, luecke: Double, breite: Double, funke: Bool,
                    funkeGenommen: Bool, passiert: Bool, pendel: Double = 0, periode: Double = 0, alter: Double = 0,
                    tor: Int = 0, flaute: Bool = false, item: FlugItem? = nil, itemGenommen: Bool = false) {
            self.x = x
            self.lueckeMitte = lueckeMitte
            self.luecke = luecke
            self.breite = breite
            self.funke = funke
            self.funkeGenommen = funkeGenommen
            self.passiert = passiert
            self.pendel = pendel
            self.periode = periode
            self.alter = alter
            self.tor = tor
            self.flaute = flaute
            self.item = item
            self.itemGenommen = itemGenommen
        }

        private enum CodingKeys: String, CodingKey {
            case x, lueckeMitte, luecke, breite, funke, funkeGenommen, passiert, pendel, periode, alter, tor, flaute
            case item, itemGenommen, funkeVersatzX, funkeVersatzY
        }

        /// Columns saved before the obstacles existed still load as plain columns; so do columns from before F2.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(x: try c.decode(Double.self, forKey: .x),
                      lueckeMitte: try c.decode(Double.self, forKey: .lueckeMitte),
                      luecke: try c.decode(Double.self, forKey: .luecke),
                      breite: try c.decode(Double.self, forKey: .breite),
                      funke: try c.decode(Bool.self, forKey: .funke),
                      funkeGenommen: try c.decode(Bool.self, forKey: .funkeGenommen),
                      passiert: try c.decode(Bool.self, forKey: .passiert),
                      pendel: try c.decodeIfPresent(Double.self, forKey: .pendel) ?? 0,
                      periode: try c.decodeIfPresent(Double.self, forKey: .periode) ?? 0,
                      alter: try c.decodeIfPresent(Double.self, forKey: .alter) ?? 0,
                      tor: try c.decodeIfPresent(Int.self, forKey: .tor) ?? 0,
                      flaute: try c.decodeIfPresent(Bool.self, forKey: .flaute) ?? false,
                      item: try c.decodeIfPresent(FlugItem.self, forKey: .item),
                      itemGenommen: try c.decodeIfPresent(Bool.self, forKey: .itemGenommen) ?? false)
            funkeVersatzX = try c.decodeIfPresent(Double.self, forKey: .funkeVersatzX) ?? 0
            funkeVersatzY = try c.decodeIfPresent(Double.self, forKey: .funkeVersatzY) ?? 0
        }

        /// The gap's centre now: a pendulum column swings around its resting centre.
        public var mitte: Double { mitte(nach: 0) }

        /// The gap's centre after `sekunden` more.
        public func mitte(nach sekunden: Double) -> Double {
            guard pendel > 0, periode > 0 else { return lueckeMitte }
            return lueckeMitte + pendel * sin(2 * .pi * (alter + sekunden) / periode)
        }

        /// The Flaute field: centred in the gap, `flauteBreite` × `flauteHoehe`.
        public func inFlaute(x px: Double, y py: Double) -> Bool {
            flaute && abs(px - (x + breite / 2)) < Hindernis.flauteBreite / 2
                && abs(py - mitte) < Hindernis.flauteHoehe / 2
        }
    }

    /// Numbers of the obstacles (C.1). Each one shows itself at least `vorwarnung` before it can hit.
    public enum Hindernis {
        public static let vorwarnung = 0.5
        static let pendelAb = 1
        static let pendelJede = 3
        static let pendelAmplitude = (eins: 10.0, sechs: 16.0)
        static let pendelPeriode = (eins: 2.4, sechs: 1.9)
        static let torAb = 4
        static let torJede = 6
        public static let torAbstand = 26.0
        static let torVersatz = 18.0
        static let flauteAb = 5
        static let flauteJede = 5
        public static let flauteBreite = 20.0
        public static let flauteHoehe = 16.0
        static let flauteAuftrieb = 40.0
        static let drohneAb = 3
        public static let drohneWarnung = 0.8
        static let drohneHoehen = [50.0, 90.0, 130.0]
        static let drohneTempo = 1.3
        static let drohneAbstand = (drei: 6.0, sechs: 3.4)
        public static let drohneHalbBreite = 3.5
        public static let drohneHalbHoehe = 2.5
        /// How far the drone keeps from the path between the two gaps where it meets Plingy.
        static let drohneWegAbstand = 16.0

        /// A number between its level-1 and level-6 value.
        static func stufenWert(_ stufe: Int, von eins: Double, bis sechs: Double, ab start: Int = 1) -> Double {
            let anteil = Double(min(max(stufe, start), 6) - start) / Double(max(1, 6 - start))
            return eins + (sechs - eins) * anteil
        }
    }

    /// Stördrohne: first a warning mark at its height on the right edge, then it flies against Plingy.
    public nonisolated struct Drohne: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        /// Time left of the warning; it flies once this is zero.
        public var warnung: Double
    }
}
