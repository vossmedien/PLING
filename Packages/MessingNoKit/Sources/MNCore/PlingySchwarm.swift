import Foundation

/// Plingy: „Schwarm“ — der Überlebensmodus. Gegnerwellen strömen von den Rändern auf Plingy zu, er schießt von selbst,
/// der Spieler bewegt ihn nur. Besiegte Gegner lassen Erfahrung und gelegentlich einen Gegenstand fallen, jeder
/// Stufenaufstieg bietet eine von drei eigenen Gaben, und nach 32 Sekunden kommt der Rauschschwarm mit
/// einem eigenen Muster. Schwarm 2.0 (`docs/design/plingy-kurzspiele/SCHWARM2.md`): Gaben gelten nur für diesen
/// Durchgang, höchstens drei verschiedene mit je höchstens drei Stapeln, jede mit einem Haken; dazu angekündigte
/// Ereignisse und Wände, die auftauchen und verschwinden. Reine, geseedete Simulation: gleicher Seed, gleicher Lauf; der ganze Zustand ist ein Spielstand
/// (`Codable`). Keine Ansicht, keine Grafik.
public nonisolated struct PlingySchwarm: Sendable, Equatable, Codable {
    // MARK: Feld und Regeln

    public static let feldBreite = 100.0
    public static let feldHoehe = 180.0
    public static let lebenStart = 4
    /// So lange laufen die Wellen, dann erscheint der Boss (32 Sekunden).
    public static let bossAb = 32.0
    /// So viele Stapel einer Gabe sind höchstens möglich (Schwarm 2.0: 3 statt 5).
    public static let perkMaxStapel = 3
    /// So viele verschiedene Gaben hält Plingy höchstens zugleich; sind sie belegt, wachsen nur noch ihre Stapel.
    public static let hoechstensGaben = 3
    /// Die Stapelgrenze von vor Schwarm 2.0. Nur ein gespeicherter Stand von damals darf sie noch tragen, damit er
    /// lesbar bleibt; neue Stapel wachsen nie darüber hinaus (`Perk.stapelGrenze`).
    static let alteStapelGrenze = 5

    static let spielerHalb = 4.0
    static let spielerTempo = 54.0
    static let angriffReichweite = 42.0
    static let angriffTakt = 0.55
    static let grundSchaden = 2
    static let kugelTempo = 95.0
    static let magnetRadius = 12.0
    static let kontaktRadius = 5.0
    /// Schwarm 2.0: 1,6 s statt 1 s. Ohne mitgebrachte Gaben brach Plingy im dichten Schwarm sonst in Ketten von
    /// Treffern ein; der erste Treffer bleibt so leicht wie vorher.
    static let unverwundbarDauer = 1.6
    /// Schwarm 2.0: So lange kommt nach einem Treffer kein neuer Gegner. Zusammen mit dem Schutz bricht das Ketten von
    /// Treffern ab, ohne den ersten Treffer leichter zu machen.
    static let atempause = 2.5
    static let wellenDauer = 6.0
    static let schubDauer = 6.0
    static let schussStreuung = 0.16
    /// Anteil der Heilung an den Zufallsfunden (Lebensgewinn höchstens 0,2 bis 0,5 je Durchgang, Konzept B.2).
    static let heilAnteil = 0.07
    /// Der erste Gegner kommt sofort, nicht erst nach einer Anlaufpause.
    static let ersterSpawn = 0.3

    // MARK: Gaben und Funde der Bahn S2 (Konzept C.4)

    /// Kettenblitz: Umkreis des Sprungs und Anteil des Schadens.
    public static let kettenblitzRadius = 14.0
    static let kettenblitzAnteil = 0.6
    /// Orbit: Bahnradius und Dauer eines Umlaufs.
    public static let orbitRadius = 12.0
    public static let orbitUmlauf = 1.6
    static let orbitSchaden = 1
    /// So lange darf derselbe Funke denselben Gegner nicht wieder treffen.
    static let orbitKontakt = 0.4
    /// Splitterschuss: Reichweite der Splitter und Anteil des Schadens.
    public static let splitterschussReichweite = 18.0
    static let splitterschussAnteil = 0.5
    /// Zweite Luft: Radius der Stoßwelle und wie weit sie Gegner schiebt.
    public static let zweiteLuftRadius = 16.0
    static let zweiteLuftStoss = 6.0
    /// Wagnis: so viel schneller werden die Gegner.
    static let wagnisTempo = 0.15
    /// Bombe: Radius und Anteil, den der Boss an Höchstleben verliert.
    public static let bombenRadius = 30.0
    static let bombenBossAnteil = 0.1
    /// Magnetkern: so lange zieht er alle Funde an.
    public static let magnetkernDauer = 6.0

    // MARK: Schwierigkeitskurve

    /// Der Schwierigkeitsfaktor einer Stufe: steigt anfangs spürbar, flacht dann ab und hat eine feste Obergrenze.
    /// Die reine Funktion ist der ganze Vertrag zwischen Stufe und Spielparametern.
    public static func stufenFaktor(_ stufe: Int) -> Double {
        let s = Double(max(1, stufe))
        return min(3.2, 1 + 0.6 * log2(s))
    }

    /// Erfahrung, die der nächste Aufstieg kostet. Jede Stufe wird etwas teurer; jeder Durchgang beginnt bei Niveau 1.
    public static func naechsteErfahrung(niveau: Int) -> Int {
        3 + max(0, niveau) * 2
    }

    /// Was „+50 Punkte“ in der Bonuswahl bringt.
    public static let bonusPunkte = 50

    /// Gegner-Leben mit den Gaben dieses Durchgangs: × min(1,3; 1 + 0,03 · Stapelsumme). Gegner skalieren mit der
    /// Zahl der Gaben, nicht nur mit der Stufe (Schwarm 2.0); gilt für jeden Gegner, der danach erscheint.
    public static func gegnerLebenFaktor(stapel: Int) -> Double {
        min(1.3, 1 + 0.03 * Double(max(0, stapel)))
    }

    /// Druck mit den Gaben dieses Durchgangs: Gegnertempo und Nachschub × min(1,15; 1 + 0,015 · Stapelsumme).
    public static func druckFaktor(stapel: Int) -> Double {
        min(1.15, 1 + 0.015 * Double(max(0, stapel)))
    }

    /// Boss-Leben mit den Gaben dieses Durchgangs, beim Auftritt des Bosses festgelegt: × min(1,3; 1 + 0,03 · Stapel).
    /// Höchstens neun Stapel und die Haken halten die Schussleistung klein, deshalb wächst das Boss-Leben nur mäßig.
    public static func bossLebenFaktor(stapel: Int) -> Double {
        min(1.3, 1 + 0.03 * Double(max(0, stapel)))
    }

    // MARK: Zustand

    public nonisolated enum Zustand: String, Codable, Sendable, Equatable {
        case bereit, laeuft, aufstieg, vorbei
    }

    public nonisolated enum Ergebnis: String, Codable, Sendable, Equatable {
        case gewonnen, verloren
    }

    /// Die eigenen Gaben dieses Modus. Jede ist stapelbar; die Wirkung wächst mit dem Stapel und ist unten gedeckelt.
    /// Sechs davon kamen mit Bahn S2 (Konzept C.4): Kettenblitz, Orbit, Rückstoß, Splitterschuss, Zweite Luft, Wagnis.
    public nonisolated enum Perk: String, Codable, Sendable, Equatable, CaseIterable {
        case reichweite, takt, wucht, durchschlag, schritt, panzer, magnet, buendel
        case kettenblitz, orbit, rueckstoss, splitterschuss, zweiteLuft, wagnis

        public var name: String { PlingySchwarmText.perkName(self) }
        public var beschreibung: String { PlingySchwarmText.perkBeschreibung(self) }
        public var hakenText: String { PlingySchwarmText.perkHaken(self) }
        var textStamm: String { "plingy.schwarm.perk.\(rawValue)" }

        /// Ab welcher Modusstufe die Gabe in der Wahl erscheint (Konzept C.4 „ab Stufe“).
        public var abStufe: Int {
            switch self {
            case .splitterschuss, .zweiteLuft: 3
            case .wagnis: 4
            default: 1
            }
        }

        /// So viele Stapel sind höchstens möglich (Wagnis 1, Zweite Luft 2, alle übrigen 3).
        public var stapelGrenze: Int {
            switch self {
            case .wagnis: 1
            case .zweiteLuft: 2
            default: PlingySchwarm.perkMaxStapel
            }
        }

        /// Der Haken der Gabe (Schwarm 2.0): was sie je Stapel kostet. Die Liste steht in
        /// `docs/design/plingy-kurzspiele/SCHWARM2.md`; die Wahl zeigt ihn unter der Beschreibung.
        public var haken: Haken {
            switch self {
            case .reichweite: Haken(art: .takt, jeStapel: 0.05)
            case .takt: Haken(art: .reichweite, jeStapel: 3)
            case .wucht: Haken(art: .takt, jeStapel: 0.06)
            case .durchschlag: Haken(art: .kugeltempo, jeStapel: 0.10)
            case .schritt: Haken(art: .reichweite, jeStapel: 3)
            case .panzer: Haken(art: .tempo, jeStapel: 4)
            case .magnet: Haken(art: .gegnertempo, jeStapel: 0.04)
            case .buendel: Haken(art: .takt, jeStapel: 0.10)
            case .kettenblitz: Haken(art: .reichweite, jeStapel: 3)
            case .orbit: Haken(art: .tempo, jeStapel: 3)
            case .rueckstoss: Haken(art: .takt, jeStapel: 0.05)
            case .splitterschuss: Haken(art: .kugeltempo, jeStapel: 0.08)
            case .zweiteLuft: Haken(art: .tempo, jeStapel: 4)
            case .wagnis: Haken(art: .gegnertempo, jeStapel: PlingySchwarm.wagnisTempo)
            }
        }
    }

    /// Ein Haken: welcher Wert leidet und um wie viel je Stapel. Takt, Kugel- und Gegnertempo als Anteil (0,05 =
    /// 5 %), Reichweite und Plingys Tempo in Feldeinheiten.
    public nonisolated struct Haken: Sendable, Equatable {
        public nonisolated enum Art: String, Sendable, Equatable, CaseIterable {
            /// Plingy schießt seltener (Takt länger).
            case takt
            /// Die Schussweite schrumpft.
            case reichweite
            /// Plingy läuft langsamer.
            case tempo
            /// Plingys Kugeln fliegen langsamer.
            case kugeltempo
            /// Neue Gegner laufen schneller.
            case gegnertempo
        }

        public let art: Art
        public let jeStapel: Double
    }

    public nonisolated struct PerkStufe: Codable, Sendable, Equatable {
        public var perk: Perk
        public var stapel: Int

        public init(perk: Perk, stapel: Int) {
            self.perk = perk
            self.stapel = stapel
        }
    }

    /// Die Gegnerarten. Kriecher, Sprinter und Brocken sind die ersten drei; die übrigen kommen mit Stufe und Welle
    /// (Konzept C.4, `PlingySchwarm+Gegner.swift`).
    public nonisolated enum Gegnerart: String, Codable, Sendable, Equatable, CaseIterable {
        case kriecher, sprinter, brocken, spucker, jaeger, spalter, sprengling, schirmer

        public var name: String { PlingySchwarmText.gegnerName(self) }
    }

    public nonisolated enum Fundart: String, Codable, Sendable, Equatable, CaseIterable {
        case erfahrung, heilung, schild, schub, bombe, magnetkern, truhe

        public var name: String { PlingySchwarmText.fundName(self) }
    }

    public nonisolated struct Spieler: Codable, Sendable, Equatable {
        public internal(set) var x = PlingySchwarm.feldBreite / 2
        public internal(set) var y = PlingySchwarm.feldHoehe - 34
        public internal(set) var angriffBis = 0.0
        public internal(set) var schild = false
        public internal(set) var schubBis = 0.0
        public internal(set) var unverwundbarBis = 0.0
        /// Der Magnetkern zieht bis zu diesem Zeitpunkt alle Funde an (Konzept C.4, 6 s). Optional, damit ein
        /// älterer Stand lesbar bleibt.
        public internal(set) var magnetkernBis: Double? = nil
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
        public internal(set) var punkte: Int
        /// Verstärkt (Elite): fünffaches Leben, größer, weißer Rand, sicherer Fund. Optional wie alle neuen Felder,
        /// damit ein älterer Stand lesbar bleibt.
        public internal(set) var elite: Bool? = nil
        /// Brut eines Bosses: lässt nichts fallen.
        public internal(set) var brut: Bool? = nil
        /// Die eigene Uhr der Art: Schusstakt des Spuckers, Lauf des Jägers, Aufblähen des Sprenglings.
        public internal(set) var uhr: Double? = nil
        /// Der Sprengling bläht sich auf.
        public internal(set) var zuendet: Bool? = nil
        /// Die Laufrichtung des Jägers, beim Ansprung festgelegt (Winkel).
        public internal(set) var richtung: Double? = nil
        /// Rückstoß: so viele Bilder zuckt der Gegner noch (Konzept C.4: 2 Bilder). Nur Darstellung.
        public internal(set) var zucken: Int? = nil
        /// Ein Teilstück aus dem Ereignis Splitter: teilt sich nicht weiter und lässt nichts fallen.
        public internal(set) var geteilt: Bool? = nil

        public var istElite: Bool { elite ?? false }
    }

    public nonisolated struct Kugel: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var vx: Double
        public internal(set) var vy: Double
        public internal(set) var schaden: Int
        /// So viele Gegner trifft sie noch, bevor sie vergeht.
        public internal(set) var restTreffer: Int
    }

    public nonisolated struct Fund: Codable, Sendable, Equatable {
        public internal(set) var art: Fundart
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var menge: Int
    }

    public nonisolated struct Feindschuss: Codable, Sendable, Equatable {
        public internal(set) var x: Double
        public internal(set) var y: Double
        public internal(set) var vx: Double
        public internal(set) var vy: Double
    }

    /// Die zwei Bosse: der Rauschschwarm (immer bis Stufe 5) und ab Stufe 6 je Seed abwechselnd die Brutmutter.
    public nonisolated enum Bossart: String, Codable, Sendable, Equatable, CaseIterable {
        case rauschschwarm, brutmutter

        public var name: String { PlingySchwarmText.bossName(self) }
        var textSchluessel: String {
            self == .rauschschwarm ? "plingy.schwarm.boss" : "plingy.schwarm.boss.\(rawValue)"
        }
    }

    /// Ein Trabant des Rauschschwarms in Phase 2: kreist um ihn und fängt Plingys Schüsse ab.
    public nonisolated struct Trabant: Codable, Sendable, Equatable {
        public internal(set) var leben: Int
        public internal(set) var maxLeben: Int
        /// Sein Winkel auf der Bahn um den Boss; er bleibt, wenn der andere Trabant fällt.
        public internal(set) var versatz: Double? = nil
    }

    /// Der Rauschschwarm kreist, schießt Fächer und stürzt dazwischen auf Plingy zu; unter der Hälfte seines Lebens
    /// beginnt Phase 2. Die Brutmutter steht in der Mitte, setzt Brut und schießt Ringe mit einer Lücke.
    public nonisolated struct Boss: Codable, Sendable, Equatable {
        public internal(set) var x = PlingySchwarm.feldBreite / 2
        public internal(set) var y = 46.0
        public internal(set) var leben: Int
        public internal(set) var maxLeben: Int
        public internal(set) var phase = 0.0
        public internal(set) var winkel = 0.0
        public internal(set) var schussBis = 1.6
        public internal(set) var brutBis = 0.0
        /// Fehlt in Ständen von vor der Brutmutter: dann ist es der Rauschschwarm.
        public internal(set) var art: Bossart? = nil
        public internal(set) var zweitePhase: Bool? = nil
        public internal(set) var trabanten: [Trabant]? = nil
        /// Die Bewegung des letzten Bildes; der Autoangriff zielt damit vor den Boss (Konzept C.4, Bahn S2).
        public internal(set) var vx: Double? = nil
        public internal(set) var vy: Double? = nil

        public var bossart: Bossart { art ?? .rauschschwarm }
        public var inZweiterPhase: Bool { zweitePhase ?? false }
    }

    public internal(set) var zustand: Zustand = .bereit
    public internal(set) var ergebnis: Ergebnis?
    public internal(set) var stufe: Int
    /// Die Runde des Durchlaufs, aus der dieser Schwarm stammt. Ab Runde 20 hängt auch die Boss-Art an ihr (Konzept C.4).
    /// Optional, damit ein Stand von vor S2 lesbar bleibt; fehlt sie, zählt allein die Stufe.
    public internal(set) var runde: Int? = nil
    public internal(set) var zeit = 0.0
    public internal(set) var punkte = 0
    public internal(set) var besiegt = 0
    public internal(set) var leben = PlingySchwarm.lebenStart
    public internal(set) var maxLeben = PlingySchwarm.lebenStart
    public internal(set) var niveau = 1
    public internal(set) var erfahrung = 0
    public internal(set) var welle = 0
    public internal(set) var perks: [PerkStufe] = []
    /// Die drei Gaben des offenen Aufstiegs; leer, solange keine Wahl ansteht.
    public internal(set) var wahl: [Perk] = []
    public internal(set) var spieler = Spieler()
    public internal(set) var gegner: [Gegner] = []
    public internal(set) var kugeln: [Kugel] = []
    public internal(set) var funde: [Fund] = []
    public internal(set) var feindschuesse: [Feindschuss] = []
    /// Kurzlebige Spuren der Gaben für die Ansicht: Kettenblitz-Linien, Splitter, Stoßwellen (Konzept C.4). Sie
    /// wirken nicht auf das Spiel. Optional, damit ein älterer Stand lesbar bleibt.
    public internal(set) var spuren: [Spur]? = nil
    /// Was die Runde des Durchlaufs diesem Schwarm mitgibt (Konzept D.2); nil im Labor und in älteren Ständen.
    public internal(set) var rundenwerte: PlingyRundenwerte? = nil
    public internal(set) var boss: Boss?
    /// Vor Schwarm 2.0: die Stapelsumme der aus früheren Runden mitgebrachten Gaben. Gaben reisen nicht mehr mit; das
    /// Feld bleibt nur, damit ein alter Stand lesbar ist, und wirkt nicht mehr.
    public internal(set) var mitgebrachteStapel: Int?
    /// Die drei Ereignisse dieses Durchgangs, aus dem Seed beim Start geplant (Schwarm 2.0). Fehlt im alten Stand:
    /// dann gibt es keine Ereignisse.
    public internal(set) var ereignisplan: [Ereignisslot]?
    /// Die Wände dieses Durchgangs, aus dem Seed beim Start geplant (Schwarm 2.0). Fehlt im alten Stand.
    public internal(set) var waende: [Wand]?
    /// Alle Gaben sind voll: Der Aufstieg bietet statt Gaben „+1 Splitter“ (0) oder „+50 Punkte“ (1) an (Konzept D.3).
    public internal(set) var bonusWahl: Bool?
    /// So viele Splitter hat dieser Schwarm aus der Bonuswahl gewonnen; der Durchlauf schreibt sie gut.
    public internal(set) var splitterGewonnen: Int?
    /// Die letzte Welle, in der ein Elite-Gegner kam.
    var eliteWelle: Int?

    let saat: UInt64
    var zufall: SchwarmZufall
    var spawnBis = PlingySchwarm.ersterSpawn
    var wellenBis = PlingySchwarm.wellenDauer
    var naechsteKennung = 1
    /// Je Orbit-Funke der Zeitpunkt, ab dem er wieder treffen darf (Konzept C.4).
    var orbitBereit: [Double]? = nil

    public init(saat: UInt64 = UInt64.random(in: 1 ... .max), stufe: Int = 1, runde: Int = 0) {
        self.saat = saat
        self.stufe = max(1, stufe)
        self.runde = runde > 0 ? runde : nil
        self.zufall = SchwarmZufall(saat: saat)
    }

    // MARK: Abgeleitete Werte

    public func stapel(_ perk: Perk) -> Int {
        perks.first { $0.perk == perk }?.stapel ?? 0
    }

    /// Die Summe der Haken einer Art über alle gehaltenen Gaben.
    public func hakenSumme(_ art: Haken.Art) -> Double {
        perks.reduce(0) { $1.perk.haken.art == art ? $0 + $1.perk.haken.jeStapel * Double($1.stapel) : $0 }
    }

    /// Schussweite: +5 je Stapel Weitblick, abzüglich der Reichweiten-Haken; nie unter 26.
    public var reichweite: Double {
        max(26, Self.angriffReichweite + 5 * Double(stapel(.reichweite)) - hakenSumme(.reichweite))
    }
    /// Die Schussweite, mit der Plingy gerade zielt: Im Ereignis Dunkel trifft er nur, was im Lichtkegel liegt.
    public var wirksameReichweite: Double {
        aktivesEreignis?.art == .dunkel ? min(reichweite, Self.lichtRadius) : reichweite
    }
    public var takt: Double {
        max(0.16, Self.angriffTakt * pow(0.92, Double(stapel(.takt))) * (1 + hakenSumme(.takt)))
    }
    /// Grundschaden der Kugeln; Wagnis hebt ihn um 50 % (Konzept C.4).
    public var schaden: Int {
        let grund = Self.grundSchaden + stapel(.wucht)
        return stapel(.wagnis) > 0 ? Int((Double(grund) * 1.5).rounded()) : grund
    }
    public var durchschlag: Int { stapel(.durchschlag) }
    /// Plingys Lauftempo: +9 je Stapel Schritt, abzüglich der Tempo-Haken; nie unter 40.
    public var tempo: Double { max(40, Self.spielerTempo + 9 * Double(stapel(.schritt)) - hakenSumme(.tempo)) }
    /// Tempo seiner Kugeln, gebremst durch die Kugeltempo-Haken; nie unter 60 %.
    public var kugeltempo: Double { Self.kugelTempo * max(0.6, 1 - hakenSumme(.kugeltempo)) }
    /// Faktor auf das Tempo neuer Gegner aus den Gegnertempo-Haken (Magnet, Wagnis).
    public var gegnertempoHaken: Double { 1 + hakenSumme(.gegnertempo) }
    public var magnet: Double { Self.magnetRadius + 9 * Double(stapel(.magnet)) }
    public var schussAnzahl: Int { 1 + stapel(.buendel) }
    /// So viele Gegner springt ein Treffer zusätzlich an (höchstens 3).
    public var kettenblitzSpruenge: Int { min(3, stapel(.kettenblitz)) }
    /// So viele Funken kreisen um Plingy (höchstens 3).
    public var orbitFunken: Int { min(3, stapel(.orbit)) }
    /// Um so viele Einheiten schiebt ein Treffer Gegner zurück: 4, 6, 8 bei einem, zwei und drei Stapeln.
    public var rueckstoss: Double { stapel(.rueckstoss) > 0 ? 2 + 2 * Double(min(3, stapel(.rueckstoss))) : 0 }
    /// So viele Splitter wirft ein besiegter Gegner (3, 4, 5).
    public var splitterschussSplitter: Int {
        stapel(.splitterschuss) > 0 ? 2 + min(3, stapel(.splitterschuss)) : 0
    }
    /// So viele Sekunden länger ist Plingy nach einem Treffer unverwundbar (0 bis 2).
    public var zweiteLuftSekunden: Double { Double(min(2, stapel(.zweiteLuft))) }
    /// Zieht der Magnetkern gerade alle Funde an?
    public var magnetkernAktiv: Bool { (spieler.magnetkernBis ?? 0) > zeit }

    /// Alle Stapel aller Gaben zusammen.
    public var stapelSumme: Int { perks.reduce(0) { $0 + $1.stapel } }
    /// Gegner- und Boss-Leben und Druck, gehoben durch die Gaben dieses Durchgangs.
    public var gegnerLebenFaktor: Double { Self.gegnerLebenFaktor(stapel: stapelSumme) }
    public var bossLebenFaktor: Double { Self.bossLebenFaktor(stapel: stapelSumme) }
    public var druck: Double { Self.druckFaktor(stapel: stapelSumme) }

    public var bietetBonus: Bool { zustand == .aufstieg && (bonusWahl ?? false) }

    public var modusName: String { PlingySchwarmText.wert("plingy.modus.schwarm") }
    public var fortschritt: Double { min(1, zeit / Self.bossAb) }

    // MARK: Spielstand

    /// Der ganze Zustand als Spielstand. Ein kaputter oder manipulierter Stand wird beim Laden verworfen.
    public var spielstand: Data? {
        try? JSONEncoder().encode(self)
    }

    public init?(spielstand: Data) {
        guard let geladen = try? JSONDecoder().decode(PlingySchwarm.self, from: spielstand),
              geladen.istPlausibel else { return nil }
        self = geladen
    }

    public var istPlausibel: Bool {
        stufe >= 1 && stufe <= 1000
            && (runde ?? 0) >= 0 && (runde ?? 0) <= 2000
            && zeit.isFinite && zeit >= 0 && zeit < 7200
            && maxLeben >= 1 && maxLeben <= 20 && leben >= 0 && leben <= maxLeben
            && niveau >= 1 && niveau <= 200
            && erfahrung >= 0 && punkte >= 0 && besiegt >= 0
            && perks.count <= Perk.allCases.count
            && perks.allSatisfy { $0.stapel > 0 && $0.stapel <= max($0.perk.stapelGrenze, Self.alteStapelGrenze) }
            && (0 ... Perk.allCases.count * Self.alteStapelGrenze).contains(mitgebrachteStapel ?? 0)
            && (ereignisplan?.count ?? 0) <= 8 && (ereignisplan ?? []).allSatisfy { $0.ab.isFinite && ($0.abgebrochen?.isFinite ?? true) }
            && (waende?.count ?? 0) <= 4 && (waende ?? []).allSatisfy(\.istPlausibel)
            && gegner.count <= 400 && kugeln.count <= 400 && funde.count <= 400 && feindschuesse.count <= 400
            && (orbitBereit?.count ?? 0) <= 3 && (spuren?.count ?? 0) <= Self.hoechstensSpuren
            && (boss?.trabanten?.count ?? 0) <= 4 && (splitterGewonnen ?? 0) >= 0
            && spieler.x >= -20 && spieler.x <= Self.feldBreite + 20
            && spieler.y >= -20 && spieler.y <= Self.feldHoehe + 20
    }

    // MARK: Übergänge

    /// Ein frischer Lauf: volle Leben, keine Gaben, Welle 1, gleicher Seed → gleicher Verlauf, gleiche Ereignisse und
    /// Wände.
    public mutating func starten() {
        zustand = .laeuft
        ergebnis = nil
        zeit = 0
        punkte = 0
        besiegt = 0
        leben = Self.lebenStart
        maxLeben = Self.lebenStart
        niveau = 1
        erfahrung = 0
        welle = 0
        perks = []
        wahl = []
        spieler = Spieler()
        gegner = []
        kugeln = []
        funde = []
        feindschuesse = []
        boss = nil
        mitgebrachteStapel = nil
        bonusWahl = nil
        splitterGewonnen = nil
        eliteWelle = nil
        spawnBis = Self.ersterSpawn
        wellenBis = Self.wellenDauer
        naechsteKennung = 1
        orbitBereit = nil
        spuren = nil
        zufall = SchwarmZufall(saat: saat)
        ereignisplan = Self.ereignisplan(saat: saat)
        waende = Self.waende(saat: saat)
    }

    /// Nur Labor und Tests: stellt die Zeit kurz vor den Boss, damit sein Muster ohne Wartezeit prüfbar ist.
    public mutating func labKurzVorDemBoss(sekunden: Double = 0) {
        guard zustand == .laeuft else { return }
        zeit = max(0, Self.bossAb - sekunden)
        boss = nil
    }

    /// Ein Schritt der Simulation. Während einer offenen Gabe pausiert das Spiel; nur die Wahl zählt dann.
    public mutating func schritt(dt: Double, eingabe: SchwarmEingabe = SchwarmEingabe()) {
        guard zustand == .laeuft || zustand == .aufstieg else { return }
        let dt = min(max(dt, 0), 0.05)
        guard dt > 0 else { return }

        if zustand == .aufstieg {
            if let index = eingabe.perkWahl {
                if bonusWahl ?? false { waehleBonus(index) } else { waehlePerk(index) }
            }
            return
        }

        zeit += dt
        spurenSchritt(dt: dt)
        ereignisSchritt(dt: dt)
        spielerSchritt(dt: dt, zielX: eingabe.zielX, zielY: eingabe.zielY)
        angriff(dt: dt)
        kugelnSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        orbitSchritt()
        guard zustand == .laeuft else { return }
        gegnerSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        fundeSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        wellenSchritt(dt: dt)
        bossSchritt(dt: dt)
        guard zustand == .laeuft else { return }
        feindschussSchritt(dt: dt)
        aufstiegPruefen()
    }

    public mutating func waehlePerk(_ index: Int) {
        guard zustand == .aufstieg, wahl.indices.contains(index) else { return }
        guard istWaehlbar(wahl[index]) else {
            // Ein Stand von vor Schwarm 2.0 kann eine Wahl tragen, in der keine Karte mehr erlaubt ist: neu ziehen
            // (sonst die Bonuswahl), damit der Durchgang nicht im Aufstieg stehen bleibt.
            if !wahl.contains(where: istWaehlbar) { oeffneWahl() }
            return
        }
        let perk = wahl[index]
        if let vorhanden = perks.firstIndex(where: { $0.perk == perk }) {
            perks[vorhanden].stapel = min(perk.stapelGrenze, perks[vorhanden].stapel + 1)
        } else {
            perks.append(PerkStufe(perk: perk, stapel: 1))
        }
        if perk == .panzer {
            // Only the maximum grows (Konzept C.4): the armour makes room for a heal, it heals nothing itself.
            maxLeben = min(PlingyDurchlauf.lebenGrenze, maxLeben + 1)
        }
        wahl = []
        bonusWahl = nil
        zustand = .laeuft
    }

    /// Die Bonuswahl bei vollen Gaben: 0 = „+1 Splitter“, 1 = „+50 Punkte“.
    public mutating func waehleBonus(_ index: Int) {
        guard zustand == .aufstieg, bonusWahl ?? false, (0 ... 1).contains(index) else { return }
        if index == 0 { splitterGewonnen = (splitterGewonnen ?? 0) + 1 } else { punkte += Self.bonusPunkte }
        bonusWahl = nil
        zustand = .laeuft
    }
}

/// Was der Spieler in einem Bild tut: ein Zielpunkt im Feld und, bei offener Gabe, die Wahl.
public nonisolated struct SchwarmEingabe: Sendable, Equatable {
    public var zielX: Double?
    public var zielY: Double?
    public var perkWahl: Int?

    public init(zielX: Double? = nil, zielY: Double? = nil, perkWahl: Int? = nil) {
        self.zielX = zielX
        self.zielY = zielY
        self.perkWahl = perkWahl
    }
}

/// SplitMix64 wie im übrigen Spiel, hier aber selbst `Codable`: ein Spielstand trägt den Zufallsstand mit.
nonisolated struct SchwarmZufall: Sendable, Equatable, Codable {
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

/// Alle Wörter des Modus im Katalog `PlingyTexteSchwarm.xcstrings`, Deutsch und Englisch. Der Zugriff läuft über denselben
/// Leser wie im übrigen Spiel; die Schlüsselliste hält den Katalogtest vollständig.
public nonisolated enum PlingySchwarmText {
    public static let schluessel: [String] = [
        "plingy.modus.schwarm",
        "plingy.schwarm.perk.wahl",
        "plingy.schwarm.boss",
        "plingy.schwarm.gewonnen",
        "plingy.schwarm.verloren",
        "plingy.schwarm.welle",
        "plingy.schwarm.niveau",
        "plingy.ziel.schwarm.gaben",
        "plingy.schwarm.horde",
        "plingy.schwarm.phase2",
        "plingy.schwarm.gegner.elite",
        "plingy.schwarm.bonus.wahl",
        "plingy.schwarm.bonus.splitter",
        "plingy.schwarm.bonus.punkte",
        "plingy.schwarm.boss.brutmutter",
    ] + PlingySchwarm.Perk.allCases.flatMap {
        [$0.textStamm + ".name", $0.textStamm + ".beschreibung", $0.textStamm + ".kurz", $0.textStamm + ".haken"]
    }
        + PlingySchwarm.Ereignis.allCases.map(\.textSchluessel)
        + PlingySchwarm.Gegnerart.allCases.map { "plingy.schwarm.gegner.\($0.rawValue)" }
        + PlingySchwarm.Fundart.allCases.map { "plingy.schwarm.fund.\($0.rawValue)" }

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func perkName(_ perk: PlingySchwarm.Perk, sprache: Locale? = nil) -> String {
        wert(perk.textStamm + ".name", sprache: sprache)
    }

    public static func perkBeschreibung(_ perk: PlingySchwarm.Perk, sprache: Locale? = nil) -> String {
        wert(perk.textStamm + ".beschreibung", sprache: sprache)
    }

    /// Der Haken der Gabe in Kurzform, etwa „−TAKT“ (Schwarm 2.0).
    public static func perkHaken(_ perk: PlingySchwarm.Perk, sprache: Locale? = nil) -> String {
        wert(perk.textStamm + ".haken", sprache: sprache)
    }

    public static func gegnerName(_ art: PlingySchwarm.Gegnerart, sprache: Locale? = nil) -> String {
        wert("plingy.schwarm.gegner.\(art.rawValue)", sprache: sprache)
    }

    public static func bossName(_ art: PlingySchwarm.Bossart, sprache: Locale? = nil) -> String {
        wert(art.textSchluessel, sprache: sprache)
    }

    public static func fundName(_ art: PlingySchwarm.Fundart, sprache: Locale? = nil) -> String {
        wert("plingy.schwarm.fund.\(art.rawValue)", sprache: sprache)
    }
}

extension PlingySchwarm {
    /// Wirkzeiten und Gabenleiste dieses Modus im HUD (U5, Konzept D.3): jede gehaltene Gabe mit Kurzzeichen und Stapel.
    var hudInhalt: PlingyHUDInhalt {
        PlingyHUDInhalt(gaben: perks.map {
            PlingyHUDInhalt.Gabe(kurz: PlingySchwarmText.wert($0.perk.textStamm + ".kurz"), name: $0.perk.name,
                                 stapel: $0.stapel)
        })
    }
}
