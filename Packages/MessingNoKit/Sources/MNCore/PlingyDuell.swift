import Foundation

/// Plingy „Duell“: a small card duel against the machine. Pure, seeded and Codable, so every rule is testable
/// without a screen and a running duel survives a relaunch.
///
/// Rules in one breath (concept E.2): energy fills up every turn and grows by one, to `min(turn, 7)`; what is not
/// spent is gone (R1). A card costs energy, enters the field and attacks from the next turn on, once per turn. An
/// empty draw pile is shuffled anew from the deck minus what is in hand and on the field (R2). Whoever brings the
/// enemy hero to zero wins. The machine's strength comes from `stufe` alone.
///
/// The player attacks by hand (`angreifen`): a ready card picks an enemy card or the enemy hero. Ready cards that
/// have not attacked by the end of the turn attack the enemy hero by themselves (R4, R5). The machine's attacks kill
/// the most valuable enemy card they can bring down, otherwise they hit the hero. A turn end is computed at once but
/// shown in steps (`zugSchritte`, R3).
public nonisolated struct PlingyDuell: Sendable, Equatable, Codable {
    // MARK: Rules

    public static let deckGroesse = 8
    /// The offer holds every known kind (E.2 R6): the eight recommended cards are chosen from it, the deck is its own.
    public static let angebotsGroesse = Kartenart.alle.count
    /// The deck never grows past the twelve kinds: a reward at the limit replaces a card instead of adding one.
    public static let deckGrenze = 12
    public static let heldLebenSpieler = 30
    /// Die Herzmarke (Konzept B.2): Fällt Plingys Heldenleben in einem Duell zum ersten Mal auf oder unter diesen
    /// Wert, kostet das ein Leben des Durchlaufs. Sie liegt einen Punkt unter dem Startleben: Der erste Angriff, der
    /// zum Helden durchbricht, kostet das Leben, auch in einem gewonnenen Duell (Bot, 96 Seeds: 0,15 auf Duellstufe 1
    /// und 0,42 auf Duellstufe 3; Soll 0,20 ± 0,15 und 0,60 ± 0,25).
    public static let herzMarke = heldLebenSpieler - 1
    /// Energy in turn n is `min(n, maxEnergie)` (R1): the dearest card (Kern, 7) is playable from turn 7 on.
    public static let maxEnergie = 7
    public static let feldGrenze = 5
    public static let handGrenze = 8
    /// Four cards to start and two per turn of one's own: with energy that fills up (R1) the hand never runs dry,
    /// so every turn has something to play and a duel lasts 5 to 7 turns (measured with `PlingyDuellBot`).
    public static let starthand = 4
    public static let ziehenJeZug = 2
    /// A duel that drags on ends after this many turns: the side with more hero life wins, a tie goes to the machine.
    public static let zugGrenze = 40
    public static let belohnungsGroesse = 3

    // MARK: Cards

    /// The twelve cards of the duel. Only cost, attack, life and optional armour — nothing else.
    public nonisolated enum Kartenart: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
        case funke, splitter, schild, puls, schwarm, stoerung, waechter, klinge, bollwerk, spiegel, titan, kern
        // Die sechs Karten aus Konzept C.5; sie kommen nur über die Belohnung ins Deck (E.2 R6).
        case wall, zuender, loetkolben, relais, verstaerker, ueberspannung

        public static var alle: [Kartenart] { allCases }

        public var kosten: Int {
            switch self {
            case .funke, .splitter, .zuender: 1
            case .schild, .puls, .schwarm, .wall, .loetkolben, .relais, .ueberspannung: 2
            case .stoerung, .waechter, .verstaerker: 3
            case .klinge, .bollwerk: 4
            case .spiegel: 5
            case .titan: 6
            case .kern: 7
            }
        }

        public var angriff: Int {
            switch self {
            case .funke: 1
            case .splitter: 2
            case .schild: 1
            case .puls: 3
            case .schwarm: 2
            case .stoerung: 4
            case .waechter: 2
            case .klinge: 5
            case .bollwerk: 3
            case .spiegel: 4
            case .titan: 6
            case .kern: 8
            case .wall, .ueberspannung: 0
            case .zuender, .relais, .verstaerker: 2
            case .loetkolben: 1
            }
        }

        public var leben: Int {
            switch self {
            case .funke, .splitter: 1
            case .puls, .stoerung: 2
            case .schwarm, .klinge: 3
            case .schild: 4
            case .waechter, .spiegel: 5
            case .bollwerk: 7
            case .titan: 8
            case .kern: 9
            case .zuender: 1
            case .relais: 2
            case .loetkolben, .verstaerker: 3
            case .wall: 5
            // Eine AKTION bleibt nie auf dem Feld; sie hat dort keine Werte.
            case .ueberspannung: 0
            }
        }

        /// Armour takes damage before life and is used up by it. Zero for most cards.
        public var ruestung: Int {
            switch self {
            case .schild, .spiegel: 1
            case .waechter, .bollwerk, .kern: 2
            default: 0
            }
        }

        /// Rough worth of a card: what it brings to the field for what it costs.
        public var wert: Int { angriff * 2 + leben + ruestung - kosten }

        public var name: String { PlingyDuellText.wert("plingy.duell.karte." + rawValue) }
    }

    /// One card in hand or on the field. Only its own life and armour change; cost and attack come from the kind.
    public nonisolated struct Karte: Sendable, Equatable, Codable, Identifiable {
        public var id: Int
        public var art: Kartenart
        public internal(set) var leben: Int
        public internal(set) var ruestung: Int
        /// True once this card attacked in the current turn of its side.
        public internal(set) var hatAngegriffen = false
        /// True from the turn it was played until the next turn of its side: a new card attacks only from then on.
        public internal(set) var wartet = false
        /// Das Rauschen: the card is protected in the turn it is played, +1 armour until its side's next turn.
        public internal(set) var schutz = false

        public init(id: Int, art: Kartenart) {
            self.id = id
            self.art = art
            self.leben = art.leben
            self.ruestung = art.ruestung
        }

        private enum CodingKeys: String, CodingKey { case id, art, leben, ruestung, hatAngegriffen, wartet, schutz }

        /// Cards saved before hand attacks or the waiting rule existed still load (they have not attacked, they are
        /// ready).
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            art = try c.decode(Kartenart.self, forKey: .art)
            leben = try c.decode(Int.self, forKey: .leben)
            ruestung = try c.decode(Int.self, forKey: .ruestung)
            hatAngegriffen = try c.decodeIfPresent(Bool.self, forKey: .hatAngegriffen) ?? false
            wartet = try c.decodeIfPresent(Bool.self, forKey: .wartet) ?? false
            schutz = try c.decodeIfPresent(Bool.self, forKey: .schutz) ?? false
        }

        /// Ready to attack: on the field since the last turn and not used in this one.
        public var bereit: Bool { !wartet && !hatAngegriffen }

        public var angriff: Int { art.angriff }
        public var kosten: Int { art.kosten }
        /// Life plus armour: what an attacker has to bring to kill this card in one hit.
        public var wirksamesLeben: Int { leben + ruestung }
        public var lebt: Bool { leben > 0 }

        /// Armour takes the damage first, the rest goes to life.
        public mutating func schaden(_ menge: Int) {
            var rest = max(0, menge)
            let abgefangen = min(ruestung, rest)
            ruestung -= abgefangen
            rest -= abgefangen
            leben -= rest
        }
    }

    // MARK: Sides and phases

    public nonisolated enum Seite: String, Sendable, Codable, Equatable {
        case spieler, ki
    }

    public nonisolated enum Phase: String, Sendable, Codable, Equatable {
        /// The offer stands, the deck has not been chosen yet.
        case deckwahl
        case laeuft
        /// The duel is won; one of three cards may still go into the deck.
        case belohnung
        case vorbei
    }

    public nonisolated enum Ergebnis: String, Sendable, Codable, Equatable {
        case offen, sieg, niederlage
    }

    // MARK: State

    public internal(set) var phase: Phase = .deckwahl
    public internal(set) var ergebnis: Ergebnis = .offen
    public internal(set) var stufe: Int
    public internal(set) var zug = 1
    public internal(set) var amZug: Seite = .spieler
    public internal(set) var spielerLeben = heldLebenSpieler
    public internal(set) var kiLeben: Int
    public internal(set) var spielerEnergie = 0
    public internal(set) var kiEnergie = 0
    /// Der Gegner dieses Duells (Konzept C.5): Die Stille, Das Rauschen, Der Schwarmgeist oder im Bossduell Der
    /// Nullsender. Der Seed und die Stufe legen ihn fest.
    public internal(set) var gegner: Gegner = .stille
    /// Bossduell: jede dritte Runde des Durchlaufs tritt der Nullsender an, mit Sperrplatz und fetterer Belohnung.
    public internal(set) var boss = false
    /// Sperrplatz (C.5): so viele Züge lang ist je Seite ein Feldplatz gesperrt; nur im Bossduell.
    public internal(set) var sperrplatzRest = 0
    /// Das Schild der Runde (Konzept D.2): es fängt den ersten Treffer auf den eigenen Helden ab.
    public internal(set) var heldSchild: Bool?
    /// Das Heldenleben ist in diesem Duell auf oder unter die Herzmarke gefallen.
    public internal(set) var herzGetroffen: Bool?
    /// Der Durchlauf hat das Leben für die Herzmarke abgezogen.
    var herzAbgerechnet: Bool?
    /// The twelve cards the player chooses from, in seeded order.
    public internal(set) var angebot: [Kartenart]
    public internal(set) var spielerDeck: [Kartenart] = []
    public internal(set) var kiDeck: [Kartenart] = []
    public internal(set) var spielerNachziehstapel: [Kartenart] = []
    public internal(set) var kiNachziehstapel: [Kartenart] = []
    public internal(set) var spielerHand: [Karte] = []
    public internal(set) var kiHand: [Karte] = []
    public internal(set) var spielerFeld: [Karte] = []
    public internal(set) var kiFeld: [Karte] = []
    /// Stars travel with the run: one per won duel.
    public internal(set) var sterne = 0
    /// The three cards offered after a win; empty until then.
    public internal(set) var belohnung: [Kartenart] = []
    /// True while the side whose turn it is sends every attack at the enemy hero.
    public internal(set) var zielHeld = false
    public let saat: UInt64

    var naechsteID = 1
    var zufallszaehler: UInt64 = 0

    // MARK: Presentation (not saved)

    /// The steps of the last turn end still to be shown, oldest first (R3). The duel itself is already at the end
    /// of the turn; the view shows `anzeige`. Not saved: after a relaunch the table simply shows the result.
    public internal(set) var abspiel: [PlingyDuell] = []
    /// Time since the current step of `abspiel` came on screen.
    var abspielZeit = 0.0
    /// The guided first turn (concept E.4), nil when it is not running.
    public internal(set) var fuehrung: Fuehrung?
    var fuehrungZeit = 0.0
    /// The rule card (concept E.3) is open.
    public internal(set) var regelkarte = false
    /// Die gewählte AKTION-Karte in der Hand (C.5): sie wartet auf ihr Ziel, kostet noch keine Energie und wird nicht
    /// gespeichert. Nur die Bedienung des Spielers nutzt das; der Bot spielt sie sofort aus.
    public internal(set) var aktion: Int?

    private enum CodingKeys: String, CodingKey {
        case phase, ergebnis, stufe, zug, amZug, spielerLeben, kiLeben, spielerEnergie, kiEnergie, angebot,
             spielerDeck, kiDeck, spielerNachziehstapel, kiNachziehstapel, spielerHand, kiHand, spielerFeld, kiFeld,
             sterne, belohnung, zielHeld, saat, naechsteID, zufallszaehler, gegner, boss, sperrplatzRest, heldSchild,
             herzGetroffen, herzAbgerechnet
    }

    public init(saat: UInt64 = UInt64.random(in: 1 ... .max), stufe: Int = 1, boss: Bool = false) {
        self.saat = saat
        self.stufe = max(1, stufe)
        self.boss = boss
        self.gegner = Self.gegner(saat: saat, stufe: max(1, stufe), boss: boss)
        self.kiLeben = Self.startLeben(gegner: self.gegner, stufe: max(1, stufe))
        self.angebot = Self.mische(Kartenart.alle, saat: saat, zweck: 1)
        self.sperrplatzRest = boss ? Self.sperrplatzZuege : 0
    }

    /// Ein Stand aus einer älteren Fassung kennt weder Gegner noch Sperrplatz: Dann gilt Die Stille ohne Sperrplatz.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.decode(Phase.self, forKey: .phase)
        ergebnis = try c.decode(Ergebnis.self, forKey: .ergebnis)
        stufe = try c.decode(Int.self, forKey: .stufe)
        zug = try c.decode(Int.self, forKey: .zug)
        amZug = try c.decode(Seite.self, forKey: .amZug)
        spielerLeben = try c.decode(Int.self, forKey: .spielerLeben)
        kiLeben = try c.decode(Int.self, forKey: .kiLeben)
        spielerEnergie = try c.decode(Int.self, forKey: .spielerEnergie)
        kiEnergie = try c.decode(Int.self, forKey: .kiEnergie)
        gegner = try c.decodeIfPresent(Gegner.self, forKey: .gegner) ?? .stille
        boss = try c.decodeIfPresent(Bool.self, forKey: .boss) ?? false
        sperrplatzRest = try c.decodeIfPresent(Int.self, forKey: .sperrplatzRest) ?? 0
        heldSchild = try c.decodeIfPresent(Bool.self, forKey: .heldSchild)
        herzGetroffen = try c.decodeIfPresent(Bool.self, forKey: .herzGetroffen)
        herzAbgerechnet = try c.decodeIfPresent(Bool.self, forKey: .herzAbgerechnet)
        angebot = try c.decode([Kartenart].self, forKey: .angebot)
        spielerDeck = try c.decode([Kartenart].self, forKey: .spielerDeck)
        kiDeck = try c.decode([Kartenart].self, forKey: .kiDeck)
        spielerNachziehstapel = try c.decode([Kartenart].self, forKey: .spielerNachziehstapel)
        kiNachziehstapel = try c.decode([Kartenart].self, forKey: .kiNachziehstapel)
        spielerHand = try c.decode([Karte].self, forKey: .spielerHand)
        kiHand = try c.decode([Karte].self, forKey: .kiHand)
        spielerFeld = try c.decode([Karte].self, forKey: .spielerFeld)
        kiFeld = try c.decode([Karte].self, forKey: .kiFeld)
        sterne = try c.decode(Int.self, forKey: .sterne)
        belohnung = try c.decode([Kartenart].self, forKey: .belohnung)
        zielHeld = try c.decode(Bool.self, forKey: .zielHeld)
        saat = try c.decode(UInt64.self, forKey: .saat)
        naechsteID = try c.decode(Int.self, forKey: .naechsteID)
        zufallszaehler = try c.decode(UInt64.self, forKey: .zufallszaehler)
    }

    // MARK: Reading the state

    public var istVorbei: Bool { phase == .vorbei }

    public func hand(_ seite: Seite) -> [Karte] { seite == .spieler ? spielerHand : kiHand }

    public func feld(_ seite: Seite) -> [Karte] { seite == .spieler ? spielerFeld : kiFeld }

    public func energie(_ seite: Seite) -> Int { seite == .spieler ? spielerEnergie : kiEnergie }

    public func heldLeben(_ seite: Seite) -> Int { seite == .spieler ? spielerLeben : kiLeben }

    public func deck(_ seite: Seite) -> [Kartenart] { seite == .spieler ? spielerDeck : kiDeck }

    public var empfohlenesDeck: [Kartenart] { Self.empfohlenesDeck(aus: angebot) }

    // MARK: Run values

    /// What a duel hands back to the run: the carried deck and the stars collected so far.
    public nonisolated struct Durchlaufwerte: Sendable, Equatable, Codable {
        public var deck: [Kartenart]
        public var sterne: Int

        public init(deck: [Kartenart], sterne: Int) {
            self.deck = deck
            self.sterne = sterne
        }
    }

    public var durchlaufwerte: Durchlaufwerte { Durchlaufwerte(deck: spielerDeck, sterne: sterne) }

    // MARK: Starting

    /// Starts a duel with the given deck. In a run the deck is fixed (R6): the recommended eight, later grown by
    /// rewards; a carried deck may hold up to `deckGrenze` cards, a card twice, of any known kind.
    @discardableResult
    public mutating func starten(mit deck: [Kartenart], sterne: Int = 0) -> Bool {
        guard phase == .deckwahl, deck.count >= Self.deckGroesse, deck.count <= Self.deckGrenze else { return false }
        spielerDeck = deck
        kiDeck = Self.kiDeck(aus: angebot, stufe: stufe, saat: saat)
        spielerNachziehstapel = Self.mitEinstieg(Self.mische(deck, saat: saat, zweck: 2))
        kiNachziehstapel = Self.mische(kiDeck, saat: saat, zweck: 3)
        spielerHand = []
        kiHand = []
        spielerFeld = []
        kiFeld = []
        spielerLeben = Self.heldLebenSpieler
        kiLeben = Self.startLeben(gegner: gegner, stufe: stufe)
        spielerEnergie = 0
        kiEnergie = 0
        zug = 1
        amZug = .spieler
        zielHeld = false
        ergebnis = .offen
        self.sterne = max(0, sterne)
        belohnung = []
        phase = .laeuft
        for _ in 0 ..< Self.starthand { _ = ziehe(.spieler) }
        // Der Schwarmgeist beginnt mit zwei Karten auf dem Feld statt auf der Hand (C.5): Sein Startblatt ist um
        // diese zwei kleiner, damit er nicht mehr Karten als Die Stille hat.
        for _ in 0 ..< kiStarthand { _ = ziehe(.ki) }
        gegnerAufstellen()
        energieAuffuellen(.spieler)
        return true
    }

    /// Die Karten, die der Gegner vor seinem ersten Zug auf der Hand hat.
    var kiStarthand: Int {
        let grund = Self.stufenWerte(stufe: stufe).starthand
        return max(1, grund + (gegner == .schwarmgeist ? -2 : 0))
    }

    @discardableResult
    public mutating func starten(sterne: Int = 0) -> Bool {
        starten(mit: empfohlenesDeck, sterne: sterne)
    }

    // MARK: Player actions

    /// Plays the hand card at `index` if it is the player's turn, the field has room and the energy is there. The
    /// card waits on the field until the next turn before it can attack. An AKTION card (C.5) never lies on the
    /// field: it strikes at once, at `ziel` or, without one, at the most useful enemy target.
    @discardableResult
    public mutating func spielen(_ index: Int, ziel: Angriffsziel? = nil) -> Bool {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty, spielerHand.indices.contains(index)
        else { return false }
        let karte = spielerHand[index]
        guard karte.kosten <= spielerEnergie else { return false }
        if karte.art == .ueberspannung { return aktionAusfuehren(index, ziel: ziel ?? aktionZielVorschlag) }
        guard spielerFeld.count < platzGrenze(.spieler) else { return false }
        aktion = nil
        spielerEnergie -= karte.kosten
        var gespielt = spielerHand.remove(at: index)
        gespielt.wartet = true
        spielerFeld.append(gespielt)
        nachDemAusspielen(gespielt, seite: .spieler)
        if kiLeben <= 0 { siege() }
        return true
    }

    /// True if the hand card at `index` can be played now (energy and room); an AKTION needs no room on the field.
    public func kannSpielen(_ index: Int) -> Bool {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty, spielerHand.indices.contains(index),
              spielerHand[index].kosten <= spielerEnergie else { return false }
        return spielerHand[index].art == .ueberspannung || spielerFeld.count < platzGrenze(.spieler)
    }

    /// How many of the player's cards may still attack this turn: the count on the main button (R4).
    public var angriffsbereit: Int { spielerFeld.indices.filter(kannAngreifen).count }

    /// True when the ready cards bring the enemy hero to zero: the hint line says so and the hero is framed.
    public var siegMoeglich: Bool {
        guard phase == .laeuft, amZug == .spieler else { return false }
        let schaden = spielerFeld.indices.filter(kannAngreifen)
            .reduce(0) { $0 + angriff(spielerFeld[$1], von: .spieler) }
        return schaden > 0 && schaden >= kiLeben
    }

    /// The next step for the player, as a catalogue key for the hint line: one sentence, the most useful step.
    public var hinweisSchluessel: String? {
        guard phase == .laeuft, amZug == .spieler else { return nil }
        if aktion != nil { return "plingy.duell.hinweis.aktion" }
        if siegMoeglich { return "plingy.duell.hinweis.sieg" }
        if angriffsbereit > 0 { return "plingy.duell.hinweis.angreifen" }
        let platz = spielerFeld.count < platzGrenze(.spieler)
        if platz, spielerHand.indices.contains(where: kannSpielen) { return "plingy.duell.hinweis.spielen" }
        if platz, !spielerHand.isEmpty { return "plingy.duell.hinweis.energie" }
        return "plingy.duell.hinweis.ende"
    }

    /// What a hand attack aims at.
    public nonisolated enum Angriffsziel: Sendable, Equatable {
        case held
        case karte(Int)
    }

    /// True if the player's field card at `index` may still attack this turn: it came before this turn and has not
    /// attacked yet.
    public func kannAngreifen(_ index: Int) -> Bool {
        phase == .laeuft && amZug == .spieler && abspiel.isEmpty && spielerFeld.indices.contains(index)
            && spielerFeld[index].bereit
    }

    /// The player's field card at `index` attacks an enemy card or the enemy hero, once per turn. In front of a card
    /// with DECKUNG only that card may be attacked (C.5). Armour takes the damage first; a card brought to zero
    /// leaves the field; the enemy hero at zero ends the duel as a win.
    @discardableResult
    public mutating func angreifen(_ index: Int, ziel: Angriffsziel) -> Bool {
        guard kannAngreifen(index), zielErlaubt(ziel) else { return false }
        if case let .karte(zielIndex) = ziel, !kiFeld.indices.contains(zielIndex) { return false }
        let schaden = angriff(spielerFeld[index], von: .spieler)
        spielerFeld[index].hatAngegriffen = true
        treffe(ziel, schaden: schaden, seite: .ki)
        if kiLeben <= 0 { siege() }
        return true
    }

    /// Sends every attack of this turn at the enemy hero instead of at enemy cards.
    /// For the machine and `PlingyDuellBot`; the player picks targets by tapping (R5).
    public mutating func aufHeldZielen() {
        guard phase == .laeuft else { return }
        zielHeld = true
    }

    /// Takes one of the three cards offered after a win into the deck and closes the duel. A deck already at
    /// `deckGrenze` makes room: `ersetze` names the card that leaves, otherwise the weakest one does.
    @discardableResult
    public mutating func belohnungWaehlen(_ index: Int, ersetze: Int? = nil) -> Bool {
        guard phase == .belohnung, belohnung.indices.contains(index) else { return false }
        let karte = belohnung[index]
        if spielerDeck.count < Self.deckGrenze {
            spielerDeck.append(karte)
        } else if let ersetze, spielerDeck.indices.contains(ersetze) {
            spielerDeck[ersetze] = karte
        } else if let schwach = spielerDeck.indices.min(by: { spielerDeck[$0].wert < spielerDeck[$1].wert }) {
            spielerDeck[schwach] = karte
        }
        belohnung = []
        phase = .vorbei
        return true
    }
}

/// The duel's own words. They live in the mode's catalogue (`PlingyTexteDuell.xcstrings`), German and English, like
/// the rest of Plingy: no text only in code.
public nonisolated enum PlingyDuellText {
    public static let tabelle = PlingyText.tabelle(fuer: .duell)

    /// All keys the duel uses. The localisation test walks this list so a missing translation cannot slip through.
    public static let schluessel: [String] = [
        "plingy.duell.titel",
        "plingy.duell.untertitel",
        "plingy.duell.deckwahl",
        "plingy.duell.deck.bestaetigen",
        "plingy.duell.spieler",
        "plingy.duell.gegner",
        "plingy.duell.energie",
        "plingy.duell.energie.wert",
        "plingy.duell.held",
        "plingy.duell.held.wert",
        "plingy.duell.zug",
        "plingy.duell.zug.wert",
        "plingy.duell.zug.beenden",
        "plingy.duell.ziel.wert",
        "plingy.duell.ziel.held",
        "plingy.duell.gewaehlt",
        "plingy.duell.feld",
        "plingy.duell.hand",
        "plingy.duell.kosten",
        "plingy.duell.angriff",
        "plingy.duell.leben",
        "plingy.duell.ruestung",
        "plingy.duell.sieg",
        "plingy.duell.niederlage",
        "plingy.duell.hinweis.spielen",
        "plingy.duell.hinweis.angreifen",
        "plingy.duell.hinweis.ziel",
        "plingy.duell.hinweis.energie",
        "plingy.duell.hinweis.ende",
        "plingy.duell.belohnung",
        "plingy.duell.sterne",
        "plingy.duell.sterne.wert",
        "plingy.duell.karte.funke",
        "plingy.duell.karte.splitter",
        "plingy.duell.karte.schild",
        "plingy.duell.karte.puls",
        "plingy.duell.karte.schwarm",
        "plingy.duell.karte.stoerung",
        "plingy.duell.karte.waechter",
        "plingy.duell.karte.klinge",
        "plingy.duell.karte.bollwerk",
        "plingy.duell.karte.spiegel",
        "plingy.duell.karte.titan",
        "plingy.duell.karte.kern",
        "plingy.duell.karte.wall",
        "plingy.duell.karte.zuender",
        "plingy.duell.karte.loetkolben",
        "plingy.duell.karte.relais",
        "plingy.duell.karte.verstaerker",
        "plingy.duell.karte.ueberspannung",
        "plingy.duell.wort.deckung",
        "plingy.duell.wort.sofort",
        "plingy.duell.wort.nachhall",
        "plingy.duell.wort.aura",
        "plingy.duell.wort.aktion",
        "plingy.duell.gegner.stille",
        "plingy.duell.gegner.rauschen",
        "plingy.duell.gegner.schwarmgeist",
        "plingy.duell.gegner.nullsender",
        "plingy.duell.eigenschaft.funkstille",
        "plingy.duell.sperrplatz",
        "plingy.duell.phase.zwei",
        "plingy.duell.hinweis.aktion",
        "plingy.duell.karte.wartet",
        "plingy.duell.karte.bereit",
        "plingy.duell.karte.erledigt",
        "plingy.duell.handkarte.wert",
        "plingy.duell.handkarte.teuer",
        "plingy.duell.gegner.hand",
        "plingy.duell.band.spieler",
        "plingy.duell.band.gegner",
        "plingy.duell.knopf.angriffende",
        "plingy.duell.knopf.warten",
        "plingy.duell.hinweis.sieg",
        "plingy.duell.hinweis.ueberspringen",
        "plingy.duell.regel.titel",
        "plingy.duell.regel.1",
        "plingy.duell.regel.2",
        "plingy.duell.regel.3",
        "plingy.duell.regel.4",
        "plingy.duell.regel.los",
        "plingy.duell.regel.oeffnen",
        "plingy.duell.fuehrung.1",
        "plingy.duell.fuehrung.2",
        "plingy.duell.fuehrung.3",
        "plingy.duell.fuehrung.4",
        "plingy.duell.fuehrung.ueberspringen",
    ]

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }
}

extension PlingyDuell {
    /// Wirkzeiten und Gabenleiste dieses Modus im HUD (U5). Noch leer; die Inhalte kommen aus Bahn D.
    var hudInhalt: PlingyHUDInhalt { .leer }
}
