import CoreGraphics
import SwiftUI
import XCTest

/// The headline is plain text between rifts and tears visibly during one.
nonisolated final class GlitchTitelTests: XCTestCase {
    /// Tightly packed RGBA of a rendered view on a clear ground.
    @MainActor private func pixel<Inhalt: View>(_ inhalt: Inhalt) throws -> (daten: [UInt8], breite: Int, hoehe: Int) {
        let renderer = ImageRenderer(content: inhalt.padding(30).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let bild = try XCTUnwrap(renderer.cgImage)
        var daten = [UInt8](repeating: 0, count: bild.width * bild.height * 4)
        try daten.withUnsafeMutableBytes { speicher in
            let ctx = try XCTUnwrap(CGContext(data: speicher.baseAddress, width: bild.width, height: bild.height, bitsPerComponent: 8,
                                              bytesPerRow: bild.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(bild, in: CGRect(x: 0, y: 0, width: bild.width, height: bild.height))
        }
        return (daten, bild.width, bild.height)
    }

    /// Pixels with a clear color cast, unlike the neutral headline text.
    private func farbpixel(_ daten: [UInt8]) -> Int {
        stride(from: 0, to: daten.count, by: 4).filter { i in
            let kanaele = daten[i ..< i + 3]
            return kanaele.max()! - kanaele.min()! > 48
        }.count
    }

    @MainActor func testAusserhalbEinesRissesSindVersatzUndKanalNull() {
        for hoehe: CGFloat in [0, 15, 20, 31, 38] {
            let bild = GlitchTitelBild(riss: 0, kanal: 0, hoehe: hoehe)
            XCTAssertEqual(bild, .ruhe)
            XCTAssertEqual(bild.versatz, 0)
            XCTAssertEqual(bild.geist, 0)
        }
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(4))
        let aktuell = { GlitchTitelBild(riss: system.rissTitelVersatz(still: false), kanal: system.rissKanalVersatz(still: false), hoehe: 38) }
        XCTAssertEqual(aktuell(), .ruhe)
        for variante in GlitchVariante.allCases {
            system.rissAbspielen(stark: true, variante: variante)
            XCTAssertNotEqual(aktuell(), .ruhe, "\(variante)")
            uhr.vorspulen(2)
            XCTAssertEqual(aktuell(), .ruhe, "\(variante)")
        }
    }

    @MainActor func testStillerTitelBleibtImRissInRuhe() {
        let (system, _) = testSystem(zufall: GlitchSamenZufall(5))
        for variante in GlitchVariante.allCases {
            system.rissAbspielen(stark: true, variante: variante)
            XCTAssertTrue(GlitchTitelBild.istRuhe(riss: system.rissTitelVersatz(still: true), kanal: system.rissKanalVersatz(still: true)), "\(variante)")
            system.abbrechen()
        }
    }

    @MainActor func testStillerGlitchTitelIstImRissReinerText() throws {
        let system = GlitchSystem.shared
        defer { system.abbrechen() }
        let schrift = Font.system(size: 26, weight: .bold, design: .monospaced)
        let text = try pixel(Text("WhatsApp").foregroundStyle(Theme.textPrimary).font(schrift))
        for variante in GlitchVariante.allCases {
            system.rissAbspielen(stark: true, variante: variante)
            let still = try pixel(GlitchTitel("WhatsApp").font(schrift).environment(\.glitchStill, true))
            XCTAssertTrue(still.daten == text.daten, "\(variante)")
            system.abbrechen()
        }
    }

    @MainActor func testGlitchTitelZeigtImRissNurDieHaelften() throws {
        let system = GlitchSystem.shared
        defer { system.abbrechen() }
        // Tall enough for the full offset, so the expected picture needs no measured height.
        let schrift = Font.system(size: 32, weight: .bold, design: .monospaced)
        let text = try pixel(Text("WhatsApp").foregroundStyle(Theme.textPrimary).font(schrift))
        for variante in GlitchVariante.allCases {
            system.rissAbspielen(stark: true, variante: variante)
            let bild = GlitchTitelBild(riss: system.rissTitelVersatz, kanal: system.rissKanalVersatz, hoehe: 40)
            let titel = try pixel(GlitchTitel("WhatsApp").font(schrift))
            let erwartet = try pixel(Text("WhatsApp").opacity(0).overlay { GlitchTitelRiss(text: "WhatsApp", bild: bild) }.font(schrift))
            XCTAssertTrue(titel.daten == erwartet.daten, "Keine dritte Textebene in \(variante)")
            XCTAssertFalse(titel.daten == text.daten, "\(variante)")
            system.abbrechen()
        }
    }

    func testKleinerTitelBehaeltDieHaelfteDesVersatzes() {
        XCTAssertEqual(GlitchVorgaben.titelRissAnteil(hoehe: 15), 0.5)
        XCTAssertEqual(GlitchVorgaben.titelRissAnteil(hoehe: 20), 0.5)
        XCTAssertEqual(GlitchVorgaben.titelRissAnteil(hoehe: 38), 1)
    }

    func testJederRissIstAuchAmKleinenTitelDeutlich() {
        let schwach = GlitchVorgaben.staerkeBereich.lowerBound
        for variante in GlitchVariante.allCases {
            let weite = variante.titel.map(abs).max()! * schwach
            let kanal = variante.kanal.first ?? 0
            let klein = GlitchTitelBild(riss: weite, kanal: kanal * schwach, hoehe: 15)
            XCTAssertGreaterThanOrEqual(klein.versatz, 2, "\(variante)")
            XCTAssertGreaterThanOrEqual(klein.geist, 1.5, "\(variante)")
        }
    }

    func testGeistLiegtAuchBeiNegativemKanalAussen() {
        XCTAssertEqual(GlitchTitelBild(riss: 0, kanal: -3, hoehe: 38).geist, -6)
        XCTAssertEqual(GlitchTitelBild(riss: 0, kanal: 3, hoehe: 38).geist, 6)
    }

    @MainActor func testRuhenderTitelIstPixelgleichMitReinemText() throws {
        XCTAssertFalse(RuhigeDarstellung.shared.istAktiv, "Sonst prüft der Test nur den ruhigen Zweig")
        for groesse: CGFloat in [13, 17, 18, 20, 26, 32] {
            let schrift = Font.system(size: groesse, weight: .bold, design: .monospaced)
            let titel = try pixel(GlitchTitel("WhatsApp gjpqy").font(schrift))
            let text = try pixel(Text("WhatsApp gjpqy").foregroundStyle(Theme.textPrimary).font(schrift))
            XCTAssertEqual(titel.breite, text.breite)
            XCTAssertEqual(titel.hoehe, text.hoehe)
            XCTAssertTrue(titel.daten == text.daten, "\(groesse) pt")
            XCTAssertEqual(farbpixel(titel.daten), 0, "Kein Farbschatten in Ruhe bei \(groesse) pt")
            XCTAssertGreaterThan(titel.daten.count(where: { $0 != 0 }), 0)
        }
    }

    @MainActor func testRissbildZeigtFarbkanaeleUndVersatz() throws {
        let schrift = Font.system(size: 26, weight: .bold, design: .monospaced)
        let bild = GlitchTitelBild(riss: 16, kanal: 0, hoehe: 38)
        let riss = try pixel(GlitchTitelRiss(text: "WhatsApp", bild: bild).frame(width: 240, height: 40).font(schrift))
        XCTAssertGreaterThan(farbpixel(riss.daten), 200)
        var ohneVersatz = bild
        ohneVersatz.versatz = 0
        let stehend = try pixel(GlitchTitelRiss(text: "WhatsApp", bild: ohneVersatz).frame(width: 240, height: 40).font(schrift))
        let obereHaelfte = 90 * riss.breite * 4
        let abweichung = zip(riss.daten, stehend.daten).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? riss.daten.count
        XCTAssertGreaterThanOrEqual(abweichung, obereHaelfte, "Die obere Hälfte bleibt stehen, erste Abweichung in Zeile \(abweichung / (riss.breite * 4))")
        XCTAssertFalse(riss.daten == stehend.daten, "Die untere Hälfte wandert")
    }
}
