import Foundation

extension PlingyRundeBot {
    /// Der Bot in der Abwehr: ausweichen, zielen, vor dem Rauschkönig in Schussreichweite bleiben, Pixel vor dem
    /// Boden zuerst abschießen.
    static func abwehrEingabe(_ spiel: PlingySpiel) -> PlingyEingabe {
        let abwehr = spiel.abwehr
        let x = abwehr.x
        // Wo ein feindlicher Schuss auf Plingys Höhe ankommt (die Fächerschüsse wandern seitlich).
        let schuesse = abwehr.geschosse.filter { $0.feindlich && $0.y > 40 && $0.y < 162 && $0.vy > 0 }
            .map { $0.x + $0.vx * (155 - $0.y) / $0.vy }
        func gefahr(_ ort: Double) -> Double { min(12, schuesse.map { abs($0 - ort) }.min() ?? 12) }
        func feld(_ ort: Double) -> Double { min(91, max(9, ort)) }
        /// Der sicherste Platz nahe `mitte`: größter Abstand zu den Schüssen (bis 12), bei Gleichstand der nächste.
        func platz(nahe mitte: Double, spanne: Int) -> Double {
            let orte = (-spanne ... spanne).map { feld(mitte + Double($0) * 3) }
            return orte.max { a, b in
                let ga = gefahr(a), gb = gefahr(b)
                return ga != gb ? ga < gb : abs(a - mitte) > abs(b - mitte)
            } ?? mitte
        }

        // Ein Pixel, das tiefer steht als der Rauschkönig, geht vor: es kostet sonst am Boden ein Leben.
        // Der Störer bleibt oben stehen; ihn nimmt der Bot, wenn kein anderes Pixel schon tief steht.
        let tiefster = abwehr.gegner.filter { $0.art != .stoerer && $0.y > 90 }.max { $0.y < $1.y }
            ?? abwehr.gegner.max { $0.y < $1.y }
        if let boss = abwehr.boss {
            if let tiefster, tiefster.y > boss.y + boss.hoehe / 2 + 2 {
                return PlingyEingabe(zielX: platz(nahe: tiefster.x, spanne: 4))
            }
            // In Schussreichweite bleiben (sonst trifft der Bot den Boss nicht), dort den sichersten Platz.
            return PlingyEingabe(zielX: platz(nahe: boss.x, spanne: 6))
        }
        // Vor dem Boss: fallenden Schüssen ausweichen, sonst den tiefsten Gegner beschießen.
        if gefahr(x) < 8 { return PlingyEingabe(zielX: platz(nahe: x, spanne: 9)) }
        if let ziel = tiefster ?? abwehr.gegner.first {
            return PlingyEingabe(zielX: platz(nahe: ziel.art == .zickzack ? ziel.zielX : ziel.x, spanne: 4))
        }
        return PlingyEingabe(zielX: 50)
    }
}
