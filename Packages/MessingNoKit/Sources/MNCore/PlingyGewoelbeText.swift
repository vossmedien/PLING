import Foundation

/// Alle Wörter des Modus im Katalog `PlingyTexteGewoelbe.xcstrings`, Deutsch und Englisch. Der Zugriff läuft über denselben
/// Leser wie im übrigen Spiel; die Schlüsselliste hält den Katalogtest vollständig.
public nonisolated enum PlingyGewoelbeText {
    public static let schluessel: [String] = [
        "plingy.modus.gewoelbe",
        "plingy.gewoelbe.raum",
        "plingy.gewoelbe.tuer",
        "plingy.gewoelbe.boss",
        "plingy.gewoelbe.boss.hueter",
        "plingy.gewoelbe.phase2",
        "plingy.gewoelbe.gewonnen",
        "plingy.gewoelbe.verloren",
        "plingy.gewoelbe.fund.waffe",
        "plingy.gewoelbe.fund.staerkung",
        "plingy.gewoelbe.raum.typ",
        "plingy.gewoelbe.waffenwahl",
        "plingy.gewoelbe.waffenwahl.nehmen",
        "plingy.gewoelbe.waffenwahl.behalten",
    ] + PlingyGewoelbe.Waffe.allCases.flatMap { [$0.textStamm + ".name", $0.textStamm + ".beschreibung"] }
        + PlingyGewoelbe.Staerkung.allCases.map(\.textStamm)
        + PlingyGewoelbe.Seite.allCases.map { "plingy.gewoelbe.seite.\($0.rawValue)" }
        + PlingyGewoelbe.Gegnerart.allCases.map { "plingy.gewoelbe.gegner.\($0.rawValue)" }
        + PlingyGewoelbe.Raumtyp.allCases.map { "plingy.gewoelbe.raumtyp.\($0.rawValue)" }

    public static func wert(_ schluessel: String, sprache: Locale? = nil) -> String {
        PlingyText.wert(schluessel, sprache: sprache)
    }

    public static func waffenName(_ waffe: PlingyGewoelbe.Waffe, sprache: Locale? = nil) -> String {
        wert(waffe.textStamm + ".name", sprache: sprache)
    }

    public static func waffenBeschreibung(_ waffe: PlingyGewoelbe.Waffe, sprache: Locale? = nil) -> String {
        wert(waffe.textStamm + ".beschreibung", sprache: sprache)
    }

    public static func staerkungName(_ staerkung: PlingyGewoelbe.Staerkung, sprache: Locale? = nil) -> String {
        wert(staerkung.textStamm, sprache: sprache)
    }

    public static func seitenName(_ seite: PlingyGewoelbe.Seite, sprache: Locale? = nil) -> String {
        wert("plingy.gewoelbe.seite.\(seite.rawValue)", sprache: sprache)
    }

    public static func gegnerName(_ art: PlingyGewoelbe.Gegnerart, sprache: Locale? = nil) -> String {
        wert("plingy.gewoelbe.gegner.\(art.rawValue)", sprache: sprache)
    }

    public static func raumtypName(_ typ: PlingyGewoelbe.Raumtyp, sprache: Locale? = nil) -> String {
        wert("plingy.gewoelbe.raumtyp.\(typ.rawValue)", sprache: sprache)
    }
}
