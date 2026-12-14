import AppKit
import SwiftUI
import XCTest

/// Scramble, contrast and color resolution.
nonisolated final class GlitchInhaltTests: XCTestCase {
    /// A reference type, so a change through any copy would show.
    private final class Chat {
        var name: String
        init(name: String) { self.name = name }
    }

    @MainActor func testScrambleEndetExaktAufDemOriginal() {
        let texte = ["Demo Mira", "Ümläut Straße", "👩‍👩‍👧 Familie 🇩🇪", "e\u{301} kombiniert", "Zeile\nzwei", "   ", "", "x"]
        let zufall = GlitchSamenZufall(1)
        for text in texte {
            let bilder = GlitchScramble.bilder(text) { zufall.naechste() }
            XCTAssertEqual(bilder.count, GlitchVorgaben.scrambleSchritte + 1)
            XCTAssertEqual(bilder.last, text)
            XCTAssertTrue(bilder.last?.elementsEqual(text) == true)
            for bild in bilder { XCTAssertEqual(bild.count, text.count, "Gleiche Zeichenzahl") }
        }
    }

    @MainActor func testScrambleHaeltLeerzeichenUndDeckeAuf() {
        let bilder = GlitchScramble.bilder("ab cd ef gh") { 0.5 }
        for bild in bilder { XCTAssertEqual(Array(bild)[2], " ") }
        XCTAssertFalse(bilder[0].contains("a"))
        var aufgedeckt = -1
        for bild in bilder {
            let gleich = zip(bild, "ab cd ef gh").prefix { $0 == $1 }.count
            XCTAssertGreaterThanOrEqual(gleich, aufgedeckt)
            aufgedeckt = gleich
        }
    }

    @MainActor func testScrambleLaeuftFuenfSchritteZu66Millisekunden() {
        let ablauf = GlitchScramble.ablauf("Demo") { 0 }
        XCTAssertEqual(ablauf.bilder.count, 5)
        XCTAssertEqual(ablauf.bildDauer, 0.066, accuracy: 1e-9)
        XCTAssertEqual(GlitchVorgaben.gewichtHover, 0.06)
    }

    @MainActor func testScrambleAendertNurDieAnzeige() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        let original = "Demo Mira"
        let chat = Chat(name: original)
        var anzeige: String?
        var gesehen: [String?] = []
        system.abspielen(GlitchScramble.ablauf(chat.name) { 0.3 }) {
            anzeige = $0
            gesehen.append($0)
        }
        XCTAssertNotNil(anzeige)
        XCTAssertNotEqual(anzeige, chat.name)
        XCTAssertEqual(chat.name, original, "Das Modell bleibt während des Laufs unverändert")
        uhr.vorspulen(0.33)
        XCTAssertNil(anzeige, "Am Ende zeigt die Ansicht wieder den echten Text")
        XCTAssertEqual(gesehen.count, 6)
        XCTAssertEqual(chat.name, original)
    }

    @MainActor func testAlleTextpaareErreichenDenKontrast() {
        for paar in GlitchKontrast.paare {
            let dunkel = GlitchKontrast.verhaeltnis(paar.text.dunkel, paar.grund.dunkel)
            let hell = GlitchKontrast.verhaeltnis(paar.text.hell, paar.grund.hell)
            XCTAssertGreaterThanOrEqual(dunkel, GlitchKontrast.minimum, "dunkel: \(paar.name)")
            XCTAssertGreaterThanOrEqual(hell, GlitchKontrast.minimum, "hell: \(paar.name)")
        }
    }

    @MainActor func testKontrastFormelTrifftBekannteWerte() {
        XCTAssertEqual(GlitchKontrast.verhaeltnis(0xFFFFFF, 0x000000), 21, accuracy: 0.001)
        XCTAssertEqual(GlitchKontrast.verhaeltnis(0x777777, 0xFFFFFF), 4.48, accuracy: 0.01)
    }

    @MainActor func testTokensDerVorgabe() {
        typealias P = GlitchPalette
        XCTAssertEqual(P.grund.dunkel, 0x0B0C10)
        XCTAssertEqual(P.flaeche.dunkel, 0x111318)
        XCTAssertEqual(P.liste.dunkel, 0x181B22)
        XCTAssertEqual(P.feld.dunkel, 0x21252E)
        XCTAssertEqual(P.linie.dunkel, 0x262A33)
        XCTAssertEqual(P.blase.dunkel, 0x232731)
        XCTAssertEqual(P.eigeneBlase.dunkel, 0x1E4E4A)
        XCTAssertEqual(P.text.dunkel, 0xECEEF2)
        XCTAssertEqual(P.sekundaer.dunkel, 0x9AA1AE)
        XCTAssertEqual(P.metaEigen.dunkel, 0xC9DBD9)
        XCTAssertEqual(P.cyan.dunkel, 0x3ED6C8)
        XCTAssertEqual(P.lime.dunkel, 0xA8C93A)
        XCTAssertEqual(P.magenta.dunkel, 0xE8467C)
    }

    /// Chat line 3929: SwiftUI's async renderer resolves dynamic colors off the main actor.
    @MainActor func testFarbenLassenSichAbseitsDesMainActorsAufloesen() async {
        let farbe = NSColor(Theme.cyan)
        let ergebnis = await Task.detached { () -> String in
            var name = ""
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                name = farbe.usingColorSpace(.sRGB).map { String(format: "%.2f", $0.redComponent) } ?? "?"
            }
            return name
        }.value
        XCTAssertEqual(ergebnis, "0.24")
    }
}
