import Foundation

extension PlingyEffektSchicht {
    // MARK: Duell

    /// Every duel action gets an answer on the table: a played card lights up, a hit card flashes with its damage,
    /// a fallen card bursts, a hit hero shakes the table, a won duel celebrates.
    static func duell(vorher: PlingyDuell, nachher: PlingyDuell, effekte: inout PlingyEffekte,
                      zufall: inout PlingyZufall, ruhig: Bool) -> [PlingyEreignis] {
        var ereignisse: [PlingyEreignis] = []
        for seite in [PlingyDuell.Seite.spieler, .ki] {
            let alt = vorher.feld(seite)
            let neu = nachher.feld(seite)
            let neuNachID = Dictionary(neu.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
            let altIDs = Set(alt.map(\.id))
            for (index, karte) in neu.enumerated() where !altIDs.contains(karte.id) {
                let r = PlingyDuellLayout.karte(index, von: neu.count, seite: seite)
                effekte.trefferBlitz(x: r.x + r.breite / 2, y: r.y + r.hoehe / 2, breite: r.breite, hoehe: r.hoehe,
                                     magenta: seite == .ki)
                ereignisse.append(.schlaeger)
                // Eine Karte mit Schlüsselwort sagt es an (C.5): DECKUNG, SOFORT, NACHHALL, AURA, AKTION.
                if karte.art.schluesselwort != nil { ereignisse.append(.karteSchluesselwort) }
            }
            for (index, karte) in alt.enumerated() {
                if let neuIndex = neuNachID[karte.id] {
                    let jetzt = neu[neuIndex]
                    let schaden = karte.wirksamesLeben - jetzt.wirksamesLeben
                    guard schaden > 0 else { continue }
                    let r = PlingyDuellLayout.karte(neuIndex, von: neu.count, seite: seite)
                    effekte.trefferBlitz(x: r.x + r.breite / 2, y: r.y + r.hoehe / 2, breite: r.breite,
                                         hoehe: r.hoehe, magenta: true)
                    effekte.popup(x: r.x + r.breite / 2, y: r.y - 1, wert: schaden, text: "-\(schaden)")
                    ereignisse.append(.schlag)
                } else {
                    let r = PlingyDuellLayout.karte(index, von: alt.count, seite: seite)
                    effekte.trefferBlitz(x: r.x + r.breite / 2, y: r.y + r.hoehe / 2, breite: r.breite,
                                         hoehe: r.hoehe, magenta: true)
                    effekte.splitter(x: r.x + r.breite / 2, y: r.y + r.hoehe / 2, anzahl: 8, zufall: &zufall, gross: true)
                    ereignisse.append(.ziegelZerbricht)
                }
            }
        }
        let kiSchaden = vorher.heldLeben(.ki) - nachher.heldLeben(.ki)
        if kiSchaden > 0 {
            let h = PlingyDuellLayout.kiHeld
            effekte.trefferBlitz(x: h.x + h.breite / 2, y: h.y + h.hoehe / 2, breite: h.breite, hoehe: h.hoehe,
                                 magenta: true)
            effekte.popup(x: 74, y: h.y + 4, wert: kiSchaden, text: "-\(kiSchaden)")
            if !ruhig { effekte.wackle(staerke: 0.6); effekte.pause(0.04) }
            ereignisse.append(.bossTreffer)
        }
        let spielerSchaden = vorher.heldLeben(.spieler) - nachher.heldLeben(.spieler)
        if spielerSchaden > 0 {
            let h = PlingyDuellLayout.spielerHeld
            effekte.trefferBlitz(x: h.x + h.breite / 2, y: h.y + h.hoehe / 2, breite: h.breite, hoehe: h.hoehe,
                                 magenta: true)
            effekte.popup(x: 80, y: h.y + 4, wert: spielerSchaden, text: "-\(spielerSchaden)")
            if !ruhig { effekte.wackle(staerke: 1.0) }
            ereignisse.append(.schlag)
        }
        if vorher.ergebnis == .offen, nachher.ergebnis == .sieg {
            effekte.einblenden("plingy.einblendung.sieg", art: .belohnung, dauer: 1.8)
            effekte.regen(starten: 1.4)
            if !ruhig { effekte.pause(0.12) }
            ereignisse.append(.bossBesiegt)
        }
        // Der Nullsender kippt in seine zweite Phase: die Leiste bekommt ihre Marke, eine Einblendung sagt es an.
        if nachher.gegner == .nullsender, !vorher.kiPhase2, nachher.kiPhase2 {
            effekte.einblenden("plingy.duell.phase.zwei", art: .warnung, dauer: 1.4)
            if !ruhig { effekte.pause(0.08) }
            ereignisse.append(.bossPhase)
        }
        return einmal(ereignisse)
    }
}
