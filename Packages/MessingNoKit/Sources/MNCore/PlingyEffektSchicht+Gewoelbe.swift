import Foundation

extension PlingyEffektSchicht {
    // MARK: Gewölbe

    static func gewoelbe(vorher: PlingyGewoelbe, nachher: PlingyGewoelbe, effekte: inout PlingyEffekte,
                         zufall: inout PlingyZufall, ruhig: Bool) -> [PlingyEreignis] {
        var ereignisse: [PlingyEreignis] = []
        let feld = PlingyGewoelbe.Feld.self
        let skala = feld.skala

        if nachher.raum != vorher.raum, let raum = nachher.aktuellerRaum {
            // A new room: its name, and for the boss room his name with the boss in its arrival (the warning came
            // when the door to his room opened).
            if raum.boss != nil {
                effekte.einblenden(nachher.bossart.textSchluessel, art: .warnung, dauer: 1.6)
                effekte.bossTrittAuf()
                if !ruhig { effekte.wackle(staerke: 1.0) }
                ereignisse.append(.bossTreffer)
            } else {
                effekte.einblenden("plingy.einblendung.raum", .wert("\(nachher.raum + 1)"),
                                   .wert("\(nachher.raeume.count)"),
                                   art: .info, dauer: 1.1)
                ereignisse.append(.funke)
            }
        } else if let alterRaum = vorher.aktuellerRaum, let neuerRaum = nachher.aktuellerRaum {
            if !vorher.tuerOffen, nachher.tuerOffen, nachher.raeume.indices.contains(nachher.raum + 1),
               nachher.raeume[nachher.raum + 1].istBossraum {
                effekte.einblenden("plingy.einblendung.naht", .schluessel(nachher.bossart.textSchluessel),
                                   art: .warnung, dauer: 2.2)
            }
            let jetzt = Dictionary(neuerRaum.gegner.map { ($0.kennung, $0) }, uniquingKeysWith: { a, _ in a })
            var getroffen = false
            var gefallen = 0
            // A summoner calls a crawler, a divider falls apart: the special-enemy sound, once per frame.
            let alteKennungen = Set(alterRaum.gegner.map(\.kennung))
            if neuerRaum.gegner.contains(where: { !alteKennungen.contains($0.kennung) }) {
                ereignisse.append(.sonderGegner)
            }
            for alt in alterRaum.gegner {
                let p = feld.feld(x: alt.x, y: alt.y)
                if let neu = jetzt[alt.kennung] {
                    guard neu.leben < alt.leben else { continue }
                    let q = feld.feld(x: neu.x, y: neu.y)
                    treffer(x: q.x, y: q.y, halb: neu.halbmesser * skala, schaden: alt.leben - neu.leben,
                            effekte: &effekte)
                    getroffen = true
                } else {
                    effekte.trefferBlitz(x: p.x, y: p.y, breite: alt.halbmesser * 2 * skala,
                                         hoehe: alt.halbmesser * 2 * skala, magenta: false)
                    let gross = alt.halbmesser >= 4.5
                    effekte.splitter(x: p.x, y: p.y, anzahl: gross ? 8 : 5, zufall: &zufall, gross: gross)
                    gefallen += 1
                }
            }
            if gefallen > 0 { ereignisse.append(.ziegelZerbricht) } else if getroffen { ereignisse.append(.schlag) }

            if let alt = alterRaum.boss {
                let p = feld.feld(x: alt.x, y: alt.y)
                if let neu = neuerRaum.boss, neu.leben < alt.leben {
                    bossTreffer(x: p.x, y: p.y, breite: alt.halbmesser * 2 * skala, schaden: alt.leben - neu.leben,
                                effekte: &effekte, ruhig: ruhig, ereignisse: &ereignisse)
                } else if neuerRaum.boss == nil {
                    bossBesiegt(x: p.x, y: p.y, name: alt.art.textSchluessel,
                                effekte: &effekte, zufall: &zufall, ruhig: ruhig, ereignisse: &ereignisse)
                }
                if let neu = neuerRaum.boss {
                    bossTakt(alt: alt, neu: neu, effekte: &effekte, ruhig: ruhig, ereignisse: &ereignisse)
                }
            }
            // A mine goes off under Plingy: a magenta flash where it lay (an expired one just fades).
            if nachher.leben < vorher.leben, nachher.minen.count < vorher.minen.count,
               let mine = vorher.minen.first(where: { alt in !nachher.minen.contains { $0.x == alt.x && $0.y == alt.y } }) {
                let p = feld.feld(x: mine.x, y: mine.y)
                let breite = PlingyGewoelbe.minenRadius * 2 * skala
                effekte.trefferBlitz(x: p.x, y: p.y, breite: breite, hoehe: breite, magenta: true)
            }
            if neuerRaum.funde.count < alterRaum.funde.count {
                let s = feld.feld(x: nachher.spieler.x, y: nachher.spieler.y)
                effekte.trefferBlitz(x: s.x, y: s.y, breite: 9, hoehe: 9, magenta: true)
                ereignisse.append(.powerUp)
            }
            if alterRaum.tuer?.offen == false, neuerRaum.tuer?.offen == true {
                ereignisse.append(.kombo)
            }
        }

        if nachher.leben < vorher.leben {
            let s = feld.feld(x: nachher.spieler.x, y: nachher.spieler.y)
            spielerTreffer(x: s.x, y: s.y, effekte: &effekte, ruhig: ruhig)
            ereignisse.append(.leben)
        }
        ende(warOffen: vorher.ergebnis == nil, gewonnen: nachher.ergebnis.map { $0 == .gewonnen },
             effekte: &effekte)
        return einmal(ereignisse)
    }

    /// What the boss's change of beat shows: phase 2 of the Schlund (banner, short stop, sound), the shock wave of
    /// its landing, and the Hüter's thrust ending with its shields down.
    private static func bossTakt(alt: PlingyGewoelbe.Boss, neu: PlingyGewoelbe.Boss, effekte: inout PlingyEffekte,
                                 ruhig: Bool, ereignisse: inout [PlingyEreignis]) {
        let feld = PlingyGewoelbe.Feld.self
        let p = feld.feld(x: neu.x, y: neu.y)
        if !alt.phaseZwei, neu.phaseZwei {
            effekte.einblenden("plingy.gewoelbe.phase2", .schluessel(neu.art.textSchluessel), art: .warnung,
                               dauer: 1.4)
            effekte.pause(0.25)
            if !ruhig { effekte.wackle(staerke: 0.8) }
            ereignisse.append(.bossPhase)
        }
        if alt.takt == .sprung, neu.takt == .ruhe {
            let breite = PlingyGewoelbe.schlundStosswelle * 2 * feld.skala
            effekte.trefferBlitz(x: p.x, y: p.y, breite: breite, hoehe: breite, magenta: true)
            if !ruhig { effekte.wackle(staerke: 0.9) }
            ereignisse.append(.harterZiegel)
        }
        if alt.takt == .stoss, neu.takt == .offen {
            if !ruhig { effekte.wackle(staerke: 0.7) }
            ereignisse.append(.schildGebrochen)
        }
    }
}
