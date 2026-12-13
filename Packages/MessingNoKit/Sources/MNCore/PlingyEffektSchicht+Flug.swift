import Foundation

extension PlingyFlugRegeln {
    /// The goal names no number: the threshold grows with the level, the HUD shows it.
    static var zielArgumente: [PlingyEffekte.Einblendung.Teil] { [] }

    /// The flight's announcements: a reached checkpoint, the Rauschfalke's arrival and his defeat.
    static func effekteNachSchritt(vorher: PlingySpiel, nachher: PlingySpiel, effekte: inout PlingyEffekte,
                                   ruhig: Bool) {
        let punkt = nachher.flugSicherung
        if punkt > vorher.flugSicherung, nachher.flug.falke == nil {
            effekte.einblenden("plingy.einblendung.sicherung", .wert("\(punkt)"), art: .info, dauer: 1.2)
        }
        if vorher.flug.falke == nil, nachher.flug.falke != nil {
            effekte.einblenden("plingy.einblendung.rauschfalke", art: .warnung, dauer: 1.4)
            if !ruhig { effekte.wackle(staerke: 0.8) }
        }
        if vorher.flug.falke != nil, nachher.flug.falke == nil, nachher.flug.falkeBesiegt {
            effekte.einblenden("plingy.einblendung.besiegt", .schluessel("plingy.einblendung.rauschfalke"),
                               art: .belohnung, dauer: 1.6)
            effekte.regen(starten: 1.4)
        }
        // Knappflug: die Einblendung „KNAPP“ gehört zur Mechanik (D.1).
        if nachher.flug.knapp > vorher.flug.knapp {
            effekte.einblenden("plingy.einblendung.knapp", art: .info, dauer: 0.9)
        }
    }
}
