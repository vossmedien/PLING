import Foundation

/// A simple, honest player: it takes a lethal turn when it sees one and otherwise plays the best card it can afford.
/// It exists so „level 1 is easy, level 20 is still winnable“ can be proven instead of claimed.
public nonisolated enum PlingyDuellBot {
    public static func deck(aus angebot: [PlingyDuell.Kartenart]) -> [PlingyDuell.Kartenart] {
        PlingyDuell.empfohlenesDeck(aus: angebot)
    }

    /// Plays one complete player turn: lethal first, otherwise the best value, then ends the turn.
    public static func zug(_ spiel: inout PlingyDuell) {
        guard spiel.phase == .laeuft, spiel.amZug == .spieler, !spiel.spieltAb else { return }
        if let auswahl = spiel.toedlicheAuswahl(fuer: .spieler) {
            spiel.aufHeldZielen()
            for index in auswahl.sorted(by: >) { _ = spiel.spielen(index) }
        } else {
            while let index = besteKarte(spiel) { _ = spiel.spielen(index) }
        }
        handAngriffe(&spiel)
        if spiel.phase == .laeuft { spiel.zugBeenden() }
    }

    /// Every field card attacks by hand, with the rule of the automatic attack: the most valuable killable enemy
    /// card, otherwise the hero (always the hero while `zielHeld`).
    public static func handAngriffe(_ spiel: inout PlingyDuell) {
        var index = 0
        while index < spiel.feld(.spieler).count, spiel.phase == .laeuft {
            guard let ziel = naechstesZiel(spiel, angreifer: index) else { index += 1; continue }
            _ = spiel.angreifen(index, ziel: ziel)
            index += 1
        }
    }

    /// The target the automatic attack would pick for the player's card at `angreifer`.
    public static func naechstesZiel(_ spiel: PlingyDuell, angreifer: Int) -> PlingyDuell.Angriffsziel? {
        guard spiel.kannAngreifen(angreifer) else { return nil }
        // Vor einer Karte mit DECKUNG geht jeder Angriff auf diese.
        if let deckend = spiel.deckung(.ki) { return .karte(deckend) }
        let karte = spiel.feld(.spieler)[angreifer]
        let gegner = spiel.feld(.ki)
        guard !spiel.zielHeld, !gegner.isEmpty else { return .held }
        let kraft = spiel.angriff(karte, von: .spieler)
        // Nur ein lohnender Abtausch: Was ein Angriff über das Leben der Zielkarte hinaus trifft, fehlt am Helden.
        // Der Bot nimmt eine Karte deshalb nur, wenn ihre Kosten mindestens die halbe Wucht des Angriffs wert sind.
        let toetbar = gegner.indices.filter { kraft >= gegner[$0].wirksamesLeben }
        let lohnend = toetbar.filter { gegner[$0].art.kosten * 2 >= max(1, kraft) }
        guard let ziel = lohnend.max(by: { gegner[$0].art.kosten < gegner[$1].art.kosten }) else { return .held }
        return .karte(ziel)
    }

    /// Plays a whole duel and returns the finished game (won duels stop at the card choice). `gegner` forces the
    /// opponent; without it the seed decides (C.5).
    public static func spiele(saat: UInt64, stufe: Int, deck: [PlingyDuell.Kartenart]? = nil, boss: Bool = false,
                              gegner: PlingyDuell.Gegner? = nil) -> PlingyDuell {
        var spiel = PlingyDuell(saat: saat, stufe: stufe, boss: boss)
        if let gegner {
            spiel.gegner = gegner
            spiel.kiLeben = PlingyDuell.startLeben(gegner: gegner, stufe: stufe)
        }
        _ = spiel.starten(mit: deck ?? spiel.empfohlenesDeck)
        var zuege = 0
        while spiel.phase == .laeuft, zuege < 100 {
            zug(&spiel)
            zuege += 1
        }
        return spiel
    }

    /// How many of these seeds the strategy wins at that level (with `boss` against the Nullsender).
    public static func siege(stufe: Int, saaten: [UInt64], boss: Bool = false) -> Int {
        saaten.filter { spiele(saat: $0, stufe: stufe, boss: boss).ergebnis == .sieg }.count
    }

    /// The card the bot would play next (value first), or nil when nothing fits or the field is full. An AKTION
    /// card (C.5) needs no room on the field.
    public static func besteKarte(_ spiel: PlingyDuell) -> Int? {
        guard !spiel.spieltAb else { return nil }
        let platz = spiel.feld(.spieler).count < spiel.platzGrenze(.spieler)
        let hand = spiel.hand(.spieler)
        let gegner = spiel.feld(.ki)
        let bezahlbar = hand.indices.filter {
            hand[$0].kosten <= spiel.energie(.spieler) && (platz || hand[$0].art == .ueberspannung)
        }
        guard !bezahlbar.isEmpty else { return nil }
        return bezahlbar.max { wert(hand[$0], gegen: gegner) < wert(hand[$1], gegen: gegner) }
    }

    private static func wert(_ karte: PlingyDuell.Karte, gegen gegner: [PlingyDuell.Karte]) -> Int {
        // Die AKTION macht 3 Schaden und bleibt nicht liegen: eine Karte, die das tötet, ist ihr bester Fall.
        if karte.art == .ueberspannung {
            return gegner.contains { PlingyDuell.aktionsSchaden >= $0.wirksamesLeben } ? 9 : 4
        }
        var wert = karte.angriff * 3 + karte.leben + karte.ruestung - karte.kosten
        if gegner.contains(where: { karte.angriff >= $0.wirksamesLeben }) { wert += 8 }
        return wert
    }
}
