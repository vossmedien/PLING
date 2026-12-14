import Foundation

// MARK: - Die Modi einer Runde

/// Die Spiele einer Runde. Drei davon sind die bestehenden Modi aus `PlingySpiel`, die übrigen eigene, geseedete
/// Simulationen. Die Runde wechselt zwischen den spielbaren; jeder Modus hat seine eigene Perspektive.
public nonisolated enum PlingyModus: String, Sendable, Codable, Equatable, CaseIterable {
    case flug, abwehr, durchbruch, schwarm, duell, gewoelbe, turmwacht, kartenzug

    /// Die Modi, die eine Runde spielt. Durchbruch, Duell und Gewölbe sind seit 26.11.2026 aus dem Spielfluss genommen
    /// (Nutzer: zu langwierig, kurze Spiele gewünscht); ihr Code, ihre Texte und das Labor bleiben. Turmwacht und
    /// Kartenzug kamen am selben Tag als kurze Spiele dazu (`docs/design/plingy-kurzspiele/`).
    public static let spielbar: [PlingyModus] = [.flug, .abwehr, .schwarm, .turmwacht, .kartenzug]

    /// Die drei Modi des bestehenden Zustandsautomaten.
    public static let bestand: [PlingyModus] = [.flug, .abwehr, .durchbruch]
    public var istBestand: Bool { Self.bestand.contains(self) }

    /// Der passende Modus im bestehenden Zustandsautomaten, falls es einen gibt.
    public var bestandsModus: PlingySpiel.Modus? {
        switch self {
        case .flug: .flug
        case .abwehr: .abwehr
        case .durchbruch: .durchbruch
        case .schwarm, .duell, .gewoelbe, .turmwacht, .kartenzug: nil
        }
    }

    public var name: String {
        switch self {
        case .flug: PlingyText.wert("plingy.modus.flug")
        case .abwehr: PlingyText.wert("plingy.modus.abwehr")
        case .durchbruch: PlingyText.wert("plingy.modus.durchbruch")
        case .schwarm: PlingySchwarmText.wert("plingy.modus.schwarm")
        case .duell: PlingyRundeText.wert("plingy.modus.duell")
        case .gewoelbe: PlingyGewoelbeText.wert("plingy.modus.gewoelbe")
        case .turmwacht: PlingyTurmwachtText.wert("plingy.modus.turmwacht")
        case .kartenzug: PlingyKartenzugText.wert("plingy.modus.kartenzug")
        }
    }

    /// Schwarm und Gewölbe bewegen Plingy auf beiden Achsen; die übrigen Modi zielen nur waagerecht.
    public var zieltSenkrecht: Bool { self == .schwarm || self == .gewoelbe }

    /// Die eigene Perspektive jedes Modus. Die drei Bestandsmodi behalten ihre Kamera aus `PlingySpiel`; die drei
    /// neuen Modi bekommen eigene, ruhige Werte (Schwarm und Gewölbe ohne Neigung, weil dort auf beiden Achsen
    /// gezielt wird). Der Wechsel mischt sie mit `PlingySpiel.Blick.mischen`.
    public var blick: PlingySpiel.Blick {
        switch self {
        case .flug, .abwehr, .durchbruch:
            PlingySpiel.Blick.fuer(bestandsModus ?? .flug)
        case .schwarm: PlingySpiel.Blick(winkel: 1.5, skala: 1.02, neigung: 0, versatzY: 2, farbton: 0.4)
        case .duell: PlingySpiel.Blick(winkel: 0, skala: 1.0, neigung: -4, versatzY: -3, farbton: 0.7)
        // Der Raum füllt die volle Feldbreite (`PlingyGewoelbe.Feld`); Drehung oder Zoom schnitte seine Mauern an.
        case .gewoelbe: PlingySpiel.Blick(winkel: 0, skala: 1.0, neigung: 0, versatzY: 0, farbton: 0.15)
        // Türme werden auf Plätze getippt: ein ruhiger, gerader Blick, damit Platz und Finger übereinanderliegen.
        case .turmwacht: PlingySpiel.Blick(winkel: 0, skala: 1.0, neigung: 0, versatzY: 0, farbton: 0.55)
        // Karten werden unter dem Feld gespielt; der Tisch bleibt gerade und lesbar.
        case .kartenzug: PlingySpiel.Blick(winkel: 0, skala: 1.0, neigung: 0, versatzY: 0, farbton: 0.85)
        }
    }
}

// MARK: - A2: Reihenfolge einer Runde

/// Die Reihenfolge der spielbaren Modi. Sie kommt allein aus Seed und Rundennummer: gleicher Seed, gleiche Runde,
/// gleiche Reihenfolge. Innerhalb einer Runde kommt kein Modus zweimal vor, und der letzte Modus einer Runde ist nie der
/// erste der nächsten.
public nonisolated enum PlingyReihenfolge {
    public static func runde(_ runde: Int, saat: UInt64) -> [PlingyModus] {
        var reihe = roh(1, saat: saat)
        var index = 1
        let ziel = max(1, runde)
        while index < ziel {
            index += 1
            var naechste = roh(index, saat: saat)
            if naechste.first == reihe.last {
                // Eine feste, seedbestimmte Stelle tauscht mit dem ersten Platz: kein Zufall, keine Wiederholung.
                var zufall = PlingyZufall(saat: saat &+ UInt64(index) &* 0xD1B5_4A32_D192_ED03)
                let stelle = 1 + Int(zufall.naechste() % UInt64(naechste.count - 1))
                naechste.swapAt(0, stelle)
            }
            reihe = naechste
        }
        return reihe
    }

    /// Fisher-Yates über die spielbaren Modi, geseedet aus `saat` und Rundennummer.
    private static func roh(_ runde: Int, saat: UInt64) -> [PlingyModus] {
        var zufall = PlingyZufall(saat: saat &+ UInt64(max(1, runde)) &* 0x9E37_79B9_7F4A_7C15)
        var reihe = PlingyModus.spielbar
        guard reihe.count > 1 else { return reihe }
        for index in stride(from: reihe.count - 1, to: 0, by: -1) {
            let tausch = Int(zufall.naechste() % UInt64(index + 1))
            reihe.swapAt(index, tausch)
        }
        return reihe
    }
}

// MARK: - A3: Schwierigkeitskurve

/// Die Schwierigkeitskurve als reine Funktion Stufe → Parameter. Sie steigt anfangs spürbar, flacht mit dem
/// Logarithmus ab und hat eine feste Obergrenze; ab Stufe 20 ändert sich nichts mehr. Die Modi bekommen die gedeckelte
/// Modusstufe, damit ein später Durchlauf anspruchsvoll, aber immer spielbar bleibt.
public nonisolated struct PlingyKurve: Sendable, Equatable, Codable {
    /// Höchste Modusstufe. Ab hier ist die Kurve flach.
    public static let obergrenze = 10
    /// Ab dieser Runde steigt nichts mehr.
    public static let flachAb = 20

    /// Die Stufe, die die Modi tatsächlich spüren (1 … 10).
    public var modusStufe: Int
    /// Punkte werden mit der Stufe wertvoller; der Highscore bleibt über die Runden vergleichbar.
    public var punkteFaktor: Double

    public static func parameter(_ stufe: Int) -> PlingyKurve {
        let s = max(1, stufe)
        // Die Modusstufe erreicht ihre Obergrenze genau in Runde `flachAb` und bleibt danach fest:
        // 1, 3, 4, 5, 5, 6, 6, 7, 8, 8, … 10 ab Runde 20.
        let roh = 1 + Int((Double(obergrenze - 1) * log2(Double(s)) / log2(Double(flachAb))).rounded())
        let modusStufe = min(obergrenze, roh)
        return PlingyKurve(modusStufe: modusStufe,
                           punkteFaktor: min(3, 1 + 0.2 * Double(modusStufe - 1)))
    }
}

// MARK: - A4: Sterne und dauerhafte Startvorteile

/// Sterne sammelt man über Durchläufe: je bestandenem Boss und je gewonnenem Duell einen. Damit kauft man dauerhafte
/// Startvorteile; jede weitere Stufe kostet mehr, damit der Highscore vergleichbar bleibt.
public nonisolated struct PlingySterne: Sendable, Equatable, Codable {
    public nonisolated enum Vorteil: String, Sendable, Codable, Equatable, CaseIterable {
        /// Eine Karte mehr zur Auswahl nach einem gewonnenen Duell (1 aus 3 → 1 aus 4/5).
        case kartenAuswahl
        /// Ein Neuwurf der Perk-Wahl im Schwarm.
        case perkNeuwurf
        /// Ein zusätzliches Startleben.
        case startLeben
        /// Eine zusätzliche Startkarte im Deck.
        case startkarte
        /// Ein Schild zu Beginn des Durchlaufs (Konzept D.2 Nr. 4).
        case startSchild
        /// + 10 % Item-Chance je Stufe (Konzept D.2 Nr. 4).
        case itemGlueck

        public var hoechsteStufe: Int {
            switch self {
            case .kartenAuswahl, .itemGlueck: 2
            case .perkNeuwurf, .startkarte, .startSchild: 1
            case .startLeben: 3
            }
        }

        /// Bis zu dieser Stufe lässt sich kaufen. Startleben enden an der Lebensgrenze des Durchlaufs (#25); eine früher
        /// gekaufte höhere Stufe bleibt gültig (`hoechsteStufe`), wirkt aber nicht über die Grenze hinaus.
        public var kaufbareStufe: Int {
            switch self {
            case .startLeben: min(hoechsteStufe, PlingyDurchlauf.lebenGrenze - PlingyDurchlauf.lebenStart)
            default: hoechsteStufe
            }
        }

        /// Kosten der ersten Stufe; jede weitere Stufe kostet ein Vielfaches.
        public var grundKosten: Int {
            switch self {
            case .kartenAuswahl, .itemGlueck: 3
            case .perkNeuwurf, .startSchild: 4
            case .startLeben: 5
            case .startkarte: 6
            }
        }

        /// Der Modus, in dem allein der Vorteil wirkt; `nil` wirkt im ganzen Durchlauf.
        public var nurIn: PlingyModus? {
            switch self {
            case .kartenAuswahl, .startkarte: .duell
            case .perkNeuwurf: .schwarm
            case .startLeben, .startSchild, .itemGlueck: nil
            }
        }

        /// Was der Sternenladen anbietet: nur Vorteile, deren Modus im Spielfluss ist. Seit dem 26.11.2026 ist das Duell
        /// draußen, Karten-Auswahl und Startkarte würden also nichts bewirken. Gekaufte Stufen bleiben gespeichert.
        public static var imLaden: [Vorteil] {
            allCases.filter { $0.nurIn.map(PlingyModus.spielbar.contains) ?? true }
        }

        public var name: String { PlingyRundeText.wert("plingy.sterne.vorteil.\(rawValue)") }
        public var beschreibung: String { PlingyRundeText.wert("plingy.sterne.vorteil.\(rawValue).beschreibung") }
    }

    public static let schluessel = "messingno.plingy.sterne"
    public static let guthabenGrenze = 1_000_000

    /// Alle je verdienten Sterne.
    public private(set) var verdient: Int
    /// Alle je ausgegebenen Sterne.
    public private(set) var ausgegeben: Int
    /// Gekaufte Stufen je Vorteil.
    public private(set) var stufen: [Vorteil: Int]

    public init(verdient: Int = 0, ausgegeben: Int = 0, stufen: [Vorteil: Int] = [:]) {
        self.verdient = max(0, verdient)
        self.ausgegeben = max(0, ausgegeben)
        self.stufen = stufen.filter { $0.value > 0 }
    }

    /// Liest den gespeicherten Stand. Ohne eigenen Wert bleibt `PlingySterne()` der leere Stand.
    public init(defaults: UserDefaults) {
        self = Self.lesen(defaults)
    }

    public var guthaben: Int { max(0, verdient - ausgegeben) }

    public func stufe(_ vorteil: Vorteil) -> Int { min(vorteil.hoechsteStufe, max(0, stufen[vorteil] ?? 0)) }

    /// Was die nächste Stufe kostet; `nil`, wenn der Vorteil schon voll ausgebaut ist.
    public func naechsteKosten(_ vorteil: Vorteil) -> Int? {
        guard stufe(vorteil) < vorteil.kaufbareStufe else { return nil }
        return Self.kosten(vorteil, stufe: stufe(vorteil) + 1)
    }

    /// Die Kosten einer bestimmten Stufe. Jede Stufe kostet mehr als die vorige.
    public static func kosten(_ vorteil: Vorteil, stufe: Int) -> Int? {
        guard stufe >= 1, stufe <= vorteil.hoechsteStufe else { return nil }
        return vorteil.grundKosten * stufe
    }

    /// Sterne für einen bestandenen Boss oder ein gewonnenes Duell.
    @discardableResult
    public mutating func verdienen(_ anzahl: Int) -> Bool {
        guard anzahl > 0, verdient + anzahl <= Self.guthabenGrenze else { return false }
        verdient += anzahl
        return true
    }

    /// Kauft die nächste Stufe eines Vorteils, wenn das Guthaben reicht.
    @discardableResult
    public mutating func kaufe(_ vorteil: Vorteil) -> Bool {
        guard let kosten = naechsteKosten(vorteil), kosten <= guthaben else { return false }
        stufen[vorteil] = stufe(vorteil) + 1
        ausgegeben += kosten
        return true
    }

    // MARK: Wirkung im Durchlauf

    public var kartenAuswahl: Int { 3 + stufe(.kartenAuswahl) }
    public var perkNeuwurf: Bool { stufe(.perkNeuwurf) > 0 }
    public var startLeben: Int { stufe(.startLeben) }
    /// Die zusätzliche Startkarte: eine billige, verlässliche Karte.
    public var startkarte: PlingyDuell.Kartenart? { stufe(.startkarte) > 0 ? .funke : nil }

    // MARK: Grenzen

    public var istPlausibel: Bool {
        verdient >= 0 && verdient <= Self.guthabenGrenze
            && ausgegeben >= 0 && ausgegeben <= verdient
            // Die Stufen vor der Summe: ein fremder Stand mit Unsinnswerten wird verworfen, nicht ausgerechnet.
            && stufen.allSatisfy { $0.value >= 0 && $0.value <= $0.key.hoechsteStufe }
            && ausgegeben == Self.summe(stufen)
    }

    public static func summe(_ stufen: [Vorteil: Int]) -> Int {
        // Jede gekaufte Stufe kostet; die Summe ist der Preis aller Stufen, nicht nur der letzten.
        // Eine Stufe ≤ 0 kostet nichts (`1...0` wäre ein Laufzeitfehler, Review P1); über der höchsten Stufe gibt
        // es keinen Preis, die Spanne bleibt deshalb klein, auch für einen manipulierten Stand.
        stufen.reduce(0) { summe, eintrag in
            guard eintrag.value > 0 else { return summe }
            let stufenKosten = (1 ... min(eintrag.value, eintrag.key.hoechsteStufe)).compactMap { kosten(eintrag.key, stufe: $0) }
            return summe + stufenKosten.reduce(0, +)
        }
    }

    // MARK: Ablage

    public func speichern(defaults: UserDefaults = .standard) {
        guard istPlausibel, let daten = try? JSONEncoder().encode(self) else {
            defaults.removeObject(forKey: Self.schluessel)
            return
        }
        defaults.set(daten, forKey: Self.schluessel)
    }

    public static func lesen(_ defaults: UserDefaults) -> PlingySterne {
        guard let daten = defaults.data(forKey: schluessel),
              let stand = try? JSONDecoder().decode(PlingySterne.self, from: daten),
              stand.istPlausibel else { return PlingySterne() }
        return stand
    }

    /// Übernimmt einen fremden Sternestand, ohne eigene Sterne zu verlieren: verdiente und ausgegebene Sterne wachsen
    /// nur, gekaufte Stufen bleiben erhalten.
    public mutating func uebernehmen(_ fremd: PlingySterne) {
        guard fremd.istPlausibel else { return }
        verdient = max(verdient, fremd.verdient)
        for (vorteil, stufe) in fremd.stufen { stufen[vorteil] = max(self.stufe(vorteil), stufe) }
        ausgegeben = Self.summe(stufen)
        if ausgegeben > verdient { verdient = ausgegeben }
    }
}

// MARK: - A5: Spielstand

/// Der ganze Durchlauf als ein Stand: Seed, Moduszustände, Punkte, Leben, Perks, Deck, Waffen und Sterne. Er reist
/// über denselben Weg wie der Bestwert; der neuere Stand gewinnt, ein manipulierter wird verworfen.
public nonisolated struct PlingySpielstand: Sendable, Equatable, Codable {
    public nonisolated enum Zustand: String, Sendable, Codable, Equatable { case laeuft, pausiert }

    public nonisolated enum Geraet: String, Sendable, Codable, Equatable, CaseIterable {
        case mac = "Mac"
        case iPhone = "iPhone"
    }

    /// Wie beim Bestwert: alles außerhalb dieser Grenzen kann aus keinem echten Lauf stammen.
    public static let punkteGrenze = 1_000_000
    public static let rundenGrenze = 2000

    public var kennung: UUID
    public var saat: UInt64
    public var runde: Int
    public var modus: PlingyModus
    public var punkte: Int
    public var leben: Int
    /// Die Leben des Durchlaufs (Vertrag A7); nil in Ständen von vor der Rundenregel.
    public var durchlaufLeben: Int?
    public var verdienteSterne: Int
    public var sterneStufen: [PlingySterne.Vorteil: Int]
    public var perks: [PlingySchwarm.PerkStufe]
    public var deck: [PlingyDuell.Kartenart]
    public var waffen: [PlingyGewoelbe.Waffe]
    public var spiel: PlingySpiel?
    public var schwarm: PlingySchwarm?
    public var duell: PlingyDuell?
    public var gewoelbe: PlingyGewoelbe?
    /// Die laufende Turmwacht; nil in älteren Ständen und in anderen Modi.
    public var turmwacht: PlingyTurmwacht?
    /// Der laufende Kartenzug und das Deck des Durchlaufs (Rohwerte, damit eine neuere Karte nicht den Stand kippt).
    public var kartenzug: PlingyKartenzug?
    public var kartenzugDeck: [String]?
    public var geraet: Geraet
    /// Milliseconds since 1970, when this stand was written.
    public var stand: Int64
    public var zustand: Zustand
    /// Die getragene Waffe und die Stärkungen des Durchlaufs (Gewölbe).
    public var waffe: PlingyGewoelbe.Waffe
    public var staerkungen: [PlingyGewoelbe.Staerkung: Int]
    /// Herz-Splitter und ob die laufende Runde noch ohne Lebensverlust ist (#25); nil in älteren Ständen.
    public var herzSplitter: Int?
    public var rundeOhneVerlust: Bool?
    /// Die Rundengaben des Durchlaufs als Rohwerte (Konzept D.2); nil in älteren Ständen. Ein unbekannter Rohwert
    /// einer neueren Fassung bleibt im Stand stehen und wird beim Fortsetzen ausgelassen.
    public var rundengaben: [String]?
    /// Die schon gespielten Modi der laufenden Runde, für die Rundenbilanz; nil in älteren Ständen.
    public var rundenverlauf: [Modusergebnis]?
    /// Die Runde ist gespielt und ihre Bilanz noch offen; der Stand trägt dann keine Simulation.
    public var bilanzOffen: Bool?
    /// Lebensverluste im laufenden Modus und ob „Reserve“ in dieser Runde schon gewirkt hat.
    public var modusVerloren: Int?
    public var reserveBenutzt: Bool?

    public init(kennung: UUID, saat: UInt64, runde: Int, modus: PlingyModus, punkte: Int, leben: Int,
                durchlaufLeben: Int? = nil, verdienteSterne: Int, sterneStufen: [PlingySterne.Vorteil: Int],
                perks: [PlingySchwarm.PerkStufe], deck: [PlingyDuell.Kartenart],
                waffen: [PlingyGewoelbe.Waffe], spiel: PlingySpiel?, schwarm: PlingySchwarm?,
                duell: PlingyDuell?, gewoelbe: PlingyGewoelbe?, geraet: Geraet, stand: Int64,
                zustand: Zustand, waffe: PlingyGewoelbe.Waffe = .stakkato,
                staerkungen: [PlingyGewoelbe.Staerkung: Int] = [:], herzSplitter: Int? = nil,
                rundeOhneVerlust: Bool? = nil) {
        self.kennung = kennung
        self.saat = saat
        self.runde = runde
        self.modus = modus
        self.punkte = punkte
        self.leben = leben
        self.durchlaufLeben = durchlaufLeben
        self.verdienteSterne = verdienteSterne
        self.sterneStufen = sterneStufen
        self.perks = perks
        self.deck = deck
        self.waffen = waffen
        self.spiel = spiel
        self.schwarm = schwarm
        self.duell = duell
        self.gewoelbe = gewoelbe
        self.geraet = geraet
        self.stand = stand
        self.zustand = zustand
        self.waffe = waffe
        self.staerkungen = staerkungen
        self.herzSplitter = herzSplitter
        self.rundeOhneVerlust = rundeOhneVerlust
    }

    public var tag: Date { Date(timeIntervalSince1970: Double(stand) / 1000) }

    /// Was aus einem echten Lauf stammen kann. Ein Stand außerhalb dieser Grenzen wird an der Sync-Grenze verworfen.
    public var istPlausibel: Bool {
        runde >= 1 && runde <= Self.rundenGrenze
            && punkte >= 0 && punkte <= Self.punkteGrenze
            // Im Duell ist „leben" das Heldenleben (30), in den anderen Modi das Leben des Modus.
            // Die ältere Lebensgrenze bleibt plausibel, damit ein pausierter Lauf das Update übersteht (#25).
            && leben >= 0 && leben <= max(PlingyDurchlauf.standLebenGrenze, PlingyDuell.heldLebenSpieler)
            && (durchlaufLeben.map { $0 >= 0 && $0 <= PlingyDurchlauf.standLebenGrenze } ?? true)
            && (herzSplitter.map { $0 >= 0 && $0 < PlingyDurchlauf.splitterJeLeben } ?? true)
            && (rundengaben.map { $0.count <= PlingyRundengabe.hoechstens && Set($0).count == $0.count } ?? true)
            && (rundenverlauf.map { verlauf in
                verlauf.count <= PlingyModus.allCases.count
                    && verlauf.allSatisfy { $0.punkte >= 0 && $0.punkte <= Self.punkteGrenze
                        && $0.verloren >= 0 && $0.verloren <= PlingyDurchlauf.standLebenGrenze }
            } ?? true)
            && (modusVerloren.map { $0 >= 0 && $0 <= PlingyDurchlauf.standLebenGrenze } ?? true)
            && verdienteSterne >= 0 && verdienteSterne <= PlingySterne.guthabenGrenze
            && sterneStufen.allSatisfy { $0.value >= 0 && $0.value <= $0.key.hoechsteStufe }
            && verdienteSterne >= PlingySterne.summe(sterneStufen)
            && deck.count <= PlingyDuell.deckGrenze
            && deck.allSatisfy { PlingyDuell.Kartenart.alle.contains($0) }
            && !waffen.isEmpty && waffen.count <= PlingyGewoelbe.Waffe.allCases.count
            && Set(waffen).count == waffen.count
            && waffen.allSatisfy { PlingyGewoelbe.Waffe.allCases.contains($0) }
            && waffen.contains(waffe)
            && staerkungen.values.allSatisfy { $0 >= 0 && $0 <= PlingyGewoelbe.staerkeMax }
            && perks.count <= PlingySchwarm.Perk.allCases.count
            && perks.allSatisfy { $0.stapel > 0 && $0.stapel <= max($0.perk.stapelGrenze, PlingySchwarm.alteStapelGrenze) }
            && stand >= 0 && stand <= PlingyBestwertEintrag.datumGrenze
            && (spiel?.istPlausibel ?? true)
            && (schwarm?.istPlausibel ?? true)
            && (duell?.istPlausibel ?? true)
            && (gewoelbe?.istPlausibel ?? true)
            && (turmwacht?.istPlausibel ?? true)
            && (kartenzug?.istPlausibel ?? true)
            && (kartenzugDeck?.count ?? 0) <= PlingyKartenzug.deckGrenze
    }

    /// Einmalige Stichzeit (ms seit 1970, 26.11.2026 ≈ 17:52 MEZ): Nutzerwunsch, alle bis dahin gespeicherten Läufe zu
    /// verwerfen, als Durchbruch, Duell und Gewölbe aus dem Spielfluss gingen. Lokale Ablage und Sync lesen ältere
    /// Stände nicht mehr, auf jedem Gerät; ein neuer Lauf überschreibt sie.
    public static let gueltigAb: Int64 = 1_795_698_722_000
    public var istAktuell: Bool { stand >= Self.gueltigAb }

    /// Der Stand als kleine Datenmenge. Ein kaputter oder manipulierter Stand wird beim Laden verworfen.
    public var daten: Data? { try? JSONEncoder().encode(self) }

    public init?(spielstand: Data) {
        guard let geladen = try? JSONDecoder().decode(PlingySpielstand.self, from: Self.ohnePing(spielstand)),
              geladen.istPlausibel else { return nil }
        self = geladen
    }

    /// Umschreib-Vorstufe für Stände aus dem gelöschten Modus `ping` (U4, Konzept F.3): Nennt das JSON
    /// `"modus":"ping"`, fallen die Simulationen weg, die schon erspielten Ping-Punkte zählen wie bei einem Abbruch
    /// mit, und der Stand beginnt beim ersten Modus seiner Runde. Kennung, Leben, Gaben, Deck und Waffen bleiben.
    /// Lokale Ablage und Sync lesen beide hier; jeder andere Stand geht unverändert durch.
    static func ohnePing(_ daten: Data) -> Data {
        guard var objekt = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              objekt["modus"] as? String == "ping",
              let saat = (objekt["saat"] as? NSNumber)?.uint64Value,
              let runde = (objekt["runde"] as? NSNumber)?.intValue, runde >= 1, runde <= rundenGrenze,
              let punkte = (objekt["punkte"] as? NSNumber)?.intValue, (0 ... punkteGrenze).contains(punkte)
        else { return daten }
        // Unplausible Simulationspunkte verwerfen den Stand wie früher die Prüfung der Ping-Simulation.
        let simulation = ((objekt["spiel"] as? [String: Any])?["punkte"] as? NSNumber)?.intValue ?? 0
        guard (0 ... punkteGrenze).contains(simulation) else { return daten }
        let faktor = PlingyKurve.parameter(runde).punkteFaktor
        objekt["punkte"] = min(punkteGrenze, punkte + Int((Double(simulation) * faktor).rounded()))
        objekt["modus"] = PlingyReihenfolge.runde(runde, saat: saat)[0].rawValue
        for simulationsFeld in ["spiel", "schwarm", "duell", "gewoelbe", "turmwacht", "kartenzug"] { objekt[simulationsFeld] = nil }
        return (try? JSONSerialization.data(withJSONObject: objekt)) ?? daten
    }

    /// Zusammenführen wie beim Bestwert: der neuere Stand gewinnt, gleicher Zeitstempel behält den lokalen. Ein neuerer
    /// Stand eines anderen Geräts gilt als „anderswo fortgesetzt“; das erste Gerät spielt ihn nicht noch einmal.
    public static func zusammenfuehren(lokal: PlingySpielstand?,
                                       fremd: PlingySpielstand?) -> PlingySpielstandErgebnis? {
        let eigen = lokal.flatMap { $0.istPlausibel ? $0 : nil }
        let anderer = fremd.flatMap { $0.istPlausibel ? $0 : nil }
        switch (eigen, anderer) {
        case (nil, nil):
            return nil
        case (let eigen?, nil):
            return PlingySpielstandErgebnis(stand: eigen, anderswoFortgesetzt: false)
        case (nil, let anderer?):
            return PlingySpielstandErgebnis(stand: anderer, anderswoFortgesetzt: false)
        case (let eigen?, let anderer?):
            guard anderer.stand > eigen.stand else {
                return PlingySpielstandErgebnis(stand: eigen, anderswoFortgesetzt: false)
            }
            return PlingySpielstandErgebnis(stand: anderer, anderswoFortgesetzt: anderer.geraet != eigen.geraet)
        }
    }
}

/// Ergebnis des Zusammenführens: der gültige Stand und ob er anderswo fortgesetzt wurde.
public nonisolated struct PlingySpielstandErgebnis: Sendable, Equatable {
    public var stand: PlingySpielstand
    public var anderswoFortgesetzt: Bool

    public init(stand: PlingySpielstand, anderswoFortgesetzt: Bool) {
        self.stand = stand
        self.anderswoFortgesetzt = anderswoFortgesetzt
    }
}

// MARK: - Grenzen der Bestandssimulation

extension PlingySpiel {
    /// Was ein geladener Stand aus einem echten Lauf enthalten kann.
    public var istPlausibel: Bool {
        stufe >= 1 && stufe <= 1000
            // Startleben aus den Sternen heben die Obergrenze des Modus an.
            && leben >= 0 && leben <= PlingyDurchlauf.standLebenGrenze
            && punkte >= 0 && punkte <= PlingySpielstand.punkteGrenze
            && zeit.isFinite && zeit >= 0 && zeit < 100_000
            && flug.fortschritt >= 0 && abwehr.fortschritt >= 0
            && flug.saeulen.count <= 40 && abwehr.gegner.count <= 200 && abwehr.geschosse.count <= 200
            && durchbruch.ziegel.count <= 200 && durchbruch.funken.count <= 200
            // Die Felder aus „Plingy Excitement“: Mehrfachball, Power-ups, Effekte und der Takt-Rest.
            && durchbruch.baelle.count <= 64 && durchbruch.powerUps.count <= 64
            && durchbruch.baelle.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.vx.isFinite && $0.vy.isFinite }
            && restzeit.isFinite && restzeit >= 0 && restzeit <= 1
            && effektZeit.isFinite && effektZeit >= 0 && effektZeit < 100_000
            && effekte.istPlausibel
    }
}

extension PlingyDuell {
    public var istPlausibel: Bool {
        stufe >= 1 && stufe <= 1000
            && spielerLeben >= 0 && spielerLeben <= 1000
            && kiLeben >= 0 && kiLeben <= 1000
            && spielerDeck.count <= Self.deckGrenze
            && spielerFeld.count <= Self.feldGrenze && kiFeld.count <= Self.feldGrenze
            && spielerHand.count <= Self.handGrenze && kiHand.count <= Self.handGrenze
    }
}

// MARK: - Wörter der Runde

public nonisolated enum PlingyRundeText {
    public static let schluessel: [String] = [
        "plingy.modus.duell",
        "plingy.runde",
        "plingy.runde.wert",
        "plingy.runde.pause",
        "plingy.runde.verlassen",
        "plingy.runde.fortsetzen",
        "plingy.runde.anderswo",
        "plingy.sterne",
        "plingy.sterne.wert",
        "plingy.sterne.guthaben",
        "plingy.sterne.kaufen",
        "plingy.sterne.voll",
    ] + PlingySterne.Vorteil.allCases.flatMap { vorteil in
        ["plingy.sterne.vorteil.\(vorteil.rawValue)",
         "plingy.sterne.vorteil.\(vorteil.rawValue).beschreibung"]
    } + PlingyRundengabe.schluessel

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }

    /// Die Fortschrittszeile des HUD, wenn der Moduszustand fehlt: Hinter der Bilanz ist die Runde geschafft, das ist
    /// der letzte sinnvolle Stand; sonst bleibt die Zeile leer, statt einen Platzhalter zu zeigen.
    static func fortschrittOhneModus(_ lauf: PlingyDurchlauf) -> String {
        lauf.zustand == .bilanz ? format("plingy.bilanz.titel", "\(lauf.runde)") : ""
    }
}

/// Der lokale Ablageplatz des Spielstands. Er hält genau einen Stand; kaputte Daten werden verworfen.
public nonisolated struct PlingySpielstandAblage {
    public static let schluessel = "messingno.plingy.spielstand"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func lesen() -> PlingySpielstand? {
        guard let daten = defaults.data(forKey: Self.schluessel) else { return nil }
        guard let stand = PlingySpielstand(spielstand: daten), stand.istAktuell else {
            defaults.removeObject(forKey: Self.schluessel)
            return nil
        }
        return stand
    }

    public func schreiben(_ stand: PlingySpielstand?) {
        guard let stand, let daten = stand.daten else {
            defaults.removeObject(forKey: Self.schluessel)
            return
        }
        defaults.set(daten, forKey: Self.schluessel)
    }
}
