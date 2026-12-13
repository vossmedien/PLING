import Foundation

// MARK: - Items, Trefferserie und Sturmwelle der Abwehr (Konzept C.2/D.1)

extension PlingySpiel.Abwehr {
    public nonisolated enum Item: String, Sendable, Equatable, Codable, CaseIterable {
        case doppelschuss, schnellfeuer, schild, rauschloescher, durchschuss

        /// Die Stufe, ab der das Item fallen kann (Konzept C.2).
        public var abStufe: Int {
            switch self {
            case .doppelschuss, .schnellfeuer, .schild: 1
            case .rauschloescher: 3
            case .durchschuss: 4
            }
        }

        /// Wie lange die Wirkung hält; 0 für die Items, die sofort wirken.
        public var dauer: Double {
            switch self {
            case .doppelschuss: 8
            case .schnellfeuer: 6
            case .durchschuss: 6
            case .schild, .rauschloescher: 0
            }
        }

        /// Kurzzeichen im HUD, höchstens drei Zeichen.
        public var kurz: String {
            switch self {
            case .doppelschuss: "DS"
            case .schnellfeuer: "SF"
            case .schild: "SD"
            case .rauschloescher: "RL"
            case .durchschuss: "DG"
            }
        }

        public var nameKey: String { "plingy.item.\(rawValue)" }
        public var name: String { PlingyText.wert(nameKey) }
    }

    /// Ein gefundenes Item, das mit Tempo 20 sinkt und beim Berühren aufgenommen wird.
    public nonisolated struct Fund: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var item: Item

        public init(x: Double, y: Double, item: Item) {
            (self.x, self.y, self.item) = (x, y, item)
        }
    }

    /// Alles, was Items, Trefferserie und Sturmwelle am Zustand der Abwehr ändern.
    public nonisolated struct Hilfen: Sendable, Equatable, Codable {
        public var funde: [Fund] = []
        public var doppelschuss = 0.0
        public var schnellfeuer = 0.0
        public var durchschuss = 0.0
        public var schild = false
        /// Treffer in Folge; fünf verdoppeln die Punkte.
        public var serie = 0
        public var serieAktiv = false
        /// Sturmwelle: Restzeit der Ansage (-1: keine), offene Pixel, gelaufen.
        public var welleBis = -1.0
        public var welleOffen = 0
        public var welleGelaufen = false
        /// Item-Faktor und Zähler der Runde (Konzept D.2); nil im Labor und in älteren Ständen.
        var rundenwerte: PlingyRundenwerte?

        public init() {}
    }

    // MARK: Regeln (C.2)

    public static let itemChance = 0.12
    public static let fundTempo = 20.0
    public static let serieAb = 5
    public static let welleAbPixel = 8
    public static let welleAnsage = 2.0
    public static let wellePixel = 6
    public static let doppelschussVersatz = 3.0
    public static let schnellfeuerTakt = 0.6
    public static let durchschussZiele = 2
    public static let rauschloescherTreffer = 3

    func itemWurf(stufe: Int, zufall: inout PlingyZufall) -> Item? {
        guard zufall.doppel() < Self.itemChance * itemFaktor else { return nil }
        let moeglich = Item.allCases.filter { $0.abStufe <= stufe }
        guard !moeglich.isEmpty else { return nil }
        return moeglich[min(moeglich.count - 1, Int(zufall.doppel() * Double(moeglich.count)))]
    }

    mutating func fundeSchritt(dt: Double, plingyX: Double, stufe: Int, bericht: inout Bericht) {
        var bleiben: [Fund] = []
        for var fund in hilfen.funde {
            fund.y += Self.fundTempo * dt
            if fund.y > PlingySpiel.feldHoehe - 4 { continue }
            if fund.y >= 148, abs(fund.x - plingyX) <= 9 {
                itemNehmen(fund.item, stufe: stufe, bericht: &bericht)
                continue
            }
            bleiben.append(fund)
        }
        hilfen.funde = bleiben
    }

    mutating func itemNehmen(_ item: Item, stufe: Int, bericht: inout Bericht) {
        bericht.itemGenommen = true
        switch item {
        case .doppelschuss: hilfen.doppelschuss = item.dauer
        case .schnellfeuer: hilfen.schnellfeuer = item.dauer
        case .durchschuss: hilfen.durchschuss = item.dauer
        case .schild: hilfen.schild = true
        case .rauschloescher:
            gegner = []
            geschosse = []
            if var b = boss {
                b.treffer = max(0, b.treffer - Self.rauschloescherTreffer)
                b.blitz = 0.18
                if b.treffer <= 0 {
                    boss = nil
                    bericht.bossBesiegt = true
                } else {
                    boss = b
                }
            }
        }
    }

    mutating func wirkzeitenSchritt(dt: Double, bericht: inout Bericht) {
        func rest(_ wert: inout Double) {
            guard wert > 0 else { return }
            wert = max(0, wert - dt)
            if wert == 0 { bericht.itemAbgelaufen = true }
        }
        rest(&hilfen.doppelschuss)
        rest(&hilfen.schnellfeuer)
        rest(&hilfen.durchschuss)
    }

    /// Nach dem achten Pixel wird die Welle zwei Sekunden angesagt; dann sinken sechs Pixel in V-Form.
    mutating func wellenSchritt(dt: Double, bericht: inout Bericht) {
        guard boss == nil else { return }
        if hilfen.welleBis < 0, !hilfen.welleGelaufen, erschienen >= Self.welleAbPixel {
            hilfen.welleBis = Self.welleAnsage
            bericht.welle = true
        }
        guard hilfen.welleBis >= 0 else { return }
        hilfen.welleBis -= dt
        guard hilfen.welleBis <= 0 else { return }
        hilfen.welleBis = -1
        hilfen.welleGelaufen = true
        for (index, dx) in [-15.0, -9, -3, 3, 9, 15].enumerated() {
            var pixel = PlingySpiel.Gegner(art: .spam, x: min(92, max(8, 50 + dx)), y: -6 - abs(dx) * 1.2,
                                           magenta: index % 2 == 0)
            pixel.welle = true
            gegner.append(pixel)
        }
        hilfen.welleOffen = Self.wellePixel
    }

    mutating func trefferSerie() {
        hilfen.serie += 1
        if hilfen.serie >= Self.serieAb { hilfen.serieAktiv = true }
    }

    mutating func serieReissen() {
        hilfen.serie = serieStart
        hilfen.serieAktiv = serieStart >= Self.serieAb
    }

    func punkte(_ wert: Int) -> Int { hilfen.serieAktiv ? wert * 2 : wert }

    /// Ein Wellenpixel ist gefallen: die letzte Lücke belohnt sicher mit einem Item.
    mutating func wellePunktGefallen(x: Double, y: Double) {
        guard hilfen.welleOffen > 0 else { return }
        hilfen.welleOffen -= 1
        guard hilfen.welleOffen == 0 else { return }
        hilfen.funde.append(Fund(x: min(92, max(8, x)), y: y, item: .durchschuss))
    }

    /// Der Schuss des Spielers: Doppelschuss zwei nebeneinander, Schnellfeuer kürzerer Takt,
    /// Durchschuss bis zu drei Ziele.
    mutating func feuer(stufe: Int) {
        let durch = hilfen.durchschuss > 0 ? Self.durchschussZiele : 0
        if hilfen.doppelschuss > 0 {
            geschosse.append(PlingySpiel.Geschoss(x: max(4, x - Self.doppelschussVersatz), y: 162, vy: -95,
                                                  feindlich: false, durchschlag: durch))
            geschosse.append(PlingySpiel.Geschoss(x: min(96, x + Self.doppelschussVersatz), y: 162, vy: -95,
                                                  feindlich: false, durchschlag: durch))
        } else {
            geschosse.append(PlingySpiel.Geschoss(x: x, y: 162, vy: -95, feindlich: false, durchschlag: durch))
        }
        let takt = max(0.28, 0.5 - 0.04 * Double(stufe - 1))
        schussBis = takt * (hilfen.schnellfeuer > 0 ? Self.schnellfeuerTakt : 1)
    }

    /// Der HUD-Inhalt (U5): laufende Wirkzeiten mit Restbalken und das gehaltene Schild.
    var hudInhalt: PlingyHUDInhalt {
        var zeiten: [PlingyHUDInhalt.Wirkzeit] = []
        for (item, rest) in [(Item.doppelschuss, hilfen.doppelschuss), (.schnellfeuer, hilfen.schnellfeuer),
                             (.durchschuss, hilfen.durchschuss)] where rest > 0 {
            zeiten.append(.init(kurz: item.kurz, name: item.name, rest: rest, dauer: item.dauer))
        }
        let gaben: [PlingyHUDInhalt.Gabe] = hilfen.schild
            ? [.init(kurz: Item.schild.kurz, name: Item.schild.name, stapel: 1)] : []
        return PlingyHUDInhalt(wirkzeiten: zeiten, gaben: gaben)
    }
}

// MARK: - Labor (nur Bilder und Tests)

extension PlingySpiel {
    /// Lab and tests only: a defence scene with spam pixels in flight, so the picture shows the mode and not an empty field.
    public mutating func labAbwehrSzene() {
        guard zustand == .laeuft else { return }
        springe(zu: .abwehr, punkte: 15)
        abwehr.gegner = [
            Gegner(x: 26, y: 60, breite: 8, hoehe: 6, magenta: true),
            Gegner(x: 62, y: 96, breite: 8, hoehe: 6, magenta: false),
            Gegner(x: 80, y: 132, breite: 8, hoehe: 6, magenta: true),
        ]
        abwehr.geschosse = [
            Geschoss(x: 50, y: 120, vy: -95, feindlich: false),
            Geschoss(x: 50, y: 88, vy: -95, feindlich: false),
        ]
    }

    /// Lab and tests only: one enemy of each new kind (the Klotz with one crack, the Störer about to fire).
    public mutating func labAbwehrGegner(stufe: Int = 5) {
        guard zustand == .laeuft else { return }
        springe(zu: .abwehr, punkte: 24, stufe: stufe)
        var klotz = Gegner(art: .klotz, x: 64, y: 104)
        klotz.treffer = 2
        var stoerer = Gegner(art: .stoerer, x: 34, y: Abwehr.stoererHoehe)
        stoerer.takt = 0.3
        abwehr.gegner = [Gegner(art: .zickzack, x: 22, y: 128), klotz, Gegner(art: .zwilling, x: 80, y: 74), stoerer,
                         Gegner(art: .teil, x: 52, y: 140)]
        abwehr.geschosse = [Geschoss(x: 64, y: 140, vy: -95, feindlich: false),
                            Geschoss(x: 34, y: 92, vy: 60, feindlich: true)]
        abwehr.gesehen = Gegner.Art.sonderArten.map(\.rawValue)
    }

    /// Lab and tests only: Funde, Wirkzeiten und Schild für ein Belegbild.
    public mutating func labAbwehrItems() {
        guard zustand == .laeuft else { return }
        springe(zu: .abwehr, punkte: 40, stufe: 4)
        abwehr.hilfen.funde = [Abwehr.Fund(x: 30, y: 120, item: .doppelschuss),
                               Abwehr.Fund(x: 56, y: 100, item: .schild),
                               Abwehr.Fund(x: 76, y: 136, item: .durchschuss)]
        abwehr.hilfen.doppelschuss = 6
        abwehr.hilfen.schnellfeuer = 4
        abwehr.hilfen.schild = true
        abwehr.hilfen.serie = 5
        abwehr.hilfen.serieAktiv = true
        abwehr.gegner = [Gegner(art: .zickzack, x: 24, y: 96), Gegner(art: .klotz, x: 68, y: 76)]
        abwehr.geschosse = [Geschoss(x: 47, y: 120, vy: -95, feindlich: false),
                            Geschoss(x: 53, y: 120, vy: -95, feindlich: false)]
    }

    /// Lab and tests only: brings the Rauschkönig without waiting for Schwelle B.
    public mutating func labBoss() {
        abwehr.fortschritt = Self.schwelleAbwehr
        abwehr.bossErscheinen(stufe: stufe)
    }

    /// Lab and tests only: the Rauschkönig standing in `phase` (2 or 3), with his shots of that phase in flight.
    public mutating func labBossPhase(_ phase: Int) {
        guard zustand == .laeuft else { return }
        springe(zu: .abwehr, punkte: 40, stufe: phase >= 3 ? 4 : 1)
        labBoss()
        guard var boss = abwehr.boss else { return }
        boss.auftritt = 0
        boss.treffer = phase >= 3 ? max(1, boss.maxTreffer / 6) : boss.maxTreffer * 2 / 5
        boss.phase = Boss.phase(treffer: boss.treffer, maxTreffer: boss.maxTreffer, phasen: boss.phasen)
        boss.kroneBlitz = 0.18
        abwehr.boss = boss
        if phase >= 3 {
            abwehr.geschosse = Abwehr.faecher(x: boss.x, y: boss.y + boss.hoehe / 2).map {
                Geschoss(x: $0.x + $0.vx * 0.5, y: $0.y + $0.vy * 0.5, vy: $0.vy, feindlich: true, vx: $0.vx)
            }
        } else {
            abwehr.geschosse = [Geschoss(x: boss.x - 12, y: boss.y + 30, vy: 52, feindlich: true),
                                Geschoss(x: boss.x - 12, y: boss.y + 17, vy: 52, feindlich: true)]
            abwehr.gegner = [Gegner(art: .spam, x: boss.x - 10, y: boss.y + 34),
                             Gegner(art: .spam, x: boss.x + 10, y: boss.y + 34)]
        }
        abwehr.geschosse.append(Geschoss(x: boss.x, y: boss.y + 30, vy: -95, feindlich: false))
    }
}
