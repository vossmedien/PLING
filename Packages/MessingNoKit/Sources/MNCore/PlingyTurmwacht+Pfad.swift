import Foundation

// MARK: - Pfad, Pfadschwenk und Turmplätze

extension PlingyTurmwacht {
    /// Ein Punkt im Feld (100 × 180).
    public nonisolated struct Punkt: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double

        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }

        func abstand(_ anderer: Punkt) -> Double { hypot(x - anderer.x, y - anderer.y) }
    }

    /// Die acht Grundformen des Pfads (Board „Turmwacht“). Jede Runde wählt der Seed eine Form und ob sie gespiegelt
    /// wird; dazu eine Ecke, die mitten in der Welle umschwenkt.
    public nonisolated enum Form: String, Sendable, Codable, Equatable, CaseIterable {
        case schlange, zickzack, spirale, bogen, treppe, maeander, zange, welle

        /// Die Wegpunkte von der Quelle oben bis zum Postfach (letzter Punkt).
        var wegpunkte: [Punkt] {
            let roh: [(Double, Double)] = switch self {
            case .schlange: [(14, 4), (14, 44), (86, 44), (86, 92), (14, 92), (14, 140), (86, 140), (86, 166)]
            case .zickzack: [(14, 4), (86, 36), (14, 70), (86, 104), (14, 138), (50, 166)]
            case .spirale: [(10, 12), (90, 12), (90, 152), (16, 152), (16, 58), (66, 58), (66, 112), (44, 112)]
            case .bogen: [(22, 4), (22, 150), (78, 150), (78, 26), (50, 26), (50, 112)]
            case .treppe: [(8, 16), (32, 16), (32, 52), (56, 52), (56, 88), (80, 88), (80, 124), (50, 124), (50, 166)]
            case .maeander: [(10, 4), (10, 120), (36, 120), (36, 30), (64, 30), (64, 120), (90, 120), (90, 166)]
            case .zange: [(10, 20), (90, 20), (10, 140), (90, 140), (90, 166)]
            case .welle: [(6, 30), (28, 10), (50, 30), (50, 80), (72, 100), (90, 80), (90, 132), (50, 166)]
            }
            return roh.map { Punkt($0.0, $0.1) }
        }
    }

    /// Der Rand, in dem Wegpunkte, Schwenk und Plätze bleiben: unter den Knöpfen und der Anzeige oben, über der
    /// Bedienleiste unten (Sichtprüfung 26.11.: Quelle und Postfach lagen sonst halb verdeckt).
    static let feldRand = (minX: 6.0, maxX: 94.0, minY: 22.0, maxY: 158.0)

    /// Die Form der Runde, gespiegelt oder nicht, allein aus Saat und Runde.
    static func formWahl(saat: UInt64, runde: Int) -> (form: Form, gespiegelt: Bool) {
        var zufall = PlingyZufall(saat: saat ^ (UInt64(max(1, runde)) &* 0xC2B2_AE3D_27D4_EB4F) ^ 0x7055_5257)
        let form = Form.allCases[Int(zufall.naechste() % UInt64(Form.allCases.count))]
        return (form, zufall.naechste() % 2 == 1)
    }

    /// Die Wegpunkte der Formen sind auf y 4 … 166 gezeichnet; im Feld liegen sie zwischen `feldRand.minY + 2` und
    /// `feldRand.maxY − 2`.
    static func pfad(_ form: Form, gespiegelt: Bool) -> [Punkt] {
        let oben = feldRand.minY + 2, unten = feldRand.maxY - 2
        return form.wegpunkte.map {
            Punkt(gespiegelt ? PlingySpiel.feldBreite - $0.x : $0.x, oben + ($0.y - 4) * (unten - oben) / 162)
        }
    }

    /// Der Pfadschwenk: Eine innere Ecke klappt auf die Gegenseite ihres Rechtecks (`vor + nach − ecke`). So
    /// verschiebt sich ein ganzer Abschnitt sichtbar, und Türme, die genau an ihm standen, stehen danach abseits.
    /// Läge die geklappte Ecke außerhalb des Felds (spitze Ecken wie im Zickzack), streckt sie sich stattdessen zur
    /// Geraden zwischen ihren Nachbarn.
    static func schwenk(_ pfad: [Punkt], zufall: inout PlingyZufall) -> Schwenk? {
        let rand = feldRand
        var kandidaten: [Schwenk] = []
        for index in 1 ..< max(1, pfad.count - 1) {
            let geklappt = Punkt(pfad[index - 1].x + pfad[index + 1].x - pfad[index].x,
                                 pfad[index - 1].y + pfad[index + 1].y - pfad[index].y)
            let gestreckt = Punkt((pfad[index - 1].x + pfad[index + 1].x) / 2, (pfad[index - 1].y + pfad[index + 1].y) / 2)
            let imFeld = { (p: Punkt) in
                p.x >= rand.minX && p.x <= rand.maxX && p.y >= rand.minY + 8 && p.y <= rand.maxY
            }
            let neu = imFeld(geklappt) ? geklappt : gestreckt
            guard imFeld(neu), neu.abstand(pfad[index]) >= 20 else { continue }
            kandidaten.append(Schwenk(ecke: index, neu: neu, alt: pfad[index]))
        }
        guard !kandidaten.isEmpty else { return nil }
        return kandidaten[Int(zufall.naechste() % UInt64(kandidaten.count))]
    }

    /// Die freien Plätze am Pfad: neben jedem Abschnitt, nicht auf dem Pfad (auch nicht auf dem geschwenkten),
    /// nicht am Postfach und mit Abstand zueinander. Die Reihenfolge der Auswahl kommt aus dem Seed.
    static func plaetze(_ pfad: [Punkt], schwenk: Schwenk?, zufall: inout PlingyZufall) -> [Punkt] {
        var mitSchwenk = pfad
        if let schwenk { mitSchwenk[schwenk.ecke] = schwenk.neu }
        var kandidaten: [Punkt] = []
        for index in 0 ..< pfad.count - 1 {
            let a = pfad[index], b = pfad[index + 1]
            let laenge = a.abstand(b)
            guard laenge > 1 else { continue }
            let nx = -(b.y - a.y) / laenge, ny = (b.x - a.x) / laenge
            var weg = 8.0
            while weg < laenge - 4 {
                let t = weg / laenge
                let mitte = Punkt(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                for seite in [-1.0, 1.0] {
                    kandidaten.append(Punkt(mitte.x + nx * platzAbstand * seite, mitte.y + ny * platzAbstand * seite))
                }
                weg += 12
            }
        }
        let ende = pfad[pfad.count - 1]
        let rand = feldRand
        kandidaten = kandidaten.filter { p in
            p.x >= 8 && p.x <= 92 && p.y >= rand.minY && p.y <= rand.maxY && p.abstand(ende) >= 16
                && abstandZumPfad(p, pfad) >= 9 && abstandZumPfad(p, mitSchwenk) >= 9
        }
        for index in stride(from: kandidaten.count - 1, to: 0, by: -1) {
            kandidaten.swapAt(index, Int(zufall.naechste() % UInt64(index + 1)))
        }
        var gewaehlt: [Punkt] = []
        for kandidat in kandidaten where gewaehlt.count < platzAnzahl {
            if gewaehlt.allSatisfy({ $0.abstand(kandidat) >= 16 }) { gewaehlt.append(kandidat) }
        }
        // Von oben nach unten, damit Bild, VoiceOver und Bot dieselbe Reihenfolge lesen.
        return gewaehlt.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    static let platzAbstand = 13.0
    static let platzAnzahl = 9

    static func abstandZumPfad(_ p: Punkt, _ pfad: [Punkt]) -> Double {
        var kleinster = Double.infinity
        for index in 0 ..< max(0, pfad.count - 1) {
            kleinster = min(kleinster, abstandZurStrecke(p, pfad[index], pfad[index + 1]))
        }
        return kleinster
    }

    static func abstandZurStrecke(_ p: Punkt, _ a: Punkt, _ b: Punkt) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let laenge2 = dx * dx + dy * dy
        guard laenge2 > 0 else { return p.abstand(a) }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / laenge2))
        return p.abstand(Punkt(a.x + dx * t, a.y + dy * t))
    }

    static func laenge(_ pfad: [Punkt]) -> Double {
        zip(pfad, pfad.dropFirst()).reduce(0) { $0 + $1.0.abstand($1.1) }
    }

    /// Wie viel Pfad (in Feldeinheiten, in Schritten von 2) ein Turm an diesem Platz mit dieser Reichweite abdeckt.
    static func abdeckung(_ platz: Punkt, reichweite: Double, pfad: [Punkt]) -> Double {
        var summe = 0.0
        for index in 0 ..< max(0, pfad.count - 1) {
            let a = pfad[index], b = pfad[index + 1]
            let laenge = a.abstand(b)
            var weg = 0.0
            while weg < laenge {
                let t = weg / max(laenge, 0.001)
                if Punkt(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t).abstand(platz) <= reichweite { summe += 2 }
                weg += 2
            }
        }
        return summe
    }
}
