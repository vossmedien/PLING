import Foundation

// MARK: - Die Karten aus Konzept C.5

/// Jede der sechs neuen Karten trägt genau ein Schlüsselwort. Es steht als Symbol und als ein Wort auf der Karte.
extension PlingyDuell {
    public nonisolated enum Schluesselwort: String, Sendable, Codable, Equatable, CaseIterable {
        case deckung, sofort, nachhall, aura, aktion

        /// Das Wort auf der Karte (E.5: DECKUNG, SOFORT, NACHHALL, AURA, AKTION).
        public var wort: String { PlingyDuellText.wert("plingy.duell.wort." + rawValue) }

        /// Das Symbol über dem Wort, 5 × 3 Zellen: Schild, Blitz, Karte, Pfeil nach oben, großer Blitz.
        public var muster: [String] {
            switch self {
            case .deckung: ["AAAAA", "AAAAA", ".AAA."]
            case .sofort: ["..AAA", "AAA..", "..AAA"]
            case .nachhall: ["AAAAA", "A...A", "AAAAA"]
            case .aura: ["..A..", ".AAA.", "A.A.A"]
            case .aktion: ["A.A.A", "AAAAA", "A.A.A"]
            }
        }
    }
}

extension PlingyDuell.Kartenart {
    /// Die zwölf klassischen Karten: Startdeck und Deck der Maschine bleiben daraus (E.2 R6). Die sechs neuen
    /// Karten kommen nur über die Belohnung ins Spielerdeck.
    public static let klassische: [PlingyDuell.Kartenart] = [
        .funke, .splitter, .schild, .puls, .schwarm, .stoerung, .waechter, .klinge, .bollwerk, .spiegel, .titan, .kern,
    ]

    public var istKlassisch: Bool { Self.klassische.contains(self) }

    /// Das Schlüsselwort aus C.5; die klassischen Karten tragen keines.
    public var schluesselwort: PlingyDuell.Schluesselwort? {
        switch self {
        case .wall: .deckung
        case .zuender, .loetkolben: .sofort
        case .relais: .nachhall
        case .verstaerker: .aura
        case .ueberspannung: .aktion
        default: nil
        }
    }

    /// Ab welcher Duellstufe die Karte in der Belohnung erscheint (C.5, Spalte „ab Stufe“).
    public var abStufe: Int { self == .verstaerker || self == .ueberspannung ? 3 : 1 }
}

extension PlingyDuell {
    // MARK: AURA

    /// +1 Angriff für die anderen Karten einer Seite, solange dort ein Verstärker liegt (C.5).
    public func auraBonus(_ seite: Seite) -> Int {
        feld(seite).contains { $0.art == .verstaerker } ? 1 : 0
    }

    /// Der Angriff, mit dem `karte` tatsächlich zuschlägt: ihr Grundwert, die AURA der eigenen Seite und in der
    /// zweiten Phase des Nullsenders +1 für alle seine Karten.
    public func angriff(_ karte: Karte, von seite: Seite) -> Int {
        var wert = karte.angriff
        if karte.art != .verstaerker { wert += auraBonus(seite) }
        if seite == .ki, kiPhase2 { wert += 1 }
        return wert
    }

    // MARK: DECKUNG

    /// Die Karte einer Seite, die zuerst angegriffen werden muss (DECKUNG, C.5), oder nil.
    public func deckung(_ seite: Seite) -> Int? {
        feld(seite).firstIndex { $0.art == .wall }
    }

    /// True, wenn ein Angriff auf dieses Ziel erlaubt ist: vor einer Karte mit DECKUNG nur auf diese.
    public func zielErlaubt(_ ziel: Angriffsziel, gegen seite: Seite = .ki) -> Bool {
        guard let deckend = deckung(seite) else { return true }
        if case let .karte(index) = ziel { return index == deckend }
        return false
    }

    // MARK: SOFORT, NACHHALL

    /// Was beim Ausspielen sofort geschieht (SOFORT): Der Zünder trifft den gegnerischen Helden, der Lötkolben heilt
    /// den eigenen. Für beide Seiten; die Maschine führt nur klassische Karten.
    mutating func nachDemAusspielen(_ karte: Karte, seite: Seite) {
        switch karte.art {
        case .zuender: treffe(.held, schaden: 1, seite: seite == .spieler ? .ki : .spieler)
        case .loetkolben: heile(seite, um: 3)
        default: break
        }
    }

    /// Der Lötkolben heilt höchstens bis zum Startleben des Helden.
    mutating func heile(_ seite: Seite, um menge: Int) {
        let grenze = seite == .spieler ? Self.heldLebenSpieler : Self.startLeben(gegner: gegner, stufe: stufe)
        switch seite {
        case .spieler: spielerLeben = min(grenze, spielerLeben + max(0, menge))
        case .ki: kiLeben = min(grenze, kiLeben + max(0, menge))
        }
    }

    /// NACHHALL: eine zerstörte Relais zieht eine Karte. Wird aufgerufen, wo eine Karte das Feld verlässt.
    mutating func nachhall(_ karte: Karte, seite: Seite) {
        guard karte.art == .relais else { return }
        _ = ziehe(seite)
    }

    /// Eine Karte verlässt das Feld, weil sie gefallen ist: ihr NACHHALL wirkt noch.
    mutating func karteFaellt(_ karte: Karte, seite: Seite) {
        nachhall(karte, seite: seite)
    }

    // MARK: AKTION

    /// Der Schaden einer AKTION (Überspannung, C.5).
    public static let aktionsSchaden = 3

    /// Das Ziel einer AKTION ohne Angabe: die teuerste gegnerische Karte, die der Schaden tötet, sonst der Held.
    public var aktionZielVorschlag: Angriffsziel {
        let toetbar = kiFeld.indices.filter { Self.aktionsSchaden >= kiFeld[$0].wirksamesLeben }
        guard let ziel = toetbar.max(by: { kiFeld[$0].art.kosten < kiFeld[$1].art.kosten }) else { return .held }
        return .karte(ziel)
    }

    /// Wählt eine AKTION-Karte in der Hand für einen Angriff aus; sie kostet noch nichts, bis das Ziel getippt ist.
    /// Ein zweiter Aufruf auf derselben Karte nimmt die Wahl zurück.
    @discardableResult
    public mutating func aktionWaehlen(_ index: Int) -> Bool {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty, spielerHand.indices.contains(index),
              spielerHand[index].art == .ueberspannung, spielerHand[index].kosten <= spielerEnergie else {
            aktion = nil
            return false
        }
        aktion = aktion == index ? nil : index
        return aktion != nil
    }

    /// Führt die gewählte AKTION auf `ziel` aus.
    @discardableResult
    public mutating func aktionAusfuehren(_ ziel: Angriffsziel) -> Bool {
        guard let index = aktion else { return false }
        return aktionAusfuehren(index, ziel: ziel)
    }

    /// Überspannung: 3 Schaden auf eine gegnerische Karte oder den Helden; die Karte bleibt nicht liegen.
    @discardableResult
    mutating func aktionAusfuehren(_ index: Int, ziel: Angriffsziel) -> Bool {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty, spielerHand.indices.contains(index),
              spielerHand[index].art == .ueberspannung, spielerHand[index].kosten <= spielerEnergie,
              zielErlaubt(ziel) else { return false }
        if case let .karte(zielIndex) = ziel, !kiFeld.indices.contains(zielIndex) { return false }
        spielerEnergie -= spielerHand[index].kosten
        spielerHand.remove(at: index)
        aktion = nil
        treffe(ziel, schaden: Self.aktionsSchaden, seite: .ki)
        if kiLeben <= 0 { siege() }
        return true
    }
}
