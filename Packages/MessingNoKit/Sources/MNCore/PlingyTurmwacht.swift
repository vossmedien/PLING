import Foundation

/// Turmwacht (Tower Defense, ≈ 45 s; Board `docs/design/plingy-kurzspiele/board/Main.dc.html`): Spam-Pixel laufen
/// einen Pfad zum Postfach. In 10 s Aufbau setzt man bis zu drei Filtertürme auf freie Plätze am Pfad, dann rollt
/// eine Welle mit 20 Pixeln (die letzten drei gepanzert) und zum Schluss der Rauschkönig als langsamer Brocken.
///
/// Jede Runde bringt einen neuen, geseedeten Pfad aus acht Grundformen; mitten in der Welle schwenkt eine Ecke auf
/// die Gegenseite (vorher angekündigt), damit Türme nicht dauerhaft passen. Nicht gesetzte Türme lassen sich auch
/// während der Welle noch setzen: Wer einen zurückhält, kann auf den Schwenk antworten.
///
/// Eine reine, geseedete Simulation: gleicher Seed, gleiche Runde, gleiche Eingaben, gleiches Spiel. Was durchkommt,
/// rechnet der Durchlauf in Leben um (`PlingyDurchlauf+Turmwacht.swift`).
public nonisolated struct PlingyTurmwacht: Sendable, Equatable, Codable {
    public nonisolated enum Phase: String, Sendable, Codable, Equatable { case aufbau, welle, vorbei }

    /// Die drei Turmarten: Netz bremst, Funke trifft einzeln, Welle trifft Gruppen.
    public nonisolated enum Turmart: String, Sendable, Codable, Equatable, CaseIterable {
        case netz, funke, welle

        public var reichweite: Double {
            switch self {
            case .netz: 21
            case .funke: 27
            case .welle: 18
            }
        }

        /// Sekunden zwischen zwei Schüssen (Netz wirkt dauernd).
        var takt: Double {
            switch self {
            case .netz: 0
            case .funke: 0.42
            case .welle: 0.9
            }
        }

        /// Schaden je Treffer: der Funke trifft einen hart, die Welle alle in Reichweite leicht.
        public var schaden: Int {
            switch self {
            case .netz: 0
            case .funke: 2
            case .welle: 1
            }
        }

        public var name: String { PlingyTurmwachtText.wert("plingy.turmwacht.turm.\(rawValue)") }
        public var beschreibung: String { PlingyTurmwachtText.wert("plingy.turmwacht.turm.\(rawValue).beschreibung") }
    }

    public nonisolated struct Turm: Sendable, Equatable, Codable {
        public var platz: Int
        public var art: Turmart
        /// Zeit bis zum nächsten Schuss.
        public var laden: Double
        /// Restzeit des sichtbaren Pulses (Welle) oder Strahls (Funke).
        public var puls: Double
        /// Das letzte Ziel des Funkens, für den Strahl im Bild.
        public var ziel: Punkt?
    }

    public nonisolated struct Pixel: Sendable, Equatable, Codable, Identifiable {
        public var id: Int
        public var x: Double
        public var y: Double
        /// Der nächste Wegpunkt.
        public var ziel: Int
        /// Der zurückgelegte Weg; der Funke zielt auf den Pixel, der am weitesten ist.
        public var weg: Double
        public var leben: Int
        public var maxLeben: Int
        public var gepanzert: Bool
        public var koenig: Bool
        /// Ob ein Netz ihn gerade bremst (für das Bild).
        public var gebremst: Bool
        /// Restzeit des Trefferblitzes.
        public var treffer: Double
    }

    /// Der angekündigte Pfadschwenk: Die Ecke `ecke` springt von `alt` nach `neu`.
    public nonisolated struct Schwenk: Sendable, Equatable, Codable {
        public var ecke: Int
        public var neu: Punkt
        public var alt: Punkt
    }

    // MARK: Feste Werte

    public static let aufbauDauer = 10.0
    public static let turmGrenze = 3
    public static let pixelAnzahl = 20
    public static let gepanzerte = 3
    public static let spawnTakt = 0.85
    /// Ab hier ist der Schwenk angekündigt, ab `schwenkZeit` gilt er (Sekunden der Welle).
    public static let ankuendigungZeit = 6.5
    public static let schwenkZeit = 9.5
    /// Netz: so schnell laufen gebremste Pixel noch (König weniger stark gebremst).
    static let netzFaktor = 0.45
    static let netzFaktorKoenig = 0.7

    // MARK: Zustand

    public internal(set) var saat: UInt64
    public internal(set) var stufe: Int
    public internal(set) var runde: Int
    public internal(set) var form: Form
    public internal(set) var gespiegelt: Bool
    public internal(set) var pfad: [Punkt]
    public internal(set) var schwenk: Schwenk?
    public internal(set) var geschwenkt = false
    public internal(set) var plaetze: [Punkt]
    public internal(set) var tuerme: [Turm] = []
    /// Die Art, die der nächste Tipp auf einen freien Platz setzt.
    public internal(set) var gewaehlteArt: Turmart = .funke
    public internal(set) var phase: Phase = .aufbau
    public internal(set) var aufbauRest = PlingyTurmwacht.aufbauDauer
    /// Sekunden seit Beginn der Welle.
    public internal(set) var zeit = 0.0
    /// Die ganze Uhr des Modus (Aufbau und Welle), für Bild und Effekte.
    public internal(set) var uhr = 0.0
    public internal(set) var pixel: [Pixel] = []
    public internal(set) var gespawnt = 0
    public internal(set) var koenigGespawnt = false
    public internal(set) var naechsteID = 1
    /// Durchgelassene Pixel (ohne König) und ob der König durchkam.
    public internal(set) var durchgelassen = 0
    public internal(set) var koenigDurch = false
    public internal(set) var koenigBesiegt = false
    public internal(set) var erledigt = 0
    public internal(set) var punkte = 0
    /// „Starker Start“ und „Startschild“: der erste durchgelassene Pixel prallt ab.
    public internal(set) var schild = false
    public internal(set) var rundenwerte: PlingyRundenwerte?
    /// Was im letzten Schritt das Feld verließ (erledigt oder durch), für die Effekte des Durchlaufs.
    public internal(set) var abgaenge: [Abgang] = []

    public nonisolated struct Abgang: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var koenig: Bool
        public var durch: Bool
        public var punkte: Int
    }

    public init(saat: UInt64, stufe: Int, runde: Int) {
        self.saat = saat
        self.stufe = max(1, stufe)
        self.runde = max(1, runde)
        let wahl = Self.formWahl(saat: saat, runde: runde)
        form = wahl.form
        gespiegelt = wahl.gespiegelt
        let grund = Self.pfad(wahl.form, gespiegelt: wahl.gespiegelt)
        pfad = grund
        var zufall = PlingyZufall(saat: saat ^ (UInt64(max(1, runde)) &* 0x1656_67B1_9E37_79F9))
        schwenk = Self.schwenk(grund, zufall: &zufall)
        plaetze = Self.plaetze(grund, schwenk: schwenk, zufall: &zufall)
    }

    // MARK: Abgeleitete Werte

    public var postfach: Punkt { pfad[pfad.count - 1] }
    public var istVorbei: Bool { phase == .vorbei }
    /// Gewonnen ist die Turmwacht, wenn der Rauschkönig fällt.
    public var gewonnen: Bool { phase == .vorbei && koenigBesiegt }
    public var schwenkAngekuendigt: Bool {
        phase == .welle && !geschwenkt && schwenk != nil && zeit >= Self.ankuendigungZeit
    }
    public var freieTuerme: Int { Self.turmGrenze - tuerme.count }
    public func turm(auf platz: Int) -> Turm? { tuerme.first { $0.platz == platz } }
    public func istFrei(_ platz: Int) -> Bool { plaetze.indices.contains(platz) && turm(auf: platz) == nil }
    /// Alle Gegner der Welle, König eingeschlossen.
    public static var gegnerGesamt: Int { pixelAnzahl + 1 }
    public var abgehandelt: Int { erledigt + durchgelassen + (koenigDurch ? 1 : 0) }

    /// Laufzeit eines Pixels über den ganzen Pfad in Sekunden; der Pfad jeder Form dauert gleich lang.
    var laufzeit: Double { max(11, 16 - 0.4 * Double(stufe - 1)) }
    var laufzeitKoenig: Double { max(20, 30 - 0.8 * Double(stufe - 1)) }
    var pixelLeben: Int { 3 + (stufe - 1) / 2 }
    var panzerLeben: Int { 8 + stufe }
    var koenigLeben: Int {
        let grund = 20 + 4 * (stufe - 1)
        return rundenwerte?.sturm == true ? grund + grund / 2 : grund
    }

    // MARK: Eingaben

    public mutating func waehleArt(_ art: Turmart) {
        guard phase != .vorbei else { return }
        gewaehlteArt = art
    }

    /// Setzt einen Turm der gewählten Art auf einen freien Platz; höchstens drei, auch noch während der Welle.
    @discardableResult
    public mutating func setze(platz: Int, art: Turmart? = nil) -> Bool {
        guard phase != .vorbei, istFrei(platz), tuerme.count < Self.turmGrenze else { return false }
        let neueArt = art ?? gewaehlteArt
        tuerme.append(Turm(platz: platz, art: neueArt, laden: 0.2, puls: 0, ziel: nil))
        return true
    }

    /// Beendet den Aufbau vor der Zeit („LOS“).
    public mutating func los() {
        guard phase == .aufbau else { return }
        phase = .welle
        aufbauRest = 0
    }

    // MARK: Schritt

    public mutating func schritt(dt: Double) {
        let dt = min(max(dt, 0), 0.05)
        guard dt > 0, phase != .vorbei else { return }
        abgaenge.removeAll(keepingCapacity: true)
        uhr += dt
        if phase == .aufbau {
            aufbauRest -= dt
            if aufbauRest <= 0 { los() }
            return
        }
        zeit += dt
        spawnen()
        schwenken()
        bewegen(dt: dt)
        schiessen(dt: dt)
        aufraeumen()
        if koenigGespawnt, pixel.isEmpty {
            phase = .vorbei
            if durchgelassen == 0, !koenigDurch { punkte += Self.punkteOhneLeck }
        }
    }

    private mutating func spawnen() {
        let start = pfad[0]
        while gespawnt < Self.pixelAnzahl, zeit >= Double(gespawnt) * Self.spawnTakt {
            let gepanzert = gespawnt >= Self.pixelAnzahl - Self.gepanzerte
            let leben = gepanzert ? panzerLeben : pixelLeben
            pixel.append(Pixel(id: naechsteID, x: start.x, y: start.y, ziel: 1, weg: 0, leben: leben,
                               maxLeben: leben, gepanzert: gepanzert, koenig: false, gebremst: false, treffer: 0))
            naechsteID += 1
            gespawnt += 1
        }
        let koenigAb = Double(Self.pixelAnzahl) * Self.spawnTakt + 1.4
        if !koenigGespawnt, gespawnt >= Self.pixelAnzahl, zeit >= koenigAb {
            koenigGespawnt = true
            pixel.append(Pixel(id: naechsteID, x: start.x, y: start.y, ziel: 1, weg: 0, leben: koenigLeben,
                               maxLeben: koenigLeben, gepanzert: true, koenig: true, gebremst: false, treffer: 0))
            naechsteID += 1
        }
    }

    /// Der angekündigte Schwenk: Die Ecke springt; wer gerade zu ihr lief, läuft zur neuen Ecke.
    private mutating func schwenken() {
        guard !geschwenkt, let schwenk, zeit >= Self.schwenkZeit else { return }
        geschwenkt = true
        pfad[schwenk.ecke] = schwenk.neu
    }

    private mutating func bewegen(dt: Double) {
        let laenge = max(1, Self.laenge(pfad))
        let netze = tuerme.filter { $0.art == .netz }.map { (plaetze[$0.platz], $0.art.reichweite) }
        for index in pixel.indices {
            var p = pixel[index]
            let punkt = Punkt(p.x, p.y)
            p.gebremst = netze.contains { punkt.abstand($0.0) <= $0.1 }
            let grund = laenge / (p.koenig ? laufzeitKoenig : laufzeit)
            var rest = grund * dt * (p.gebremst ? (p.koenig ? Self.netzFaktorKoenig : Self.netzFaktor) : 1)
            p.treffer = max(0, p.treffer - dt)
            while rest > 0, p.ziel < pfad.count {
                let ziel = pfad[p.ziel]
                let abstand = hypot(ziel.x - p.x, ziel.y - p.y)
                if abstand <= rest {
                    p.x = ziel.x
                    p.y = ziel.y
                    p.weg += abstand
                    rest -= abstand
                    p.ziel += 1
                } else {
                    p.x += (ziel.x - p.x) / abstand * rest
                    p.y += (ziel.y - p.y) / abstand * rest
                    p.weg += rest
                    rest = 0
                }
            }
            pixel[index] = p
        }
    }

    private mutating func schiessen(dt: Double) {
        for index in tuerme.indices {
            var turm = tuerme[index]
            turm.puls = max(0, turm.puls - dt)
            turm.laden = max(0, turm.laden - dt)
            let ort = plaetze[turm.platz]
            let inReichweite = pixel.indices.filter {
                pixel[$0].ziel < pfad.count && Punkt(pixel[$0].x, pixel[$0].y).abstand(ort) <= turm.art.reichweite
            }
            guard turm.art != .netz, turm.laden <= 0, !inReichweite.isEmpty else {
                tuerme[index] = turm
                continue
            }
            switch turm.art {
            case .funke:
                // Der Funke trifft den Pixel, der am weitesten ist.
                guard let ziel = inReichweite.max(by: { pixel[$0].weg < pixel[$1].weg }) else { break }
                treffe(ziel, schaden: turm.art.schaden)
                turm.ziel = Punkt(pixel[ziel].x, pixel[ziel].y)
                turm.puls = 0.12
            case .welle:
                for ziel in inReichweite { treffe(ziel, schaden: turm.art.schaden) }
                turm.puls = 0.35
            case .netz:
                break
            }
            turm.laden = turm.art.takt
            tuerme[index] = turm
        }
    }

    private mutating func treffe(_ index: Int, schaden: Int) {
        pixel[index].leben -= schaden
        pixel[index].treffer = 0.12
    }

    /// Erledigte Pixel geben Punkte, durchgelassene zählen für den Durchlauf.
    private mutating func aufraeumen() {
        var bleiben: [Pixel] = []
        for p in pixel {
            if p.leben <= 0 {
                erledigt += 1
                let wert = p.koenig ? Self.punkteKoenig : p.gepanzert ? Self.punktePanzer : Self.punktePixel
                punkte += wert
                if p.koenig { koenigBesiegt = true }
                abgaenge.append(Abgang(x: p.x, y: p.y, koenig: p.koenig, durch: false, punkte: wert))
            } else if p.ziel >= pfad.count {
                if p.koenig {
                    koenigDurch = true
                } else if schild {
                    schild = false
                    erledigt += 1
                } else {
                    durchgelassen += 1
                }
                abgaenge.append(Abgang(x: p.x, y: p.y, koenig: p.koenig, durch: true, punkte: 0))
            } else {
                bleiben.append(p)
            }
        }
        pixel = bleiben
    }

    static let punktePixel = 4
    static let punktePanzer = 8
    static let punkteKoenig = 30
    static let punkteOhneLeck = 15

    // MARK: Rahmen

    /// Schild, Sturm und Reserve aus dem Durchlauf (Konzept D.2).
    mutating func rundenwerteSetzen(_ werte: PlingyRundenwerte, schild neu: Bool) {
        rundenwerte = werte
        if neu { schild = true }
    }

    public var istPlausibel: Bool {
        stufe >= 1 && stufe <= 1000 && runde >= 1 && runde <= PlingySpielstand.rundenGrenze
            && pfad.count >= 2 && pfad.count <= 16 && plaetze.count <= Self.platzAnzahl
            && (schwenk.map { $0.ecke >= 1 && $0.ecke <= pfad.count - 2 && $0.neu.x.isFinite && $0.neu.y.isFinite }
                ?? true)
            && tuerme.count <= Self.turmGrenze && tuerme.allSatisfy { plaetze.indices.contains($0.platz) }
            && Set(tuerme.map(\.platz)).count == tuerme.count
            && pixel.count <= Self.gegnerGesamt && gespawnt <= Self.pixelAnzahl && abgaenge.count <= Self.gegnerGesamt
            && pixel.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.weg.isFinite && $0.ziel >= 0 }
            && durchgelassen >= 0 && durchgelassen <= Self.gegnerGesamt && erledigt <= Self.gegnerGesamt
            && punkte >= 0 && punkte <= PlingySpielstand.punkteGrenze
            && zeit.isFinite && zeit >= 0 && zeit < 10_000 && uhr.isFinite && uhr >= 0 && uhr < 10_000
            && aufbauRest.isFinite && aufbauRest <= Self.aufbauDauer && aufbauRest >= -1
            // Ein fremder Stand darf keine Schleife dehnen, keine Rechnung überlaufen lassen und niemanden ausperren.
            && gespawnt >= 0 && erledigt >= 0 && (1 ... Self.gegnerGesamt + 1).contains(naechsteID)
            && pixel.allSatisfy { (-100_000 ... 100_000).contains($0.leben) && $0.ziel <= pfad.count && Self.imFeld(Punkt($0.x, $0.y)) }
            && (pfad + plaetze + (schwenk.map { [$0.neu, $0.alt] } ?? [])).allSatisfy(Self.imFeld)
            && abgaenge.allSatisfy { Self.imFeld(Punkt($0.x, $0.y)) }
    }

    /// Das Feld mit Rand; weiter draußen liegt kein echter Wegpunkt, Platz oder Pixel.
    private static func imFeld(_ punkt: Punkt) -> Bool {
        (-200 ... 400).contains(punkt.x) && (-200 ... 400).contains(punkt.y)
    }
}

// MARK: - Bot

extension PlingyTurmwacht {
    /// Der Bot setzt im Aufbau alle drei Türme: die Welle an den Platz, der am meisten Pfad abdeckt, den Funken an den
    /// nächstbesten, das Netz an den dritten. Gezählt wird der Pfad vor und nach dem Schwenk.
    public nonisolated enum Bot {
        public static func setzen(_ t: PlingyTurmwacht) -> (platz: Int, art: Turmart)? {
            guard t.phase == .aufbau, t.freieTuerme > 0 else { return nil }
            var nachher = t.pfad
            if let s = t.schwenk { nachher[s.ecke] = s.neu }
            let reihe: [Turmart] = [.welle, .funke, .netz]
            let art = reihe[min(t.tuerme.count, reihe.count - 1)]
            let frei = t.plaetze.indices.filter { t.istFrei($0) }
            let bester = frei.max { links, rechts in
                wert(t.plaetze[links], art, t, nachher) < wert(t.plaetze[rechts], art, t, nachher)
            }
            return bester.map { ($0, art) }
        }

        private static func wert(_ p: Punkt, _ art: Turmart, _ t: PlingyTurmwacht, _ nachher: [Punkt]) -> Double {
            // Abstand zu den schon gesetzten Türmen zählt wenig: Gruppen wirken zusammen besser.
            abdeckung(p, reichweite: art.reichweite, pfad: t.pfad) + abdeckung(p, reichweite: art.reichweite, pfad: nachher)
        }
    }
}

// MARK: - Wörter

public nonisolated enum PlingyTurmwachtText {
    public static let schluessel: [String] = [
        "plingy.modus.turmwacht",
        "plingy.ziel.turmwacht",
        "plingy.turmwacht.aufbau",
        "plingy.turmwacht.welle",
        "plingy.turmwacht.los",
        "plingy.turmwacht.platz",
        "plingy.turmwacht.platz.frei",
        "plingy.turmwacht.fortschritt",
        "plingy.turmwacht.schwenk.naht",
        "plingy.turmwacht.schwenk.jetzt",
        "plingy.turmwacht.durch",
        "plingy.turmwacht.koenig",
        "plingy.turmwacht.postfach",
    ] + PlingyTurmwacht.Turmart.allCases.flatMap {
        ["plingy.turmwacht.turm.\($0.rawValue)", "plingy.turmwacht.turm.\($0.rawValue).beschreibung"]
    }

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }
}
