import Foundation

/// Wording of the typing indicator, shared by Mac, iPhone and the tests.
public enum Tippanzeige {
    /// A typing event that never sends its stop expires after this long.
    public static let ablauf: TimeInterval = 10

    /// Nil for nobody. One person shows their name in a group; several count instead of listing names.
    public static func text(anzahl: Int, name: String? = nil) -> String? {
        switch anzahl {
        case ..<1: return nil
        case 1: return name.map { "\($0) tippt…" } ?? "tippt…"
        default: return "\(anzahl) Personen tippen…"
        }
    }

    /// Short form for the chat list preview.
    public static var liste: String { "tippt…" }
}
