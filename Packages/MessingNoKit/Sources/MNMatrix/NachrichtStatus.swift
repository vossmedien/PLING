import Foundation

/// What an own message's status tells the sender. Matrix itself has no delivery receipt (only `m.read`), so
/// `zugestellt` appears only when a source reports it; without such a signal the message stays "gesendet".
public enum NachrichtStatus: Equatable, Sendable {
    case wirdGesendet
    case gesendet
    case zugestellt
    case gelesen
    case fehlgeschlagen

    /// One rule for Mac, iPhone and the tests.
    ///
    /// `zugestellt` is an explicit input because no Matrix receipt carries delivery; a bridge that never reports it
    /// leaves the message at "gesendet". `leser` counts the foreign receipts that cover this message.
    public static func ableiten(sendeZustand: SendState, hatEreignis: Bool, leser: Int, zugestellt: Bool = false) -> NachrichtStatus {
        switch sendeZustand {
        case .failed: return .fehlgeschlagen
        case .sending: return .wirdGesendet
        case .sent:
            if leser > 0 { return .gelesen }
            if zugestellt { return .zugestellt }
            return hatEreignis ? .gesendet : .wirdGesendet
        }
    }

    /// VoiceOver text; shape and number already tell the states apart without colour.
    public var vorlesen: String {
        switch self {
        case .wirdGesendet: "wird gesendet"
        case .gesendet: "gesendet"
        case .zugestellt: "zugestellt"
        case .gelesen: "gelesen"
        case .fehlgeschlagen: "fehlgeschlagen"
        }
    }
}
