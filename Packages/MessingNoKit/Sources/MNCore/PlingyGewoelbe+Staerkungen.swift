import Foundation

/// Die sechs Stärkungen des Gewölbes (Konzept C.6): Leben, Schaden und Tempo aus dem Bestand, dazu die drei der
/// Bahn G2 (Fernrohr, Taktgeber, Schild). Die Lebensstärkung bleibt wie in G1 selten und hebt Höchstleben und Leben
/// um eins; die Umstellung auf „nur Höchstleben“ macht erst X1.
extension PlingyGewoelbe {
    public nonisolated enum Staerkung: String, Codable, Sendable, Equatable, CaseIterable {
        case leben, schaden, tempo, fernrohr, taktgeber, schild

        public var name: String { PlingyGewoelbeText.staerkungName(self) }

        /// Ab dieser Stufe kann die Stärkung im Gang liegen.
        public var abStufe: Int {
            switch self {
            case .leben, .schaden, .tempo, .fernrohr, .taktgeber: 1
            case .schild: 3
            }
        }

        public var istNeu: Bool {
            switch self {
            case .leben, .schaden, .tempo: false
            case .fernrohr, .taktgeber, .schild: true
            }
        }

        var textStamm: String { "plingy.gewoelbe.staerkung.\(rawValue)" }
    }

    /// Fernrohr: so viel weiter fliegen die Geschosse je Stück. Taktgeber: so viel kürzer wird der Schusstakt je Stück.
    public static let fernrohrZuwachs = 0.15
    public static let taktgeberAbzug = 0.08

    /// Die Reichweite des eigenen Feuers mit Fernrohr.
    public var reichweite: Double {
        Self.angriffReichweite * (1 + Self.fernrohrZuwachs * Double(staerke(.fernrohr)))
    }

    /// Der Schusstakt einer Waffe mit Taktgeber.
    public func takt(_ waffe: Waffe) -> Double {
        Self.regel(waffe).takt * (1 - Self.taktgeberAbzug * Double(staerke(.taktgeber)))
    }

    /// Die Schildstärkung fängt je Raum einen Treffer ab, bis zu zwei Stück.
    public var schildStaerke: Int { staerke(.schild) }
}
