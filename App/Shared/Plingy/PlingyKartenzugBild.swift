import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    static let kartenzugVarianten: [PlingyLabor] = [
        /// Der erste Zug: Hand, Absicht über dem Gegner, die Regel des Gegners darunter.
        PlingyLabor("kartenzug") { v in
            v.laborModus(.kartenzug)
            for _ in 0 ..< 150 { v.lauf.schritt(dt: 1.0 / 60) }
        },
        /// Zweiter Zug nach einer gespielten Karte, Gift auf dem Gegner.
        PlingyLabor("kartenzugzug") { v in
            v.laborModus(.kartenzug)
            kartenzugBot(v, bisZug: 2)
            if let k = v.lauf.kartenzug, let karte = PlingyKartenzug.Bot.karte(k) { v.lauf.kartenzugSpielen(karte) }
        },
        /// Die Kartenwahl nach dem Kampf, mit dem Deck darunter.
        PlingyLabor("kartenzugwahl") { v in
            v.laborModus(.kartenzug)
            kartenzugBot(v, bisZug: nil)
        },
        /// Volles Deck (8 Karten): die gewählte Karte wartet auf ihren Tauschplatz.
        PlingyLabor("kartenzugtausch") { v in
            v.lauf = PlingyDurchlauf(saat: 20_261_103)
            v.lauf.setzeRuhig(v.ruhig)
            v.lauf.starten()
            v.lauf.laborKartenzugDeck([.schlag, .schlag, .schlag, .block, .block, .gift, .ziehen, .konter])
            kartenzugBot(v, bisZug: nil)
            v.lauf.kartenzugWaehlen(0)
        },
    ]

    /// Spielt mit dem Bot bis zum Zug `bisZug` oder (nil) bis zur Kartenwahl; dort klingen die Banner noch ab.
    @MainActor
    private static func kartenzugBot(_ v: PlingySpielView, bisZug: Int?) {
        for _ in 0 ..< 4_000 {
            guard v.lauf.modus == .kartenzug, v.lauf.zustand == .laeuft, let k = v.lauf.kartenzug else { return }
            if let ziel = bisZug, k.zug >= ziel, k.phase == .zug { return }
            if bisZug == nil, k.phase == .wahl {
                for _ in 0 ..< 180 { v.lauf.schritt(dt: 1.0 / 60) }
                return
            }
            PlingyRundeBot.schritt(&v.lauf)
        }
    }
}

// MARK: HUD, Eingabe

extension PlingySpielView {
    var kartenzugZielLeiste: some View { zielBalken }

    /// Ein Tipp ins Feld überspringt nur den Gegnerzug; gespielt wird über die Karten.
    var kartenzugNimmtTipp: Bool { lauf.kartenzug?.phase == .gegner }
}

// MARK: Bild

extension PlingyModusBild {
    func kartenzug(_ k: PlingyKartenzug, deckung: CGFloat) {
        pixel(deckung).kartenzug(k)
    }
}

extension PlingyModusPixel {
    // MARK: Kartenzug

    func kartenzug(_ k: PlingyKartenzug) {
        let gegner = PlingyKartenzug.Layout.gegner
        let held = PlingyKartenzug.Layout.held
        // The rule of this enemy, always readable below the HUD and clear of its buttons on both sides.
        let regel = PlingyKartenzugText.wert("plingy.kartenzug.regel.\(k.regel.rawValue)")
        m.fuellen(16, 35, 68, 8, farben.flaeche, deckung: deckung)
        m.fuellen(16, 35, 1.2, 8, farben.magenta, deckung: deckung)
        m.text(regel, 50.6, 39, min(3, 62 / (0.96 * Double(max(1, regel.count)))), farben.magenta, deckung: deckung)
        // The intent above the enemy; dimmed while it is being carried out.
        if let absicht = k.absicht {
            let text = PlingyKartenzugText.absicht(absicht, aufgeladen: absicht.istAngriff ? k.aufgeladen : 0)
            let farbe = absicht.istAngriff ? farben.magenta : farben.cyan
            let breite = Double(text.count) * 2.9 + 6
            m.fuellen(50 - breite / 2, 46, breite, 7, farbe, deckung: deckung * (k.phase == .gegner ? 0.5 : 1))
            m.text(text, 50, 49.5, 2.9, farben.aufAkzent, deckung: deckung)
        }
        let gegnerMuster = PlingyMuster.gegner(k.gegner)
        muster(gegnerMuster, gegner.x, gegner.y, zelle: 2.8, deckung: k.gewonnen ? 0.25 : 1, akzent: farben.magenta)
        balken(30, 86, 40, anteil: Double(k.gegnerLeben) / Double(max(1, k.gegnerMax)), farbe: farben.magenta, hoehe: 1.8)
        m.text("\(k.gegner.name) \(k.gegnerLeben)/\(k.gegnerMax)", 50, 91.5, 2.6, farben.text, deckung: deckung)
        var marken: [String] = []
        if k.gegnerBlock > 0 { marken.append(PlingyKartenzugText.format("plingy.kartenzug.block", "\(k.gegnerBlock)")) }
        if k.gift > 0 { marken.append(PlingyKartenzugText.format("plingy.kartenzug.gift", "\(k.gift)")) }
        if !marken.isEmpty { m.text(marken.joined(separator: " · "), 50, 97, 2.5, farben.cyan, deckung: deckung) }

        // The table: a calm line between the two sides.
        m.fuellen(8, 103, 84, 0.6, farben.linie, deckung: deckung * 0.7)
        plingy(held.x, held.y, zelle: 2.2)
        // After the fight the card choice below needs the room; the hero's numbers no longer matter then.
        guard k.phase == .zug || k.phase == .gegner else { return }
        if k.heldBlock > 0 {
            m.text(PlingyKartenzugText.format("plingy.kartenzug.block", "\(k.heldBlock)"), 76, held.y, 2.6, farben.cyan,
                   deckung: deckung)
        }
        balken(30, 130, 40, anteil: Double(max(0, k.heldLeben)) / Double(PlingyKartenzug.heldLeben),
               farbe: farben.cyan, hoehe: 1.8)
        m.text("\(PlingyKartenzugText.wert("plingy.kartenzug.held")) \(max(0, k.heldLeben))/\(PlingyKartenzug.heldLeben)",
               50, 135.5, 2.6, farben.text, deckung: deckung)
        let zug = PlingyKartenzugText.format("plingy.kartenzug.zug", "\(min(k.zug, PlingyKartenzug.zuege))",
                                             "\(PlingyKartenzug.zuege)")
        let energie = String(repeating: "◆", count: max(0, k.energieRest))
            + String(repeating: "◇", count: max(0, k.energieJeZug - k.energieRest))
        m.text("\(zug) · \(energie)", 50, 143, 2.8, farben.text, deckung: deckung)
        if k.doppelt { m.text("×2", 80, 143, 3, farben.magenta, deckung: deckung) }
    }
}

extension PlingyMuster {
    /// Die Kartenbilder des Duells, für die sechs Grundkarten wiederverwendet.
    static func kartenzug(_ karte: PlingyKartenzug.Karte) -> [String] {
        switch karte {
        case .schlag: Self.karte(.klinge)
        case .block: Self.karte(.schild)
        case .gift: Self.karte(.stoerung)
        case .ziehen: Self.karte(.relais)
        case .doppel: Self.karte(.verstaerker)
        case .konter: Self.karte(.spiegel)
        }
    }
}
