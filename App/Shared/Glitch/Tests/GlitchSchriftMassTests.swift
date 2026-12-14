import AppKit
import CoreText
import os
import XCTest

/// The fixed cells of the glitch title (#57): measured from the glyph table, never through string drawing, cached per
/// size and never zero or broken, whatever the font returns.
nonisolated final class GlitchSchriftMassTests: XCTestCase {
    func testZelleIstEchterVorschubDerRuheschrift() {
        let breite = GlitchSchriftMass.zellBreite(groesse: 15)
        let hoehe = GlitchSchriftMass.zeilenHoehe(groesse: 15)
        let schrift = NSFont.monospacedSystemFont(ofSize: 15, weight: .medium)
        XCTAssertGreaterThan(breite, 0)
        XCTAssertGreaterThan(hoehe, 0)
        XCTAssertEqual(breite, GlitchSchriftMass.vorschub(schrift as CTFont) ?? 0, accuracy: 0.001,
                       "Die Zelle ist der gemessene Vorschub, nicht der Rückfall")
        XCTAssertEqual(breite, schrift.advancement(forGlyph: schrift.glyph(withName: "M")).width, accuracy: 0.001)
        XCTAssertEqual(hoehe, ceil(schrift.ascender - schrift.descender + schrift.leading))
    }

    func testRueckfallGreiftBeiUnbrauchbarerMessung() {
        let erwartet = ceil(15 * GlitchSchriftMass.rueckfallBreite * 100) / 100
        for kaputt: CGFloat? in [nil, 0, -3, .nan, .infinity] {
            let wert = GlitchSchriftMass.geprueft(kaputt, groesse: 15, rueckfall: GlitchSchriftMass.rueckfallBreite)
            XCTAssertEqual(wert, erwartet, "Rückfall für \(String(describing: kaputt))")
            XCTAssertGreaterThan(wert, 0)
        }
        XCTAssertEqual(GlitchSchriftMass.geprueft(9.27, groesse: 15, rueckfall: GlitchSchriftMass.rueckfallBreite), 9.27)
        // Even a broken size never yields zero.
        XCTAssertGreaterThan(GlitchSchriftMass.geprueft(nil, groesse: 0, rueckfall: GlitchSchriftMass.rueckfallHoehe), 0)
        XCTAssertGreaterThan(GlitchSchriftMass.geprueft(nil, groesse: .nan, rueckfall: GlitchSchriftMass.rueckfallHoehe), 0)
    }

    func testMassIstGecachtUndAusVielenThreadsGleich() {
        let erstes = GlitchSchriftMass.mass(groesse: 23)
        let ergebnisse = OSAllocatedUnfairLock(initialState: [GlitchSchriftMass.Mass]())
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let mass = GlitchSchriftMass.mass(groesse: index.isMultiple(of: 2) ? 23 : 31)
            ergebnisse.withLock { $0.append(mass) }
        }
        let alle = ergebnisse.withLock { $0 }
        XCTAssertEqual(alle.count, 200)
        XCTAssertTrue(alle.allSatisfy { $0 == erstes || $0 == GlitchSchriftMass.mass(groesse: 31) })
        XCTAssertTrue(alle.allSatisfy { $0.breite > 0 && $0.hoehe > 0 })
    }

    func testCacheWaechstNurUmNeueGroessen() {
        _ = GlitchSchriftMass.mass(groesse: 27)
        let vorher = GlitchSchriftMass.gespeicherteGroessen
        for _ in 0 ..< 50 {
            _ = GlitchSchriftMass.mass(groesse: 27)
            _ = GlitchSchriftMass.mass(groesse: 27.001)
        }
        XCTAssertEqual(GlitchSchriftMass.gespeicherteGroessen, vorher, "Dieselbe Größe wird nur einmal gemessen")
        for kaputt: CGFloat in [.nan, .infinity, 0, -4] {
            let mass = GlitchSchriftMass.mass(groesse: kaputt)
            XCTAssertGreaterThan(mass.breite, 0)
            XCTAssertGreaterThan(mass.hoehe, 0)
        }
        XCTAssertEqual(GlitchSchriftMass.gespeicherteGroessen, vorher, "Kaputte Größen landen nie im Speicher")
    }
}
