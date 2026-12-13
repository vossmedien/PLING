import Foundation

extension PlingyEffektSchicht {
    /// The Schwarm boss is announced this long before it arrives.
    static let warnungVorBoss = 4.0

    // MARK: Schwarm

    static func schwarm(vorher: PlingySchwarm, nachher: PlingySchwarm, effekte: inout PlingyEffekte,
                        zufall: inout PlingyZufall, ruhig: Bool) -> [PlingyEreignis] {
        var ereignisse: [PlingyEreignis] = []
        let jetzt = Dictionary(nachher.gegner.map { ($0.kennung, $0) }, uniquingKeysWith: { a, _ in a })
        var getroffen = false
        var gefallen = 0
        for alt in vorher.gegner {
            if let neu = jetzt[alt.kennung] {
                guard neu.leben < alt.leben else { continue }
                treffer(x: neu.x, y: neu.y, halb: neu.halbmesser, schaden: alt.leben - neu.leben, effekte: &effekte)
                getroffen = true
            } else if nachher.boss != nil, vorher.boss == nil {
                // The boss clears the field: the swarm dissolves instead of vanishing.
                effekte.splitter(x: alt.x, y: alt.y, anzahl: 3, zufall: &zufall, gross: false)
            } else if alt.art == .sprengling {
                // The Sprengling bursts with its blast ring, whether it was shot or reached Plingy.
                let radius = PlingySchwarm.sprengRadius
                effekte.trefferBlitz(x: alt.x, y: alt.y, breite: radius * 2, hoehe: radius * 2, magenta: true)
                effekte.splitter(x: alt.x, y: alt.y, anzahl: 9, zufall: &zufall, gross: true)
                if !ruhig { effekte.wackle(staerke: 0.5) }
                gefallen += 1
            } else {
                let schwer = alt.halbmesser >= 7
                effekte.trefferBlitz(x: alt.x, y: alt.y, breite: alt.halbmesser * 2, hoehe: alt.halbmesser * 2,
                                     magenta: false)
                effekte.splitter(x: alt.x, y: alt.y, anzahl: schwer ? 8 : 5, zufall: &zufall, gross: schwer)
                gefallen += 1
            }
        }
        if gefallen > 0 { ereignisse.append(.ziegelZerbricht) } else if getroffen { ereignisse.append(.schlag) }

        // A new elite: its own tone and a tag over it.
        let alteKennungen = Set(vorher.gegner.map(\.kennung))
        for neu in nachher.gegner where neu.istElite && !alteKennungen.contains(neu.kennung) {
            effekte.popup(x: neu.x, y: neu.y - neu.halbmesser - 3, wert: 0, text: "ELITE")
            ereignisse.append(.sonderGegner)
        }

        // The horde: a banner and its tone when the warning starts.
        if vorher.hordephase == nil, nachher.hordephase == .warnung {
            effekte.einblenden("plingy.schwarm.horde", art: .warnung, dauer: 1.4)
            if !ruhig { effekte.wackle(staerke: 0.6) }
            ereignisse.append(.horde)
        }

        // The boss: a warning first, then an arrival, hits with weight, a defeat with a pause and spark rain.
        let warnAb = PlingySchwarm.bossAb - warnungVorBoss
        if vorher.boss == nil, vorher.zeit < warnAb, nachher.zeit >= warnAb, nachher.ergebnis == nil {
            effekte.einblenden("plingy.einblendung.naht", .schluessel(nachher.bossart.textSchluessel),
                               art: .warnung, dauer: 2.6)
            ereignisse.append(.funke)
        }
        if vorher.boss == nil, nachher.boss != nil {
            effekte.bossTrittAuf()
            if !ruhig { effekte.wackle(staerke: 1.2) }
            ereignisse.append(.bossTreffer)
        }
        if let alt = vorher.boss, let neu = nachher.boss {
            if !alt.inZweiterPhase, neu.inZweiterPhase {
                effekte.einblenden("plingy.schwarm.phase2", .schluessel(neu.bossart.textSchluessel), art: .warnung,
                                   dauer: 1.4)
                effekte.trefferBlitz(x: neu.x, y: neu.y, breite: 30, hoehe: 22, magenta: true)
                if !ruhig { effekte.wackle(staerke: 1.0) }
                ereignisse.append(.bossPhase)
            }
            // The satellite that fell is the one whose angle is gone.
            let bleiben = Set((neu.trabanten ?? []).map { $0.versatz ?? -1 })
            for (trabant, ort) in zip(alt.trabanten ?? [], vorher.trabantOrte(alt))
            where !bleiben.contains(trabant.versatz ?? -1) {
                effekte.splitter(x: ort.x, y: ort.y, anzahl: 6, zufall: &zufall, gross: false)
            }
        }
        if let alt = vorher.boss {
            if let neu = nachher.boss, neu.leben < alt.leben {
                bossTreffer(x: neu.x, y: neu.y, breite: 20, schaden: alt.leben - neu.leben,
                            effekte: &effekte, ruhig: ruhig, ereignisse: &ereignisse)
            } else if nachher.boss == nil, nachher.ergebnis == .gewonnen {
                bossBesiegt(x: alt.x, y: alt.y, name: alt.bossart.textSchluessel,
                            effekte: &effekte, zufall: &zufall, ruhig: ruhig, ereignisse: &ereignisse)
            }
        }

        if nachher.leben < vorher.leben {
            spielerTreffer(x: nachher.spieler.x, y: nachher.spieler.y, effekte: &effekte, ruhig: ruhig)
            ereignisse.append(.leben)
        }
        if nachher.niveau > vorher.niveau {
            effekte.einblenden("plingy.einblendung.stufe", .wert("\(nachher.niveau)"),
                               art: .belohnung, dauer: 1.2)
            effekte.popup(x: nachher.spieler.x, y: nachher.spieler.y - 8, wert: 0, text: "LV \(nachher.niveau)")
            ereignisse.append(.kombo)
        }
        if nachher.funde.count < vorher.funde.count, nachher.leben >= vorher.leben, !gefundenNurDurchBoss(vorher, nachher) {
            ereignisse.append(.funke)
        }
        ende(warOffen: vorher.ergebnis == nil, gewonnen: nachher.ergebnis.map { $0 == .gewonnen },
             effekte: &effekte)
        return einmal(ereignisse)
    }

    /// The boss's arrival clears the drops too; that is no pickup.
    private static func gefundenNurDurchBoss(_ vorher: PlingySchwarm, _ nachher: PlingySchwarm) -> Bool {
        vorher.boss == nil && nachher.boss != nil
    }
}
