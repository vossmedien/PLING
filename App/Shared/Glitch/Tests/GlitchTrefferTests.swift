import AppKit
import SwiftUI
import XCTest

/// Real SwiftUI views in an offscreen window. Events go directly into that window, never onto the desktop.
nonisolated final class GlitchTrefferTests: XCTestCase {
    private final class TestFenster: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    @MainActor private func oeffnen<Inhalt: View>(_ inhalt: Inhalt, groesse: CGSize) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let fenster = TestFenster(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: groesse), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
        fenster.isReleasedWhenClosed = false
        fenster.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: inhalt.frame(width: groesse.width, height: groesse.height))
        host.frame = CGRect(origin: .zero, size: groesse)
        fenster.contentView = host
        fenster.orderFrontRegardless()
        warten(0.05)
        host.layoutSubtreeIfNeeded()
        return (fenster, host)
    }

    @MainActor private func warten(_ sekunden: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(sekunden))
    }

    @MainActor private func klicken(_ fenster: NSWindow, _ punkt: CGPoint) {
        for art in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let ereignis = NSEvent.mouseEvent(with: art, location: punkt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: fenster.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            fenster.sendEvent(ereignis)
            warten(0.03)
        }
    }

    @MainActor private func bild(_ ansicht: NSView, _ ausschnitt: CGRect) -> Data {
        let rep = ansicht.bitmapImageRepForCachingDisplay(in: ausschnitt)!
        ansicht.cacheDisplay(in: ausschnitt, to: rep)
        return rep.tiffRepresentation ?? Data()
    }

    /// True when the region really holds a picture; guards the comparisons against empty bitmaps.
    @MainActor private func hatInhalt(_ ansicht: NSView, _ ausschnitt: CGRect) -> Bool {
        let rep = ansicht.bitmapImageRepForCachingDisplay(in: ausschnitt)!
        ansicht.cacheDisplay(in: ausschnitt, to: rep)
        guard let daten = rep.bitmapData else { return false }
        return Set(UnsafeBufferPointer(start: daten, count: rep.bytesPerRow * rep.pixelsHigh)).count > 2
    }

    /// Two adjacent buttons; the left one shows its pixels moved far over the right one.
    private struct Zwei: View {
        let versatz: CGSize
        let getroffen: (String) -> Void

        var body: some View {
            HStack(spacing: 0) {
                Button { getroffen("links") } label: { Color.red.frame(width: 100, height: 60).glitchSichtversatz(versatz) }
                    .buttonStyle(.plain)
                Button { getroffen("rechts") } label: { Color.blue.frame(width: 100, height: 60) }
                    .buttonStyle(.plain)
            }
        }
    }

    @MainActor func testVersatzAendertDasTrefferzielNicht() {
        var ziele: [String] = []
        // Fifty points: far more than any effect moves anything.
        let (fenster, _) = oeffnen(Zwei(versatz: CGSize(width: 50, height: 0)) { ziele.append($0) }, groesse: CGSize(width: 200, height: 60))
        defer { fenster.close() }
        klicken(fenster, CGPoint(x: 10, y: 30))
        XCTAssertEqual(ziele, ["links"], "Klick links neben dem verschobenen Bild trifft weiter links")
        ziele.removeAll()
        klicken(fenster, CGPoint(x: 90, y: 30))
        XCTAssertEqual(ziele, ["links"], "Rand der alten Fläche bleibt links")
        ziele.removeAll()
        klicken(fenster, CGPoint(x: 120, y: 30))
        XCTAssertEqual(ziele, ["rechts"], "Klick auf das hinübergeschobene Bild trifft das echte Ziel")
    }

    @MainActor func testDruckStilBehaeltDieTrefferflaeche() {
        var ziele: [String] = []
        struct Inhalt: View {
            let getroffen: (String) -> Void
            var body: some View {
                HStack(spacing: 0) {
                    Button { getroffen("links") } label: { Color.red.frame(width: 100, height: 60) }.buttonStyle(GlitchDruckStil())
                    Button { getroffen("rechts") } label: { Color.blue.frame(width: 100, height: 60) }.buttonStyle(GlitchDruckStil())
                }
            }
        }
        let (fenster, _) = oeffnen(Inhalt { ziele.append($0) }, groesse: CGSize(width: 200, height: 60))
        defer { fenster.close() }
        // One pixel beside the shared edge, repeated so that the chance of the jitter hits as well.
        for _ in 0 ..< 6 {
            ziele.removeAll()
            klicken(fenster, CGPoint(x: 99, y: 30))
            klicken(fenster, CGPoint(x: 101, y: 30))
            XCTAssertEqual(ziele, ["links", "rechts"])
        }
    }

    @MainActor func testVersatzAendertDasLayoutNicht() {
        let ohne = NSHostingView(rootView: Zwei(versatz: .zero) { _ in })
        let mit = NSHostingView(rootView: Zwei(versatz: CGSize(width: 50, height: 25)) { _ in })
        XCTAssertEqual(ohne.fittingSize, mit.fittingSize)
    }

    @MainActor func testEbenenNehmenNieEinenTreffer() {
        let host = GlitchEbenenHost(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertNil(host.hitTest(CGPoint(x: 50, y: 50)))
        let band = GlitchLichtbandHost(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertNil(band.hitTest(CGPoint(x: 50, y: 50)))
    }

    @MainActor func testKachelebeneUeberEinemKnopfLaesstKlicksDurch() {
        var ziele: [String] = []
        let ansicht = ZStack {
            Button { ziele.append("knopf") } label: { Color.gray.frame(width: 200, height: 120) }.buttonStyle(.plain)
            GlitchKachelebene(.kopf)
        }
        let (fenster, _) = oeffnen(ansicht, groesse: CGSize(width: 280, height: 120))
        defer { fenster.close() }
        klicken(fenster, CGPoint(x: 140, y: 60))
        XCTAssertEqual(ziele, ["knopf"])
    }

    /// Text in a bubble with a running rift and arrival: its pixels must stay identical.
    private struct Blase: View {
        var body: some View {
            Text("Demo-Nachricht bleibt still")
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .frame(width: 240, height: 40)
                .padding(16)
                .background(GlitchBlasenHintergrund(id: "t", eigen: true, ankunft: true))
                .frame(width: 400, height: 140)
                .background(GlitchRissLinien())
        }
    }

    @MainActor func testNachrichtentextBewegtSichNieUndWirdNieVerfremdet() {
        let (fenster, host) = oeffnen(Blase(), groesse: CGSize(width: 400, height: 140))
        defer { fenster.close() }
        let textBereich = CGRect(x: 80, y: 50, width: 240, height: 40)
        warten(0.4)
        XCTAssertFalse(RuhigeDarstellung.shared.istAktiv, "Sonst liefe kein Effekt")
        XCTAssertTrue(hatInhalt(host, textBereich), "Der Vergleich braucht echte Pixel")
        let vorher = bild(host, textBereich)
        let ganzVorher = bild(host, host.bounds)
        var ganzGeaendert = false
        let system = GlitchSystem.shared
        system.takt.spurenLaufen = true
        for runde in 0 ..< 8 {
            system.abbrechen()
            // Bypass chance and lock: the rift must run for this test.
            system.rissAbspielen(stark: true)
            warten(0.03)
            XCTAssertEqual(bild(host, textBereich), vorher, "Bild \(runde) während des Risses")
            ganzGeaendert = ganzGeaendert || bild(host, host.bounds) != ganzVorher
            warten(0.1)
            XCTAssertEqual(bild(host, textBereich), vorher, "Bild \(runde) in der zweiten Rissphase")
        }
        system.abbrechen()
        XCTAssertTrue(ganzGeaendert, "Gegenprobe: Um den Text herum muss der Riss sichtbar sein")
    }

    @MainActor func testEingabefeldBleibtBeimEffektUnveraendert() {
        struct Feld: View {
            var jitter: Int
            var fokus = true
            var body: some View {
                Text("Entwurf")
                    .foregroundStyle(.white)
                    .frame(width: 200, height: 40)
                    .background(Color.black)
                    .glitchJitter(bei: jitter)
                    .glitchEingabefeld(fokus: fokus, text: "Entwurf")
            }
        }
        let system = GlitchSystem.shared
        let host = NSHostingView(rootView: Feld(jitter: 0))
        let (fenster, _) = oeffnen(Color.clear, groesse: CGSize(width: 200, height: 40))
        defer { fenster.close() }
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
        fenster.contentView = host
        warten(0.05)
        let vorher = bild(host, host.bounds)
        host.rootView = Feld(jitter: 1)
        warten(0.01)
        XCTAssertEqual(system.laufendeEffekte, 0, "Im aktiven Feld startet kein Effekt")
        XCTAssertEqual(bild(host, host.bounds), vorher)
        XCTAssertTrue(hatInhalt(host, host.bounds), "Der Vergleich braucht echte Pixel")
        host.rootView = Feld(jitter: 1, fokus: false)
        warten(0.01)
        host.rootView = Feld(jitter: 2, fokus: false)
        warten(0.01)
        XCTAssertGreaterThan(system.laufendeEffekte, 0, "Gegenprobe: Ohne Fokus läuft der Jitter")
        system.abbrechen()
    }

    @MainActor func testEingabefeldMeldetAnfangsfokusUndTippen() {
        struct Feld: View {
            var text: String
            var body: some View { Text(text).glitchEingabefeld(fokus: true, text: text) }
        }
        let system = GlitchSystem.shared
        let host = NSHostingView(rootView: Feld(text: "a"))
        let (fenster, _) = oeffnen(Color.clear, groesse: CGSize(width: 200, height: 40))
        defer { fenster.close() }
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
        fenster.contentView = host
        warten(0.05)
        host.rootView = Feld(text: "ab")
        warten(0.05)
        XCTAssertTrue(system.tipptGerade, "Das Feld hatte schon beim Erscheinen den Fokus")
        fenster.contentView = NSView()
        warten(0.05)
        XCTAssertFalse(system.tipptGerade, "Ein verschwundenes Feld hält keinen Fokus")
    }

    @MainActor func testLichtbandStopptMitRuhe() {
        func band(in ansicht: NSView) -> GlitchLichtbandHost? {
            (ansicht as? GlitchLichtbandHost) ?? ansicht.subviews.lazy.compactMap { band(in: $0) }.first
        }
        GlitchFensterWaechter.aktivUnterstellen = true
        RuhigeDarstellung.shared.setzen(false)
        defer {
            GlitchFensterWaechter.aktivUnterstellen = false
            RuhigeDarstellung.shared.setzen(false)
        }
        let (fenster, wurzel) = oeffnen(GlitchLichtband(), groesse: CGSize(width: 400, height: 300))
        defer { fenster.close() }
        warten(0.05)
        let host = band(in: wurzel)
        XCTAssertNotNil(host)
        XCTAssertEqual(host?.laeuft, fenster.occlusionState.contains(.visible))
        RuhigeDarstellung.shared.setzen(true)
        warten(0.05)
        XCTAssertNil(band(in: wurzel), "Mit Ruhe verschwindet das Band samt Animation")
    }

    @MainActor func testFensterWaechterMeldetNurEchteAktivitaet() {
        let (fenster, _) = oeffnen(GlitchKachelebene(.kopf), groesse: CGSize(width: 280, height: 112))
        defer { fenster.close() }
        let waechter = GlitchFensterWaechter {}
        waechter.binden(nil)
        XCTAssertFalse(waechter.lebendig, "Ohne Fenster keine Arbeit")
        waechter.binden(fenster)
        // The test process is not the active app and the window lies offscreen.
        XCTAssertFalse(waechter.lebendig, "Inaktives oder verdecktes Fenster bleibt still")
    }

    /// The value views hand to the event gate comes from their own window.
    @MainActor func testFensterAktivKommtAusDemEigenenFenster() {
        struct Sonde: View {
            @GlitchFensterAktiv private var fensterAktiv
            let melden: (Bool) -> Void
            var body: some View { Color.clear.onAppear { melden(fensterAktiv) } }
        }
        var werte: [Bool] = []
        let (ohne, _) = oeffnen(Sonde { werte.append($0) }, groesse: CGSize(width: 80, height: 40))
        defer { ohne.close() }
        warten(0.05)
        XCTAssertEqual(werte, [false], "Der Testprozess ist nicht die aktive App")
        GlitchFensterWaechter.aktivUnterstellen = true
        defer { GlitchFensterWaechter.aktivUnterstellen = false }
        let (mit, _) = oeffnen(Sonde { werte.append($0) }, groesse: CGSize(width: 80, height: 40))
        defer { mit.close() }
        warten(0.05)
        XCTAssertEqual(werte, [false, true])
    }

    @MainActor func testFensterWaechterFolgtFensterUndSheet() {
        GlitchFensterWaechter.aktivUnterstellen = true
        defer { GlitchFensterWaechter.aktivUnterstellen = false }
        let (fenster, _) = oeffnen(Color.clear, groesse: CGSize(width: 280, height: 112))
        defer { fenster.close() }
        let sichtbar = fenster.occlusionState.contains(.visible)
        let waechter = GlitchFensterWaechter {}
        waechter.binden(fenster)
        XCTAssertEqual(waechter.lebendig, sichtbar)
        let blatt = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        blatt.isReleasedWhenClosed = false
        fenster.beginSheet(blatt)
        warten(0.05)
        waechter.pruefen()
        XCTAssertFalse(waechter.lebendig, "Hinter einem Sheet stehen die Effekte still")
        fenster.endSheet(blatt)
        warten(0.05)
        waechter.pruefen()
        XCTAssertEqual(waechter.lebendig, sichtbar)
        fenster.orderOut(nil)
        waechter.pruefen()
        XCTAssertFalse(waechter.lebendig, "Verborgenes Fenster bleibt still")
    }

    @MainActor func testEinstellungsSchalterFolgtSperre() {
        let bewegung = TestSystemBewegung()
        bewegung.istReduziert = true
        let ruhig = RuhigeDarstellung(speicher: testSpeicher(), system: bewegung)
        XCTAssertTrue(ruhig.schalter)
        ruhig.schalter = false
        XCTAssertTrue(ruhig.schalter)
    }
}
