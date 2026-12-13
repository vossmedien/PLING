import Foundation

extension PlingyDurchbruchRegeln {
    /// The Kernziegel announces itself two bricks before it comes („KERNZIEGEL NAHT“) and enters with its name.
    static func effekteNachSchritt(vorher: PlingySpiel, nachher: PlingySpiel, effekte: inout PlingyEffekte,
                                   ruhig: Bool) {
        let vor = vorher.durchbruch
        let nach = nachher.durchbruch
        let warnAb = PlingySpiel.Durchbruch.kernAb + 2
        if nach.kernFolgt, nach.kern == nil, !nach.kernBesiegt, vor.stehend > warnAb, nach.stehend <= warnAb,
           nach.stehend > PlingySpiel.Durchbruch.kernAb {
            effekte.einblenden("plingy.einblendung.naht", .schluessel("plingy.einblendung.kern"), art: .warnung,
                               dauer: 2.2)
        }
        if vor.kern == nil, nach.kern != nil {
            effekte.einblenden("plingy.einblendung.kern", art: .warnung, dauer: 1.4)
            if !ruhig { effekte.wackle(staerke: 1.0) }
        }
    }
}
