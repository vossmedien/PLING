import CoreGraphics
import XCTest

/// Pins the measurements that keep the service rows aligned and the brand glyph on the pixel grid.
nonisolated final class MitteilungsDarstellungTests: XCTestCase {
    func testSymbolIstGrossGenugFuerDieKurven() {
        XCTAssertEqual(MitteilungsDarstellung.symbolGroesse, 26)
    }

    func testUnterzeileBeginntUnterDemNamen() {
        #if os(macOS)
        XCTAssertEqual(MitteilungsDarstellung.unterzeilenEinzug, 12 + 26 + 8)
        XCTAssertEqual(MitteilungsDarstellung.schalterVersatz, -4)
        #else
        XCTAssertEqual(MitteilungsDarstellung.unterzeilenEinzug, 32 + 26 + 8)
        #endif
    }

    func testGlyphBleibtAufDemPixelraster() {
        for kachel in [16.0, 18.0, 22.0, 24.0, 26.0, 28.0, 34.0, 36.0, 44.0] {
            let glyph = DienstKachel.glyphGroesse(fuer: kachel)
            XCTAssertEqual(glyph, glyph.rounded(), "glyph for \(kachel) is not a whole point size")
            XCTAssertGreaterThan(glyph, 0)
            XCTAssertLessThanOrEqual(glyph, kachel)
        }
        XCTAssertEqual(DienstKachel.glyphGroesse(fuer: 24), 16)
        XCTAssertEqual(DienstKachel.glyphGroesse(fuer: 26), 17)
        XCTAssertEqual(DienstKachel.glyphGroesse(fuer: 44), 29)
    }
}
