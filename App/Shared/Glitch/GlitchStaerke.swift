import CoreGraphics
import Foundation
import Observation

/// How hard the Glitch theme works. „Wild“ is the default of the design; „Ruhig“ stays near the old picture,
/// „Extrem“ pushes whole sections much further. The calm switch still stops everything above this.
@Observable
final class GlitchStaerkeStand {
    nonisolated enum Stufe: String, CaseIterable, Identifiable, Sendable {
        case ruhig
        case wild
        case extrem

        var id: String { rawValue }

        var name: String {
            switch self {
            case .ruhig: "Ruhig"
            case .wild: "Wild"
            case .extrem: "Extrem"
            }
        }

        /// Multiplier on the design's strength. „Wild“ is the new default and clearly above the old picture.
        var faktor: CGFloat {
            switch self {
            case .ruhig: 1
            case .wild: 1.5
            case .extrem: 2.2
            }
        }
    }

    static let shared = GlitchStaerkeStand()
    nonisolated static let schluessel = "messingno.glitchStaerke"
    nonisolated static let standard = Stufe.wild

    /// The stored choice. Unknown or missing values mean „Wild“.
    private(set) var stufe: Stufe

    @ObservationIgnored private let speicher: UserDefaults

    init(speicher: UserDefaults = .standard) {
        self.speicher = speicher
        stufe = Stufe(rawValue: speicher.string(forKey: Self.schluessel) ?? "") ?? Self.standard
    }

    /// Multiplier for every offset, every tile mass and every single rift.
    var faktor: CGFloat { stufe.faktor }

    /// The design's baseline times the chosen level.
    var staerke: CGFloat { GlitchVorgaben.staerke * faktor }

    func setzen(_ neu: Stufe) {
        guard neu != stufe else { return }
        stufe = neu
        speicher.set(neu.rawValue, forKey: Self.schluessel)
    }
}
