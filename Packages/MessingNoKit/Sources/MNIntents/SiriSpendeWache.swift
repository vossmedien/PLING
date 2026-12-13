import Foundation

/// A-36 follow-up: whether the app may talk to the system's Siri stores at all. `INVocabulary` raises an uncatchable
/// `NSInternalInconsistencyException` when the process lacks `com.apple.developer.siri` (unsigned simulator builds),
/// so the call must not happen without it. Off switch and missing entitlement both mean: do nothing.
public enum SiriSpendeWache {
    public enum Urteil: Equatable {
        case spenden
        /// The user's switch is off: callers clear what they own and skip the donation.
        case schalterAus
        /// No entitlement: a no-op with exactly one content-free log line (`SiriSpende.ohneBerechtigung`).
        case ohneBerechtigung
    }

    public static func urteil(schalterAn: Bool, berechtigung: Bool) -> Urteil {
        guard berechtigung else { return .ohneBerechtigung }
        return schalterAn ? .spenden : .schalterAus
    }

    /// The single line logged when the entitlement is missing: no chat name, no text.
    public static let logZeile = "Siri-Spende übersprungen: Berechtigung com.apple.developer.siri fehlt"
}
