import Foundation

/// Kartenzug (Deckbau-Kurzform, ≈ 40 s; Board `docs/design/plingy-kurzspiele/board/Kartenzug.dc.html`): ein Gegner,
/// höchstens drei Züge, drei Handkarten, drei Energie je Zug und sechs Grundkarten. Die Absicht des Gegners steht
/// sichtbar über ihm. Gegen Eintönigkeit ändert jeder Gegner eine Regel (geseedet je Runde, beim Start angesagt und
/// unter dem Gegner zu lesen), und Gegner skalieren mit der Rundenstufe. Nach dem Kampf wählt man eine von drei
/// Karten fürs Deck des Durchlaufs; es trägt höchstens acht Karten, danach wird getauscht.
///
/// Eine reine, geseedete Simulation. Den Gegner und seine Bilder leiht sie sich vom Duell (`PlingyDuell.Gegner`).
public nonisolated struct PlingyKartenzug: Sendable, Equatable, Codable {
    public nonisolated enum Phase: String, Sendable, Codable, Equatable {
        /// Der Spieler ist am Zug.
        case zug
        /// Der Gegner handelt; der Tisch zeigt das Ergebnis `gegnerDauer` lang.
        case gegner
        /// Kampf vorbei, eine von drei Karten wählen (oder auslassen).
        case wahl
        case vorbei
    }

    /// Die sechs Grundkarten, je mit einem Wort.
    public nonisolated enum Karte: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
        case schlag, block, gift, ziehen, doppel, konter

        public var kosten: Int {
            switch self {
            case .ziehen: 0
            case .schlag, .block, .doppel, .konter: 1
            // Gift wirkt jeden Zug weiter und kostet deshalb zwei (Board).
            case .gift: 2
            }
        }

        /// Die Zahl auf der Karte (Schaden, Block, Gift, gezogene Karten, Konterschaden).
        public var wert: Int {
            switch self {
            case .schlag: 6
            case .block: 5
            case .gift: 3
            case .ziehen: 2
            case .doppel: 2
            case .konter: 5
            }
        }

        public var name: String { PlingyKartenzugText.wert("plingy.kartenzug.karte.\(rawValue)") }
        /// Die Wirkung in wenigen Worten, mit der Zahl.
        public var wirkung: String {
            PlingyKartenzugText.format("plingy.kartenzug.karte.\(rawValue).wirkung", "\(wert)")
        }
    }

    /// Die Regel, die ein Gegner ändert.
    public nonisolated enum Regel: String, Sendable, Codable, Equatable, CaseIterable {
        /// Nur 2 Energie je Zug.
        case zweiEnergie
        /// Jede gespielte Karte kostet 1 Leben des Helden.
        case kartenKostenLeben
        /// Gift wirkt doppelt.
        case giftDoppelt
        /// Nur 2 Karten auf der Hand.
        case handZwei
        /// Der Gegner beginnt jeden Zug mit 4 Block.
        case panzer
        /// Der Gegner greift um 3 stärker an.
        case wut

        public var name: String { PlingyKartenzugText.wert("plingy.kartenzug.regel.\(rawValue)") }
    }

    /// Was der Gegner nach dem Zug des Spielers tut; steht vorher über ihm.
    public nonisolated enum Absicht: Sendable, Codable, Equatable {
        case angriff(Int)
        case doppelangriff(Int)
        case block(Int)
        /// Lädt auf: der nächste Angriff trifft um so viel stärker.
        case aufladen(Int)

        public var istAngriff: Bool {
            switch self {
            case .angriff, .doppelangriff: true
            case .block, .aufladen: false
            }
        }

        /// Die Zahl der Absicht, gleich welcher Art.
        var zahl: Int {
            switch self {
            case .angriff(let n), .doppelangriff(let n), .block(let n), .aufladen(let n): n
            }
        }

        /// Wie viel Schaden die Absicht ohne Block macht.
        public var schaden: Int {
            switch self {
            case .angriff(let n): n
            case .doppelangriff(let n): 2 * n
            case .block, .aufladen: 0
            }
        }
    }

    // MARK: Feste Werte

    public static let zuege = 3
    public static let hand = 3
    public static let energie = 3
    public static let deckGrenze = 8
    public static let panzerBlock = 4
    public static let heldLeben = 24
    public static let angebotGroesse = 3
    public static let gegnerDauer = 0.9
    static let werteGrenze = 0 ... 10_000
    public static let startDeck: [Karte] = [.schlag, .schlag, .schlag, .block, .block, .gift]

    // MARK: Zustand

    public internal(set) var saat: UInt64
    public internal(set) var stufe: Int
    public internal(set) var runde: Int
    public internal(set) var gegner: PlingyDuell.Gegner
    public internal(set) var regel: Regel
    public internal(set) var absichten: [Absicht]
    public internal(set) var phase: Phase = .zug
    /// 1 … 3.
    public internal(set) var zug = 1
    public internal(set) var deck: [Karte]
    public internal(set) var stapel: [Karte] = []
    public internal(set) var ablage: [Karte] = []
    public internal(set) var handkarten: [Karte] = []
    public internal(set) var energieRest = 0
    public internal(set) var heldLeben = PlingyKartenzug.heldLeben
    public internal(set) var heldBlock = 0
    public internal(set) var gegnerLeben: Int
    public internal(set) var gegnerMax: Int
    public internal(set) var gegnerBlock = 0
    public internal(set) var gift = 0
    public internal(set) var aufgeladen = 0
    /// „Doppel“ wartet auf die nächste Karte dieses Zugs.
    public internal(set) var doppelt = false
    /// „Konter“: Schaden zurück, falls der Gegner in diesem Zug angreift.
    public internal(set) var konter = 0
    public internal(set) var schadenGesamt = 0
    public internal(set) var gegnerRest = 0.0
    public internal(set) var uhr = 0.0
    /// Die drei Karten zur Wahl nach dem Kampf; bei vollem Deck wartet `getauscht` auf den Platz.
    public internal(set) var angebot: [Karte] = []
    public internal(set) var gewaehlt: Karte?
    public internal(set) var punkte = 0
    /// „Starker Start“ und „Startschild“: der Held beginnt mit Block.
    public internal(set) var schild = false
    public internal(set) var rundenwerte: PlingyRundenwerte?
    private var zufall: PlingyZufall

    public init(saat: UInt64, stufe: Int, runde: Int, deck: [Karte]) {
        self.saat = saat
        self.stufe = max(1, stufe)
        self.runde = max(1, runde)
        var zufall = PlingyZufall(saat: saat ^ (UInt64(max(1, runde)) &* 0x2545_F491_4F6C_DD1D) ^ 0x4B41_5254)
        let gegnerListe = PlingyDuell.Gegner.allCases
        gegner = gegnerListe[Int(zufall.naechste() % UInt64(gegnerListe.count))]
        regel = Regel.allCases[Int(zufall.naechste() % UInt64(Regel.allCases.count))]
        let leben = 26 + 5 * (self.stufe - 1) + (gegner.istBoss ? 6 : 0)
        gegnerLeben = leben
        gegnerMax = leben
        let angriff = 5 + (self.stufe - 1) + (regel == .wut ? 3 : 0)
        absichten = Self.absichten(angriff: angriff, stufe: self.stufe, zufall: &zufall)
        let start = deck.isEmpty ? Self.startDeck : Array(deck.prefix(Self.deckGrenze))
        self.deck = start
        self.zufall = zufall
        stapel = mischen(start)
        zugBeginnen()
    }

    /// Drei Absichten aus festen Mustern: Jedes Muster greift mindestens einmal an, so muss man auch blocken.
    static func absichten(angriff: Int, stufe: Int, zufall: inout PlingyZufall) -> [Absicht] {
        let block = 5 + stufe
        let muster: [[Absicht]] = [
            [.angriff(angriff), .block(block), .angriff(angriff + 2)],
            [.block(block), .angriff(angriff + 1), .doppelangriff(angriff / 2 + 1)],
            [.aufladen(4), .angriff(angriff), .angriff(angriff)],
            [.angriff(angriff), .doppelangriff(angriff / 2 + 1), .block(block)],
            [.doppelangriff(angriff / 2 + 1), .aufladen(3), .angriff(angriff + 1)],
        ]
        return muster[Int(zufall.naechste() % UInt64(muster.count))]
    }

    // MARK: Abgeleitete Werte

    public var absicht: Absicht? { phase == .zug || phase == .gegner ? absichten[min(zug, Self.zuege) - 1] : nil }
    /// Der Schaden der kommenden Absicht mit Aufladung.
    public var absichtSchaden: Int {
        guard let absicht, absicht.istAngriff else { return 0 }
        if case .doppelangriff(let n) = absicht { return 2 * (n + aufgeladen) }
        return absicht.schaden + aufgeladen
    }
    public var energieJeZug: Int { regel == .zweiEnergie ? 2 : Self.energie }
    public var handGroesse: Int { regel == .handZwei ? 2 : Self.hand }
    public var gewonnen: Bool { gegnerLeben <= 0 }
    public var heldBesiegt: Bool { heldLeben <= 0 }
    public var kampfVorbei: Bool { gewonnen || heldBesiegt || (zug > Self.zuege) }
    public var istVorbei: Bool { phase == .vorbei }
    /// Ob die gewählte Karte einen Platz im vollen Deck braucht.
    public var tauschOffen: Bool { gewaehlt != nil }

    public func kannSpielen(_ index: Int) -> Bool {
        phase == .zug && handkarten.indices.contains(index) && handkarten[index].kosten <= energieRest
            && !(regel == .kartenKostenLeben && heldLeben <= 1)
    }

    // MARK: Ablauf

    private mutating func mischen(_ karten: [Karte]) -> [Karte] {
        var neu = karten
        for index in stride(from: neu.count - 1, to: 0, by: -1) {
            neu.swapAt(index, Int(zufall.naechste() % UInt64(index + 1)))
        }
        return neu
    }

    private mutating func ziehen(_ anzahl: Int) {
        for _ in 0 ..< anzahl {
            if stapel.isEmpty {
                guard !ablage.isEmpty else { return }
                stapel = mischen(ablage)
                ablage = []
            }
            handkarten.append(stapel.removeLast())
        }
    }

    private mutating func zugBeginnen() {
        phase = .zug
        energieRest = energieJeZug
        heldBlock = zug == 1 && schild ? 6 : 0
        doppelt = false
        konter = 0
        if regel == .panzer { gegnerBlock += Self.panzerBlock }
        ziehen(handGroesse)
    }

    /// Spielt eine Handkarte.
    @discardableResult
    public mutating func spielen(_ index: Int) -> Bool {
        guard kannSpielen(index) else { return false }
        let karte = handkarten.remove(at: index)
        energieRest -= karte.kosten
        if regel == .kartenKostenLeben { heldLeben -= 1 }
        let mal = doppelt && karte != .doppel ? 2 : 1
        if karte != .doppel { doppelt = false }
        for _ in 0 ..< mal { wirken(karte) }
        ablage.append(karte)
        if gewonnen { kampfBeenden() }
        return true
    }

    private mutating func wirken(_ karte: Karte) {
        switch karte {
        case .schlag: schaden(karte.wert)
        case .block: heldBlock += karte.wert
        case .gift: gift += karte.wert
        case .ziehen: ziehen(karte.wert)
        case .doppel: doppelt = true
        case .konter:
            heldBlock += 3
            konter += karte.wert
        }
    }

    private mutating func schaden(_ wert: Int) {
        let geblockt = min(gegnerBlock, wert)
        gegnerBlock -= geblockt
        let rest = min(gegnerLeben, wert - geblockt)
        gegnerLeben -= rest
        schadenGesamt += rest
    }

    /// Beendet den Zug: Der Gegner handelt nach seiner Absicht, dann wirkt das Gift. Der Tisch zeigt das Ergebnis
    /// `gegnerDauer` lang, dann beginnt der nächste Zug oder der Kampf ist vorbei.
    public mutating func zugBeenden() {
        guard phase == .zug, let absicht else { return }
        ablage += handkarten
        handkarten = []
        // Block hält nur einen Zug; der Panzer legt jeden Zug frisch 4 nach, er stapelt nicht.
        gegnerBlock = 0
        switch absicht {
        case .angriff(let n):
            gegnerTrifft(n + aufgeladen)
            aufgeladen = 0
        case .doppelangriff(let n):
            gegnerTrifft(n + aufgeladen)
            gegnerTrifft(n + aufgeladen)
            aufgeladen = 0
        case .block(let n): gegnerBlock += n
        case .aufladen(let n): aufgeladen += n
        }
        // Ein besiegter Held kontert nicht mehr, und sein Gift wirkt nicht nach: Niederlage und Sieg schließen sich aus.
        if absicht.istAngriff, konter > 0, !heldBesiegt { schaden(konter) }
        if gift > 0, gegnerLeben > 0, !heldBesiegt {
            let wirkung = gift * (regel == .giftDoppelt ? 2 : 1)
            let rest = min(gegnerLeben, wirkung)
            gegnerLeben -= rest
            schadenGesamt += rest
        }
        phase = .gegner
        gegnerRest = Self.gegnerDauer
    }

    private mutating func gegnerTrifft(_ wert: Int) {
        let geblockt = min(heldBlock, wert)
        heldBlock -= geblockt
        heldLeben = max(0, heldLeben - (wert - geblockt))
    }

    public mutating func schritt(dt: Double) {
        let dt = min(max(dt, 0), 0.05)
        guard dt > 0, phase != .vorbei else { return }
        uhr += dt
        guard phase == .gegner else { return }
        gegnerRest -= dt
        guard gegnerRest <= 0 else { return }
        gegnerRest = 0
        // Fällt der Gegner am Zugende (Gift, Konter), zählt dieser Zug als der Siegzug wie bei einem Kartenschlag.
        if gewonnen || heldBesiegt { kampfBeenden(); return }
        zug += 1
        if zug > Self.zuege { kampfBeenden() } else { zugBeginnen() }
    }

    /// Ein Tipp während des Gegnerzugs springt zum nächsten Zug.
    public mutating func gegnerUeberspringen() {
        guard phase == .gegner else { return }
        gegnerRest = 0.001
        schritt(dt: 0.002)
    }

    /// Punkte: zwei je Schaden, 25 für den Sieg und 10 je nicht gebrauchtem Zug. Danach die Kartenwahl, außer der
    /// Held liegt am Boden.
    private mutating func kampfBeenden() {
        zug = min(zug, Self.zuege)
        punkte = 2 * schadenGesamt
        if gewonnen { punkte += 25 + 10 * (Self.zuege - zug) }
        ablage += handkarten
        handkarten = []
        if heldBesiegt {
            phase = .vorbei
            return
        }
        angebot = Array(mischen(Karte.allCases).prefix(Self.angebotGroesse))
        phase = .wahl
    }

    /// Wählt eine Karte des Angebots. Ist das Deck voll, wartet sie auf `tauschen`.
    @discardableResult
    public mutating func waehle(_ index: Int) -> Bool {
        guard phase == .wahl, gewaehlt == nil, angebot.indices.contains(index) else { return false }
        if deck.count < Self.deckGrenze {
            deck.append(angebot[index])
            phase = .vorbei
        } else {
            gewaehlt = angebot[index]
        }
        return true
    }

    /// Bei vollem Deck: Die gewählte Karte ersetzt diese Deckkarte.
    @discardableResult
    public mutating func tauschen(_ deckIndex: Int) -> Bool {
        guard phase == .wahl, let neu = gewaehlt, deck.indices.contains(deckIndex) else { return false }
        deck[deckIndex] = neu
        gewaehlt = nil
        phase = .vorbei
        return true
    }

    /// Keine Karte nehmen (oder den Tausch abbrechen und keine nehmen).
    public mutating func auslassen() {
        guard phase == .wahl else { return }
        gewaehlt = nil
        phase = .vorbei
    }

    // MARK: Rahmen

    mutating func rundenwerteSetzen(_ werte: PlingyRundenwerte, schild neu: Bool) {
        rundenwerte = werte
        if neu {
            schild = true
            if zug == 1, phase == .zug { heldBlock = max(heldBlock, 6) }
        }
    }

    public var istPlausibel: Bool {
        stufe >= 1 && stufe <= 1000 && runde >= 1 && runde <= PlingySpielstand.rundenGrenze
            && zug >= 1 && zug <= Self.zuege + 1 && absichten.count == Self.zuege
            && deck.count <= Self.deckGrenze && handkarten.count <= Self.deckGrenze + 4
            && stapel.count + ablage.count + handkarten.count <= Self.deckGrenze + 1
            && heldLeben >= -1 && heldLeben <= Self.heldLeben && gegnerLeben >= 0 && gegnerLeben <= gegnerMax
            && gegnerMax <= 1000 && angebot.count <= Self.angebotGroesse
            && punkte >= 0 && punkte <= PlingySpielstand.punkteGrenze
            && uhr.isFinite && uhr >= 0 && uhr < 10_000 && gegnerRest.isFinite
            // Ein fremder Stand darf keine Rechnung überlaufen lassen; ein echter Kampf bleibt weit darunter.
            && [gift, aufgeladen, konter, heldBlock, gegnerBlock, schadenGesamt].allSatisfy(Self.werteGrenze.contains)
            && (0 ... Self.energie).contains(energieRest)
            && absichten.allSatisfy { Self.werteGrenze.contains($0.zahl) }
    }
}
