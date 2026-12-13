import Foundation

/// How an account names itself under its service. One rule for every surface (rail, service row, title, folders):
/// a number or user name is needed only while two accounts of one service must be told apart, and then a real
/// account or workspace name stands before the phone number.
public enum Kontokennung {
    /// Whether a service shows its account's own identification at all.
    public static func zeigen(anzahl: Int) -> Bool { anzahl > 1 }

    /// The best name among the user's own name and the service's name. A pure number is the last choice; the
    /// login's own technical name only stands in when the service reports no name at all.
    public static func bevorzugt(eigener: String?, dienst: String?, ersatz: String?) -> String? {
        let kandidaten = [eigener, dienst].compactMap(bereinigt)
        if let name = kandidaten.first(where: { !istNummer($0) }) { return name }
        return kandidaten.first ?? bereinigt(ersatz)
    }

    /// A phone number (with any usual punctuation) has no name to show.
    public static func istNummer(_ text: String) -> Bool {
        let zeichen = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !zeichen.isEmpty else { return false }
        let digits = zeichen.filter(\.isNumber)
        guard !digits.isEmpty else { return false }
        return zeichen.allSatisfy { $0.isNumber || "+-() /. ".contains($0) }
    }

    private static func bereinigt(_ text: String?) -> String? {
        guard let text else { return nil }
        let sauber = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return sauber.isEmpty ? nil : sauber
    }
}
