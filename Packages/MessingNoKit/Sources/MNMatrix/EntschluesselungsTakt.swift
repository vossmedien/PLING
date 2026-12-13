import Foundation

/// The retry rhythm after undecryptable rows: a first attempt after a short pause, then growing gaps, and an end
/// after four attempts while the set of missing sessions stays the same.
public enum EntschluesselungsTakt {
    public static let abstaende: [Double] = [20, 60, 180, 600]
    public static let maxVersuche = 4

    /// Gap after the given attempt (1…4); a later attempt keeps the last, longest gap.
    public static func abstand(nach versuch: Int) -> Double {
        guard versuch >= 1 else { return abstaende[0] }
        return abstaende[min(versuch - 1, abstaende.count - 1)]
    }
}
