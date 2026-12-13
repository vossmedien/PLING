import Foundation

extension PlingyKartenzug {
    /// Ein einfacher, ehrlicher Spieler: Er liest die Absicht, blockt nur, was sonst durchkäme, legt Gift früh,
    /// spielt „Ziehen“ zuerst und „Doppel“ vor dem stärksten Schlag. Nach dem Kampf nimmt er die nützlichste Karte.
    public nonisolated enum Bot {
        /// Die Handkarte, die er als Nächstes spielt; nil beendet den Zug.
        public static func karte(_ k: PlingyKartenzug) -> Int? {
            guard k.phase == .zug else { return nil }
            let spielbar = k.handkarten.indices.filter { k.kannSpielen($0) }
            func erste(_ art: Karte) -> Int? { spielbar.first { k.handkarten[$0] == art } }
            // Liegt nur noch „Ziehen“ im Stapel, zöge er die Gratiskarte endlos nach.
            if let index = erste(.ziehen), (k.stapel + k.ablage).contains(where: { $0 != .ziehen }) { return index }
            let drohend = max(0, k.absichtSchaden - k.heldBlock)
            // Tödlich: erst schlagen, wenn ein Schlag reicht.
            if let index = erste(.schlag), k.gegnerLeben <= k.wert(.schlag) + k.gegnerBlock { return index }
            if drohend > 0, k.heldLeben - drohend <= 8 || drohend >= 7 {
                if let index = erste(.konter) ?? erste(.block) { return index }
            }
            if let index = erste(.gift), k.zug < Self.letzterZug, drohend == 0 || k.energieRest >= 3 { return index }
            if !k.doppelt, k.energieRest >= 2, let index = erste(.doppel),
               k.handkarten.contains(where: { $0 == .schlag || $0 == .gift }) { return index }
            if let index = erste(.schlag) { return index }
            if let index = erste(.gift) { return index }
            if drohend > 0, let index = erste(.konter) ?? erste(.block) { return index }
            return nil
        }

        static let letzterZug = PlingyKartenzug.zuege
        static let rang: [Karte] = [.doppel, .gift, .schlag, .ziehen, .konter, .block]

        /// Die Karte des Angebots, die er nimmt.
        public static func wahl(_ k: PlingyKartenzug) -> Int {
            k.angebot.indices.min { (rang.firstIndex(of: k.angebot[$0]) ?? 9) < (rang.firstIndex(of: k.angebot[$1]) ?? 9) }
                ?? 0
        }

        /// Bei vollem Deck: die schwächste Deckkarte, wenn die neue besser ist; sonst nil (auslassen).
        public static func tausch(_ k: PlingyKartenzug) -> Int? {
            guard let neu = k.gewaehlt else { return nil }
            let wert = { (karte: Karte) in rang.firstIndex(of: karte) ?? 9 }
            guard let schwaechste = k.deck.indices.max(by: { wert(k.deck[$0]) < wert(k.deck[$1]) }),
                  wert(k.deck[schwaechste]) > wert(neu) else { return nil }
            return schwaechste
        }
    }

    /// Wie viel eine Karte jetzt bewirkt (mit „Doppel“).
    func wert(_ karte: Karte) -> Int { karte.wert * (doppelt ? 2 : 1) }
}

// MARK: - Wörter

public nonisolated enum PlingyKartenzugText {
    public static let schluessel: [String] = [
        "plingy.modus.kartenzug",
        "plingy.ziel.kartenzug",
        "plingy.kartenzug.zug",
        "plingy.kartenzug.energie",
        "plingy.kartenzug.zug.beenden",
        "plingy.kartenzug.regel",
        "plingy.kartenzug.zeit",
        "plingy.kartenzug.niederlage",
        "plingy.kartenzug.wahl",
        "plingy.kartenzug.tausch",
        "plingy.kartenzug.auslassen",
        "plingy.kartenzug.deck",
        "plingy.kartenzug.held",
        "plingy.kartenzug.block",
        "plingy.kartenzug.gift",
        "plingy.kartenzug.ueberspringen",
        "plingy.kartenzug.absicht.angriff",
        "plingy.kartenzug.absicht.doppelangriff",
        "plingy.kartenzug.absicht.block",
        "plingy.kartenzug.absicht.aufladen",
    ] + PlingyKartenzug.Karte.allCases.flatMap {
        ["plingy.kartenzug.karte.\($0.rawValue)", "plingy.kartenzug.karte.\($0.rawValue).wirkung"]
    } + PlingyKartenzug.Regel.allCases.map { "plingy.kartenzug.regel.\($0.rawValue)" }

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }

    /// Die Absicht als kurzer Text über dem Gegner („ANGRIFF 6“).
    public static func absicht(_ absicht: PlingyKartenzug.Absicht, aufgeladen: Int = 0) -> String {
        switch absicht {
        case .angriff(let n): format("plingy.kartenzug.absicht.angriff", "\(n + aufgeladen)")
        case .doppelangriff(let n): format("plingy.kartenzug.absicht.doppelangriff", "\(n + aufgeladen)")
        case .block(let n): format("plingy.kartenzug.absicht.block", "\(n)")
        case .aufladen(let n): format("plingy.kartenzug.absicht.aufladen", "\(n)")
        }
    }
}
