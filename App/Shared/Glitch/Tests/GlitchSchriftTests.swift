import AppKit
import SwiftUI
import XCTest

/// „Wähle einen Chat.“: rest writing of the design, font jumps in fixed cells, scramble with a font channel, the
/// shared rift as its tear, and the calm/still case. Every frame is deterministic from its seed.
nonisolated final class GlitchSchriftTests: XCTestCase {
    private let text = "Wähle einen Chat."

    // MARK: Ablauf

    func testSpringBilderHaltenTextUndZellenzahl() {
        let bilder = GlitchSchriftAblauf.bilder(text, zufall: GlitchSamenZufall(7).naechste)
        XCTAssertEqual(bilder.count, GlitchVorgaben.schriftSchritte)
        let zeichen = Array(text)
        for bild in bilder {
            XCTAssertEqual(bild.anzeige, text, "Ein Sprung ändert die Schrift, nie den Text")
            XCTAssertEqual(bild.schriften.count, zeichen.count)
            for (index, zeichenWert) in zeichen.enumerated() where zeichenWert.isWhitespace {
                XCTAssertEqual(bild.schriften[index], .mono, "Das Leerzeichen springt nicht")
            }
            let sprung = bild.schriften.filter { !$0.istRuhe }.count
            XCTAssertGreaterThanOrEqual(sprung, 2, "Zwei Buchstaben springen mindestens, sonst ist es bei 15 pt kaum zu sehen")
            XCTAssertLessThanOrEqual(sprung, GlitchVorgaben.schriftHoechstens)
        }
    }

    func testEinLaufZeigtJedeSprungschrift() {
        let bilder = GlitchSchriftAblauf.bilder(text, zufall: GlitchSamenZufall(11).naechste)
        let benutzt = Set(bilder.flatMap(\.schriften))
        XCTAssertTrue(benutzt.contains(.mono), "Die meisten Zeichen bleiben in der Ruhe-Schrift")
        XCTAssertEqual(benutzt.intersection(GlitchSchrift.springend), Set(GlitchSchrift.springend),
                       "Mono, Grotesk, Serif und Rund kommen in einem Lauf vor")
        XCTAssertEqual(Set(GlitchSchrift.springend).count, 3, "Mindestens drei deutlich verschiedene Schriften")
    }

    func testSpringenIstMitGleichemSamenGleich() {
        let eins = GlitchSchriftAblauf.bilder(text, zufall: GlitchSamenZufall(19).naechste)
        let zwei = GlitchSchriftAblauf.bilder(text, zufall: GlitchSamenZufall(19).naechste)
        XCTAssertEqual(eins, zwei)
    }

    func testAblaufEndetInDerRuhe() {
        let ablauf = GlitchSchriftAblauf.springen(text, zufall: GlitchSamenZufall(3).naechste)
        XCTAssertNil(ablauf.ruhe, "Das letzte Bild ist der reine Text")
        XCTAssertEqual(ablauf.bilder.count, GlitchVorgaben.schriftSchritte)
        XCTAssertEqual(ablauf.dauer, GlitchVorgaben.schriftBildDauer * Double(GlitchVorgaben.schriftSchritte), accuracy: 1e-12)
        XCTAssertLessThanOrEqual(ablauf.dauer, 0.4, "Nach kurzer Zeit ist der Text wieder ruhig")
    }

    func testScrambleKanalSetztRauschzeichenUndSchriften() {
        let zufall = GlitchSamenZufall(23)
        let ablauf = GlitchScramble.schriftAblauf(text, zufall: zufall.naechste)
        XCTAssertNil(ablauf.ruhe)
        XCTAssertEqual(ablauf.bilder.count, GlitchVorgaben.scrambleSchritte)
        let zeichen = Array(text)
        for bild in ablauf.bilder {
            guard let anzeige = bild else { return XCTFail("Ein Rauschbild fehlt") }
            XCTAssertEqual(anzeige.schriften.count, zeichen.count)
            XCTAssertEqual(anzeige.anzeige.count, zeichen.count, "Ein Rauschbild behält die Zellenzahl")
            for (index, zeichenWert) in zeichen.enumerated() where zeichenWert.isWhitespace {
                XCTAssertEqual(Array(anzeige.anzeige)[index], zeichenWert, "Leerzeichen bleiben Leerzeichen")
            }
        }
        let alleSchriften = ablauf.bilder.compactMap { $0 }.flatMap(\.schriften)
        XCTAssertTrue(alleSchriften.contains { !$0.istRuhe }, "Der Schrift-Kanal färbt die Rauschzeichen")
        XCTAssertTrue(ablauf.bilder.compactMap { $0 }.contains { $0.anzeige != text }, "Es erscheinen Rauschzeichen")
        // Deterministic like the plain scramble.
        XCTAssertEqual(ablauf.bilder, GlitchScramble.schriftAblauf(text, zufall: GlitchSamenZufall(23).naechste).bilder)
    }

    func testAbstaendeSindUnregelmaessigUndImRahmen() {
        var kurz = 0, mittel = 0, lang = 0
        for samen in 1 ... 200 {
            let abstand = GlitchSchriftRegie.warten(GlitchSamenZufall(UInt32(samen)))
            XCTAssertGreaterThanOrEqual(abstand, 1.2)
            XCTAssertLessThanOrEqual(abstand, 9.0)
            if abstand < 2.4 { kurz += 1 } else if abstand < 4.6 { mittel += 1 } else { lang += 1 }
        }
        XCTAssertGreaterThan(kurz, 0)
        XCTAssertGreaterThan(mittel, 0)
        XCTAssertGreaterThan(lang, 0, "Auch die lange Ruhe kommt vor")
        // The share of scrambling runs over many picks.
        let zufall = GlitchSamenZufall(77)
        let treffer = (0 ..< 5000).filter { _ in GlitchSchriftRegie.scrambelt(zufall) }.count
        XCTAssertEqual(Double(treffer) / 5000, GlitchVorgaben.schriftScrambleAnteil, accuracy: 0.03)
    }

    // MARK: Grenzen

    func testSchriftwechselBleibtUnterDerEffektgrenze() {
        let grenze = GlitchVorgaben.grenzen.first { $0.name == "Schriftwechsel im Leerzustand" }
        let gesehen = try! XCTUnwrap(grenze)
        XCTAssertLessThan(gesehen.flaechenAnteil, GlitchVorgaben.flaechenGrenze)
        // Real geometry of the 15 pt line, with the rift's offset and both colour ghosts as margin.
        let breite = GlitchSchriftMass.zellBreite(groesse: 15) * CGFloat(text.count) + 2 * 24
        let hoehe = GlitchSchriftMass.zeilenHoehe(groesse: 15) + 2 * 6
        let flaeche = Double(breite * hoehe) / (1280.0 * 800.0)
        XCTAssertLessThanOrEqual(flaeche, gesehen.flaechenAnteil, "Die Linie samt Riss bleibt in ihrer Grenze")
    }

    func testSchriftbildTaktBleibtImRahmenDesBestehendenScramble() {
        // A one-shot like the scramble, not a continuous track: its step is not faster than the scramble's 66 ms,
        // the whole run is over after at most 0.4 s, and no permanent track was added.
        XCTAssertGreaterThanOrEqual(GlitchVorgaben.schriftBildDauer, GlitchVorgaben.scrambleTakt,
                                    "Nicht schneller als der bestehende Scramble")
        XCTAssertLessThanOrEqual(GlitchVorgaben.schriftBildDauer * Double(GlitchVorgaben.schriftSchritte), 0.4)
        XCTAssertFalse(GlitchVorgaben.alleSpuren.contains { $0.name.contains("Schrift") },
                       "Der Schriftwechsel ist kein Dauerkanal")
    }

    // MARK: System

    @MainActor func testSchriftLaufNimmtDieSperreUndEndet() throws {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(5))
        XCTAssertTrue(system.schriftAbspielen(text, scramble: false, fensterLebendig: true))
        XCTAssertNotNil(system.schriftBild)
        XCTAssertFalse(system.ausloesen(.chatwechsel), "Der Schriftlauf hält die gemeinsame Sperre")
        uhr.vorspulen(GlitchVorgaben.schriftBildDauer * Double(GlitchVorgaben.schriftSchritte) + 0.01)
        XCTAssertNil(system.schriftBild)
        XCTAssertEqual(system.laufendeEffekte, 0)
        uhr.vorspulen(GlitchVorgaben.sperre)
        XCTAssertTrue(system.schriftAbspielen(text, scramble: true, fensterLebendig: true))
        XCTAssertNotNil(system.schriftBild)
    }

    @MainActor func testRissWartetAufDenSchriftLauf() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(5))
        XCTAssertTrue(system.schriftAbspielen(text, scramble: false, fensterLebendig: true))
        system.chatGewechselt()
        XCTAssertNil(system.riss, "Kein Logo-Riss über dem Schriftlauf")
        uhr.vorspulen(GlitchVorgaben.sperre + 0.01)
        system.chatGewechselt()
        XCTAssertNotNil(system.riss)
    }

    @MainActor func testStillesFensterUndRuheZeigenKeinenSchriftLauf() {
        let (system, ruhig) = testSystem()
        XCTAssertFalse(system.schriftAbspielen(text, scramble: false, fensterLebendig: false))
        XCTAssertNil(system.schriftBild)
        ruhig.schalter = true
        XCTAssertFalse(system.schriftAbspielen(text, scramble: false, fensterLebendig: true))
        XCTAssertNil(system.schriftBild)
    }

    @MainActor func testRuheLoeschtEinLaufendesBild() {
        let uhr = TestUhr()
        let (system, ruhig) = testSystem(uhr: uhr)
        XCTAssertTrue(system.schriftAbspielen(text, scramble: false, fensterLebendig: true))
        ruhig.schalter = true
        XCTAssertNil(system.schriftBild)
        XCTAssertEqual(system.laufendeEffekte, 0)
    }

    // MARK: Darstellung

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

    private func farbpixel(_ daten: [UInt8]) -> Int {
        stride(from: 0, to: daten.count, by: 4).filter { i in
            let kanaele = daten[i ..< i + 3]
            return kanaele.max()! - kanaele.min()! > 48
        }.count
    }

    @MainActor func testRuhezeileBleibtFarblosUndGefuellt() throws {
        let zeile = GlitchSchriftZeile(anzeige: text, schriften: Array(repeating: .mono, count: text.count),
                                       groesse: 15, gewicht: .medium)
        let gerendert = try pixel(zeile)
        XCTAssertEqual(farbpixel(gerendert.daten), 0, "Die Ruhezeile trägt keine Farbgeister")
        XCTAssertGreaterThan(gerendert.daten.count(where: { $0 != 0 }), 0, "Die Zeile zeichnet den Text")
        let erwartet = Double((GlitchSchriftMass.zellBreite(groesse: 15) * CGFloat(text.count) + 60) * 2)
        XCTAssertEqual(Double(gerendert.breite), erwartet, accuracy: 2,
                       "Jede Zelle behält die Breite der Ruhe-Schrift")
    }

    @MainActor func testSprungZeichnetAndereSchriftInGleicherZelle() throws {
        let ruhe = try pixel(GlitchSchriftZeile(anzeige: text, schriften: Array(repeating: .mono, count: text.count),
                                                groesse: 15, gewicht: .medium))
        var schriften = Array(repeating: GlitchSchrift.mono, count: text.count)
        schriften[0] = .grotesk
        schriften[6] = .serif
        schriften[12] = .rund
        let sprung = try pixel(GlitchSchriftZeile(anzeige: text, schriften: schriften, groesse: 15, gewicht: .medium))
        XCTAssertEqual(sprung.breite, ruhe.breite, "Die Zellen bleiben gleich breit")
        XCTAssertEqual(sprung.hoehe, ruhe.hoehe)
        XCTAssertFalse(sprung.daten == ruhe.daten, "Der Sprung ist sichtbar")
    }

    @MainActor func testStilleAnsichtIstDerRuhetext() throws {
        XCTAssertFalse(RuhigeDarstellung.shared.istAktiv, "Sonst prüft der Test nur den ruhigen Zweig")
        let still = try pixel(GlitchSchriftTitel().environment(\.glitchStill, true))
        XCTAssertEqual(farbpixel(still.daten), 0, "Keine Farbgeister in einer stillen Ansicht")
        let schrift = Font.system(size: 15, weight: .medium, design: .monospaced)
        let erwartet = try pixel(Text(text).font(schrift).foregroundStyle(Theme.textPrimary)
            .frame(width: GlitchSchriftMass.zellBreite(groesse: 15) * CGFloat(text.count),
                   height: GlitchSchriftMass.zeilenHoehe(groesse: 15), alignment: .leading))
        XCTAssertTrue(still.daten == erwartet.daten)
    }

    func testVoiceOverLiestDenKlartextAuchImScrambleBild() {
        XCTAssertEqual(GlitchSchriftTitel.text, "Wähle einen Chat.")
        let ruhe = GlitchSchriftZugang(text: text, bild: nil)
        XCTAssertEqual(ruhe.anzeige, text)
        XCTAssertEqual(ruhe.beschriftung, text)

        for bild in GlitchSchriftAblauf.bilder(text, zufall: GlitchSamenZufall(31).naechste) {
            let zugang = GlitchSchriftZugang(text: text, bild: bild)
            XCTAssertEqual(zugang.anzeige, text)
            XCTAssertEqual(zugang.beschriftung, text)
        }

        let rauschen = GlitchScramble.schriftAblauf(text, zufall: GlitchSamenZufall(32).naechste).bilder.compactMap { $0 }
        XCTAssertFalse(rauschen.isEmpty)
        for bild in rauschen {
            let zugang = GlitchSchriftZugang(text: text, bild: bild)
            XCTAssertNotEqual(zugang.anzeige, text, "Das Bild zeigt wirklich Rauschen, kein Ruhetext")
            XCTAssertEqual(zugang.beschriftung, text, "VoiceOver liest trotzdem genau den Klartext")
        }
    }
}
