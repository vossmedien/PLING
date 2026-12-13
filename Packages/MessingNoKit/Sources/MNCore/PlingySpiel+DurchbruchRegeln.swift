import Foundation

/// Der Durchbruch als Modus: was der Spielrahmen und der Durchlauf von ihm wissen.
enum PlingyDurchbruchRegeln: PlingySpielRegeln, PlingyDurchlaufRegeln {
    static let schluessel: [String] = [
        "plingy.modus.durchbruch",
        "plingy.fortschritt.ziegel",
        "plingy.fortschritt.kern",
        "plingy.powerup.mehrfachball",
        "plingy.powerup.durchschlag",
        "plingy.powerup.breitband",
        "plingy.powerup.laser",
        "plingy.powerup.fangnetz",
        "plingy.powerup.magnet",
        "plingy.powerup.glutball",
        "plingy.powerup.zeitlupe",
        "plingy.powerup.laser",
        "plingy.powerup.fangnetz",
        "plingy.powerup.magnet",
        "plingy.powerup.glutball",
        "plingy.powerup.zeitlupe",
        "plingy.wirkung.schmal",
        "plingy.einblendung.kern",
        "plingy.ansage.ziegel",
        "plingy.ansage.ziegel.ohne",
        "plingy.ansage.kombo",
        "plingy.ansage.powerup",
    ]

    static func modusStarten(_ spiel: inout PlingySpiel) { spiel.durchbruchStarten() }

    static func nachWechselStarten(_ spiel: inout PlingySpiel) { modusStarten(&spiel) }

    static func nachLebensverlust(_ spiel: inout PlingySpiel) { spiel.durchbruch.ballNeu(zufall: &spiel.zufall) }

    static func schritt(_ spiel: inout PlingySpiel, dt: Double, eingabe: PlingyEingabe) {
        spiel.durchbruchSchritt(dt: dt, eingabe: eingabe)
    }

    /// The wall up to the Kernziegel is the first 60 % of the bar, the core's hits the rest.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let durchbruch = lauf.spiel?.durchbruch else { return 0 }
        let gesamt = max(1, durchbruch.ziegelGesamt)
        guard durchbruch.kernFolgt else { return 1 - Double(durchbruch.ziegel.count) / Double(gesamt) }
        if durchbruch.kernBesiegt { return 1 }
        let wandZiel = Double(gesamt - PlingySpiel.Durchbruch.kernAb)
        let wand = min(1, Double(gesamt - durchbruch.stehend) / wandZiel)
        let kern = durchbruch.kern.map { 1 - Double($0.treffer) / Double(max(1, $0.maxTreffer)) } ?? 0
        return 0.6 * wand + 0.4 * kern
    }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        // Ohne Simulation (hinter einer fortgesetzten Bilanz) kein Platzhalter „0/15“, sondern das Rundenergebnis.
        guard let spiel = lauf.spiel else { return PlingyRundeText.fortschrittOhneModus(lauf) }
        if let kern = spiel.durchbruch.kern {
            return PlingyText.format("plingy.fortschritt.kern", "\(kern.treffer)", "\(kern.maxTreffer)")
        }
        return PlingyText.format("plingy.fortschritt.ziegel", "\(spiel.durchbruch.stehend)")
    }
}

extension PlingyDurchbruchRegeln {
    /// Wirkzeiten im HUD: Durchschlag, Breitband und der vom Werfer verschmälerte Schläger.
    static func hudInhalt(_ spiel: PlingySpiel) -> PlingyHUDInhalt {
        let d = spiel.durchbruch
        var wirkzeiten: [PlingyHUDInhalt.Wirkzeit] = []
        if d.durchschlagBis > spiel.zeit {
            wirkzeiten.append(.init(kurz: "DS", name: PlingyText.wert("plingy.powerup.durchschlag"),
                                    rest: d.durchschlagBis - spiel.zeit, dauer: 6))
        }
        if d.breiteBis > spiel.zeit, d.breite > 22 {
            wirkzeiten.append(.init(kurz: "BB", name: PlingyText.wert("plingy.powerup.breitband"),
                                    rest: d.breiteBis - spiel.zeit, dauer: 8))
        }
        if d.schmalRest > 0 {
            wirkzeiten.append(.init(kurz: "SM", name: PlingyText.wert("plingy.wirkung.schmal"),
                                    rest: d.schmalRest, dauer: PlingySpiel.Durchbruch.schmalDauer))
        }
        wirkzeiten += d.wirkzeiten
        return PlingyHUDInhalt(wirkzeiten: wirkzeiten, gaben: d.itemGaben)
    }
}
