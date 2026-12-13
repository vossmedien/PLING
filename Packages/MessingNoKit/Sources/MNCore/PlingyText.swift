import Foundation

/// Every word the game shows lives in a string catalogue, German and English: the frame's words in
/// `PlingyTexte.xcstrings`, each mode's own words in `PlingyTexte<Modus>.xcstrings`. A key lives in exactly one of them.
/// The rest of the app stays German for now: only the game's own texts are prepared for both languages.
public nonisolated enum PlingyText {
    /// The frame's table; each catalogue file and its table share the name.
    public static let tabelle = "PlingyTexte"

    /// The frame's table first, then one table per mode (`PlingyTexteFlug`, …). The lookup walks them in this order.
    public static let tabellen: [String] = [tabelle] + PlingyModus.allCases.map { tabelle(fuer: $0) }

    /// The catalogue of a mode's own words.
    public static func tabelle(fuer modus: PlingyModus) -> String {
        tabelle + modus.rawValue.prefix(1).uppercased() + modus.rawValue.dropFirst()
    }

    /// All keys the game uses. The localisation test walks this list so a missing translation cannot slip through.
    public static let schluessel: [String] = [
        "plingy.start.titel",
        "plingy.start.untertitel",
        "plingy.start.tippen",
        "plingy.start.modi",
        "plingy.hinweis.mac",
        "plingy.hinweis.iphone",
        "plingy.signal",
        "plingy.signal.wert",
        "plingy.stufe",
        "plingy.stufe.wert",
        "plingy.beste",
        "plingy.beste.leer",
        "plingy.ende.titel",
        "plingy.ende.nochmal",
        "plingy.ende.zurueck",
        "plingy.ton.aus",
        "plingy.ton.an",
        "plingy.schliessen",
        "plingy.spielen",
        "plingy.feld",
        "plingy.feld.hinweis.laeuft",
        "plingy.feld.hinweis.bereit",
        "plingy.ansage.modus",
        "plingy.ansage.ende",
        "plingy.ansage.leben",
        "plingy.ansage.splitter",
        "plingy.musik",
        "plingy.musik.an",
        "plingy.musik.aus",
        "plingy.toene",
    ] + PlingyFlugRegeln.schluessel + PlingyAbwehrRegeln.schluessel
        + PlingyDurchbruchRegeln.schluessel

    /// The text for a key. `sprache` fixes the language (the localisation test and lab captures use it); without one
    /// the user's own language decides.
    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        // The app declares only German in its own Info.plist, which can make the automatic lookup of a package bundle
        // ignore the user's English: pick the language from the user's list and the catalogue's own languages instead.
        let code = sprache?.language.languageCode?.identifier
            ?? Bundle.preferredLocalizations(from: ["de", "en"], forPreferences: Locale.preferredLanguages).first
            ?? "de"
        guard let pfad = Bundle.module.path(forResource: code, ofType: "lproj"),
              let sprachBundle = Bundle(path: pfad) else {
            return suche(schluessel, in: .module) ?? schluessel
        }
        return suche(schluessel, in: sprachBundle) ?? schluessel
    }

    /// The key's text from the first table that holds it, nil when none does.
    private static func suche(_ schluessel: String, in bundle: Bundle) -> String? {
        let fehlt = "\u{1}plingy.fehlt\u{1}"
        for tabelle in tabellen {
            let text = bundle.localizedString(forKey: schluessel, value: fehlt, table: tabelle)
            if text != fehlt { return text }
        }
        return nil
    }

    /// A template from the catalogue with its values filled in. Only text values are accepted: the templates use `%@`,
    /// and an `Int` handed to `%@` is undefined behaviour.
    public static func format(_ schluessel: String, sprache: Locale? = nil, _ werte: String...) -> String {
        String(format: wert(schluessel, sprache: sprache), arguments: werte)
    }
}
