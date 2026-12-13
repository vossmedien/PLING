import Foundation

/// The texts around bot buttons (`BotKnopfTexte.xcstrings`), German and English; the user's language decides.
public nonisolated enum BotKnopfText {
    public static let tabelle = "BotKnopfTexte"

    /// All keys of the catalogue, for the localisation test.
    public static let schluessel: [String] = [
        "botknopf.fehler.senden",
        "botknopf.gesendet",
        "botknopf.kopiert",
        "botknopf.liste",
        "botknopf.nicht.verfuegbar",
        "botknopf.link",
        "botknopf.tastatur",
    ]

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

    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }
}
