import Foundation

/// Die acht Waffen des Gewölbes (Konzept C.6): die vier aus dem Bestand (Stakkato, Streuschuss, Durchschlag,
/// Bumerang) und die vier der Bahn G2 (Funkenbogen, Sägeblatt, Mörser, Zielsucher). Eine Waffe ist eine Regel je
/// Schuss; der Schütze feuert von selbst auf das nächste Ziel in Reichweite.
extension PlingyGewoelbe {
    public nonisolated enum Waffe: String, Codable, Sendable, Equatable, CaseIterable {
        case stakkato, streuschuss, durchschlag, bumerang
        case funkenbogen, saegeblatt, moerser, zielsucher

        public var name: String { PlingyGewoelbeText.waffenName(self) }
        public var beschreibung: String { PlingyGewoelbeText.waffenBeschreibung(self) }

        /// Ab dieser Stufe kann die Waffe im Gang liegen (Konzept C.6).
        public var abStufe: Int {
            switch self {
            case .stakkato, .streuschuss, .durchschlag, .bumerang, .funkenbogen, .saegeblatt: 1
            case .moerser: 3
            case .zielsucher: 4
            }
        }

        /// Die Waffen der Bahn G2; der Katalog und die Abnahme nennen sie einzeln.
        public var istNeu: Bool {
            switch self {
            case .stakkato, .streuschuss, .durchschlag, .bumerang: false
            case .funkenbogen, .saegeblatt, .moerser, .zielsucher: true
            }
        }

        var textStamm: String { "plingy.gewoelbe.waffe.\(rawValue)" }
    }

    /// Was eine Waffe in einem Schuss tut. Die Felder ohne eigene Zahl bleiben auf ihrem Standard, damit die vier
    /// Bestandswaffen unverändert beschrieben werden.
    public nonisolated struct Waffenregel: Sendable, Equatable {
        public var takt: Double
        public var schaden: Double
        public var tempo: Double
        public var anzahl: Int
        public var streuung: Double
        /// So viele Gegner trifft ein Schuss nacheinander.
        public var durchschlag: Int
        /// Der Bumerang kommt zum Schützen zurück und trifft auch auf dem Rückweg.
        public var bumerang: Bool
        /// Der Funkenbogen springt auf so viele weitere Gegner im Umkreis `sprungAbstand`.
        public var sprung: Int
        public var sprungAbstand: Double
        /// Der Schaden der Sprünge als Anteil des ersten Treffers (C.6: 1 / 0,7 / 0,5).
        public var sprungAbfall: [Double]
        /// Das Sägeblatt prallt so oft von einer Wand ab, statt zu vergehen.
        public var abpraller: Int
        /// Der Mörser fliegt so lange im Bogen und schlägt dann mit Flächenschaden ein.
        public var bogen: Double
        public var flaeche: Double
        /// So viel Grad je Sekunde lenkt der Zielsucher nach.
        public var wendet: Double

        public init(takt: Double, schaden: Double, tempo: Double, anzahl: Int = 1, streuung: Double = 0,
                    durchschlag: Int = 0, bumerang: Bool = false, sprung: Int = 0, sprungAbstand: Double = 16,
                    sprungAbfall: [Double] = [], abpraller: Int = 0, bogen: Double = 0, flaeche: Double = 0,
                    wendet: Double = 0) {
            self.takt = takt
            self.schaden = schaden
            self.tempo = tempo
            self.anzahl = anzahl
            self.streuung = streuung
            self.durchschlag = durchschlag
            self.bumerang = bumerang
            self.sprung = sprung
            self.sprungAbstand = sprungAbstand
            self.sprungAbfall = sprungAbfall
            self.abpraller = abpraller
            self.bogen = bogen
            self.flaeche = flaeche
            self.wendet = wendet
        }

        /// Der erwartete Schaden je Sekunde, für die Waffenwahl des Bots. Nur eine Rangfolge, keine Messung: der
        /// Streuschuss trifft selten mit allen drei Schüssen, der Bumerang dafür zweimal.
        var guete: Double {
            // Für die Waffenwahl zählt der Kampf gegen einen einzelnen Boss: Sprünge, Abpraller und Durchschlag
            // treffen ihn nicht mehrfach. Nur der Bumerang trifft auf Hin- und Rückweg.
            let treffer = bumerang ? 2.0 : (anzahl > 1 ? Double(anzahl) * 0.5 : 1.0)
            return schaden * treffer / max(0.01, takt)
        }
    }

    /// Die Regel einer Waffe, ohne Stärkungen.
    public static func regel(_ waffe: Waffe) -> Waffenregel {
        switch waffe {
        case .stakkato:
            Waffenregel(takt: 0.22, schaden: 1, tempo: 135)
        case .streuschuss:
            Waffenregel(takt: 0.5, schaden: 1, tempo: 115, anzahl: 3, streuung: 0.2)
        case .durchschlag:
            Waffenregel(takt: 0.7, schaden: 3, tempo: 160, durchschlag: 3)
        case .bumerang:
            Waffenregel(takt: 1.0, schaden: 3, tempo: 95, bumerang: true)
        // Bahn G2 (Konzept C.6):
        case .funkenbogen:
            Waffenregel(takt: 0.45, schaden: 1, tempo: 170, sprung: 2, sprungAbstand: 16,
                        sprungAbfall: [0.7, 0.5])
        case .saegeblatt:
            Waffenregel(takt: 0.7, schaden: 1, tempo: 120, abpraller: 3)
        case .moerser:
            Waffenregel(takt: 0.9, schaden: 2, tempo: 0, bogen: 0.7, flaeche: 9)
        case .zielsucher:
            Waffenregel(takt: 0.6, schaden: 1.5, tempo: 45, wendet: 120)
        }
    }
}

extension PlingyGewoelbe.Gegner {
    /// Nimmt Schaden, auch halben (Zielsucher 1,5; Funkenbogen 0,7 und 0,5). Ganze Punkte fallen sofort, der Rest
    /// bleibt am Gegner und wird beim nächsten Treffer fällig. So bleiben die Leben ganze Zahlen im Spielstand.
    mutating func schadenNehmen(_ wert: Double) {
        let gesamt = schadensRest + max(0, wert)
        let ganz = Int(gesamt)
        schadensRest = min(1, max(0, gesamt - Double(ganz)))
        leben = max(0, leben - ganz)
    }
}

extension PlingyGewoelbe.Boss {
    /// Was für einen Gegner gilt, gilt auch für den Boss.
    mutating func schadenNehmen(_ wert: Double) {
        let gesamt = schadensRest + max(0, wert)
        let ganz = Int(gesamt)
        schadensRest = min(1, max(0, gesamt - Double(ganz)))
        leben = max(0, leben - ganz)
    }
}
