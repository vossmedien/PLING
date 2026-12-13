import Foundation

extension PlingyAbwehrRegeln {
    /// The Rauschkönig never pops in: a warning at four fifths of the defence's goal, then his build-up with a
    /// shake (the mode draws him growing over `Boss.auftrittDauer`). A new kind of enemy is named once as it first
    /// appears, and each new phase of the Rauschkönig is announced.
    static func effekteNachSchritt(vorher: PlingySpiel, nachher: PlingySpiel, effekte: inout PlingyEffekte,
                                   ruhig: Bool) {
        let warnAb = PlingySpiel.schwelleAbwehr * 4 / 5
        if vorher.abwehr.boss == nil, nachher.abwehr.boss == nil,
           vorher.abwehr.fortschritt < warnAb, nachher.abwehr.fortschritt >= warnAb {
            effekte.einblenden("plingy.einblendung.naht", .schluessel("plingy.einblendung.rauschkoenig"),
                               art: .warnung, dauer: 2.2)
        }
        if vorher.abwehr.boss == nil, nachher.abwehr.boss != nil {
            effekte.einblenden("plingy.einblendung.rauschkoenig", art: .warnung, dauer: 1.4)
            if !ruhig { effekte.wackle(staerke: 1.0) }
        }
        if let neu = nachher.abwehr.gesehen.dropFirst(vorher.abwehr.gesehen.count).last {
            effekte.einblenden("plingy.gegner.\(neu)", art: .info, dauer: 1.2)
        }
        if let boss = nachher.abwehr.boss, boss.phase > (vorher.abwehr.boss?.phase ?? boss.phase) {
            effekte.einblenden("plingy.einblendung.phase", .wert("\(boss.phase)"), art: .warnung, dauer: 1.2)
        }
    }
}

extension PlingySpiel.Boss {
    /// What the boss bar says to VoiceOver: his phase and where the next phases begin (Konzept D.1).
    public func leistenAnsage(sprache: Locale? = nil) -> String {
        let schwellen = schwellen.map { "\(Int(($0 * 100).rounded())) %" }.joined(separator: ", ")
        return PlingyText.format("plingy.ansage.bossleiste", sprache: sprache, "\(phase)", schwellen)
    }
}
