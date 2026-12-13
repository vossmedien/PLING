import Foundation

/// The one light effect layer for the modes that had none (Schwarm, Gewölbe) and the announcements of all modes.
///
/// It never reaches into a mode's rules: it compares the state before and after one simulation step and turns the
/// difference into effects (`PlingyEffekte` of the run) and events (the existing tones). So every mode gets the same
/// language — a flash and a damage number on a hit, splinters on a kill, hit-stop, shake and a banner for a boss, a
/// warning before it arrives — and a rule change in a mode cannot break its effects.
///
/// Calm mode („Bewegung reduzieren“): no hit-stop, no shake; flashes, banners and numbers stay (the view draws their
/// quiet variants).
nonisolated enum PlingyEffektSchicht {
    static let schluessel: [String] = [
        "plingy.einblendung.naht",
        "plingy.einblendung.besiegt",
        "plingy.einblendung.stufe",
        "plingy.einblendung.raum",
        "plingy.einblendung.sieg",
        "plingy.einblendung.niederlage",
        "plingy.einblendung.duellverloren",
        "plingy.einblendung.perfekt",
        "plingy.einblendung.herzvoll",
        "plingy.einblendung.splitter",
        "plingy.einblendung.lebenvoll",
        "plingy.einblendung.rauschkoenig",
        "plingy.ende.punkte",
        "plingy.ende.neu",
    ] + PlingyModus.allCases.map { "plingy.ziel.\($0.rawValue)" }

    /// The goal of a mode in a few words, shown as it begins.
    static func zielEinblendung(_ modus: PlingyModus) -> (schluessel: String, argumente: [PlingyEffekte.Einblendung.Teil]) {
        ("plingy.ziel.\(modus.rawValue)", modus.regeln.zielArgumente)
    }

    static func zielText(_ modus: PlingyModus) -> String {
        let ziel = zielEinblendung(modus)
        return PlingyEffekte.Einblendung(schluessel: ziel.schluessel, argumente: ziel.argumente,
                                         art: .info, rest: 0, dauer: 0).text
    }

    // MARK: Classic modes

    /// The three classic modes bring their own hits; the layer adds the weight of a boss and the end banner.
    static func bestand(vorher: PlingySpiel?, nachher: PlingySpiel, ereignisse: [PlingyEreignis],
                        effekte: inout PlingyEffekte, ruhig: Bool) {
        // A mode's own announcements (the Rauschkönig in the defence) come from its rules.
        if let vorher, vorher.modus == nachher.modus {
            nachher.modus.regeln.effekteNachSchritt(vorher: vorher, nachher: nachher, effekte: &effekte, ruhig: ruhig)
        }
        if ereignisse.contains(.bossBesiegt) {
            effekte.einblenden("plingy.einblendung.besiegt", .schluessel("plingy.einblendung.rauschkoenig"),
                               art: .belohnung, dauer: 1.6)
            if !ruhig { effekte.pause(0.15) }
            effekte.regen(starten: 1.4)
        } else if ereignisse.contains(.bossTreffer) {
            if !ruhig { effekte.pause(0.035) }
        }
        if ereignisse.contains(.leben), !ruhig { effekte.pause(0.08) }
    }

    // MARK: Shared pieces

    static func treffer(x: Double, y: Double, halb: Double, schaden: Int, effekte: inout PlingyEffekte) {
        effekte.trefferBlitz(x: x, y: y, breite: halb * 2, hoehe: halb * 2, magenta: false)
        effekte.popup(x: x, y: y - halb - 2, wert: schaden, text: "\(schaden)")
    }

    static func bossTreffer(x: Double, y: Double, breite: Double, schaden: Int, effekte: inout PlingyEffekte,
                            ruhig: Bool, ereignisse: inout [PlingyEreignis]) {
        effekte.trefferBlitz(x: x, y: y, breite: breite, hoehe: breite * 0.7, magenta: true)
        effekte.popup(x: x + Double(schaden % 3) * 2 - 2, y: y - breite / 2 - 2, wert: schaden, text: "\(schaden)")
        if !ruhig {
            effekte.pause(0.03)
            effekte.wackle(staerke: 0.35)
        }
        ereignisse.append(.bossTreffer)
    }

    static func bossBesiegt(x: Double, y: Double, name schluessel: String, effekte: inout PlingyEffekte,
                            zufall: inout PlingyZufall, ruhig: Bool, ereignisse: inout [PlingyEreignis]) {
        effekte.trefferBlitz(x: x, y: y, breite: 26, hoehe: 20, magenta: true)
        effekte.splitter(x: x, y: y, anzahl: 18, zufall: &zufall, gross: true)
        effekte.einblenden("plingy.einblendung.besiegt", .schluessel(schluessel), art: .belohnung, dauer: 1.8)
        effekte.regen(starten: 1.6)
        if !ruhig {
            effekte.pause(0.15)
            effekte.wackle(staerke: 2)
        }
        ereignisse.append(.bossBesiegt)
    }

    static func spielerTreffer(x: Double, y: Double, effekte: inout PlingyEffekte, ruhig: Bool) {
        effekte.trefferBlitz(x: x, y: y, breite: 12, hoehe: 12, magenta: true)
        if !ruhig {
            effekte.pause(0.08)
            effekte.wackle(staerke: 1.4)
        }
    }

    /// Victory or defeat of a mode as a banner; it keeps running into the mode cut.
    static func ende(warOffen: Bool, gewonnen: Bool?, effekte: inout PlingyEffekte) {
        guard warOffen, let gewonnen else { return }
        if gewonnen {
            // A boss defeat already set its own banner in the same step; it stays.
            if effekte.einblendung?.art != .belohnung {
                effekte.einblenden("plingy.einblendung.sieg", art: .belohnung, dauer: 1.6)
            }
        } else {
            effekte.einblenden("plingy.einblendung.niederlage", art: .niederlage, dauer: 1.6)
        }
    }

    /// One tone per kind and step: a volley of hits is one hit sound, not ten.
    static func einmal(_ ereignisse: [PlingyEreignis]) -> [PlingyEreignis] {
        var gesehen = Set<PlingyEreignis>()
        return ereignisse.filter { gesehen.insert($0).inserted }
    }
}

/// The goal texts for the app (the effect layer itself stays internal).
public nonisolated enum PlingyEffektSchichtText {
    public static func ziel(_ modus: PlingyModus) -> String { PlingyEffektSchicht.zielText(modus) }
}
