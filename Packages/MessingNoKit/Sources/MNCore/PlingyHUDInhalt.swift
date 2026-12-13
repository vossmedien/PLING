import Foundation

/// Was ein Modus zusätzlich im HUD zeigt (U5, Konzept D.2 Nr. 1): bis zu drei laufende Wirkzeiten mit Restbalken und
/// die Gabenleiste mit dem, was der Durchlauf trägt. Jeder Modus liefert ihn über seine eigene Funktion; ist er leer,
/// zeigt das HUD nichts Neues.
public nonisolated struct PlingyHUDInhalt: Sendable, Equatable {
    /// Eine laufende Wirkung, etwa ein Item auf Zeit.
    public struct Wirkzeit: Sendable, Equatable {
        /// Kurzzeichen im HUD, höchstens drei Zeichen.
        public var kurz: String
        /// Der ganze Name für VoiceOver.
        public var name: String
        /// Verbleibende und gesamte Dauer in Sekunden.
        public var rest: Double
        public var dauer: Double

        public init(kurz: String, name: String, rest: Double, dauer: Double) {
            self.kurz = kurz
            self.name = name
            self.rest = rest
            self.dauer = dauer
        }

        /// Der Restbalken: 1 bei Beginn, 0 am Ende.
        public var anteil: Double { dauer > 0 ? min(1, max(0, rest / dauer)) : 0 }
    }

    /// Ein Eintrag der Gabenleiste: eine Gabe mit Stapeln, eine Waffe (ein Stapel) oder ein Zähler wie die Karten.
    public struct Gabe: Sendable, Equatable {
        public var kurz: String
        public var name: String
        public var stapel: Int

        public init(kurz: String, name: String, stapel: Int) {
            self.kurz = kurz
            self.name = name
            self.stapel = stapel
        }
    }

    /// Mehr laufende Wirkzeiten zeigt das HUD nicht; die ersten drei bleiben.
    public static let hoechstensWirkzeiten = 3
    public static let leer = PlingyHUDInhalt()

    public private(set) var wirkzeiten: [Wirkzeit]
    public var gaben: [Gabe]

    public init(wirkzeiten: [Wirkzeit] = [], gaben: [Gabe] = []) {
        self.wirkzeiten = Array(wirkzeiten.prefix(Self.hoechstensWirkzeiten))
        self.gaben = gaben
    }

    public var istLeer: Bool { wirkzeiten.isEmpty && gaben.isEmpty }
}

extension PlingyDurchlauf {
    /// Wirkzeiten und Gabenleiste des laufenden Modus, aus dessen eigener Funktion; dahinter die Rundengaben des
    /// Durchlaufs (Konzept D.2), die in jedem Modus gelten.
    public var hudInhalt: PlingyHUDInhalt {
        var inhalt = modus.regeln.hudInhalt(self)
        inhalt.gaben += rundengaben.map { PlingyHUDInhalt.Gabe(kurz: $0.kurz, name: $0.name, stapel: 1) }
        return inhalt
    }
}
