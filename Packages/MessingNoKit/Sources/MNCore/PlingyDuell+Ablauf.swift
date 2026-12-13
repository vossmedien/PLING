import Foundation

extension PlingyDuell {
    // MARK: Turn end in steps (R3)

    /// How long each step of a turn end stays on screen before the next one.
    public static let schrittDauer = 0.45

    /// Ends the player's turn: the ready cards attack the enemy hero, the machine takes its turn, then the next
    /// player turn begins. The result is there at once; `zugSchritte` gives the same turn as visible steps.
    public mutating func zugBeenden() {
        var ohneSchritte: [PlingyDuell]?
        zugAblauf(&ohneSchritte)
    }

    /// The player's turn end as a sequence of states: every own attack, the machine's turn beginning, every card it
    /// plays, every attack it makes, and last the result (the same state `zugBeenden` reaches). Empty when the
    /// turn cannot end now.
    public func zugSchritte() -> [PlingyDuell] {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty else { return [] }
        var duell = self
        var schritte: [PlingyDuell]? = []
        duell.zugAblauf(&schritte)
        // The deciding blow stays a step of its own, so a won or lost duel shows the hero at zero before it ends.
        return (schritte ?? []) + [duell]
    }

    mutating func zugAblauf(_ schritte: inout [PlingyDuell]?) {
        guard phase == .laeuft, amZug == .spieler, abspiel.isEmpty else { return }
        angriffe(.spieler, &schritte)
        if kiLeben <= 0 { siege(); return }
        kiZug(&schritte)
        if spielerLeben <= 0 { niederlage(); return }
        naechsterZug()
    }

    /// The state the table shows: the oldest step of a turn end still playing, otherwise the duel itself.
    public var anzeige: PlingyDuell { abspiel.first ?? self }

    /// True while a turn end is being shown step by step; the player cannot act until it is over.
    public var spieltAb: Bool { !abspiel.isEmpty }

    // MARK: Rule card and guided first turn (concept E.3, E.4)

    /// The guided first turn, step by step. Each step lights one element; everything else waits.
    public nonisolated enum Fuehrung: Int, Sendable, Equatable, CaseIterable {
        /// „You have 1 energy. Play this card.“ The card of cost 1 and the energy are lit.
        case karteSpielen = 1
        /// „New cards wait a turn. End your turn.“ The main button is lit.
        case zugBeenden
        /// „Now your card attacks. Tap it, then the enemy.“ The own card, then the enemy hero are lit.
        case angreifen
        /// „Its life drops. At 0 you have won.“ The enemy's life bar is lit; a tap or 2.5 s end the guidance.
        case lebenSinkt

        public var textSchluessel: String { "plingy.duell.fuehrung.\(rawValue)" }
    }

    /// The settings key that remembers the guided first turn: shown once per device, not per save game (E.4).
    public static let gefuehrtSchluessel = "messingno.plingy.duell.gefuehrt"

    /// How long the last step of the guidance stays without a tap.
    public static let fuehrungsSchlussDauer = 2.5

    /// The hand card the first guidance step points at: the first one the player can play now.
    public var fuehrungsKarte: Int? { spielerHand.indices.first(where: kannSpielen) }

    /// True when the guidance can start here: the very first moment of a duel, nothing played yet.
    public var kannEingefuehrtWerden: Bool {
        phase == .laeuft && amZug == .spieler && zug == 1 && abspiel.isEmpty && spielerFeld.isEmpty
            && fuehrungsKarte != nil
    }

    /// Opens the rule card; on the first duel the guidance follows when it is closed.
    mutating func einfuehrungStarten() {
        guard kannEingefuehrtWerden else { return }
        regelkarte = true
        fuehrung = .karteSpielen
        fuehrungZeit = 0
    }

    /// Moves the guidance on after a player action; any other action ends it, so it can never block the game.
    mutating func fuehrungWeiter(nach aktion: FuehrungsAktion) {
        guard let schritt = fuehrung else { return }
        switch (schritt, aktion) {
        case (.karteSpielen, .gespielt):
            fuehrung = .zugBeenden
        case (.zugBeenden, .zugBeendet):
            // Step 3 needs the card from turn 1; if the machine took it, the guidance has nothing left to show.
            fuehrung = phase == .laeuft && angriffsbereit > 0 ? .angreifen : nil
        case (.angreifen, .angriffAufHeld):
            fuehrung = .lebenSinkt
            fuehrungZeit = 0
        default:
            fuehrung = nil
        }
    }

    enum FuehrungsAktion { case gespielt, zugBeendet, angriffAufHeld, angriffAufKarte }

    /// The clock of the last guidance step: a tap or `fuehrungsSchlussDauer` end the guidance.
    mutating func fuehrungTakt(dt: Double, tipp: Bool) {
        guard fuehrung == .lebenSinkt else { return }
        fuehrungZeit += dt
        if tipp || fuehrungZeit >= Self.fuehrungsSchlussDauer { fuehrung = nil }
    }
}
