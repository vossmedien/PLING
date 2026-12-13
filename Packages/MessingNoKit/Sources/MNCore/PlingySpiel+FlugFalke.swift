import Foundation

// MARK: - Rauschfalke

extension PlingySpiel {
    /// The flight's boss after the 18th signal: he follows Plingy's height with a lag and throws noise blocks;
    /// every collected spark hits him.
    public nonisolated struct Falke: Sendable, Equatable, Codable {
        public static let x = 82.0
        public static let auftritt = 1.0
        static let folgeVerzug = 0.5
        public static let blockHalb = 3.0
        static let blockTempo = 70.0
        public static let wurfAnsage = 0.5
        static let funkeAbstand = 2.0
        static let ersterFunke = 1.2
        static let punkteJeTreffer = 2
        static let punkteSieg = 10

        public var y = PlingySpiel.feldHoehe / 2
        public var treffer: Int
        public var gesamt: Int
        public var alter = 0.0
        /// Time until the next throw; for the last `wurfAnsage` the falcon holds still and flashes.
        public var wurfUhr: Double
        public var intervall: Double
        public var funkeUhr = Falke.ersterFunke
        public var bloecke: [Block] = []
        public var funken: [FalkenFunke] = []

        init(stufe: Int) {
            // X1: six hits on level 6 and a throw every 0,95 s there (before five and 1,1 s), for B.2's 0,60.
            treffer = stufe >= 6 ? 6 : stufe >= 5 ? 5 : stufe >= 3 ? 4 : 3
            gesamt = treffer
            intervall = Hindernis.stufenWert(stufe, von: 1.6, bis: 0.95)
            wurfUhr = Falke.auftritt + intervall
            // A weaker falcon opens with a longer dodging phase, so every fight lasts about the same 10–12 s.
            funkeUhr = Falke.ersterFunke + Double(5 - gesamt) * Falke.funkeAbstand * 0.75
        }

        /// True while he announces a throw.
        public var wirftGleich: Bool { wurfUhr <= Falke.wurfAnsage }

        /// His x while he flies in.
        public var xJetzt: Double { Falke.x + 30 * max(0, 1 - alter / Falke.auftritt) }
    }

    public nonisolated struct Block: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
    }

    public nonisolated struct FalkenFunke: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
    }
}

extension PlingySpiel.Flug {
    /// One step of the Rauschfalke. Returns true when a block hits Plingy.
    mutating func falkeSchritt(dt: Double, tempo: Double, zufall: inout PlingyZufall,
                               effekte: inout PlingyEffekte) -> Bool {
        guard var falke else { return false }
        typealias Falke = PlingySpiel.Falke
        falke.alter += dt
        // He follows Plingy's height with a lag, and holds still while he announces a throw.
        if !falke.wirftGleich {
            falke.y += (hoehe - falke.y) * min(1, dt / Falke.folgeVerzug)
            falke.y = min(max(falke.y, 16), PlingySpiel.feldHoehe - 30)
        }
        // The columns still in view fly out first: he throws only once they are gone.
        let frei = !saeulen.contains { $0.x + $0.breite > PlingySpiel.vogelX - PlingySpiel.halbBreite }
        if frei { falke.wurfUhr -= dt }
        if falke.wurfUhr <= 0 {
            falke.bloecke.append(PlingySpiel.Block(x: Falke.x - 6, y: falke.y))
            falke.wurfUhr += falke.intervall
        }
        for index in falke.bloecke.indices { falke.bloecke[index].x -= Falke.blockTempo * dt }
        falke.bloecke.removeAll { $0.x < -10 }

        // Sparks come every two seconds from the right once the last columns are gone.
        falke.funkeUhr = max(0, falke.funkeUhr - dt)
        if falke.funkeUhr == 0, frei {
            falke.funken.append(PlingySpiel.FalkenFunke(x: PlingySpiel.feldBreite + 4, y: 30 + 110 * zufall.doppel()))
            falke.funkeUhr = Falke.funkeAbstand
        }
        for index in falke.funken.indices { falke.funken[index].x -= tempo * dt }
        // Every spark Plingy collects hits the falcon.
        let hoehe = hoehe
        let genommen = falke.funken.filter {
            abs($0.x - PlingySpiel.vogelX) < PlingySpiel.halbBreite + 3 && abs($0.y - hoehe) < PlingySpiel.halbHoehe + 3
        }
        falke.funken.removeAll { funke in genommen.contains(funke) || funke.x < -6 }
        if !genommen.isEmpty {
            falke.treffer = max(0, falke.treffer - genommen.count)
            falkeTrefferNeu += genommen.count
        }
        let getroffen = falke.bloecke.contains {
            abs($0.x - PlingySpiel.vogelX) < Falke.blockHalb + PlingySpiel.halbHoehe
                && abs($0.y - hoehe) < Falke.blockHalb + PlingySpiel.halbHoehe
        }
        self.falke = falke
        return getroffen
    }
}
