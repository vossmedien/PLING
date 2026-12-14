import Foundation
@testable import MNCore
import Testing

/// Die Spieltexte liegen in einem Rahmenkatalog und je Modus einem eigenen Katalog. Jeder Schlüssel steht in genau
/// einem Katalog, mit Deutsch und Englisch, und `PlingyText.wert` findet ihn dort.
@Suite struct PlingyTextKatalogTests {
    private static let ressourcen = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/MNCore/Resources")

    /// Tabellenname → (Schlüssel → Sprache → Wert) aus den Katalogdateien im Quellbaum.
    private static func kataloge() throws -> [String: [String: [String: String]]] {
        let dateien = try FileManager.default.contentsOfDirectory(atPath: ressourcen.path)
            .filter { $0.hasPrefix(PlingyText.tabelle) && $0.hasSuffix(".xcstrings") }
        var ergebnis: [String: [String: [String: String]]] = [:]
        for datei in dateien {
            let daten = try Data(contentsOf: ressourcen.appendingPathComponent(datei))
            let json = try #require(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
            let eintraege = try #require(json["strings"] as? [String: Any])
            var tabelle: [String: [String: String]] = [:]
            for (schluessel, eintrag) in eintraege {
                let sprachen = (eintrag as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
                var werte: [String: String] = [:]
                for (sprache, inhalt) in sprachen {
                    let einheit = (inhalt as? [String: Any])?["stringUnit"] as? [String: Any]
                    if let wert = einheit?["value"] as? String { werte[sprache] = wert }
                }
                tabelle[schluessel] = werte
            }
            ergebnis[String(datei.dropLast(".xcstrings".count))] = tabelle
        }
        return ergebnis
    }

    @Test func jederKatalogIstRegistriertUndJederModusHatEinen() throws {
        let kataloge = try Self.kataloge()
        #expect(Set(kataloge.keys) == Set(PlingyText.tabellen))
        #expect(PlingyText.tabellen.count == PlingyModus.allCases.count + 1)
    }

    @Test func keinSchluesselStehtInZweiKatalogen() throws {
        var fundorte: [String: [String]] = [:]
        for (tabelle, eintraege) in try Self.kataloge() {
            for schluessel in eintraege.keys { fundorte[schluessel, default: []].append(tabelle) }
        }
        #expect(!fundorte.isEmpty)
        for (schluessel, tabellen) in fundorte {
            #expect(tabellen.count == 1, "\(schluessel) steht in \(tabellen.sorted())")
        }
    }

    @Test func jederSchluesselHatDeutschUndEnglischUndWirdGefunden() throws {
        let deutsch = Locale(identifier: "de_DE")
        let englisch = Locale(identifier: "en_US")
        for (tabelle, eintraege) in try Self.kataloge() {
            for (schluessel, werte) in eintraege {
                let de = try #require(werte["de"], "Deutsch fehlt: \(schluessel) in \(tabelle)")
                let en = try #require(werte["en"], "Englisch fehlt: \(schluessel) in \(tabelle)")
                #expect(!de.isEmpty && !en.isEmpty, "Leerer Wert: \(schluessel)")
                #expect(PlingyText.wert(schluessel, sprache: deutsch) == de, "\(schluessel) (de)")
                #expect(PlingyText.wert(schluessel, sprache: englisch) == en, "\(schluessel) (en)")
            }
        }
    }

    @Test func dieTexteEinesModusStehenInSeinemKatalog() throws {
        let kataloge = try Self.kataloge()
        for modus in PlingyModus.allCases {
            let eigener = try #require(kataloge[PlingyText.tabelle(fuer: modus)])
            for schluessel in ["plingy.modus.\(modus.rawValue)", "plingy.ziel.\(modus.rawValue)"] {
                #expect(eigener[schluessel] != nil, "\(schluessel) gehört in \(PlingyText.tabelle(fuer: modus))")
            }
        }
    }
}
