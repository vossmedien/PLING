import Foundation

extension PlingyRundeBot {
    /// Der Bot im Durchbruch folgt dem tiefsten fallenden Paket und schlägt ein wartendes Paket sofort auf.
    static func durchbruchEingabe(_ spiel: PlingySpiel) -> PlingyEingabe {
        let durchbruch = spiel.durchbruch
        let fallend = durchbruch.baelle.filter { $0.vy > 0 }.max { $0.y < $1.y }
        // C.3 „Laser“: der Bot löst seine zwei Schüsse aus, sobald der Takt frei ist.
        let laser = durchbruch.laserRest > 0 && durchbruch.laserSchuesse == 0 && durchbruch.laserTakt <= 0
        return PlingyEingabe(tipp: durchbruch.aufschlag > 0 || laser, zielX: fallend?.x ?? durchbruch.ballX)
    }
}
