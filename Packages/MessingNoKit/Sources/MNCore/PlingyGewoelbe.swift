import Foundation

/// Plingy: „Gewölbe“ — ein kleiner Raum-Dungeon in Draufsicht. Vier bis sechs Räume hängen als Gang aneinander, in
/// jedem Raum warten Gegner, und erst wenn der Raum leer ist, geht die Tür zum nächsten auf. Unterwegs liegen Waffen
/// und Stärkungen, der letzte Raum gehört dem Schlund. Alles ist eine reine, geseedete Simulation: gleicher Seed,
/// gleicher Gang; der ganze Zustand ist ein Spielstand (`Codable`). Keine Ansicht, keine Grafik.
///
/// Eigene Regeln: ein Raum ist 120 × 120 Einheiten groß, die Ansicht zeigt immer genau einen Raum. Plingy läuft nur,
/// geschossen wird von selbst auf das nächste Ziel in Reichweite. Schaden nimmt er durch Berührung und durch
/// feindliche Schüsse. Die vier eigenen Waffen sind Stakkato (der einfache Startschuss), Streuschuss (Fächer),
/// Durchschlag (durch Gegner hindurch) und Bumerang (trifft auf dem Hin- und dem Rückweg).
///
/// Bahn G1 (Konzept C.6): acht Gegnerarten (`PlingyGewoelbe+Gegner.swift`), Säulen und Stachelfelder
/// (`PlingyGewoelbe+Hindernisse.swift`), der Schlund mit zweiter Phase und der Hüter als zweiter Boss
/// (`PlingyGewoelbe+Boss.swift`).
public nonisolated struct PlingyGewoelbe: Sendable, Equatable, Codable {
    // MARK: Raum und Regeln

    public static let raumBreite = 120.0
    public static let raumHoehe = 120.0
    public static let lebenStart = 4
    /// So oft lässt sich eine Stärkung im selben Durchlauf stapeln.
    public static let staerkeMax = 6
    /// Der längste Takt aller Waffen: die Obergrenze für den Schusszähler im Spielstand.
    static let taktMax = Waffe.allCases.map { regel($0).takt }.max() ?? 1
    /// So hoch reicht die Stufe; die Kurve ist dort längst gedeckelt, ein Spielstand bleibt lesbar.
    public static let stufeMax = 1000
    /// So hoch darf der Punktestand höchstens steigen; darüber wird nicht weitergezählt.
    public static let punkteMax = 1_000_000_000
    /// Punkte für einen geleerten Raum und für den besiegten Schlund.
    public static let raumBonus = 10
    public static let bossBonus = 50
    /// Die Mauer am Rand, in der auch die Türen sitzen.
    static let rand = 5.0

    static let spielerHalb = 3.5
    static let spielerTempo = 64.0
    static let tempoProStaerkung = 9.0
    static let angriffReichweite = 58.0
    static let unverwundbarDauer = 1.3
    static let fundRadius = 6.0
    static let tuerRadius = 8.0
    static let kugelRadius = 1.5

    // MARK: Schwierigkeitskurve

    /// Der Schwierigkeitsfaktor einer Stufe: steigt anfangs deutlich, flacht danach ab und hat eine feste Obergrenze.
    /// Die reine Funktion `stufe → Faktor` ist der ganze Vertrag zwischen Stufe und Spielparametern.
    public static func stufenFaktor(_ stufe: Int) -> Double {
        let s = Double(max(1, stufe))
        return min(3.0, 1 + 0.45 * log2(s))
    }

    // MARK: Zustand

    public nonisolated enum Zustand: String, Codable, Sendable, Equatable {
        case bereit, laeuft, vorbei
    }

    public nonisolated enum Ergebnis: String, Codable, Sendable, Equatable {
        case gewonnen, verloren
    }

    /// Die Waffen und ihre Regeln stehen in `PlingyGewoelbe+Waffen.swift`, die Stärkungen in
    /// `PlingyGewoelbe+Staerkungen.swift`.

    /// Was in einem Raum liegt.
    public nonisolated enum Fund: Codable, Sendable, Equatable {
        case waffe(Waffe)
        case staerkung(Staerkung)

        public var name: String {
            switch self {
            case let .waffe(waffe): waffe.name
            case let .staerkung(staerkung): staerkung.name
            }
        }
    }

    public nonisolated struct Gegenstand: Codable, Sendable, Equatable {
        public internal(set) var fund: Fund
        public internal(set) var x: Double
        public internal(set) var y: Double
    }

    /// Die Seite eines Raums, an der die Tür zum nächsten Raum sitzt.
    public nonisolated enum Seite: String, Codable, Sendable, Equatable, CaseIterable {
        case nord, ost, sued, west

        public var name: String { PlingyGewoelbeText.seitenName(self) }
    }

    public nonisolated struct Tuer: Codable, Sendable, Equatable {
        public internal(set) var seite: Seite
        public internal(set) var offen = false

        /// Der Mittelpunkt der Tür in Raumkoordinaten.
        public var mitte: (x: Double, y: Double) {
            switch seite {
            case .nord: (PlingyGewoelbe.raumBreite / 2, PlingyGewoelbe.rand)
            case .sued: (PlingyGewoelbe.raumBreite / 2, PlingyGewoelbe.raumHoehe - PlingyGewoelbe.rand)
            case .ost: (PlingyGewoelbe.raumBreite - PlingyGewoelbe.rand, PlingyGewoelbe.raumHoehe / 2)
            case .west: (PlingyGewoelbe.rand, PlingyGewoelbe.raumHoehe / 2)
            }
        }
    }

    /// Die acht Gegnerarten; ihre Werte und ihr Verhalten stehen in `PlingyGewoelbe+Gegner.swift`.
    public nonisolated enum Gegnerart: String, Codable, Sendable, Equatable, CaseIterable {
        case krabbler, speier, waechter, huepfer, turm, minenleger, teiler, beschwoerer

        public var name: String { PlingyGewoelbeText.gegnerName(self) }
    }

    public nonisolated struct Gegner: Codable, Sendable, Equatable {
        public internal(set) var kennung: Int
        public internal(set) var art: Gegnerart
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var leben: Int
        public internal(set) var maxLeben: Int
        public internal(set) var halbmesser: Double
        public internal(set) var tempo: Double
        /// Der Takt der Art: Zeit bis zum nächsten Schuss, Sprung, zur nächsten Mine oder zum nächsten Ruf.
        public internal(set) var schussBis = 0.0
        public internal(set) var punkte: Int
        /// Hüpfer im Sprung: der Landepunkt, an dem sein Schatten liegt; sonst `nil`.
        public internal(set) var zielX: Double?
        public internal(set) var zielY: Double?
        /// Die Kennung des Beschwörers, der diesen Krabbler gerufen hat; er stirbt mit ihm.
        public internal(set) var herr: Int?
        /// Halber Schaden, der noch nicht als ganzer Lebenspunkt fällig war (0 … 1).
        public internal(set) var schadensRest = 0.0
    }

    /// Eine Mine des Minenlegers: scharf nach `minenScharfNach`, weg nach `minenDauer`.
    public nonisolated struct Mine: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var alter = 0.0
        /// Die Kennung des Minenlegers, der sie gelegt hat.
        public internal(set) var leger: Int

        public var scharf: Bool { alter >= PlingyGewoelbe.minenScharfNach }
    }

    /// Eine Säule: ein Block von 10 × 10 Einheiten, der Bewegung und Geschosse aufhält.
    public nonisolated struct Saeule: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
    }

    /// Ein Stachelfeld von 12 × 12 Einheiten: eine Sekunde harmlos, eine Sekunde scharf, im eigenen Versatz.
    public nonisolated struct Stachelfeld: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var versatz: Double

        /// Die Stelle im Zyklus: 0 … 1 harmlos, 1 … 2 scharf.
        func lage(_ zeit: Double) -> Double {
            (zeit + versatz).truncatingRemainder(dividingBy: 2 * PlingyGewoelbe.stachelWechsel)
        }

        public func scharf(_ zeit: Double) -> Bool { lage(zeit) >= PlingyGewoelbe.stachelWechsel }

        /// Die letzte halbe Sekunde vor dem Scharfwerden: das Feld blinkt.
        public func warnt(_ zeit: Double) -> Bool {
            let lage = lage(zeit)
            return lage >= PlingyGewoelbe.stachelWechsel - PlingyGewoelbe.stachelWarnung
                && lage < PlingyGewoelbe.stachelWechsel
        }
    }

    /// Die zwei Bosse; welcher im letzten Raum wartet, legt der Seed fest (der Hüter erst ab Stufe 6).
    public nonisolated enum Bossart: String, Codable, Sendable, Equatable, CaseIterable {
        case schlund, hueter

        public var textSchluessel: String {
            self == .schlund ? "plingy.gewoelbe.boss" : "plingy.gewoelbe.boss.hueter"
        }

        public var name: String { PlingyGewoelbeText.wert(textSchluessel) }
    }

    /// Was der Boss gerade tut. Schlund: `ruhe` oder `sprung` (sein Schatten liegt am Landepunkt). Hüter: `ruhe`
    /// (die Platten kreisen), `warnung` (er zeigt die Stoßrichtung), `stoss`, `offen` (ohne Schilde).
    public nonisolated enum Bosstakt: String, Codable, Sendable, Equatable {
        case ruhe, sprung, warnung, stoss, offen
    }

    /// Der Herr des letzten Raums. Der Schlund läuft auf Plingy zu und schießt einen Fächer; der Hüter trägt vier
    /// kreisende Schildplatten und stößt vor. Regeln in `PlingyGewoelbe+Boss.swift`.
    public nonisolated struct Boss: Codable, Sendable, Equatable {
        public internal(set) var x = PlingyGewoelbe.raumBreite / 2
        public internal(set) var y = 42.0
        public internal(set) var leben: Int
        public internal(set) var maxLeben: Int
        public internal(set) var halbmesser = 9.0
        public internal(set) var schussBis = 2.0
        /// Die eigene Uhr des Bosses; aus ihr folgt der Umlauf der Schildplatten.
        public internal(set) var phase = 0.0
        public internal(set) var art: Bossart = .schlund
        public internal(set) var takt: Bosstakt = .ruhe
        /// Zeit bis zum nächsten Taktwechsel; negativ, solange der Schlund noch keinen Sprung geplant hat.
        public internal(set) var taktBis = -1.0
        /// Schlund im Sprung: der Landepunkt. Hüter in Warnung und Stoß: die Stoßrichtung (Einheitsvektor).
        public internal(set) var zielX = 0.0
        public internal(set) var zielY = 0.0
        /// Halber Schaden, der noch nicht als ganzer Lebenspunkt fällig war (0 … 1).
        public internal(set) var schadensRest = 0.0
        /// Sturmrunde (Konzept D.2): der Schlund beginnt in Phase 2. Optional, damit ein älterer Stand lesbar bleibt.
        public internal(set) var sturm: Bool? = nil
    }

    public nonisolated struct Spieler: Codable, Sendable, Equatable {
        public internal(set) var x = PlingyGewoelbe.raumBreite / 2
        public internal(set) var y = PlingyGewoelbe.raumHoehe / 2
    }

    public nonisolated struct Kugel: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var vx: Double
        public internal(set) var vy: Double
        public internal(set) var schaden: Double
        /// So viele Gegner trifft sie noch, bevor sie vergeht.
        public internal(set) var restTreffer: Int
        /// Der Bumerang: Zeit bis zum Umkehrpunkt, danach fliegt er heim.
        public internal(set) var wendeBis = 0.0
        public internal(set) var heimweg = false
        /// Kennungen, die dieser Schuss auf dem aktuellen Weg schon getroffen hat.
        public internal(set) var getroffen: [Int] = []
        /// Die Waffe, aus der der Schuss kommt: sie bestimmt Sprung, Abpraller, Bogen und Nachlenken.
        public internal(set) var waffe: Waffe = .stakkato
        /// Der Mörser: Restflugzeit bis zum Einschlag und der Punkt, an dem er einschlägt.
        public internal(set) var bogenBis = 0.0
        public internal(set) var zielX = 0.0
        public internal(set) var zielY = 0.0
        /// Das Sägeblatt: so viele Abpraller an der Wand bleiben ihm noch.
        public internal(set) var abpraller = 0
        /// Der Funkenbogen: so viele Sprünge hat er schon gemacht.
        public internal(set) var spruenge = 0
    }

    public nonisolated struct Feindschuss: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var vx: Double
        public internal(set) var vy: Double
    }

    /// Der Typ eines Raums (Konzept D.1): ein Kampf, eine Elite mit verstärktem Gegner und sicherer Stärkung, eine
    /// Truhe mit einer Waffe ohne Kampf oder eine Ruhe, die einmal je Durchgang ein Leben heilt. Die Raumkarte zeigt ihn.
    public nonisolated enum Raumtyp: String, Codable, Sendable, Equatable, CaseIterable {
        case kampf, elite, truhe, ruhe

        public var name: String { PlingyGewoelbeText.raumtypName(self) }

        /// In diesem Raum wird gekämpft; Truhe und Ruhe sind leer.
        public var hatKampf: Bool { self == .kampf || self == .elite }
    }

    /// Ein Raum mit seinen Gegnern, seinen Fundstücken und der Tür zum nächsten Raum.
    public nonisolated struct Raum: Codable, Sendable, Equatable {
        public internal(set) var spalte: Int
        public internal(set) var reihe: Int
        /// Fehlt im letzten Raum: dort wartet der Schlund statt einer Tür.
        public internal(set) var tuer: Tuer?
        public internal(set) var gegner: [Gegner] = []
        public internal(set) var funde: [Gegenstand] = []
        public internal(set) var boss: Boss?
        public internal(set) var besucht = false
        public internal(set) var saeulen: [Saeule] = []
        public internal(set) var stachelfelder: [Stachelfeld] = []
        public internal(set) var typ: Raumtyp = .kampf

        public var istBossraum: Bool { tuer == nil }

        /// Ein Raum ist leer, wenn keine Gegner mehr stehen; im Bossraum, wenn der Schlund liegt.
        public var geleert: Bool {
            if istBossraum { return boss == nil }
            return gegner.isEmpty
        }
    }

    /// Die Durchlaufwerte: was das Gewölbe in den nächsten Modus mitnimmt (Vertrag A4).
    public nonisolated struct Durchlaufwerte: Codable, Sendable, Equatable {
        public var waffen: [Waffe]
        /// Die gerade getragene Waffe; die Liste allein sagt nicht, welche zuletzt in der Hand war.
        public var waffe: Waffe
        public var staerkungen: [Staerkung: Int]
        public var punkte: Int
        public var raum: Int
        public var stufe: Int

        public init(waffen: [Waffe] = [.stakkato], waffe: Waffe = .stakkato,
                    staerkungen: [Staerkung: Int] = [:],
                    punkte: Int = 0, raum: Int = 0, stufe: Int = 1) {
            self.waffen = waffen
            self.waffe = waffe
            self.staerkungen = staerkungen
            self.punkte = punkte
            self.raum = raum
            self.stufe = stufe
        }
    }

    // MARK: Laufender Zustand

    public internal(set) var zustand: Zustand = .bereit
    public internal(set) var ergebnis: Ergebnis?
    public internal(set) var stufe: Int
    public internal(set) var zeit = 0.0
    public internal(set) var punkte = 0
    public internal(set) var leben = PlingyGewoelbe.lebenStart
    public internal(set) var maxLeben = PlingyGewoelbe.lebenStart
    /// Das aus den Sternen gekaufte Startleben; es bleibt bei Lebens-Stärkungen erhalten.
    public internal(set) var startLebenBonus = 0
    /// Die gerade getragene Waffe und alle Waffen dieses Durchlaufs.
    public internal(set) var waffe: Waffe = .stakkato
    public internal(set) var waffen: [Waffe] = [.stakkato]
    public internal(set) var staerkungen: [Staerkung: Int] = [:]
    /// Eine gefundene Waffe, die auf „NEHMEN“ oder „BEHALTEN“ wartet. Solange sie wartet, steht die Simulation.
    public internal(set) var waffenwahl: Waffe?
    /// Die Ruhe eines Raums heilt nur einmal je Durchgang.
    public internal(set) var ruheGeheilt = false
    /// Ob Plingy in diesem Durchgang schon ein Leben verloren hat: Nur dann heilt eine Ruhe. Der eine Leben, das
    /// der Durchlauf weniger mitbringt als der Raum-Dungeon, gilt nicht als verloren (Konzept B.2).
    public internal(set) var verlorenImLauf = false
    /// Die Schildstärkung: so viele Treffer fängt sie in diesem Raum noch ab.
    public internal(set) var schilde = 0
    /// Was die Runde des Durchlaufs diesem Gewölbe mitgibt (Konzept D.2); nil im Labor und in älteren Ständen.
    public internal(set) var rundenwerte: PlingyRundenwerte? = nil
    public internal(set) var raum = 0
    public internal(set) var raeume: [Raum] = []
    public internal(set) var spieler = Spieler()
    public internal(set) var kugeln: [Kugel] = []
    public internal(set) var feindschuesse: [Feindschuss] = []
    public internal(set) var minen: [Mine] = []
    public internal(set) var besiegt = 0

    let saat: UInt64
    var zufall: GewoelbeZufall
    var naechsteKennung = 1
    var angriffBis = 0.0
    var unverwundbarBis = 0.0
    /// Die Art des Bosses, festgehalten beim Erzeugen des Gangs: Name und Ende bleiben nach seinem Fall bekannt.
    var gemerkteBossart: Bossart = .schlund

    public init(saat: UInt64 = UInt64.random(in: 1 ... .max), stufe: Int = 1) {
        self.saat = saat
        self.stufe = min(Self.stufeMax, max(1, stufe))
        self.zufall = GewoelbeZufall(saat: saat)
    }

    // MARK: Abgeleitete Werte

    public var aktuellerRaum: Raum? { raeume.indices.contains(raum) ? raeume[raum] : nil }

    public var faktor: Double { Self.stufenFaktor(stufe) }

    /// Der Stand einer Stärkung, gedeckelt.
    public func staerke(_ staerkung: Staerkung) -> Int {
        min(Self.staerkeMax, staerkungen[staerkung] ?? 0)
    }

    public var tempo: Double { Self.spielerTempo + Self.tempoProStaerkung * Double(staerke(.tempo)) }

    public var schaden: Double { Self.regel(waffe).schaden + Double(staerke(.schaden)) }

    public var verwundbar: Bool { zeit >= unverwundbarBis }

    /// Eine gefundene Waffe hält den Lauf an, bis „NEHMEN“ oder „BEHALTEN“ entschieden ist.
    public var wartetAufWahl: Bool { waffenwahl != nil }

    public var modusName: String { PlingyGewoelbeText.wert("plingy.modus.gewoelbe") }

    /// Der Boss dieses Gangs, auch nach seinem Ende: Der letzte Raum merkt sich die Art nicht mehr, der Seed schon.
    public var bossart: Bossart { raeume.last?.boss?.art ?? gemerkteBossart }

    /// Die Tür des aktuellen Raums ist offen, sobald der Raum leer ist.
    public var tuerOffen: Bool { aktuellerRaum?.tuer?.offen ?? false }

    public var durchlaufwerte: Durchlaufwerte {
        Durchlaufwerte(waffen: waffen, waffe: waffe, staerkungen: staerkungen,
                       punkte: punkte, raum: raum, stufe: stufe)
    }

    /// Übernimmt das gekaufte Startleben aus den Sternen. Es erhöht das Höchstleben und heilt um den Zuwachs.
    /// Die Leben des Durchlaufs (Vertrag A7): Sie gelten auch hier; der Höchstwert wächst mit, wenn der Durchlauf mehr
    /// mitbringt, als der Raum-Dungeon von sich aus hätte.
    public mutating func durchlaufLebenUebernehmen(_ wert: Int) {
        maxLeben = min(PlingyDurchlauf.lebenGrenze, max(maxLeben, wert))
        leben = min(maxLeben, max(1, wert))
    }

    public mutating func setzeStartLebenBonus(_ bonus: Int) {
        let neu = min(PlingySterne.Vorteil.startLeben.hoechsteStufe, max(0, bonus))
        guard neu != startLebenBonus else { return }
        let zuwachs = neu - startLebenBonus
        startLebenBonus = neu
        maxLeben = max(1, maxLeben + zuwachs)
        leben = min(maxLeben, max(1, leben + max(0, zuwachs)))
    }

    // MARK: Durchlauf und Spielstand

    /// Übernimmt Waffen, Stärkungen und Punkte eines laufenden Durchlaufs, damit sie beim Moduswechsel erhalten
    /// bleiben. Die Stufe gehört zum Lauf: sie wird nur übernommen, solange er noch nicht läuft — sonst stünde die
    /// bereits erzeugte Gegnerschaft auf einer anderen Stufe als die Bewegung und das Feuer.
    public mutating func uebernimm(_ werte: Durchlaufwerte) {
        var neueWaffen: [Waffe] = []
        for waffe in werte.waffen where !neueWaffen.contains(waffe) { neueWaffen.append(waffe) }
        if !neueWaffen.contains(.stakkato) { neueWaffen.insert(.stakkato, at: 0) }
        waffen = neueWaffen
        waffe = neueWaffen.contains(werte.waffe) ? werte.waffe : (neueWaffen.last ?? .stakkato)
        staerkungen = werte.staerkungen.mapValues { min(Self.staerkeMax, max(0, $0)) }.filter { $0.value > 0 }
        maxLeben = Self.lebenStart + staerke(.leben) + startLebenBonus
        leben = min(maxLeben, max(leben, 1))
        punkte = min(Self.punkteMax, max(0, werte.punkte))
        if zustand != .laeuft { stufe = min(Self.stufeMax, max(1, werte.stufe)) }
    }

    /// Der ganze Zustand als Spielstand. Ein kaputter oder manipulierter Stand wird beim Laden verworfen.
    public var spielstand: Data? {
        try? JSONEncoder().encode(self)
    }

    public init?(spielstand: Data) {
        guard let geladen = try? JSONDecoder().decode(PlingyGewoelbe.self, from: spielstand),
              geladen.istPlausibel else { return nil }
        self = geladen
    }

    // MARK: Übergänge

    /// Ein frischer Lauf im ersten Raum. Waffen, Stärkungen und Punkte gehören dem Durchlauf und bleiben erhalten
    /// (Vertrag A4); die Räume entstehen auf der Stufe des Laufs.
    public mutating func starten() {
        zustand = .laeuft
        ergebnis = nil
        zeit = 0
        besiegt = 0
        spieler = Spieler()
        kugeln = []
        feindschuesse = []
        minen = []
        naechsteKennung = 1
        angriffBis = 0
        unverwundbarBis = 0
        raum = 0
        waffenwahl = nil
        ruheGeheilt = false
        verlorenImLauf = false
        schilde = staerke(.schild)
        if waffen.isEmpty { waffen = [.stakkato] }
        if !waffen.contains(.stakkato) { waffen.insert(.stakkato, at: 0) }
        if !waffen.contains(waffe) { waffe = .stakkato }
        maxLeben = Self.lebenStart + staerke(.leben) + startLebenBonus
        leben = maxLeben
        zufall = GewoelbeZufall(saat: saat)
        raeume = Self.erzeugeRaeume(zufall: &zufall, stufe: stufe, kennung: &naechsteKennung)
        gemerkteBossart = raeume.last?.boss?.art ?? .schlund
        raeume[0].besucht = true
    }

    /// Ein Schritt der Simulation: Bewegung, eigenes Feuer, Kugeln, Gegner, Hindernisse, Fundstücke und die Tür.
    public mutating func schritt(dt: Double, eingabe: GewoelbeEingabe = GewoelbeEingabe()) {
        guard zustand == .laeuft else { return }
        let dt = min(max(dt, 0), 0.05)
        guard dt > 0 else { return }

        zeit += dt
        spielerSchritt(dt: dt, zielX: eingabe.zielX, zielY: eingabe.zielY)
        angriff(dt: dt)
        kugelnSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        gegnerSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        fundeSchritt()
        tuerSchritt()
    }
}

/// Was der Spieler in einem Bild tut: ein Zielpunkt im Raum.
public nonisolated struct GewoelbeEingabe: Sendable, Equatable {
    public var zielX: Double?
    public var zielY: Double?

    public init(zielX: Double? = nil, zielY: Double? = nil) {
        self.zielX = zielX
        self.zielY = zielY
    }
}

/// SplitMix64 wie im übrigen Spiel, hier aber selbst `Codable`: ein Spielstand trägt den Zufallsstand mit.
nonisolated struct GewoelbeZufall: Sendable, Equatable, Codable {
    private var zustand: UInt64

    init(saat: UInt64) {
        zustand = saat &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func naechste() -> UInt64 {
        zustand = zustand &+ 0x9E37_79B9_7F4A_7C15
        var wert = zustand
        wert = (wert ^ (wert >> 30)) &* 0xBF58_476D_1CE4_E5B9
        wert = (wert ^ (wert >> 27)) &* 0x94D0_49BB_1331_11EB
        return wert ^ (wert >> 31)
    }

    mutating func doppel() -> Double {
        Double(naechste() >> 11) / Double(1 << 53)
    }
}

extension PlingyGewoelbe {
    /// Wirkzeiten und Gabenleiste dieses Modus im HUD (U5). Noch leer; die Inhalte kommen aus Bahn G.
    var hudInhalt: PlingyHUDInhalt { .leer }
}
