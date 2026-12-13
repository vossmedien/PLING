import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let duellVarianten: [PlingyLabor] = [
        PlingyLabor("duell") { v in
            v.laborModus(.duell)
            _ = v.lauf.duellStarten()
            for _ in 0 ..< 3 { v.lauf.duellBotZug() }
            // The still shows the table at rest: the goal banner, flashes and numbers have faded, as in play.
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        // The enemy's turn while it is shown step by step (R3): band in magenta, „WAIT“, the hint to skip.
        PlingyLabor("duell-gegnerzug") { v in
            v.laborModus(.duell)
            for _ in 0 ..< 2 { v.lauf.duellBotZug() }
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
            v.lauf.duellZugBeenden()
            for _ in 0 ..< 60 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        // The rule card as it opens on the very first duel of a device (E.3).
        PlingyLabor("duell-regeln") { v in
            v.laborModus(.duell)
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
            _ = v.lauf.duellEinfuehrungStarten()
        },
        // Step 1 of the guided first turn (E.4): only the card of cost 1 and the energy are lit.
        PlingyLabor("duell-fuehrung") { v in
            v.laborModus(.duell)
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
            _ = v.lauf.duellEinfuehrungStarten()
            v.lauf.duellRegelkarte(false)
        },
        // Step 3 of the guidance: the card from turn 1 is ready and lit, the rest of the table waits.
        PlingyLabor("duell-fuehrung-angriff") { v in
            v.laborModus(.duell)
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
            _ = v.lauf.duellEinfuehrungStarten()
            v.lauf.duellRegelkarte(false)
            if let karte = v.lauf.duell?.fuehrungsKarte { _ = v.lauf.duellKarteSpielen(karte) }
            v.lauf.duellZugBeenden()
            v.lauf.duellAbspielenUeberspringen()
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        // Die sechs Karten aus C.5 im Spiel: ihr Schlüsselwort steht als Wort und Symbol auf der Karte (D2).
        PlingyLabor("duell-neuekarten") { v in
            v.laborModus(.duell)
            v.lauf.laborDuell(deck: [.wall, .zuender, .loetkolben, .relais, .verstaerker, .ueberspannung,
                                    .funke, .klinge])
            for _ in 0 ..< 4 { v.lauf.duellBotZug() }
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        // Das Bossduell der dritten Runde: Der Nullsender, Sperrplatz und die Marke bei der Hälfte (C.5).
        PlingyLabor("duell-boss") { v in
            v.laborModus(.duell)
            v.lauf.laborDuell(deck: PlingyDuell.Kartenart.klassische, runde: 3)
            for _ in 0 ..< 2 { v.lauf.duellBotZug() }
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
        },
    ]
}

// MARK: HUD, Eingabe

extension PlingySpielView {
    var duellZielLeiste: some View { zielBalken }

    /// The duel is played with its own targets and buttons (PlingyDuellBedienung.swift). A tap on the field only
    /// skips the enemy's turn while it is shown (R3) and closes the last step of the guidance.
    var duellNimmtTipp: Bool {
        guard let d = lauf.duell else { return false }
        return d.spieltAb || d.fuehrung == .lebenSinkt
    }
}

// MARK: Bild

extension PlingyModusBild {
    /// Duell: der Tisch mit der Stille oben, beiden Feldern und Plingy samt Energie unten, zwischen HUD-Zone
    /// (Knopfspalte bis y ≈ 50) und der Bedienung am unteren Rand. Während ein Zugende abgespielt wird, zeigt er
    /// dessen aktuellen Schritt (`PlingyDuell.anzeige`).
    func duell(_ duell: PlingyDuell, deckung: CGFloat) {
        let fuehrung = duell.spieltAb || duell.regelkarte ? nil : duell.fuehrung
        pixel(deckung).duell(duell.anzeige, fuehrung: fuehrung, abspielend: duell.spieltAb)
    }
}

extension PlingyModusPixel {
    // MARK: Duell

    func duell(_ d: PlingyDuell, fuehrung: PlingyDuell.Fuehrung?, abspielend: Bool = false) {
        // The table: a dark plate with edges and a dashed middle line between the two fields.
        m.fuellen(3, 56, 94, 84.5, farben.flaeche, deckung: deckung * 0.45)
        m.fuellen(3, 56, 94, 0.5, farben.linie, deckung: deckung)
        m.fuellen(3, 140, 94, 0.5, farben.linie, deckung: deckung)
        for x in stride(from: 6.0, to: 96, by: 6) {
            m.fuellen(x, 95.8, 3, 0.4, farben.linie, deckung: deckung * 0.8)
        }
        zugband(d)
        gegnerHeld(d)
        feldReihe(d, seite: .ki)
        feldReihe(d, seite: .spieler)
        if !abspielend { angriffsHinweise(d) }
        eigenerHeld(d)
        if let fuehrung { fuehrungsSchleier(d, schritt: fuehrung) }
    }

    /// „DU BIST DRAN · ZUG n“ in cyan, „DIE STILLE SPIELT“ in magenta while the enemy's turn is shown; while an
    /// attacker or an action is chosen, the band asks for the target.
    private func zugband(_ d: PlingyDuell) {
        guard d.phase == .laeuft else { return }
        let gegnerZug = d.amZug == .ki
        let waehlt = duellAuswahl != nil || d.aktion != nil
        let farbe = gegnerZug || waehlt ? farben.magenta : farben.cyan
        let text: String
        if gegnerZug {
            text = PlingyDuellText.format("plingy.duell.band.gegner", d.gegner.name)
        } else if waehlt {
            text = PlingyDuellText.wert("plingy.duell.hinweis.ziel").uppercased()
        } else {
            text = PlingyDuellText.format("plingy.duell.band.spieler", "\(d.zug)")
        }
        m.fuellen(3, 50.6, 94, 5.2, farbe, deckung: deckung * 0.14)
        m.fuellen(3, 55.4, 94, 0.6, farbe, deckung: deckung)
        m.text(text, 50, 53, 2.3, farbe, deckung: deckung)
    }

    /// The enemy hero: portrait, name, heart and life as a number, the magenta bar, its hand as card backs. In the
    /// boss duel the bar carries the mark at half and the second phase is named.
    private func gegnerHeld(_ d: PlingyDuell) {
        let start = max(PlingyDuell.startLeben(gegner: d.gegner, stufe: d.stufe), d.heldLeben(.ki))
        let zelle: Double = d.gegner == .nullsender ? 0.95 : d.gegner == .schwarmgeist ? 1.15 : 1.3
        muster(PlingyMuster.gegner(d.gegner), 10.4, 62.4, zelle: zelle)
        let namensGroesse = d.gegner.name.count >= 12 ? 1.7 : 2.3
        m.text(d.gegner.name, 37, 59.6, namensGroesse, farben.text, deckung: deckung)
        if d.gegner == .stille {
            m.text(PlingyDuellText.wert("plingy.duell.eigenschaft.funkstille"), 37, 62.4, 1.5, farben.sekundaer,
                   deckung: deckung)
        }
        symbol(PlingyMuster.duellHerz, 52, 59.6, farbe: farben.magenta)
        m.text("\(d.heldLeben(.ki))/\(start)", 60, 59.6, 2.3, farben.magenta, deckung: deckung)
        balken(20, 63.6, 50, anteil: Double(d.heldLeben(.ki)) / Double(max(1, start)), farbe: farben.magenta,
               hoehe: 2.2)
        if d.gegner == .nullsender {
            // Die Marke bei der Hälfte (C.5): links davon spielt er seine zweite Phase.
            m.fuellen(44.9, 63.4, 0.5, 2.6, farben.stahl, deckung: deckung)
            if d.kiPhase2 {
                m.text(PlingyDuellText.wert("plingy.duell.phase.zwei"), 74, 63.4, 1.6, farben.stahl, deckung: deckung)
            }
        }
        let rueckseiten = min(3, d.hand(.ki).count)
        for index in 0 ..< rueckseiten {
            let x = 76 + Double(index) * 3.4
            m.fuellen(x, 60, 2.6, 3.8, farben.linie, deckung: deckung)
            m.fuellen(x + 0.5, 60.5, 1.6, 2.8, farben.magenta, deckung: deckung * 0.5)
        }
        m.text("\(d.hand(.ki).count)", 89.5, 61.9, 2.3, farben.sekundaer, deckung: deckung)
        if d.siegMoeglich {
            let h = PlingyDuellLayout.kiHeld
            rahmen(h.x, h.y, h.breite, h.hoehe, farbe: farben.cyan, dicke: 0.6, deckung: 1)
        }
    }

    /// Plingy as the player's hero: name, heart and life, the cyan bar, and the energy as diamonds in a row of
    /// its own: filled = still there, outlined = spent this turn, faint = comes in later turns.
    private func eigenerHeld(_ d: PlingyDuell) {
        let start = max(PlingyDuell.heldLebenSpieler, d.heldLeben(.spieler))
        plingy(13, 130.5, zelle: 1.1)
        m.text(PlingyDuellText.wert("plingy.duell.spieler"), 28, 126.6, 2.3, farben.text, deckung: deckung)
        symbol(PlingyMuster.duellHerz, 52, 126.6, farbe: farben.cyan)
        m.text("\(d.heldLeben(.spieler))/\(start)", 60, 126.6, 2.3, farben.cyan, deckung: deckung)
        balken(20, 129.4, 50, anteil: Double(d.heldLeben(.spieler)) / Double(start), farbe: farben.cyan, hoehe: 2.2)
        let energie = d.energie(.spieler)
        let diesenZug = PlingyDuell.energieImZug(d.zug)
        m.text(PlingyDuellText.wert("plingy.duell.energie"), 29, 136, 2.0, farben.sekundaer, deckung: deckung)
        for index in 0 ..< PlingyDuell.maxEnergie {
            let x = 41 + Double(index) * 4.6
            if index < energie {
                symbol(PlingyMuster.duellRaute, x, 136, farbe: farben.cyan)
            } else {
                symbol(PlingyMuster.duellRauteLeer, x, 136, farbe: farben.cyan, deckung: index < diesenZug ? 1 : 0.3)
            }
        }
        m.text("\(energie)/\(diesenZug)", 80, 136, 2.3, farben.cyan, deckung: deckung)
    }

    /// The cards of one side, centred in up to five slots of 16 × 22 (`PlingyDuellLayout`, shared with the touch
    /// targets and the effect layer). Own cards that attacked or still wait are dimmed. While the Sperrplatz stands,
    /// the far slot of each side is a glitch cell instead of a card.
    private func feldReihe(_ d: PlingyDuell, seite: PlingyDuell.Seite) {
        let karten = d.feld(seite)
        for (index, karte) in karten.prefix(PlingyDuell.feldGrenze).enumerated() {
            let r = PlingyDuellLayout.karte(index, von: karten.count, seite: seite)
            let ruht = (seite == .spieler && karte.hatAngegriffen) || karte.wartet
            feldKarte(karte, x: r.x, y: r.y, seite: seite, angriff: d.angriff(karte, von: seite))
            if ruht { m.fuellen(r.x, r.y, r.breite, r.hoehe, farben.grund, deckung: deckung * 0.45) }
        }
        if d.sperrplatzRest > 0 {
            // The blocked slot sits at the free right end of the row, so no drawn card moves.
            sperrplatz(x: 86.5, y: seite == .ki ? PlingyDuellLayout.kiReihe : PlingyDuellLayout.spielerReihe)
        }
    }

    /// Der gesperrte Feldplatz: ein schmaler Rahmen mit Glitch-Zellen am freien Rand der Reihe (C.5).
    private func sperrplatz(x: Double, y: Double) {
        m.fuellen(x, y, 10, 22, farben.grund, deckung: deckung * 0.55)
        for zeile in 0 ..< 4 {
            for spalte in 0 ..< 2 where (zeile + spalte) % 2 == 0 {
                m.fuellen(x + 1.6 + Double(spalte) * 3.8, y + 3.4 + Double(zeile) * 4.2, 2.2, 1.8,
                          farben.magenta, deckung: deckung * 0.55)
            }
        }
        rahmen(x, y, 10, 22, farbe: farben.linie, dicke: 0.4, deckung: deckung)
    }

    /// Who can attack and whom, without pulsing: a ready card has a fixed cyan frame and a small arrow under it; the
    /// chosen one a strong frame, every valid target a magenta frame and an arrow from the attacker.
    private func angriffsHinweise(_ d: PlingyDuell) {
        guard d.phase == .laeuft, d.amZug == .spieler, !d.spieltAb else { return }
        let eigene = d.feld(.spieler)
        if let auswahl = duellAuswahl, d.kannAngreifen(auswahl) {
            let a = PlingyDuellLayout.karte(auswahl, von: eigene.count, seite: .spieler)
            rahmen(a.x - 1, a.y - 1, a.breite + 2, a.hoehe + 2, farbe: farben.cyan, dicke: 0.9, deckung: 1)
            var ziele: [(x: Double, y: Double, breite: Double, hoehe: Double)] =
                d.feld(.ki).indices.map { PlingyDuellLayout.karte($0, von: d.feld(.ki).count, seite: .ki) }
            let h = PlingyDuellLayout.kiHeld
            ziele.append((h.x, h.y, h.breite, h.hoehe))
            for z in ziele {
                rahmen(z.x - 0.6, z.y - 0.6, z.breite + 1.2, z.hoehe + 1.2, farbe: farben.magenta, dicke: 0.6,
                       deckung: 1)
                pfeil(von: (a.x + a.breite / 2, a.y), nach: (z.x + z.breite / 2, z.y + z.hoehe), deckung: 1)
            }
        } else {
            for index in eigene.indices where d.kannAngreifen(index) {
                let r = PlingyDuellLayout.karte(index, von: eigene.count, seite: .spieler)
                rahmen(r.x - 0.8, r.y - 0.8, r.breite + 1.6, r.hoehe + 1.6, farbe: farben.cyan, dicke: 0.6, deckung: 1)
                muster(PlingyMuster.duellPfeil, r.x + r.breite / 2, r.y - 2, zelle: 0.6, akzent: farben.cyan)
            }
        }
    }

    /// The guided first turn: everything but the meant element lies under a veil (concept E.4).
    private func fuehrungsSchleier(_ d: PlingyDuell, schritt: PlingyDuell.Fuehrung) {
        var loch: (x: Double, y: Double, breite: Double, hoehe: Double)?
        switch schritt {
        case .karteSpielen:
            loch = (20, 133, 77, 6)
        case .zugBeenden:
            loch = nil
        case .angreifen:
            if let auswahl = duellAuswahl, d.kannAngreifen(auswahl) {
                loch = PlingyDuellLayout.kiHeld
            } else if let bereit = d.feld(.spieler).indices.first(where: d.kannAngreifen) {
                let r = PlingyDuellLayout.karte(bereit, von: d.feld(.spieler).count, seite: .spieler)
                loch = (r.x - 1.5, r.y - 3, r.breite + 3, r.hoehe + 4.5)
            }
        case .lebenSinkt:
            loch = PlingyDuellLayout.kiHeld
        }
        let tisch = (x: 3.0, y: 50.6, breite: 94.0, hoehe: 90.0)
        let schleier = farben.grund
        guard let l = loch else {
            m.fuellen(tisch.x, tisch.y, tisch.breite, tisch.hoehe, schleier, deckung: deckung * 0.62)
            return
        }
        m.fuellen(tisch.x, tisch.y, tisch.breite, l.y - tisch.y, schleier, deckung: deckung * 0.62)
        m.fuellen(tisch.x, l.y + l.hoehe, tisch.breite, tisch.y + tisch.hoehe - l.y - l.hoehe, schleier,
                  deckung: deckung * 0.62)
        m.fuellen(tisch.x, l.y, l.x - tisch.x, l.hoehe, schleier, deckung: deckung * 0.62)
        m.fuellen(l.x + l.breite, l.y, tisch.x + tisch.breite - l.x - l.breite, l.hoehe, schleier,
                  deckung: deckung * 0.62)
        rahmen(l.x, l.y, l.breite, l.hoehe, farbe: farben.cyan, dicke: 0.7, deckung: 1)
    }

    private func rahmen(_ x: Double, _ y: Double, _ breite: Double, _ hoehe: Double, farbe: Color, dicke: Double,
                        deckung extra: CGFloat) {
        m.fuellen(x, y, breite, dicke, farbe, deckung: deckung * extra)
        m.fuellen(x, y + hoehe - dicke, breite, dicke, farbe, deckung: deckung * extra)
        m.fuellen(x, y, dicke, hoehe, farbe, deckung: deckung * extra)
        m.fuellen(x + breite - dicke, y, dicke, hoehe, farbe, deckung: deckung * extra)
    }

    /// A dotted pixel arrow with a small head, from the attacker up to a target.
    private func pfeil(von a: (Double, Double), nach b: (Double, Double), deckung extra: CGFloat) {
        let dx = b.0 - a.0, dy = b.1 - a.1
        let laenge = max(0.001, hypot(dx, dy))
        let schritte = Int(laenge / 2.2)
        // The dots run towards the target, so the direction reads even in a still frame.
        let lauf = ruhig ? 0 : (zeit * 3).truncatingRemainder(dividingBy: 1)
        for i in 0 ..< max(1, schritte) {
            let t = (Double(i) + lauf) / Double(max(1, schritte))
            guard t < 0.92 else { continue }
            m.fuellen(a.0 + dx * t - 0.4, a.1 + dy * t - 0.4, 0.8, 0.8, farben.magenta, deckung: deckung * extra)
        }
        let ux = dx / laenge, uy = dy / laenge
        for (seite, rueck) in [(1.0, 2.2), (-1.0, 2.2)] {
            let px = b.0 - ux * rueck - uy * seite * 1.4
            let py = b.1 - uy * rueck + ux * seite * 1.4
            m.fuellen(px - 0.5, py - 0.5, 1, 1, farben.magenta, deckung: deckung * extra)
        }
        m.fuellen(b.0 - 0.6, b.1 - 0.6, 1.2, 1.2, farben.magenta, deckung: deckung * extra)
    }

    /// A field card: name on top, its keyword (word and symbol) when it has one, its picture, sword + attack and
    /// heart + life at the bottom; armour as a shield with its number, only when the card has some.
    private func feldKarte(_ karte: PlingyDuell.Karte, x: Double, y: Double, seite: PlingyDuell.Seite,
                           angriff: Int) {
        let akzent = seite == .ki ? farben.magenta : farben.cyan
        m.fuellen(x, y, 16, 22, farben.flaeche, deckung: deckung)
        m.fuellen(x, y, 16, 1.0, akzent, deckung: deckung)
        m.fuellen(x, y + 21.4, 16, 0.6, farben.linie, deckung: deckung)
        m.fuellen(x, y, 0.4, 22, farben.linie, deckung: deckung)
        m.fuellen(x + 15.6, y, 0.4, 22, farben.linie, deckung: deckung)
        m.text(String(karte.art.name.uppercased().prefix(8)), x + 8, y + 3.2, 1.8, farben.text, deckung: deckung)
        if let wort = karte.art.schluesselwort {
            m.text(wort.wort.uppercased(), x + 8, y + 6.2, 1.1, farben.sekundaer, deckung: deckung)
            muster(wort.muster, x + 2.9, y + 10.6, zelle: 0.42, akzent: farben.sekundaer)
            muster(PlingyMuster.karte(karte.art), x + 9.4, y + 10.2, zelle: 1.0, akzent: akzent)
        } else {
            muster(PlingyMuster.karte(karte.art), x + 8, y + 10.2, zelle: 1.2, akzent: akzent)
        }
        if karte.ruestung > 0 {
            symbol(PlingyMuster.duellSchild, x + 13.2, y + 8.6, farbe: farben.stahl, zelle: 0.5)
            m.text("\(karte.ruestung)", x + 13.2, y + 12, 1.8, farben.stahl, deckung: deckung)
        }
        symbol(PlingyMuster.duellSchwert, x + 2.6, y + 18.4, farbe: farben.magenta, zelle: 0.5)
        m.text("\(angriff)", x + 5.6, y + 18.4, 2.6, farben.magenta, deckung: deckung)
        let verletzt = karte.leben < karte.art.leben
        symbol(PlingyMuster.duellHerz, x + 9.8, y + 18.4, farbe: verletzt ? farben.magenta : farben.text, zelle: 0.5)
        m.text("\(karte.leben)", x + 12.8, y + 18.4, 2.6, verletzt ? farben.magenta : farben.text, deckung: deckung)
    }

    /// One of the 5 × 5 symbols (sword, heart, shield, diamond), centred, in one colour.
    private func symbol(_ zeilen: [String], _ x: Double, _ y: Double, farbe: Color, zelle: Double = 0.62,
                        deckung extra: CGFloat = 1) {
        muster(zeilen, x, y, zelle: zelle, deckung: extra, akzent: farbe)
    }
}

extension PlingyMuster {
    static let stille = ["MMMMMMMMM", "MGGGGGGGM", "MGLLLLLGM", "MGGGGGGGM", "MMMMMMMMM", "MGGGGGGGM", "MMMMMMMMM"]

    /// Das Porträt des Gegners (C.5): Die Stille wie bisher, Das Rauschen mit Stahl-Rand, Der Schwarmgeist aus fünf
    /// kleinen Magenta-Gruppen, Der Nullsender 11 × 9 mit Krone.
    static func gegner(_ gegner: PlingyDuell.Gegner) -> [String] {
        switch gegner {
        case .stille:
            stille
        case .rauschen:
            ["MMMMMMMMM", "MSSSSSSSM", "MSMGMGMSM", "MSGGGGGSM", "MSMGMGMSM", "MSSSSSSSM", "MMMMMMMMM"]
        case .schwarmgeist:
            ["MM.MM.MMM", "MM.MM.MMM", ".........", ".MM...MM.", ".MM...MM.", ".........", "........."]
        case .nullsender:
            ["....M.M....", "...MMMMM...", "MMMMMMMMMMM", "MSSSSSSSSSM", "MSMMMMMMMSM", "MSMMMMMMMSM",
             "MSSSSSSSSSM", "MMMMMMMMMMM", "MM.MMMMM.MM"]
        }
    }

    // The duel's symbols, 5 × 5 cells in the accent colour (concept E.3): sword, heart, shield, diamond.
    static let duellSchwert = ["....A", "...A.", "A.A..", ".A...", "A.A.."]
    static let duellHerz = [".A.A.", "AAAAA", "AAAAA", ".AAA.", "..A.."]
    static let duellSchild = ["AAAAA", "AAAAA", "AAAAA", ".AAA.", "..A.."]
    static let duellRaute = ["..A..", ".AAA.", "AAAAA", ".AAA.", "..A.."]
    static let duellRauteLeer = ["..A..", ".A.A.", "A...A", ".A.A.", "..A.."]
    /// The small arrow under a ready card.
    static let duellPfeil = ["..A..", ".AAA.", "AAAAA"]

    /// The symbol of a card, 5 × 3 cells, in the side's accent with white and steel.
    static func karte(_ art: PlingyDuell.Kartenart) -> [String] {
        switch art {
        case .funke: ["..A..", ".AWA.", "..A.."]
        case .splitter: ["A...A", ".A.A.", "..W.."]
        case .schild: ["SSSSS", "S.W.S", ".SSS."]
        case .puls: ["A.A.A", "AWAWA", "A.A.A"]
        case .schwarm: ["A.A.A", ".A.A.", "A.A.A"]
        case .stoerung: ["AA.AA", ".W.W.", "AA.AA"]
        case .waechter: ["SSSSS", "SWSWS", "SSSSS"]
        case .klinge: ["....W", "..WW.", "AW..."]
        case .bollwerk: ["SSSSS", "SSSSS", "S.S.S"]
        case .spiegel: ["AW.WA", "A...A", "AW.WA"]
        case .titan: ["WWWWW", "W.W.W", "WWWWW"]
        case .kern: [".AAA.", "AWWWA", ".AAA."]
        case .wall: ["SSSSS", "S.A.S", "SSSSS"]
        case .zuender: ["..AA.", ".AA..", "AA..."]
        case .loetkolben: ["..W..", ".WWW.", "..W.."]
        case .relais: ["AAAAA", "A...A", "AAAAA"]
        case .verstaerker: ["..A..", ".AAA.", "A.A.A"]
        case .ueberspannung: ["A.A.A", "AWAWA", "A.A.A"]
        }
    }
}
