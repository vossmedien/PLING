import Foundation

/// The short effects of the game: hit flashes, splinters, score pop-ups, screen shake and the spark rain of a mode
/// cut. They live in the simulation (deterministic, pause with the game) and are only drawn by the view. „Ruhige
/// Darstellung“ draws the calm variants, so no flash and no shake reach a player who asked for less motion.
public nonisolated struct PlingyEffekte: Sendable, Equatable, Codable {
    /// A short rectangle of light over a hit body.
    public nonisolated struct Blitz: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var breite: Double
        public var hoehe: Double
        public var rest: Double
        public var dauer: Double
        public var magenta: Bool

        public var anteil: Double { dauer <= 0 ? 0 : max(0, rest / dauer) }
    }

    /// A pixel splinter flying away from a broken body.
    public nonisolated struct Splitter: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var vx: Double
        public var vy: Double
        public var rest: Double
        public var dauer: Double
        public var gross: Bool
        public var magenta: Bool

        public var anteil: Double { dauer <= 0 ? 0 : max(0, rest / dauer) }
    }

    /// A rising number (points, combo) or a power-up name.
    public nonisolated struct Popup: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var wert: Int
        public var text: String
        public var rest: Double
        public var dauer: Double

        public var anteil: Double { dauer <= 0 ? 0 : max(0, rest / dauer) }
    }

    public nonisolated struct Wackeln: Sendable, Equatable, Codable {
        public var rest: Double
        public var dauer: Double
        public var staerke: Double

        public var anteil: Double { dauer <= 0 ? 0 : max(0, rest / dauer) }
    }

    public internal(set) var blitze: [Blitz] = []
    public internal(set) var splitter: [Splitter] = []
    public internal(set) var popups: [Popup] = []
    public internal(set) var wackeln: Wackeln?
    /// Remaining spark rain of a mode cut; the view derives its falling sparks from this and the game clock.
    public internal(set) var funkenregen = 0.0
    public internal(set) var funkenregenDauer = 0.0
    /// A short freeze of the action on a heavy hit (hit-stop): the run skips simulation time while it lasts, the
    /// effects keep running. Never in calm mode.
    public internal(set) var trefferPause = 0.0
    /// A short announcement in the middle of the field (boss warning, level up, victory, defeat). It eases in and
    /// out instead of popping; the newest one replaces the old.
    public internal(set) var einblendung: Einblendung?
    /// Rest of a boss's arrival (descend, grow, swarmers spiralling in): the boss is never just there.
    public internal(set) var bossAuftritt = 0.0
    public static let auftrittDauer = 1.2
    /// 0 when the boss arrives, 1 once it is fully in place.
    public var bossAuftrittAnteil: Double { 1 - max(0, min(1, bossAuftritt / Self.auftrittDauer)) }

    public nonisolated struct Einblendung: Sendable, Equatable, Codable {
        public nonisolated enum Art: String, Sendable, Equatable, Codable {
            case warnung, belohnung, info, niederlage
        }

        /// One argument of the banner text: a literal (a number) or another catalogue key, translated when drawn.
        public nonisolated enum Teil: Sendable, Equatable, Codable {
            case wert(String)
            case schluessel(String)
        }

        /// The catalogue key and its arguments, not the translated text: a saved stand stays language-free and the
        /// banner speaks the language the player has when the stand is resumed.
        public var schluessel: String
        public var argumente: [Teil]
        public var art: Art
        public var rest: Double
        public var dauer: Double

        public init(schluessel: String, argumente: [Teil] = [], art: Art, rest: Double, dauer: Double) {
            self.schluessel = schluessel
            self.argumente = argumente
            self.art = art
            self.rest = rest
            self.dauer = dauer
        }

        /// The banner in the player's language (or `sprache`), translated at the moment it is drawn or announced.
        /// A template whose placeholders do not match the arguments is never formatted (that would read past them).
        public func text(sprache: Locale? = nil) -> String {
            let vorlage = PlingyText.wert(schluessel, sprache: sprache)
            guard Self.platzhalter(vorlage) == argumente.count else { return "" }
            guard !argumente.isEmpty else { return vorlage }
            let werte: [String] = argumente.map {
                switch $0 {
                case .wert(let w): w
                case .schluessel(let k): PlingyText.wert(k, sprache: sprache)
                }
            }
            return String(format: vorlage, arguments: werte)
        }

        public var text: String { text() }

        /// Keys only from the game's own namespace, few short arguments, and in every language exactly as many
        /// arguments as the template has placeholders (a key argument itself takes none): a forged or foreign stand
        /// can neither smuggle long text in nor make the drawing format past its arguments.
        var istPlausibel: Bool {
            func schluesselOk(_ k: String) -> Bool { k.hasPrefix("plingy.") && k.count <= 48 }
            func passt(_ k: String, anzahl: Int) -> Bool {
                Self.sprachen.allSatisfy { Self.platzhalter(PlingyText.wert(k, sprache: $0)) == anzahl }
            }
            return schluesselOk(schluessel) && argumente.count <= 3
                && passt(schluessel, anzahl: argumente.count)
                && argumente.allSatisfy {
                    switch $0 {
                    case .wert(let w): w.count <= 12
                    case .schluessel(let k): schluesselOk(k) && passt(k, anzahl: 0)
                    }
                }
                && rest.isFinite && rest <= dauer && dauer <= 5
        }

        static let sprachen = [Locale(identifier: "de"), Locale(identifier: "en")]

        /// The number of arguments a template takes: `%@` counts one each, `%n$@` up to the highest position, `%%`
        /// none. Any other conversion makes the template unusable here (nil).
        static func platzhalter(_ vorlage: String) -> Int? {
            var folgend = 0
            var hoechste = 0
            var zeichen = Substring(vorlage)
            while let prozent = zeichen.firstIndex(of: "%") {
                var rest = zeichen[zeichen.index(after: prozent)...]
                if rest.first == "%" { zeichen = rest.dropFirst(); continue }
                let ziffern = rest.prefix(while: \.isNumber)
                rest = rest.dropFirst(ziffern.count)
                if !ziffern.isEmpty {
                    guard rest.first == "$", let position = Int(ziffern), position >= 1 else { return nil }
                    rest = rest.dropFirst()
                    hoechste = max(hoechste, position)
                } else {
                    folgend += 1
                }
                guard rest.first == "@" else { return nil }
                zeichen = rest.dropFirst()
            }
            return max(folgend, hoechste)
        }

        /// 0 → 1 over the first 0.22 s, holds, 1 → 0 over the last 0.35 s.
        public var deckung: Double {
            let vergangen = dauer - rest
            return max(0, min(1, min(vergangen / 0.22, rest / 0.35)))
        }

        /// 0 → 1 during the ease-in, for a scale from 0.85 to 1 (the view skips it in calm mode).
        public var auftritt: Double { max(0, min(1, (dauer - rest) / 0.22)) }
    }

    /// The lists are capped, so a long round cannot grow the state without bound.
    static let hoechstens = 40

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case blitze, splitter, popups, wackeln, funkenregen, funkenregenDauer, trefferPause, einblendung, bossAuftritt
    }

    /// Stands saved before the hit-stop and the announcements existed still load (both start empty).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blitze = try c.decode([Blitz].self, forKey: .blitze)
        splitter = try c.decode([Splitter].self, forKey: .splitter)
        popups = try c.decode([Popup].self, forKey: .popups)
        wackeln = try c.decodeIfPresent(Wackeln.self, forKey: .wackeln)
        funkenregen = try c.decode(Double.self, forKey: .funkenregen)
        funkenregenDauer = try c.decode(Double.self, forKey: .funkenregenDauer)
        trefferPause = try c.decodeIfPresent(Double.self, forKey: .trefferPause) ?? 0
        // A banner saved as translated text (before the catalogue keys) is dropped: it lasts only a second or two.
        // So is one that does not fit its template: a stand from another device or a forged one must not crash the
        // drawing.
        einblendung = ((try? c.decodeIfPresent(Einblendung.self, forKey: .einblendung)) ?? nil)
            .flatMap { $0.istPlausibel ? $0 : nil }
        bossAuftritt = try c.decodeIfPresent(Double.self, forKey: .bossAuftritt) ?? 0
    }

    // MARK: Spawning

    public mutating func trefferBlitz(x: Double, y: Double, breite: Double, hoehe: Double, magenta: Bool) {
        blitze.append(Blitz(x: x, y: y, breite: breite, hoehe: hoehe, rest: 0.16, dauer: 0.16, magenta: magenta))
        if blitze.count > Self.hoechstens { blitze.removeFirst(blitze.count - Self.hoechstens) }
    }

    mutating func splitter(x: Double, y: Double, anzahl: Int, zufall: inout PlingyZufall, gross: Bool) {
        for _ in 0 ..< max(0, anzahl) {
            let winkel = zufall.doppel() * 2 * .pi
            let tempo = 18 + zufall.doppel() * 44
            splitter.append(Splitter(x: x, y: y,
                                     vx: cos(winkel) * tempo,
                                     vy: sin(winkel) * tempo - 14,
                                     rest: 0.35 + zufall.doppel() * 0.35,
                                     dauer: 0.7,
                                     gross: gross,
                                     magenta: zufall.doppel() < 0.5))
        }
        if splitter.count > Self.hoechstens { splitter.removeFirst(splitter.count - Self.hoechstens) }
    }

    public mutating func popup(x: Double, y: Double, wert: Int, text: String = "") {
        popups.append(Popup(x: x, y: y, wert: wert, text: text, rest: 0.8, dauer: 0.8))
        if popups.count > 12 { popups.removeFirst(popups.count - 12) }
    }

    public mutating func wackle(staerke: Double) {
        wackeln = Wackeln(rest: 0.35, dauer: 0.35, staerke: max(0, staerke))
    }

    /// Hit-stop of at most 0.15 s; a running one is only extended, never stacked.
    public mutating func pause(_ dauer: Double) {
        trefferPause = min(0.15, max(trefferPause, dauer))
    }

    public mutating func einblenden(_ schluessel: String, _ argumente: Einblendung.Teil..., art: Einblendung.Art,
                                    dauer: Double = 1.4) {
        einblendung = Einblendung(schluessel: schluessel, argumente: argumente, art: art, rest: dauer, dauer: dauer)
    }

    public mutating func bossTrittAuf() {
        bossAuftritt = Self.auftrittDauer
    }

    /// What a loaded stand may contain: bounded lists, a short pause, a short text.
    public var istPlausibel: Bool {
        blitze.count <= Self.hoechstens && splitter.count <= Self.hoechstens && popups.count <= 12
            && trefferPause.isFinite && trefferPause >= 0 && trefferPause <= 0.15
            && bossAuftritt.isFinite && bossAuftritt >= 0 && bossAuftritt <= Self.auftrittDauer
            && funkenregen.isFinite && funkenregen >= 0 && funkenregen <= 10
            && (einblendung?.istPlausibel ?? true)
    }

    mutating func pauseBeenden() {
        trefferPause = 0
    }

    mutating func pauseVerbrauchen(_ dt: Double) {
        trefferPause = max(0, trefferPause - dt)
    }

    public mutating func regen(starten dauer: Double) {
        funkenregen = max(funkenregen, dauer)
        funkenregenDauer = max(funkenregenDauer, dauer)
    }

    // MARK: Tick

    public mutating func fortschreiben(dt: Double) {
        for index in blitze.indices { blitze[index].rest -= dt }
        blitze.removeAll { $0.rest <= 0 }

        for index in splitter.indices {
            splitter[index].rest -= dt
            splitter[index].x += splitter[index].vx * dt
            splitter[index].y += splitter[index].vy * dt
            splitter[index].vy += 90 * dt
        }
        splitter.removeAll { $0.rest <= 0 }

        for index in popups.indices {
            popups[index].rest -= dt
            popups[index].y -= 9 * dt
        }
        popups.removeAll { $0.rest <= 0 }

        if var wackeln {
            wackeln.rest -= dt
            if wackeln.rest <= 0 { self.wackeln = nil } else { self.wackeln = wackeln }
        }

        if funkenregen > 0 { funkenregen = max(0, funkenregen - dt) }
        if funkenregenDauer > 0, funkenregen <= 0 { funkenregenDauer = 0 }

        if bossAuftritt > 0 { bossAuftritt = max(0, bossAuftritt - dt) }

        if var einblendung {
            einblendung.rest -= dt
            self.einblendung = einblendung.rest <= 0 ? nil : einblendung
        }
    }
}

/// The measured frame clock of the game view: it turns real timestamps into a bounded simulation step and keeps the
/// worst interval, so a lab run can name the frame that stuttered instead of only asserting that it looked smooth.
public nonisolated struct PlingyBildtakt: Sendable, Equatable {
    /// The longest step the simulation may receive at once (the game never fast-forwards after a stall).
    public static let groessterSchritt = 0.1
    /// A frame longer than this is reported as a stall (1.5 × the 60 Hz target from the brief).
    public static let stoerSchwelle = 1.5 / 60.0

    public private(set) var letzter: Double?
    public private(set) var anzahl = 0
    public private(set) var groesster = 0.0
    public private(set) var summe = 0.0
    public private(set) var stoerungen = 0

    public init() {}

    /// Feeds one timestamp (seconds), returns the step to simulate: never above `groessterSchritt`.
    public mutating func messen(jetzt: Double) -> Double {
        guard let letzter else {
            self.letzter = jetzt
            return PlingySpiel.festerSchritt
        }
        self.letzter = jetzt
        let abstand = max(0, jetzt - letzter)
        anzahl += 1
        summe += abstand
        groesster = max(groesster, abstand)
        if abstand > Self.stoerSchwelle { stoerungen += 1 }
        return min(abstand, Self.groessterSchritt)
    }

    public var mittel: Double { anzahl == 0 ? 0 : summe / Double(anzahl) }
}
