import Foundation

// MARK: - Rundengaben (Konzept D.2 Nr. 2)

/// Eine Rundengabe wirkt bis zum Ende des Durchlaufs in allen Modi, die ihre Mechanik haben. Nach jeder Runde wählt
/// man eine aus bis zu drei; jede gibt es einmal, ein Durchlauf trägt höchstens vier.
public nonisolated enum PlingyRundengabe: String, Sendable, Codable, Equatable, CaseIterable {
    /// Jeder Modus beginnt mit einem Schild (im Durchbruch das Fangnetz).
    case starkerStart
    /// Item-Chance × 1,25.
    case sammler
    /// Kombos und Ketten starten bei ×2.
    case zaehler
    /// Einmal je Runde kostet ein Lebensverlust einen Herz-Splitter statt eines Lebens.
    case reserve

    public static let hoechstens = 4
    /// So viele stehen nach einer Runde zur Wahl, solange noch so viele fehlen.
    public static let angebotGroesse = 3
    public static let sammlerFaktor = 1.25

    public var name: String { PlingyText.wert("plingy.rundengabe.\(rawValue)") }
    public var beschreibung: String { PlingyText.wert("plingy.rundengabe.\(rawValue).beschreibung") }

    /// Das Kurzzeichen in der Gabenleiste.
    public var kurz: String {
        switch self {
        case .starkerStart: "SS"
        case .sammler: "SA"
        case .zaehler: "×2"
        case .reserve: "RE"
        }
    }

    /// Die Texte der Runde aus X1: Gaben, Bilanz und Sturmrunde.
    static let schluessel: [String] = allCases.flatMap {
        ["plingy.rundengabe.\($0.rawValue)", "plingy.rundengabe.\($0.rawValue).beschreibung"]
    } + [
        "plingy.bilanz.titel",
        "plingy.bilanz.modus.perfekt",
        "plingy.bilanz.modus.verloren",
        "plingy.bilanz.zeile",
        "plingy.bilanz.summe",
        "plingy.bilanz.verloren",
        "plingy.bilanz.perfekt",
        "plingy.bilanz.wahl",
        "plingy.bilanz.weiter",
        "plingy.bilanz.sturm",
        "plingy.einblendung.sturm",
        "plingy.einblendung.reserve",
        "plingy.einblendung.herzmarke",
        "plingy.runde.sturm",
    ]
}

// MARK: - Was die Runde jedem Modus mitgibt

/// Die Werte, die Rundengaben, Sterne und Sturmrunde einem Modus zum Start mitgeben. Der Durchlauf rechnet sie aus;
/// jede Simulation trägt ihre eigene Kopie, damit ein fortgesetzter Stand dieselben Regeln spielt.
public nonisolated struct PlingyRundenwerte: Sendable, Equatable, Codable {
    /// Faktor auf die Item-Chance: „Sammler“ × 1,25, „Item-Glück“ + 10 % je Stufe.
    public var itemFaktor = 1.0
    /// „Zähler“: Kombos und Ketten starten bei ×2.
    public var zaehler = false
    /// Sturmrunde: der Boss des Modus beginnt in Phase 2.
    public var sturm = false
    /// „Reserve“ steht bereit: der nächste Lebensverlust in diesem Modus kostet einen Herz-Splitter statt eines Lebens.
    public var reserve = false
    /// Die Reserve hat gewirkt; der Durchlauf zieht den Splitter ab und löscht das Zeichen.
    public var reserveVerbraucht = false

    public init(itemFaktor: Double = 1, zaehler: Bool = false, sturm: Bool = false, reserve: Bool = false) {
        self.itemFaktor = itemFaktor
        self.zaehler = zaehler
        self.sturm = sturm
        self.reserve = reserve
    }

    private enum CodingKeys: String, CodingKey { case itemFaktor, zaehler, sturm, reserve, reserveVerbraucht }

    /// Fehlende Felder lesen sich als „ohne Wirkung“, damit ein Stand mit weniger Feldern lesbar bleibt.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Mehr als „Sammler“ mit zwei Stufen „Item-Glück“ (1,25 × 1,2) kann kein echter Lauf tragen.
        let faktor = try c.decodeIfPresent(Double.self, forKey: .itemFaktor) ?? 1
        itemFaktor = faktor.isFinite ? min(1.5, max(1, faktor)) : 1
        zaehler = try c.decodeIfPresent(Bool.self, forKey: .zaehler) ?? false
        sturm = try c.decodeIfPresent(Bool.self, forKey: .sturm) ?? false
        reserve = try c.decodeIfPresent(Bool.self, forKey: .reserve) ?? false
        reserveVerbraucht = try c.decodeIfPresent(Bool.self, forKey: .reserveVerbraucht) ?? false
    }

    /// Fängt die Reserve diesen Lebensverlust ab? Dann ist sie für den Modus verbraucht.
    mutating func reserveFaengtAb() -> Bool {
        guard reserve else { return false }
        reserve = false
        reserveVerbraucht = true
        return true
    }
}

extension Optional where Wrapped == PlingyRundenwerte {
    /// Die Reserve einer Simulation, die auch ohne Rundenwerte (älterer Stand, Labor) antwortet.
    mutating func reserveFaengtAb() -> Bool {
        guard var werte = self, werte.reserveFaengtAb() else { return false }
        self = werte
        return true
    }
}

// MARK: - Die Wirkung in den Modi

extension PlingySpiel {
    /// Gibt den drei Bestandsmodi die Werte der Runde. `schild` legt das Schild des Modus an: die Schildfunke im
    /// Flug, das Schild der Abwehr und im Durchbruch das Fangnetz, das den Ball einmal vom Boden zurückwirft.
    mutating func rundenwerteSetzen(_ werte: PlingyRundenwerte, schild: Bool) {
        rundenwerte = werte
        rundenwerteVerteilen()
        flug.funkenkette = flug.kettenStart
        abwehr.serieReissen()
        durchbruch.kombo = durchbruch.komboStart
        guard schild else { return }
        switch modus {
        case .flug: flug.schild = true
        case .abwehr: abwehr.hilfen.schild = true
        case .durchbruch: durchbruch.fangnetz = true
        }
    }

    /// Die Szenen lesen Item-Faktor und Zähler aus ihrer eigenen Kopie. Sie wird nicht gespeichert und vor jedem
    /// festen Schritt erneuert, weil ein Neuaufbau der Szene (neue Wand, Rückkehr in den Flug) sie verwirft.
    mutating func rundenwerteVerteilen() {
        guard let werte = rundenwerte else { return }
        flug.rundenwerte = werte
        abwehr.hilfen.rundenwerte = werte
        durchbruch.rundenwerte = werte
    }
}

extension PlingySpiel.Flug {
    /// „Zähler“: die Funkenkette beginnt bei drei, also schon bei ×2.
    var kettenStart: Int { rundenwerte?.zaehler == true ? 3 : 0 }
    var itemFaktor: Double { rundenwerte?.itemFaktor ?? 1 }
}

extension PlingySpiel.Abwehr {
    /// „Zähler“: die Trefferserie beginnt an der Schwelle, ab der sie doppelt zählt.
    var serieStart: Int { hilfen.rundenwerte?.zaehler == true ? Self.serieAb : 0 }
    var itemFaktor: Double { hilfen.rundenwerte?.itemFaktor ?? 1 }
}

extension PlingySpiel.Durchbruch {
    /// „Zähler“: die Kombo beginnt bei einer Stufe, jeder Ziegel zählt also von Anfang an 2.
    var komboStart: Int { rundenwerte?.zaehler == true ? Self.komboStufe : 0 }

    /// „Sammler“ und „Item-Glück“: Items fallen im Durchbruch aus jedem Glitch-Ziegel. Der Faktor über 1 ist deshalb
    /// die Chance, dass auch ein anderer zerbrochener Ziegel eines fallen lässt, bezogen auf den Anteil der
    /// Glitch-Ziegel einer Wand (rund ein Neuntel).
    var zusatzItemChance: Double { ((rundenwerte?.itemFaktor ?? 1) - 1) / 9 }
}

extension PlingySchwarm {
    mutating func rundenwerteSetzen(_ werte: PlingyRundenwerte, schild: Bool) {
        rundenwerte = werte
        if schild { spieler.schild = true }
    }

    var itemFaktor: Double { rundenwerte?.itemFaktor ?? 1 }
}

extension PlingyGewoelbe {
    /// Das Schild der Runde fängt im ersten Raum einen Treffer ab, wie die Schildstärkung. In der Sturmrunde beginnt
    /// der Schlund in Phase 2; der Hüter hat keine zweite Phase.
    mutating func rundenwerteSetzen(_ werte: PlingyRundenwerte, schild: Bool) {
        rundenwerte = werte
        if schild { schilde += 1 }
        if werte.sturm, let letzter = raeume.indices.last { raeume[letzter].boss?.sturm = true }
    }
}
