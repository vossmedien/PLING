import Foundation

/// The chat list's sentences that are built from parts live in one string catalogue (`ChatlisteTexte.xcstrings`),
/// German and English. Word order differs between the two, so the row never glues such a sentence together itself.
public nonisolated enum ChatlisteText {
    public static let tabelle = "ChatlisteTexte"

    /// All keys of the catalogue. The localisation test walks this list so a missing translation cannot slip through.
    public static let schluessel: [String] = [
        "chatliste.reaktion.person",
        "chatliste.reaktion.du",
        "chatliste.reaktion.direkt",
        "chatliste.reaktion.zitat",
    ]

    /// The text for a key. `sprache` fixes the language (tests and lab captures use it); without one the user's own
    /// language decides. The app declares only German in its Info.plist, so the language is picked from the user's
    /// list and the catalogue's own languages, exactly as `PlingyText` does.
    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        let code = sprache?.language.languageCode?.identifier
            ?? Bundle.preferredLocalizations(from: ["de", "en"], forPreferences: Locale.preferredLanguages).first
            ?? "de"
        guard let pfad = Bundle.module.path(forResource: code, ofType: "lproj"),
              let sprachBundle = Bundle(path: pfad) else {
            return String(localized: String.LocalizationValue(stringLiteral: schluessel),
                          table: tabelle, bundle: .module)
        }
        return sprachBundle.localizedString(forKey: schluessel, value: schluessel, table: tabelle)
    }

    /// A template with its values filled in. Only text values: the templates use `%@`.
    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }
}
