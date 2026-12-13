import Foundation
import MNPushAbruf

/// What the settings page and the copied diagnosis say about how the last pushes ended: only the counts of the
/// extension's result words (`PushErgebnisse`), never anything of a chat.
public enum MitteilungsErgebnisse {
    /// The iPhone's extension writes them. The Mac has no extension and no App Group container to ask for (asking
    /// would raise the system's cross-app prompt), so it reads nothing.
    static func lesen(ordner: URL?) -> [PushErgebnis] { PushErgebnisse.lies(in: ordner) }

    static func defaultOrdner() -> URL? {
        #if os(iOS)
        PushAblage.container()
        #else
        nil
        #endif
    }

    /// Sign-out.
    public static func leeren() { PushErgebnisse.leeren(in: defaultOrdner()) }

    /// „Letzte 50 Mitteilungen: 42 entschlüsselt, 8 Frist“, nil while nothing was recorded.
    public static func zeile() -> String? { zeile(ordner: defaultOrdner()) }
    static func zeile(ordner: URL?) -> String? { PushErgebnisse.zusammenfassung(lesen(ordner: ordner)) }

    /// The same numbers for the copied diagnosis, with one line per service.
    public static func diagnoseZeilen() -> [String] { diagnoseZeilen(ordner: defaultOrdner()) }
    static func diagnoseZeilen(ordner: URL?) -> [String] { PushErgebnisse.diagnoseZeilen(lesen(ordner: ordner)) }
}
