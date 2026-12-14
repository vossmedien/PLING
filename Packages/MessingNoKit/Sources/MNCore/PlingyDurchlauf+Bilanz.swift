import Foundation

// MARK: - Rundenbilanz (Konzept D.2 Nr. 2)

/// Was nach dem letzten Modus einer Runde zu sehen ist: Punkte je Modus, verlorene Leben, perfekte Modi, der Bonus
/// der Runde und die Rundengaben zur Wahl. Solange sie offen ist, steht der Durchlauf (`Zustand.bilanz`).
public nonisolated struct PlingyRundenbilanz: Sendable, Equatable, Codable {
    public nonisolated struct Zeile: Sendable, Equatable, Codable, Identifiable {
        public var modus: PlingyModus
        public var punkte: Int
        public var verloren: Int

        public var id: String { modus.rawValue }
        /// Ein Modus ohne Lebensverlust.
        public var perfekt: Bool { verloren == 0 }
    }

    /// Was das Ende der Runde bringt (#25): ein Leben für die perfekte Runde, sonst ein Herz-Splitter; drei Splitter
    /// ergeben ein Leben, und ein Leben über der Grenze wird zu Punkten.
    public nonisolated enum Bonus: Sendable, Equatable, Codable {
        case leben
        case lebenAusSplittern
        case splitter(Int)
        case punkte(Int)
    }

    public var runde: Int
    public var zeilen: [Zeile]
    public var bonus: Bonus
    /// Die Rundengaben zur Wahl; leer, wenn der Durchlauf schon alle trägt.
    public var angebot: [PlingyRundengabe]
    /// Die nächste Runde ist eine Sturmrunde.
    public var sturmFolgt: Bool

    public var punkte: Int { zeilen.reduce(0) { $0 + $1.punkte } }
    public var verloren: Int { zeilen.reduce(0) { $0 + $1.verloren } }
    public var perfekteModi: Int { zeilen.count { $0.perfekt } }
}

extension PlingyDurchlauf {
    // MARK: Sturmrunde (Konzept D.2 Nr. 3)

    /// Jede fünfte Runde: die Bosse der Echtzeit-Modi beginnen in Phase 2, dafür zählen die Punkte der Runde × 1,5.
    public static let sturmJede = 5
    public static let sturmPunkteFaktor = 1.5

    public static func istSturmrunde(_ runde: Int) -> Bool { runde > 0 && runde % sturmJede == 0 }
    public var istSturmrunde: Bool { Self.istSturmrunde(runde) }

    // MARK: Punkteskala (Konzept B.3)

    /// Der Faktor auf die Punkte des laufenden Modus: die Skala des Modus, die Kurve der Runde und die Sturmrunde.
    public var modusPunkteFaktor: Double {
        modus.punkteSkala * kurve.punkteFaktor * (istSturmrunde ? Self.sturmPunkteFaktor : 1)
    }

    // MARK: Rundengaben

    public func hat(_ gabe: PlingyRundengabe) -> Bool { rundengaben.contains(gabe) }

    /// Die Werte, die der nächste Modusstart mitbekommt.
    var rundenwerte: PlingyRundenwerte {
        PlingyRundenwerte(
            itemFaktor: (hat(.sammler) ? PlingyRundengabe.sammlerFaktor : 1) * sterne.itemFaktor,
            zaehler: hat(.zaehler),
            sturm: istSturmrunde,
            reserve: reserveBereit)
    }

    /// „Reserve“ wirkt einmal je Runde und nur, solange ein Herz-Splitter da ist, der den Verlust tragen kann.
    var reserveBereit: Bool { hat(.reserve) && !reserveBenutzt && herzSplitter > 0 }

    /// Nach dem Aufbau eines Modus: Schild, Item-Faktor, Zähler, Sturm und Reserve gehen in seine Simulation.
    mutating func rundenwerteAnwenden() {
        let werte = rundenwerte
        let schild = hat(.starkerStart) || startSchildOffen
        startSchildOffen = false
        switch modus {
        case .flug, .abwehr, .durchbruch: spiel?.rundenwerteSetzen(werte, schild: schild)
        case .schwarm: schwarm?.rundenwerteSetzen(werte, schild: schild)
        case .gewoelbe: gewoelbe?.rundenwerteSetzen(werte, schild: schild)
        // Das Duell hat weder Items noch Ketten, und die Sturmrunde gilt für das Bossduell nicht (Konzept C.5).
        case .duell: if schild { duell?.heldSchild = true }
        case .turmwacht: turmwacht?.rundenwerteSetzen(werte, schild: schild)
        case .kartenzug: kartenzug?.rundenwerteSetzen(werte, schild: schild)
        }
    }

    /// Hat die Reserve im laufenden Modus einen Lebensverlust abgefangen, kostet das hier den Herz-Splitter. Die
    /// Runde gilt danach nicht mehr als perfekt: der Treffer ist geschehen.
    mutating func reserveAbrechnen() {
        guard spiel?.rundenwerte?.reserveVerbraucht == true || schwarm?.rundenwerte?.reserveVerbraucht == true
                || gewoelbe?.rundenwerte?.reserveVerbraucht == true else { return }
        spiel?.rundenwerte?.reserveVerbraucht = false
        schwarm?.rundenwerte?.reserveVerbraucht = false
        gewoelbe?.rundenwerte?.reserveVerbraucht = false
        reserveVerbrauchen()
    }

    mutating func reserveVerbrauchen() {
        herzSplitter = max(0, herzSplitter - 1)
        reserveBenutzt = true
        rundeOhneVerlust = false
        ereignisse.append(.schildGebrochen)
        effekte.einblenden("plingy.einblendung.reserve", art: .info, dauer: 1.6)
    }

    /// Die Splitter haben sich mitten im Modus geändert (Bonuswahl im Schwarm): Die Reserve des laufenden Modus
    /// folgt ihnen, damit sie nie ohne Splitter wirkt und ein neuer Splitter sie scharf schaltet.
    mutating func reserveNachfuehren() {
        let bereit = reserveBereit
        spiel?.rundenwerte?.reserve = bereit
        schwarm?.rundenwerte?.reserve = bereit
        gewoelbe?.rundenwerte?.reserve = bereit
    }

    /// Die Gaben, die nach dieser Runde zur Wahl stehen: bis zu drei der noch fehlenden, vom Seed gemischt.
    func rundengabenAngebot() -> [PlingyRundengabe] {
        guard rundengaben.count < PlingyRundengabe.hoechstens else { return [] }
        var offen = PlingyRundengabe.allCases.filter { !rundengaben.contains($0) }
        var zufall = PlingyZufall(saat: saat ^ (UInt64(runde) &* 0xA24B_AED4_963E_E407))
        for index in stride(from: offen.count - 1, to: 0, by: -1) {
            offen.swapAt(index, Int(zufall.naechste() % UInt64(index + 1)))
        }
        return Array(offen.prefix(PlingyRundengabe.angebotGroesse))
    }

    // MARK: Bilanz

    /// Der Bonus, den das Ende der laufenden Runde bringt; `rundeAbrechnen` zahlt genau ihn aus.
    var rundenBonus: PlingyRundenbilanz.Bonus {
        if !rundeOhneVerlust, herzSplitter + 1 < Self.splitterJeLeben { return .splitter(herzSplitter + 1) }
        if leben < Self.lebenGrenze { return rundeOhneVerlust ? .leben : .lebenAusSplittern }
        return .punkte(Int((Double(Self.ueberschussPunkte) * kurve.punkteFaktor).rounded()))
    }

    /// Öffnet die Bilanz nach dem letzten Modus der Runde. Der Wechsel in die nächste Runde beginnt erst, wenn sie
    /// geschlossen ist; bis dahin steht das Bild des letzten Modus still.
    mutating func bilanzOeffnen() {
        // Höchstens eine Zeile je Modus: ein übernommener fremder Stand kann ältere Einträge derselben Runde tragen.
        let zeilen = verlauf.filter { $0.runde == runde }.suffix(reihenfolge.count).map {
            PlingyRundenbilanz.Zeile(modus: $0.modus, punkte: $0.punkte, verloren: $0.verloren)
        }
        bilanz = PlingyRundenbilanz(runde: runde, zeilen: zeilen, bonus: rundenBonus,
                                    angebot: rundengabenAngebot(), sturmFolgt: Self.istSturmrunde(runde + 1))
        zustand = .bilanz
        neuwurfBenutzt = false
        effekte.regen(starten: Self.wechselDauer)
    }

    /// Wählt eine der angebotenen Rundengaben und schließt die Bilanz.
    @discardableResult
    public mutating func rundengabeWaehlen(_ index: Int) -> Bool {
        guard zustand == .bilanz, let offen = bilanz, offen.angebot.indices.contains(index) else { return false }
        rundengaben.append(offen.angebot[index])
        bilanzSchliessen()
        return true
    }

    /// Schließt eine Bilanz ohne Angebot (der Durchlauf trägt schon alle Rundengaben).
    @discardableResult
    public mutating func bilanzWeiter() -> Bool {
        guard zustand == .bilanz, bilanz?.angebot.isEmpty ?? true else { return false }
        bilanzSchliessen()
        return true
    }

    private mutating func bilanzSchliessen() {
        bilanz = nil
        reserveBenutzt = false
        beginneWechsel()
    }

    /// Nur Labor und Tests: schließt die Bilanz, ohne eine Rundengabe zu nehmen (für Tests anderer Regeln).
    public mutating func laborBilanzSchliessen() {
        guard zustand == .bilanz else { return }
        bilanzSchliessen()
    }

    /// Nur Labor und Tests: gibt dem Durchlauf diese Rundengaben und wendet sie auf den laufenden Modus an.
    public mutating func laborRundengaben(_ gaben: [PlingyRundengabe]) {
        rundengaben = Array(gaben.prefix(PlingyRundengabe.hoechstens))
        rundenwerteAnwenden()
    }

    /// Nur Labor und Tests: öffnet die Bilanz der laufenden Runde mit festen Zeilen für ein Bild.
    public mutating func laborBilanz(gaben: [PlingyRundengabe] = [], verloren: Int = 1) {
        guard zustand == .laeuft, wechsel == nil else { return }
        rundengaben = Array(gaben.prefix(PlingyRundengabe.hoechstens))
        verlauf = reihenfolge.enumerated().map { platz, modus in
            Modusergebnis(runde: runde, modus: modus, gewonnen: true, punkte: 84 + 11 * ((platz * 5) % 4),
                          verloren: platz == 2 ? verloren : 0)
        }
        punkte = verlauf.reduce(0) { $0 + $1.punkte }
        rundeOhneVerlust = verloren == 0
        index = reihenfolge.count - 1
        effekte.einblendung = nil
        bilanzOeffnen()
    }
}

extension PlingyModus {
    /// Die Punkteskala (Konzept B.3): Jeder Modus soll auf Stufe 1 rund 100 Punkte je Durchgang bringen, und keiner
    /// mehr als 30 % oder weniger als 10 % der Punkte einer Runde. Die Faktoren gleichen aus, was die Modi von sich
    /// aus zählen (Bot, 96 Seeds, Stufe 1: Flug 61, Abwehr 67, Durchbruch 68, Schwarm 147, Duell 60, Gewölbe 172). Die
    /// Turmwacht kam mit Faktor 1,0 auf 28 % einer Runde aus vier Modi (fair 25 %), bei 0,9 auf 27,9 %, daher 0,8. Der
    /// Kartenzug kam mit 1,0 auf 12 % einer Runde aus fünf Modi (fair 20 %), daher 1,8.
    public var punkteSkala: Double {
        switch self {
        case .flug: 1.6
        case .abwehr, .durchbruch: 1.5
        case .schwarm: 0.7
        case .duell: 1.6
        case .gewoelbe: 0.6
        case .turmwacht: 0.8
        case .kartenzug: 1.8
        }
    }
}

extension PlingySpielstand {
    /// Die Runde, in der dieser Stand weitergeht. Ein Stand mit offener Rundenbilanz nennt schon die nächste Runde
    /// (damit eine Fassung vor X1 nichts doppelt wertet); fortgesetzt wird er in der Bilanz der gespielten.
    public var gespielteRunde: Int { bilanzOffen == true && runde > 1 ? runde - 1 : runde }
}

extension PlingySterne {
    // MARK: Wirkung der neuen Vorteile (Konzept D.2 Nr. 4)

    /// „Startschild“: ein Schild zu Beginn des Durchlaufs.
    public var startSchild: Bool { stufe(.startSchild) > 0 }
    /// „Item-Glück“: + 10 % Item-Chance je Stufe.
    public var itemFaktor: Double { 1 + 0.1 * Double(stufe(.itemGlueck)) }
}
