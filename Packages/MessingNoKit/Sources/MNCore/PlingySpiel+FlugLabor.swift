import Foundation

/// Lab scenes of the flight: a level, each obstacle and the Rauschfalke standing still for their pictures.
extension PlingySpiel {
    /// Lab only: the flight at a level with its obstacles in view, Plingy at the first gap.
    public mutating func labFlug(stufe: Int, fortschritt: Int = 0) {
        guard zustand == .laeuft else { return }
        modus = .flug
        wechsel = nil
        restzeit = 0
        self.stufe = stufe
        flugStarten()
        flug.fortschritt = fortschritt
    }

    /// Lab only: the Rauschfalke has just arrived.
    public mutating func labFalke(stufe: Int) {
        labFlug(stufe: stufe, fortschritt: Self.schwelleFlug(stufe: stufe))
        flug.saeulen = []
        flug.falkeStarten(stufe: flugStufe)
    }

    /// Lab only: one obstacle of the flight in view, standing still for its picture.
    public mutating func labFlugHindernis(_ art: FlugHindernis) {
        labFlug(stufe: art.abStufe, fortschritt: 4)
        let luecke = self.luecke
        func saeule(_ x: Double, _ mitte: Double) -> Saeule {
            Saeule(x: x, lueckeMitte: mitte, luecke: luecke, breite: Self.saeulenBreite, funke: false,
                   funkeGenommen: false, passiert: false)
        }
        flug.hoehe = 92
        var erste = saeule(44, 95)
        var zweite = saeule(96, 80)
        switch art {
        case .pendel:
            erste.pendel = Hindernis.stufenWert(stufe, von: Hindernis.pendelAmplitude.eins,
                                                bis: Hindernis.pendelAmplitude.sechs)
            erste.periode = Hindernis.pendelPeriode.eins
            erste.alter = erste.periode / 4
        case .drohne:
            erste.x = -2
            zweite.x = 50
            flug.drohne = Drohne(x: 44, y: 60, warnung: 0)
        case .tor:
            erste.tor = 1
            zweite = saeule(44 + Hindernis.torAbstand, 108)
            zweite.tor = 2
        case .flaute:
            erste.flaute = true
        }
        erste.funke = art != .flaute
        flug.saeulen = [erste, zweite]
    }

    /// The obstacles of the flight, for the lab.
    public enum FlugHindernis: String, Sendable, CaseIterable {
        case pendel, drohne, tor, flaute

        var abStufe: Int {
            switch self {
            case .pendel: Hindernis.pendelAb
            case .drohne: Hindernis.drohneAb
            case .tor: Hindernis.torAb
            case .flaute: Hindernis.flauteAb
            }
        }
    }

    /// Lab only: the Rauschfalke in his fight: a block on its way, one announced, a spark coming.
    public mutating func labFalkenKampf() {
        labFalke(stufe: 3)
        guard var falke = flug.falke else { return }
        falke.alter = Falke.auftritt + 2
        falke.y = 70
        falke.treffer = falke.gesamt - 1
        falke.wurfUhr = Falke.wurfAnsage / 2
        falke.bloecke = [Block(x: 48, y: 100)]
        falke.funken = [FalkenFunke(x: 66, y: 128)]
        flug.hoehe = 96
        flug.falke = falke
    }
}
