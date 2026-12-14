import Foundation

/// What the player does in one frame.
public nonisolated struct PlingyEingabe: Sendable, Equatable {
    /// Flight: one flap. Defence: one extra shot.
    public var tipp: Bool
    /// Horizontal target in the field (0 … 100) for defence and Durchbruch.
    public var zielX: Double?
    /// Vertical target in the field (0 … 180) for the modes that move on both axes (Schwarm, Gewölbe).
    public var zielY: Double?

    public init(tipp: Bool = false, zielX: Double? = nil, zielY: Double? = nil) {
        self.tipp = tipp
        self.zielX = zielX
        self.zielY = zielY
    }
}

/// A game event of one simulation call. The view turns each into exactly one tone, effect and announcement, so no
/// event has to be guessed from a state diff (and a short event cannot fall between two frames).
public nonisolated enum PlingyEreignis: String, Sendable, Equatable, Codable, CaseIterable {
    case start
    case fluegel
    case schlag
    case schlaeger
    case ziegel
    case harterZiegel
    case ziegelZerbricht
    case powerUp
    case funke
    case kombo
    case leben
    case bossTreffer
    case bossBesiegt
    case modusWechsel
    case spielende
    /// Rundenbonus (#25): ein Leben dazu, ein Herz-Splitter, oder Punkte statt eines Lebens über der Grenze.
    case bonusLeben
    case herzSplitter
    case bonusPunkte
    /// Allgemeine Ereignisse für die Inhalte der Modi (U5): Jeder Modus meldet sie mit seinen eigenen Items, Gegnern,
    /// Bossen und Karten; Ton, Haptik und Ansage kommen aus dem Rahmen.
    case itemGenommen
    case itemAbgelaufen
    case schildGebrochen
    case bossPhase
    case sonderGegner
    case karteSchluesselwort
    case truhe
    case horde

    /// Der Ton eines Ereignisses: der Name in `ton-plingy-<Name>.caf` (`App/Shared/Sounds`), `nil` ohne eigenen Ton.
    /// Die einzige Zuordnung von Ereignis zu Ton; die Ansicht spielt genau diesen.
    public var ton: String? {
        switch self {
        case .start: "start"
        case .fluegel: "fluegel"
        case .schlag: "schlag"
        case .schlaeger: "schlaeger"
        case .ziegel: "ziegel"
        case .harterZiegel: "hart"
        case .ziegelZerbricht: "zerbricht"
        case .powerUp, .bonusLeben: "powerup"
        case .funke, .herzSplitter: "funke"
        case .kombo, .bonusPunkte: "kombo"
        case .leben: "leben"
        case .bossTreffer: "bosstreffer"
        case .bossBesiegt: "bossbesiegt"
        case .modusWechsel: "wechsel"
        // Der Durchlauf endet nicht mit einem Modus: ein Modus ohne Leben geht in den nächsten über.
        case .spielende: nil
        case .itemGenommen: "item"
        case .itemAbgelaufen: "itemende"
        case .schildGebrochen: "schildbruch"
        case .bossPhase: "bossphase"
        case .sonderGegner: "sondergegner"
        case .karteSchluesselwort: "schluesselwort"
        case .truhe: "truhe"
        case .horde: "horde"
        }
    }
}

/// Plingy: one small game in three modes. The simulation is pure and seeded, so every rule is testable without a screen.
///
/// Order: Flug → Abwehr (with the Rauschkönig) → Durchbruch → Flug with level + 1. SIGNAL runs through all
/// modes, three lives run through all modes. Field: 100 × 180 units, y grows downwards.
///
/// Time runs in fixed steps of `festerSchritt` (1/120 s): the view only feeds real elapsed time, and every mode uses
/// the same swept collision (`PlingyKollision`) for bricks, paddle, boss, walls and shots.
public nonisolated struct PlingySpiel: Sendable, Equatable, Codable {
    public nonisolated enum Modus: String, Sendable, Equatable, Codable, CaseIterable {
        case flug, abwehr, durchbruch

        public var name: String {
            switch self {
            case .flug: PlingyText.wert("plingy.modus.flug")
            case .abwehr: PlingyText.wert("plingy.modus.abwehr")
            case .durchbruch: PlingyText.wert("plingy.modus.durchbruch")
            }
        }

        public var naechster: Modus {
            switch self {
            case .flug: .abwehr
            case .abwehr: .durchbruch
            case .durchbruch: .flug
            }
        }
    }

    public nonisolated enum Zustand: Sendable, Equatable, Codable {
        case bereit, laeuft, vorbei
    }

    /// The cut between two modes: input is locked, the picture blends, and the target state is built at the midpoint.
    public nonisolated struct Wechsel: Sendable, Equatable, Codable {
        public var von: Modus
        public var ziel: Modus
        public var rest: Double
        public var umgeschaltet: Bool

        public var fortschritt: Double {
            min(1, max(0, 1 - rest / PlingySpiel.wechselDauer))
        }
    }

    // MARK: Fixed time

    /// The one simulation step: 120 steps per second. All speeds below are units per second.
    public static let festerSchritt = 1.0 / 120.0
    /// Never run more than this many steps in one call, so a stalled frame cannot spiral.
    public static let maxSchritteProAufruf = 24

    /// The camera of a mode. Switching modes blends every value with an ease-in-out curve instead of cutting.
    public nonisolated struct Blick: Sendable, Equatable {
        public var winkel: Double
        public var skala: Double
        public var neigung: Double
        public var versatzY: Double
        public var farbton: Double

        public static func fuer(_ modus: Modus) -> Blick {
            switch modus {
            case .flug: Blick(winkel: 0, skala: 1.0, neigung: 0, versatzY: 0, farbton: 0)
            case .abwehr: Blick(winkel: -2.5, skala: 1.06, neigung: -7, versatzY: -6, farbton: 0.55)
            case .durchbruch: Blick(winkel: -1.5, skala: 1.03, neigung: -3, versatzY: -2, farbton: 0.85)
            }
        }

        /// Linear blend; the caller hands in an eased progress from `PlingyUebergang.sanft`.
        public static func mischen(_ von: Blick, _ nach: Blick, _ anteil: Double) -> Blick {
            let p = min(1, max(0, anteil))
            return Blick(winkel: von.winkel + (nach.winkel - von.winkel) * p,
                         skala: von.skala + (nach.skala - von.skala) * p,
                         neigung: von.neigung + (nach.neigung - von.neigung) * p,
                         versatzY: von.versatzY + (nach.versatzY - von.versatzY) * p,
                         farbton: von.farbton + (nach.farbton - von.farbton) * p)
        }
    }

    public nonisolated enum Uebergang {
        /// Ease in and out: zero slope at both ends, so a blend never starts or stops with a jolt.
        public static func sanft(_ fortschritt: Double) -> Double {
            let p = min(1, max(0, fortschritt))
            return p * p * (3 - 2 * p)
        }

        /// A bump from 0 over 1 back to 0 (the grid floor of the camera move, the settle at its end).
        public static func bogen(_ fortschritt: Double) -> Double {
            sin(.pi * min(1, max(0, fortschritt)))
        }

        /// The pose of one board during the camera move: tilt back around the horizontal axis (degrees), scale,
        /// roll (degrees) and vertical offset as a share of the field height (negative is up).
        public struct Pose: Sendable, Equatable {
            public var neigung: Double
            public var skala: Double
            public var rolle: Double
            public var versatz: Double

            public static let ruhe = Pose(neigung: 0, skala: 1, rolle: 0, versatz: 0)
        }

        /// The camera move of a mode cut (`docs/design/plingy-uebergaenge/`): the camera pulls back from the old
        /// board, which lies back and glides up and away, while the new board rises from below, stands up and comes
        /// forward with a small settle. Both start and end at rest, every curve has zero slope at both ends, so the
        /// move never starts, stops or hands over with a jolt.
        public static func kamera(_ fortschritt: Double) -> (alt: Pose, neu: Pose, boden: Double) {
            let p = min(1, max(0, fortschritt))
            let u = sanft(p / 0.6)
            let alt = Pose(neigung: 55 * u, skala: 1 - 0.38 * u, rolle: -5 * u,
                           versatz: -0.62 * sanft((p - 0.15) / 0.6))
            let v = sanft((p - 0.4) / 0.6)
            let nachfedern = -3 * bogen(sanft((p - 0.85) / 0.15))
            let neu = Pose(neigung: 55 * (1 - v) + nachfedern, skala: 0.62 + 0.38 * v, rolle: 5 * (1 - v),
                           versatz: 0.7 * (1 - v))
            return (alt, neu, bogen(p))
        }
    }

    // MARK: Field and rules

    public static let feldBreite = 100.0
    public static let feldHoehe = 180.0
    public static let lebenStart = 3
    public static let wechselDauer = 1.2

    // MARK: State

    public internal(set) var zustand: Zustand = .bereit
    public internal(set) var modus: Modus = .flug
    public internal(set) var stufe = 1
    public internal(set) var leben = lebenStart
    public internal(set) var punkte = 0
    public internal(set) var zeit = 0.0
    /// Keeps running during a mode cut, so effect phases (spark rain, shake, glitch pulse) never freeze.
    public internal(set) var effektZeit = 0.0
    /// Non-nil while the short mode cut runs.
    public internal(set) var wechsel: Wechsel?
    public internal(set) var flug = Flug()
    public internal(set) var abwehr = Abwehr()
    public internal(set) var durchbruch = Durchbruch()
    /// Effects are simulated with the game (so they are deterministic and pause with it) and drawn by the view.
    public internal(set) var effekte = PlingyEffekte()
    /// Events of the current `schritt` call; the view consumes them once for tone, haptics and announcements.
    public internal(set) var ereignisse: [PlingyEreignis] = []
    /// True while „Bewegung reduzieren“/„Ruhige Darstellung“ is on: no slow-motion, damped effects.
    public internal(set) var ruhig = false
    /// What the run's round hands this mode (Rundengaben, Sturmrunde); nil in the lab and in older stands.
    public internal(set) var rundenwerte: PlingyRundenwerte?

    /// Leftover real time that did not fill a whole fixed step; the view uses it to interpolate between states.
    public internal(set) var restzeit = 0.0

    private let saat: UInt64
    var zufall: PlingyZufall
    private var tippGepuffert = false
    private var zielGepuffert: Double?
    private var zielYGepuffert: Double?

    public init(saat: UInt64 = UInt64.random(in: 1 ... .max)) {
        self.saat = saat
        self.zufall = PlingyZufall(saat: saat)
    }

    // MARK: Derived rules

    /// The name shown during the cut and in the mode badge.
    public var modusName: String { wechsel?.ziel.name ?? modus.name }

    /// The camera of the current moment: the blend while a cut runs, the mode's own camera otherwise.
    public var blick: Blick {
        guard let wechsel else { return Blick.fuer(modus) }
        return Blick.mischen(Blick.fuer(wechsel.von), Blick.fuer(wechsel.ziel),
                             Uebergang.sanft(wechsel.fortschritt))
    }

    // MARK: Transitions

    /// Starts a fresh run: level 1, three lives, mode 1, same seed → same sequence everywhere.
    public mutating func starten() {
        zustand = .laeuft
        modus = .flug
        stufe = 1
        leben = Self.lebenStart
        punkte = 0
        zeit = 0
        effektZeit = 0
        wechsel = nil
        restzeit = 0
        tippGepuffert = false
        zielGepuffert = nil
        zielYGepuffert = nil
        ereignisse = [.start]
        effekte = PlingyEffekte()
        zufall = PlingyZufall(saat: saat)
        flug = Flug()
        flug.starten(luecke: luecke, zufall: &zufall)
        abwehr = Abwehr()
        durchbruch = Durchbruch()
    }

    /// The view sets this from the environment; slow motion and strong effects are skipped while it is on.
    public mutating func setzeRuhig(_ an: Bool) {
        ruhig = an
    }

    /// Hands the events of the last `schritt` call to the view once and clears them.
    public mutating func nimmEreignisse() -> [PlingyEreignis] {
        let gesammelt = ereignisse
        ereignisse.removeAll(keepingCapacity: true)
        return gesammelt
    }

    /// The run (`PlingyDurchlauf`) takes a finished mode's cut over: this game's own cut, its spark rain and its
    /// shake are dropped, because the run starts the one transition all six modes share.
    mutating func wechselAbgeben() {
        wechsel = nil
        effekte.funkenregen = 0
        effekte.funkenregenDauer = 0
        effekte.wackeln = nil
    }

    /// While the run's cut shows this finished mode, only its effects (splinters, pop-ups) keep running.
    mutating func effekteFortschreiben(dt: Double) {
        effektZeit += dt
        effekte.fortschreiben(dt: dt)
    }

    /// Lab and tests only: jumps straight into a mode with a coherent state (fresh scene, given score and level).
    /// The game itself only reaches a mode through the thresholds.
    public mutating func springe(zu modus: Modus, punkte: Int = 0, stufe: Int = 1) {
        guard zustand == .laeuft else { return }
        self.modus = modus
        self.punkte = punkte
        self.stufe = stufe
        wechsel = nil
        restzeit = 0
        modus.regeln.modusStarten(&self)
    }


    /// Lab and tests only: the lives a screenshot state should show.
    public mutating func labSetzeLeben(_ anzahl: Int) {
        leben = max(0, min(anzahl, Self.lebenStart))
    }


    // MARK: Stepping

    /// One public step. Real elapsed time is accumulated; the simulation itself only advances in fixed steps, so the
    /// same seed and the same total time produce the same result on every frame rate.
    public mutating func schritt(dt: Double, eingabe: PlingyEingabe = PlingyEingabe()) {
        guard zustand == .laeuft else { return }
        let dt = min(max(dt, 0), 0.1)
        guard dt > 0 else { return }
        ereignisse.removeAll(keepingCapacity: true)
        if eingabe.tipp { tippGepuffert = true }
        if let ziel = eingabe.zielX { zielGepuffert = ziel }
        if let ziel = eingabe.zielY { zielYGepuffert = ziel }
        restzeit += dt
        var anzahl = 0
        while restzeit + 1e-12 >= Self.festerSchritt, anzahl < Self.maxSchritteProAufruf {
            festerSchritt()
            restzeit -= Self.festerSchritt
            anzahl += 1
        }
        // A long stall (app returned from the background) is dropped instead of fast-forwarding the run.
        if anzahl >= Self.maxSchritteProAufruf { restzeit = 0 }
    }

    private mutating func festerSchritt() {
        let dt = Self.festerSchritt
        effektZeit += dt
        if wechsel != nil {
            effekte.fortschreiben(dt: dt)
            wechsel!.rest -= dt
            if !wechsel!.umgeschaltet, wechsel!.fortschritt >= 0.5 {
                wechsel!.umgeschaltet = true
                modusUmschalten()
            }
            if wechsel!.rest <= 0 { wechsel = nil }
            tippGepuffert = false
            return
        }

        zeit += dt
        rundenwerteVerteilen()
        modus.regeln.schritt(&self, dt: dt, eingabe: nimmEingabe())
        effekte.fortschreiben(dt: dt)
    }


    /// Die ganze Eingabe eines festen Schritts, für jeden Modus gleich: der gepufferte Tipp (einmal verbraucht) und die
    /// letzten Ziele auf beiden Achsen. Was ein Modus davon nutzt, entscheidet er in seiner eigenen Datei.
    mutating func nimmEingabe() -> PlingyEingabe {
        let tipp = tippGepuffert
        tippGepuffert = false
        return PlingyEingabe(tipp: tipp, zielX: zielGepuffert, zielY: zielYGepuffert)
    }

    mutating func beginneWechsel(zu ziel: Modus) {
        guard wechsel == nil else { return }
        wechsel = Wechsel(von: modus, ziel: ziel, rest: Self.wechselDauer, umgeschaltet: false)
        effekte.regen(starten: Self.wechselDauer)
        if !ruhig { effekte.wackle(staerke: 0.5) }
        ereignisse.append(.modusWechsel)
    }

    /// Called once at the midpoint of the cut: the target state is built while the picture is covered by the wipe.
    private mutating func modusUmschalten() {
        guard let ziel = wechsel?.ziel else { return }
        modus = ziel
        ziel.regeln.nachWechselStarten(&self)
    }

    /// One life is gone. At zero the run ends; otherwise the current mode restarts its action.
    mutating func lebenVerlust() {
        guard leben > 0, zustand == .laeuft else { return }
        // „Reserve“ (Konzept D.2): the hit happens, but it costs the run a heart splinter instead of this life.
        if !rundenwerte.reserveFaengtAb() { leben -= 1 }
        ereignisse.append(.leben)
        if !ruhig { effekte.wackle(staerke: 1.2) }
        if leben <= 0 {
            zustand = .vorbei
            ereignisse.append(.spielende)
            return
        }
        modus.regeln.nachLebensverlust(&self)
    }
}

// MARK: - Die Regeln eines Bestandsmodus

/// What the game frame asks of one of its modes. Each mode answers in its own file (`PlingySpiel+<Modus>.swift`), so
/// new content changes only that file and never the frame.
protocol PlingySpielRegeln {
    /// Builds the mode's fresh scene: the lab jump and the run's start of the mode.
    static func modusStarten(_ spiel: inout PlingySpiel)
    /// The game's own cut reached this mode at its midpoint.
    static func nachWechselStarten(_ spiel: inout PlingySpiel)
    /// A life is gone and the run goes on: what the mode does with its action.
    static func nachLebensverlust(_ spiel: inout PlingySpiel)
    /// One fixed step of the mode.
    static func schritt(_ spiel: inout PlingySpiel, dt: Double, eingabe: PlingyEingabe)
    /// The mode's own announcements in the run's effect layer, after a step that stayed in this mode.
    static func effekteNachSchritt(vorher: PlingySpiel, nachher: PlingySpiel, effekte: inout PlingyEffekte,
                                   ruhig: Bool)
    /// Laufende Wirkzeiten und Gabenleiste des Modus im HUD (U5).
    static func hudInhalt(_ spiel: PlingySpiel) -> PlingyHUDInhalt
}

extension PlingySpiel.Modus {
    /// The one place that maps a mode to its rules.
    var regeln: any PlingySpielRegeln.Type {
        switch self {
        case .flug: PlingyFlugRegeln.self
        case .abwehr: PlingyAbwehrRegeln.self
        case .durchbruch: PlingyDurchbruchRegeln.self
        }
    }
}

// MARK: - Die Bestandsmodi im Durchlauf

/// The three classic modes run in the run as one `PlingySpiel` simulation: start, step, lives and end are the same for
/// them; what differs per mode (goal share, finish, progress text) lives in the mode's file.
extension PlingyDurchlaufRegeln where Self: PlingySpielRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) {
        lauf.bestandStarten()
    }

    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.bestandSchritt(dt: dt, eingabe: eingabe)
    }

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { lauf.spiel?.zeit }

    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt { lauf.spiel.map { hudInhalt($0) } ?? .leer }

    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.spiel?.leben ?? 0 }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) { lauf.punkte += lauf.spiel?.punkte ?? 0 }

    /// A classic mode is won when the game itself reached its goal (its cut began).
    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.spiel else { return false }
        lauf.punkte += fertig.punkte
        return bestandGeschafft
    }
}

extension PlingyDurchlauf {
    /// Builds the classic game for the current mode with the run's values.
    mutating func bestandStarten() {
        var neu = PlingySpiel(saat: saat)
        neu.starten()
        neu.setzeRuhig(ruhig)
        if let bestand = modus.bestandsModus {
            neu.springe(zu: bestand, punkte: 0, stufe: bestandsStufe)
        }
        neu.leben = leben
        // Das Startsignal gehört zum Durchlauf, nicht zu jedem Modus.
        _ = neu.nimmEreignisse()
        spiel = neu
    }

    /// One step of the classic game; the run takes its cut and its end over, the other events pass through.
    mutating func bestandSchritt(dt: Double, eingabe: PlingyEingabe) {
        guard var laufend = spiel else { return }
        laufend.schritt(dt: dt, eingabe: eingabe)
        // Den Schnitt und das Ende eines Modus übernimmt der Durchlauf; die übrigen Ereignisse reichen durch.
        let neu = laufend.nimmEreignisse()
        PlingyEffektSchicht.bestand(vorher: spiel, nachher: laufend, ereignisse: neu, effekte: &effekte,
                                    ruhig: ruhig)
        ereignisse += neu.filter { $0 != .modusWechsel && $0 != .spielende }
        let geschafft = laufend.wechsel != nil && laufend.zustand != .vorbei
        if geschafft { laufend.wechselAbgeben() }
        spiel = laufend
        uebernimmLeben(laufend.leben)
        if geschafft { modusAbschliessen(bestandGeschafft: true) }
        else if laufend.zustand == .vorbei { durchlaufBeenden() }
    }
}


/// SplitMix64: small, fast and identical on every launch, so one seed always yields one sequence.
nonisolated struct PlingyZufall: Sendable, Equatable, Codable {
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

    /// A value in 0 ..< 1.
    mutating func doppel() -> Double {
        Double(naechste() >> 11) / Double(1 << 53)
    }
}