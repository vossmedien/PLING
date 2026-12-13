import Foundation

extension PlingyDuell {
    // MARK: Difficulty

    /// The whole difficulty of one duel. `stufe` is the only input; the curve rises fast, flattens and stops.
    public nonisolated struct DuellStufe: Sendable, Equatable, Codable {
        public var stufe: Int
        /// The machine's hero life.
        public var heldLeben: Int
        /// Cards the machine has in hand before its first turn.
        public var starthand: Int
        /// Share of turns the machine plays badly (no lethal check, random cards).
        public var fehler: Double
        /// How close the machine's deck comes to the recommended one.
        public var deckGuete: Double
    }

    /// A logarithmic curve with a hard cap: every level helps, the steps shrink, level 20 is the last real step.
    public static func stufenWerte(stufe: Int) -> DuellStufe {
        let s = max(1, stufe)
        // Level 20 is the last step: beyond it the curve is flat, so „level 20“ really is the hardest duel.
        let kurve = min(log2(20), log2(Double(s)))
        return DuellStufe(
            stufe: s,
            // 24 on duel levels 1 to 3, then rising in small steps (26 on level 6, 28 at the cap): with energy that
            // fills up (R1) and the opponents from C.5 a duel takes 5 to 7 turns for `PlingyDuellBot`.
            heldLeben: 24 + Int((1.5 * max(0, kurve - 1.4)).rounded()),
            starthand: 3 + min(2, Int(kurve / 2.4)),
            fehler: max(0, 0.75 - 0.175 * kurve),
            deckGuete: min(1, 0.2 + 0.185 * kurve)
        )
    }

    /// The best eight of an offer by the deck curve: two cheap openers, two mid cards and two finishers per band.
    /// Only the twelve classic kinds are considered: the six new cards (C.5) come into the deck
    /// through rewards alone (E.2 R6), so the start deck and the machine's deck stay what they were measured to be.
    public static func empfohlenesDeck(aus angebot: [Kartenart]) -> [Kartenart] {
        let angebot = angebot.filter(\.istKlassisch)
        func beste(_ kandidaten: [Kartenart], _ anzahl: Int) -> [Kartenart] {
            Array(kandidaten.sorted { ($0.wert, $0.angriff) > ($1.wert, $1.angriff) }.prefix(anzahl))
        }
        var deck = beste(angebot.filter { $0.kosten <= 1 }, 2)
        deck += beste(angebot.filter { $0.kosten == 2 }, 2)
        deck += beste(angebot.filter { (3 ... 4).contains($0.kosten) }, 2)
        deck += beste(angebot.filter { $0.kosten >= 5 }, 2)
        if deck.count < Self.deckGroesse {
            let uebrig = angebot.filter { !deck.contains($0) }.sorted { $0.wert > $1.wert }
            deck.append(contentsOf: uebrig.prefix(Self.deckGroesse - deck.count))
        }
        return Array(deck.prefix(Self.deckGroesse))
    }

    /// The machine's deck: the recommended cards up to its quality, the rest from the weaker end of the offer. It
    /// stays with the twelve classic kinds; its variety comes from the opponent it is (C.5), not from new cards.
    static func kiDeck(aus angebot: [Kartenart], stufe: Int, saat: UInt64) -> [Kartenart] {
        let klassisch = angebot.filter(\.istKlassisch)
        let ideal = empfohlenesDeck(aus: klassisch)
        let rang = ideal + klassisch.filter { !ideal.contains($0) }.sorted { $0.wert > $1.wert }
        let guete = stufenWerte(stufe: stufe).deckGuete
        let anzahlGut = min(Self.deckGroesse, 2 + Int((guete * 6).rounded()))
        var deck = Array(rang.prefix(anzahlGut))
        let rest = Self.mische(Array(rang.dropFirst(anzahlGut)), saat: saat, zweck: 7)
        deck.append(contentsOf: rest.prefix(Self.deckGroesse - deck.count))
        return Array(deck.prefix(Self.deckGroesse))
    }

    // MARK: Machine turn

    /// The lethal check for the side whose turn it is: `[]` when its ready cards bring the enemy hero to zero this
    /// turn, nil when they cannot. Cards from the hand never count: a new card attacks only from the next turn on.
    /// (The array stays for callers that once received the hand cards to play for the kill.)
    public func toedlicheAuswahl(fuer seite: Seite) -> [Int]? {
        guard phase == .laeuft, amZug == seite else { return nil }
        let gegnerLeben = heldLeben(seite == .spieler ? .ki : .spieler)
        let schaden = feld(seite).filter(\.bereit).reduce(0) { $0 + $1.angriff }
        return schaden >= gegnerLeben ? [] : nil
    }

    /// The machine's turn, each visible change recorded in `schritte` (R3): its turn begins (energy, a card), every
    /// card it plays, every attack of its ready cards.
    mutating func kiZug(_ schritte: inout [PlingyDuell]?) {
        amZug = .ki
        zielHeld = false
        zugBeginn(.ki)
        schritte?.append(self)
        // Die Eigenschaft der Stille: jeden dritten Zug kratzt die FUNKSTILLE an einer Karte des Spielers (C.5).
        if funkstille() { schritte?.append(self) }
        // Der Nullsender legt in seiner zweiten Phase je Zug einen Rauschsplitter 1 / 1 dazu.
        if rauschsplitter() { schritte?.append(self) }
        let schlecht = zufall() < Self.stufenWerte(stufe: stufe).fehler
        // Der tödliche Angriff: alles, was diesen Zug trifft, geht auf den Helden.
        if !schlecht, toedlicheAuswahl(fuer: .ki) != nil { zielHeld = true }
        kiSpielt(schlecht: schlecht, &schritte)
        angriffe(.ki, &schritte)
    }

    /// Plays cards until energy or room runs out. `schlecht` takes a random affordable card instead of the best one.
    mutating func kiSpielt(schlecht: Bool, _ schritte: inout [PlingyDuell]?) {
        while kiFeld.count < platzGrenze(.ki) {
            let bezahlbar = kiHand.indices.filter { kiHand[$0].kosten <= kiEnergie }
            guard !bezahlbar.isEmpty else { return }
            let index: Int
            if schlecht {
                index = bezahlbar[min(bezahlbar.count - 1, Int(zufall() * Double(bezahlbar.count)))]
            } else {
                index = bezahlbar.max { kiWert(kiHand[$0]) < kiWert(kiHand[$1]) } ?? bezahlbar[0]
            }
            kiEnergie -= kiHand[index].kosten
            let karte = kiHand.remove(at: index)
            var gespielt = karte
            gespielt.wartet = true
            kiFeld.append(gespielt)
            // Das Rauschen: seine Karte ist in dem Zug, in dem sie kommt, geschützt.
            rauschenSchutz(kiFeld.count - 1)
            nachDemAusspielen(karte, seite: .ki)
            schritte?.append(self)
        }
    }

    /// What a card is worth to the machine this turn: its stats, plus a bonus when it can kill an enemy card.
    func kiWert(_ karte: Karte) -> Int {
        var wert = karte.angriff * 2 + karte.leben + karte.ruestung - karte.kosten
        if spielerFeld.contains(where: { karte.angriff >= $0.wirksamesLeben }) { wert += 8 }
        return wert
    }

    // MARK: Turn flow

    mutating func naechsterZug() {
        zug += 1
        guard zug <= Self.zugGrenze else {
            if spielerLeben > kiLeben { siege() } else { niederlage() }
            return
        }
        amZug = .spieler
        zielHeld = false
        aktion = nil
        sperrplatzTakt()
        zugBeginn(.spieler)
    }

    /// The start of a side's turn: the protection of the previous turn falls, its cards are ready again, the energy
    /// fills up (R1), one card is drawn. In its very first turn nothing becomes ready: whatever lies on its field
    /// then (the two cards of the Schwarmgeist, C.5) is newly arrived and waits like every played card.
    mutating func zugBeginn(_ seite: Seite) {
        schutzAblegen(seite)
        switch seite {
        case .spieler:
            for index in spielerFeld.indices { spielerFeld[index].hatAngegriffen = false; spielerFeld[index].wartet = false }
        case .ki where zug > 1:
            for index in kiFeld.indices { kiFeld[index].hatAngegriffen = false; kiFeld[index].wartet = false }
        case .ki:
            break
        }
        energieAuffuellen(seite)
        // The player draws two (the machine one); its strength comes from `stufe`.
        for _ in 0 ..< (seite == .spieler ? Self.ziehenJeZug : 1) { _ = ziehe(seite) }
    }

    mutating func siege() {
        ergebnis = .sieg
        sterne += 1
        belohnung = belohnungskarten()
        phase = .belohnung
    }

    mutating func niederlage() {
        ergebnis = .niederlage
        belohnung = []
        phase = .vorbei
    }

    /// Three different cards, preferring the ones the deck does not hold yet, and only kinds that are unlocked at
    /// this duel level (C.5). The fill excludes what the pool already offers, so „one of three“ is always three
    /// choices — even when the deck holds every kind.
    func belohnungskarten() -> [Kartenart] {
        let verfuegbar = Kartenart.alle.filter { $0.abStufe <= stufe }
        var pool = Self.mische(verfuegbar.filter { !spielerDeck.contains($0) }, saat: saat, zweck: 20 + UInt64(sterne))
        if pool.count < Self.belohnungsGroesse {
            let rest = verfuegbar.filter { !pool.contains($0) }
            pool += Self.mische(rest, saat: saat, zweck: 40 + UInt64(sterne))
        }
        var karten = Array(pool.prefix(Self.belohnungsGroesse))
        // Der Nullsender lässt mindestens eine Karte ab Kosten 4 fallen (C.5).
        if boss, !karten.contains(where: { $0.kosten >= 4 }),
           let teuer = verfuegbar.first(where: { $0.kosten >= 4 && !karten.contains($0) }) {
            karten[karten.count - 1] = teuer
        }
        return karten
    }

    /// R1: energy fills up to the turn number, at most `maxEnergie`; what was not spent is gone.
    mutating func energieAuffuellen(_ seite: Seite) {
        let voll = Self.energieImZug(zug)
        switch seite {
        case .spieler: spielerEnergie = voll
        case .ki: kiEnergie = voll
        }
    }

    /// The energy of either side in turn `zug`.
    public static func energieImZug(_ zug: Int) -> Int { min(max(1, zug), maxEnergie) }

    /// The player's start: with a card of cost 1 in the deck, one is among the first three, so turn 1 always has
    /// something to play (and the guided first turn has its card).
    static func mitEinstieg(_ stapel: [Kartenart]) -> [Kartenart] {
        guard !stapel.prefix(starthand).contains(where: { $0.kosten <= 1 }),
              let index = stapel.firstIndex(where: { $0.kosten <= 1 }) else { return stapel }
        var neu = stapel
        neu.swapAt(index, starthand - 1)
        return neu
    }

    /// R2: an empty draw pile is shuffled anew from the deck, minus the cards in hand and on the field.
    mutating func neuMischen(_ seite: Seite) {
        var rest = deck(seite)
        for karte in hand(seite) + feld(seite) {
            if let index = rest.firstIndex(of: karte.art) { rest.remove(at: index) }
        }
        let gemischt = Self.mische(rest, saat: saat, zweck: 100 + UInt64(max(0, zug)) * 2 + (seite == .ki ? 1 : 0))
        switch seite {
        case .spieler: spielerNachziehstapel = gemischt
        case .ki: kiNachziehstapel = gemischt
        }
    }

    /// Draws the top card; an empty pile is shuffled anew first (R2). A full hand burns the card: it leaves the pile
    /// and comes back with the next shuffle.
    @discardableResult
    mutating func ziehe(_ seite: Seite) -> Bool {
        if (seite == .spieler ? spielerNachziehstapel : kiNachziehstapel).isEmpty { neuMischen(seite) }
        switch seite {
        case .spieler:
            guard !spielerNachziehstapel.isEmpty else { return false }
            let art = spielerNachziehstapel.removeFirst()
            guard spielerHand.count < Self.handGrenze else { return false }
            spielerHand.append(Karte(id: naechsteID, art: art))
            naechsteID += 1
            return true
        case .ki:
            guard !kiNachziehstapel.isEmpty else { return false }
            let art = kiNachziehstapel.removeFirst()
            guard kiHand.count < Self.handGrenze else { return false }
            kiHand.append(Karte(id: naechsteID, art: art))
            naechsteID += 1
            return true
        }
    }

    // MARK: Attacks

    /// Every ready card of one side attacks once, each attack recorded in `schritte` (R3). The player's cards go at
    /// the enemy hero (R5: the choice of target is the hand attack); the machine's kill the most valuable card they
    /// can bring down, otherwise they hit the hero, and with `zielHeld` every attack goes to the hero.
    mutating func angriffe(_ seite: Seite, _ schritte: inout [PlingyDuell]?) {
        let gegnerSeite: Seite = seite == .spieler ? .ki : .spieler
        var index = 0
        while index < feld(seite).count, heldLeben(gegnerSeite) > 0 {
            let angreifer = feld(seite)[index]
            guard angreifer.bereit else { index += 1; continue }
            switch seite {
            case .spieler: spielerFeld[index].hatAngegriffen = true
            case .ki: kiFeld[index].hatAngegriffen = true
            }
            treffe(automatischesZiel(angreifer, seite: seite), schaden: angriff(angreifer, von: seite),
                   seite: gegnerSeite)
            schritte?.append(self)
            index += 1
        }
    }

    /// Where an attack at the end of the turn goes (see `angriffe`): first the card that covers the others (DECKUNG),
    /// then the most valuable card the attack can bring down, otherwise the hero.
    func automatischesZiel(_ angreifer: Karte, seite: Seite) -> Angriffsziel {
        guard seite == .ki, !zielHeld else { return .held }
        if let deckend = deckung(.spieler) { return .karte(deckend) }
        let gegner = spielerFeld
        let kraft = angriff(angreifer, von: seite)
        let toetbar = gegner.indices.filter { kraft >= gegner[$0].wirksamesLeben }
        guard let ziel = toetbar.max(by: { gegner[$0].art.kosten < gegner[$1].art.kosten }) else { return .held }
        return .karte(ziel)
    }

    /// Damage on the hero or a card of `seite`; armour first, a card at zero leaves the field (and a Relais draws).
    mutating func treffe(_ ziel: Angriffsziel, schaden: Int, seite: Seite) {
        switch (ziel, seite) {
        case (.held, .spieler):
            if heldSchild == true, schaden > 0 { heldSchild = nil; return }
            let vorher = spielerLeben
            spielerLeben = max(0, spielerLeben - schaden)
            // Nur das Unterschreiten zählt: ein Duell, das unter der Marke beginnt (Labor), trifft das Herz nicht.
            if vorher > Self.herzMarke, spielerLeben <= Self.herzMarke { herzGetroffen = true }
        case (.held, .ki): kiLeben = max(0, kiLeben - schaden)
        case let (.karte(index), .spieler):
            guard spielerFeld.indices.contains(index) else { return }
            spielerFeld[index].schaden(schaden)
            if !spielerFeld[index].lebt { karteFaellt(spielerFeld.remove(at: index), seite: .spieler) }
        case let (.karte(index), .ki):
            guard kiFeld.indices.contains(index) else { return }
            kiFeld[index].schaden(schaden)
            if !kiFeld[index].lebt { karteFaellt(kiFeld.remove(at: index), seite: .ki) }
        }
    }

    // MARK: Seeded chance

    /// One seeded shuffle. The same seed and purpose always give the same order, so a save game replays exactly.
    static func mische(_ karten: [Kartenart], saat: UInt64, zweck: UInt64) -> [Kartenart] {
        var werte = karten
        guard werte.count > 1 else { return werte }
        for index in stride(from: werte.count - 1, through: 1, by: -1) {
            let ziel = Int(Self.zufall(saat: saat, zweck: zweck, index: UInt64(index)) * Double(index + 1))
            werte.swapAt(index, min(index, ziel))
        }
        return werte
    }

    static func zufall(saat: UInt64, zweck: UInt64, index: UInt64) -> Double {
        var x = saat &+ (zweck &* 0x9E37_79B9_7F4A_7C15) &+ (index &* 0xBF58_476D_1CE4_E5B9)
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(1 << 53)
    }

    /// A value in 0 ..< 1 from the running counter, so a decoded save continues the same sequence.
    mutating func zufall() -> Double {
        zufallszaehler &+= 1
        return Self.zufall(saat: saat, zweck: 0x5EED, index: zufallszaehler)
    }
}
