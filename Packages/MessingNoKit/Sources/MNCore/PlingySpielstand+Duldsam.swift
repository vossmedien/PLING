import Foundation

// MARK: - Duldsame Dekodierung (U5, Konzept D.3)

/// Neue Gaben, Karten, Waffen, Stärkungen und Sterne-Vorteile sind neue Rohwerte im synchronisierten Stand. Damit ein
/// solcher Stand auch auf einem Gerät mit älterer Version fortgesetzt werden kann, liest der Stand duldsam:
///
/// - Unbekannte Rohwerte in `perks`, `deck`, `waffen`, `staerkungen` und `sterneStufen` werden ausgelassen.
/// - Eine eingebettete Simulation (`spiel`, `schwarm`, `duell`, `gewoelbe`, `turmwacht`, `kartenzug`), die sich nicht lesen lässt, wird verworfen;
///   der Modus beginnt dann frisch (`PlingyDurchlauf.fortsetzen`), Punkte, Leben und Werte des Durchlaufs bleiben.
/// - Eine unbekannte getragene Waffe wird zur ersten bekannten Waffe des Durchlaufs.
///
/// Alles andere liest sich so streng wie zuvor; geschrieben wird der Stand weiter mit dem synthetisierten `encode`.
/// Die Prüfung `istPlausibel` läuft danach unverändert.
extension PlingySpielstand {
    private enum Schluessel: String, CodingKey {
        case kennung, saat, runde, modus, punkte, leben, durchlaufLeben, verdienteSterne, sterneStufen, perks, deck
        case waffen, spiel, schwarm, duell, gewoelbe, geraet, stand, zustand, waffe, staerkungen, herzSplitter
        case rundeOhneVerlust, rundengaben, rundenverlauf, bilanzOffen, modusVerloren, reserveBenutzt, turmwacht
        case kartenzug, kartenzugDeck
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Schluessel.self)
        let waffen = try c.decode([Duldsam<PlingyGewoelbe.Waffe>].self, forKey: .waffen).compactMap(\.wert)
        let waffe = try c.decode(Duldsam<PlingyGewoelbe.Waffe>.self, forKey: .waffe).wert
        self.init(kennung: try c.decode(UUID.self, forKey: .kennung),
                  saat: try c.decode(UInt64.self, forKey: .saat),
                  runde: try c.decode(Int.self, forKey: .runde),
                  modus: try c.decode(PlingyModus.self, forKey: .modus),
                  punkte: try c.decode(Int.self, forKey: .punkte),
                  leben: try c.decode(Int.self, forKey: .leben),
                  durchlaufLeben: try c.decodeIfPresent(Int.self, forKey: .durchlaufLeben),
                  verdienteSterne: try c.decode(Int.self, forKey: .verdienteSterne),
                  sterneStufen: try c.decode(DuldsameStufen<PlingySterne.Vorteil>.self, forKey: .sterneStufen).werte,
                  perks: try c.decode([Duldsam<PlingySchwarm.PerkStufe>].self, forKey: .perks).compactMap(\.wert),
                  deck: try c.decode([Duldsam<PlingyDuell.Kartenart>].self, forKey: .deck).compactMap(\.wert),
                  waffen: waffen,
                  spiel: Self.simulation(c, .spiel),
                  schwarm: Self.simulation(c, .schwarm),
                  duell: Self.simulation(c, .duell),
                  gewoelbe: Self.simulation(c, .gewoelbe),
                  geraet: try c.decode(Geraet.self, forKey: .geraet),
                  stand: try c.decode(Int64.self, forKey: .stand),
                  zustand: try c.decode(Zustand.self, forKey: .zustand),
                  waffe: waffe ?? waffen.first ?? .stakkato,
                  staerkungen: try c.decode(DuldsameStufen<PlingyGewoelbe.Staerkung>.self,
                                            forKey: .staerkungen).werte,
                  herzSplitter: try c.decodeIfPresent(Int.self, forKey: .herzSplitter),
                  rundeOhneVerlust: try c.decodeIfPresent(Bool.self, forKey: .rundeOhneVerlust))
        // Die Felder der Runde (X1, Konzept D.2) fehlen in älteren Ständen. Ein Modus einer neueren Fassung im
        // Rundenverlauf fällt wie jeder unbekannte Rohwert aus der Liste.
        rundengaben = try c.decodeIfPresent([String].self, forKey: .rundengaben)
        rundenverlauf = try c.decodeIfPresent([Duldsam<Modusergebnis>].self, forKey: .rundenverlauf)?
            .compactMap(\.wert)
        bilanzOffen = try c.decodeIfPresent(Bool.self, forKey: .bilanzOffen)
        modusVerloren = try c.decodeIfPresent(Int.self, forKey: .modusVerloren)
        reserveBenutzt = try c.decodeIfPresent(Bool.self, forKey: .reserveBenutzt)
        // Die kurzen Spiele (26.11.2026); eine ältere Fassung kennt sie nicht und beginnt den Modus frisch.
        turmwacht = Self.simulation(c, .turmwacht)
        kartenzug = Self.simulation(c, .kartenzug)
        // Ein längeres Deck einer anderen Fassung wird auf die Grenze gekürzt statt den ganzen Stand zu verwerfen.
        kartenzugDeck = ((try? c.decodeIfPresent([String].self, forKey: .kartenzugDeck)) ?? nil)
            .map { Array($0.prefix(PlingyKartenzug.deckGrenze)) }
    }

    /// Eine eingebettete Simulation; eine nicht lesbare zählt wie keine.
    private static func simulation<T: Decodable>(_ c: KeyedDecodingContainer<Schluessel>, _ feld: Schluessel) -> T? {
        (try? c.decodeIfPresent(T.self, forKey: feld)) ?? nil
    }
}

/// Ein Eintrag, der sich lesen lässt oder fehlt; ein unbekannter Rohwert bricht das Lesen des Ganzen nicht ab. Nur
/// der unbekannte Rohwert (`dataCorrupted`) wird geduldet: ein falscher Typ, ein fehlender Schlüssel oder `null`
/// verwerfen den Stand wie zuvor.
private nonisolated struct Duldsam<T: Decodable>: Decodable {
    let wert: T?

    init(from decoder: any Decoder) throws {
        do {
            wert = try T(from: decoder)
        } catch DecodingError.dataCorrupted {
            wert = nil
        }
    }
}

/// Ein Wörterbuch von Rohwert zu Stufe, wie `JSONEncoder` es für Schlüssel mit Rohwert schreibt: abwechselnd Schlüssel
/// und Wert in einer Liste. Paare mit unbekanntem Schlüssel fallen weg.
private nonisolated struct DuldsameStufen<Art: Decodable & Hashable>: Decodable {
    let werte: [Art: Int]

    init(from decoder: any Decoder) throws {
        var liste = try decoder.unkeyedContainer()
        var werte: [Art: Int] = [:]
        while !liste.isAtEnd {
            let art = try liste.decode(Duldsam<Art>.self).wert
            let stufe = try liste.decode(Int.self)
            if let art { werte[art] = stufe }
        }
        self.werte = werte
    }
}
