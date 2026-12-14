import SwiftUI
import XCTest

/// Theme choice, the central effect gate, contrast of every theme and the live switch.
nonisolated final class ThemeTests: XCTestCase {
    private enum Fehler: Error { case keinScrollview }

    @MainActor func testGlitchIstDiePaletteVonHeute() {
        typealias P = GlitchPalette
        let satz = ThemeKatalog.glitch.farben
        let paare: [(GlitchFarbwert, GlitchFarbwert)] = [
            (satz.grund, P.grund), (satz.flaeche, P.flaeche), (satz.liste, P.liste), (satz.feld, P.feld), (satz.feldHover, P.feldHover),
            (satz.linie, P.linie), (satz.blase, P.blase), (satz.eigeneBlase, P.eigeneBlase), (satz.text, P.text), (satz.sekundaer, P.sekundaer),
            (satz.metaEigen, P.metaEigen), (satz.cyan, P.cyan), (satz.cyanHover, P.cyanHover), (satz.lime, P.lime), (satz.magenta, P.magenta),
            (satz.auswahl, P.auswahl), (satz.hover, P.hover), (satz.fehler, P.fehler), (satz.aufAkzent, P.aufAkzent),
        ]
        for (wert, vorgabe) in paare { XCTAssertEqual(wert, vorgabe) }
        XCTAssertTrue(ThemeKatalog.glitch.effekte)
    }

    @MainActor func testOhneWahlGiltDerStandard() {
        let stand = ThemeStand(speicher: testSpeicher())
        XCTAssertEqual(stand.theme.id, "glitch")
        XCTAssertFalse(stand.glassWunsch)
        XCTAssertFalse(stand.glassAktiv)
    }

    @MainActor func testUnbekanntesThemeFaelltAufGlitchZurueck() {
        let speicher = testSpeicher()
        speicher.set("gibtsnicht", forKey: ThemeStand.themeSchluessel)
        XCTAssertEqual(ThemeStand(speicher: speicher).theme.id, "glitch")
        XCTAssertFalse(RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung()).istAktiv)
    }

    @MainActor func testEinThemeOhneEffekteIstSchlichtVorhanden() {
        XCTAssertGreaterThanOrEqual(ThemeKatalog.alle.count, 3)
        XCTAssertEqual(Set(ThemeKatalog.alle.map(\.id)).count, ThemeKatalog.alle.count)
        XCTAssertFalse(ThemeKatalog.schlicht.effekte)
    }

    @MainActor func testWahlBleibtUndSchreibtNurZweiSchluessel() {
        let speicher = testSpeicher()
        let vorher = Set(speicher.dictionaryRepresentation().keys)
        let stand = ThemeStand(speicher: speicher)
        let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        stand.waehlen(ThemeKatalog.bernstein, ruhig: ruhig)
        stand.glassSetzen(true)
        let neu = Set(speicher.dictionaryRepresentation().keys).subtracting(vorher)
        XCTAssertEqual(neu, [ThemeStand.themeSchluessel, ThemeStand.glassSchluessel])
        let zweiter = ThemeStand(speicher: speicher)
        XCTAssertEqual(zweiter.theme.id, "bernstein")
        XCTAssertTrue(zweiter.glassAktiv)
        XCTAssertTrue(RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung()).istAktiv, "Auch nach dem Neustart ohne Effekte")
    }

    @MainActor func testThemeAendertDenGespeichertenRuhigWunschNicht() {
        for wunsch in [false, true] {
            let speicher = testSpeicher()
            let stand = ThemeStand(speicher: speicher)
            let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
            ruhig.schalter = wunsch
            stand.waehlen(ThemeKatalog.schlicht, ruhig: ruhig)
            XCTAssertTrue(ruhig.istAktiv)
            XCTAssertEqual(ruhig.schalter, wunsch, "Das Theme bewegt den Schalter nicht")
            XCTAssertEqual(ruhig.nutzerWunsch, wunsch)
            XCTAssertEqual(speicher.bool(forKey: RuhigeDarstellung.schluessel), wunsch)
            stand.waehlen(ThemeKatalog.glitch, ruhig: ruhig)
            XCTAssertEqual(ruhig.istAktiv, wunsch, "Zurück auf Glitch gilt die Wahl wie vorher")
        }
    }

    @MainActor func testSchalterBleibtInSchlichtBedienbar() {
        let speicher = testSpeicher()
        let stand = ThemeStand(speicher: speicher)
        let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        stand.waehlen(ThemeKatalog.schlicht, ruhig: ruhig)
        ruhig.schalter = true
        stand.waehlen(ThemeKatalog.glitch, ruhig: ruhig)
        XCTAssertTrue(ruhig.istAktiv)
    }

    @MainActor func testBewegungReduzierenWirktInJedemTheme() {
        for theme in ThemeKatalog.alle {
            let speicher = testSpeicher()
            let bewegung = TestSystemBewegung()
            let stand = ThemeStand(speicher: speicher)
            let ruhig = RuhigeDarstellung(speicher: speicher, system: bewegung)
            stand.waehlen(theme, ruhig: ruhig)
            bewegung.umschalten(true)
            XCTAssertTrue(ruhig.istAktiv, theme.name)
            XCTAssertTrue(ruhig.istGesperrt, theme.name)
            XCTAssertTrue(ruhig.schalter, theme.name)
            bewegung.umschalten(false)
            XCTAssertEqual(ruhig.istAktiv, !theme.effekte, theme.name)
        }
    }

    @MainActor func testSchlichtStopptLaufendeEffekteImSelbenTakt() {
        let speicher = testSpeicher()
        let stand = ThemeStand(speicher: speicher)
        let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        let system = GlitchSystem(ruhig: ruhig, uhr: TestUhr(), zufall: TestZufall([0.1, 0.5]), selbstRiss: false)
        system.rissAbspielen(stark: true)
        XCTAssertGreaterThan(system.laufendeEffekte, 0)
        XCTAssertTrue(system.takt.spurenLaufen)
        stand.waehlen(ThemeKatalog.schlicht, ruhig: ruhig)
        XCTAssertEqual(system.laufendeEffekte, 0)
        XCTAssertNil(system.riss)
        XCTAssertFalse(system.takt.spurenLaufen)
        XCTAssertFalse(system.ausloesen(.selbst, fensterLebendig: true))
        stand.waehlen(ThemeKatalog.glitch, ruhig: ruhig)
        XCTAssertTrue(system.takt.spurenLaufen)
    }

    @MainActor func testGlassIstUnabhaengigVomTheme() {
        let speicher = testSpeicher()
        let stand = ThemeStand(speicher: speicher)
        stand.glassSetzen(true)
        for theme in ThemeKatalog.alle {
            stand.waehlen(theme, ruhig: RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung()))
            XCTAssertTrue(stand.glassAktiv, theme.name)
        }
    }

    @MainActor func testTransparenzReduzierenSchaltetGlassAbUndBehaeltDenWunsch() {
        let speicher = testSpeicher()
        let stand = ThemeStand(speicher: speicher)
        stand.glassSetzen(true)
        stand.transparenzGeaendert(reduziert: true)
        XCTAssertFalse(stand.glassAktiv)
        XCTAssertTrue(stand.glassGesperrt)
        stand.glassSetzen(false)
        XCTAssertTrue(stand.glassWunsch, "Der gesperrte Schalter ändert nichts")
        stand.transparenzGeaendert(reduziert: false)
        XCTAssertTrue(stand.glassAktiv)
    }

    @MainActor func testKontrastDecktJedesThemeMitGlassUndAlleHintergruendeAb() {
        let namen = GlitchKontrast.paare.map(\.name)
        for theme in ThemeKatalog.alle {
            XCTAssertTrue(namen.contains { $0.hasPrefix("\(theme.name): ") }, theme.name)
            for hintergrund in ["0", "ffffff"] {
                XCTAssertTrue(namen.contains { $0.hasPrefix("\(theme.name) Glass: ") && $0.hasSuffix("über \(hintergrund)") }, theme.name)
            }
        }
        XCTAssertEqual(GlassVorgaben.hintergruende.first, 0x000000)
        XCTAssertEqual(GlassVorgaben.hintergruende.last, 0xFFFFFF)
    }

    @MainActor func testMischen() {
        XCTAssertEqual(GlitchKontrast.mischen(0x000000, 0xFFFFFF, anteil: 0.5), 0x808080)
        XCTAssertEqual(GlitchKontrast.mischen(0x102030, 0x102030, anteil: 0.35), 0x102030)
        XCTAssertEqual(GlitchFarbwert(dunkel: 0xFF0000, hell: 0xFF0000).ueber(0xFF0000).dunkel, 0xFF0000)
    }

    @MainActor func testTokenLesenMeldetDenWechsel() {
        let stand = ThemeStand(speicher: testSpeicher())
        let ruhig = RuhigeDarstellung(speicher: testSpeicher(), system: TestSystemBewegung())
        let gemeldet = expectation(description: "Observation meldet den Wechsel")
        withObservationTracking { _ = stand.farben.cyan } onChange: { gemeldet.fulfill() }
        stand.waehlen(ThemeKatalog.schlicht, ruhig: ruhig)
        wait(for: [gemeldet], timeout: 1)
    }

    /// Chat line 3929 of the glitch review applies to every theme.
    @MainActor func testFarbenWerdenAbseitsDesMainActorsGelesen() async {
        let farbe = await Task.detached { Theme.cyan }.value
        XCTAssertNotNil(NSColor(farbe).usingColorSpace(.sRGB))
    }

    /// The journey of the acceptance: a scrolled view with a draft stays the same view while the theme changes.
    @MainActor func testWechselZeichntNeuUndBehaeltScrollstandUndEntwurf() throws {
        let ruhig = RuhigeDarstellung(speicher: testSpeicher(), system: TestSystemBewegung())
        defer { ThemeStand.shared.waehlen(ThemeKatalog.glitch, ruhig: ruhig) }
        let sonde = WechselSonde()
        let groesse = CGSize(width: 300, height: 200)
        let host = NSHostingView(rootView: WechselAnsicht(sonde: sonde).frame(width: groesse.width, height: groesse.height))
        host.frame = CGRect(origin: .zero, size: groesse)
        let fenster = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: groesse), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        fenster.isReleasedWhenClosed = false
        fenster.contentView = host
        fenster.orderFrontRegardless()
        defer { fenster.orderOut(nil) }
        warten()

        guard let scroll = scrollAnsicht(in: host) else { throw Fehler.keinScrollview }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600))
        scroll.reflectScrolledClipView(scroll.contentView)
        sonde.entwurf?.wrappedValue = "Bis morgen"
        warten()
        let koerperVorher = sonde.koerper
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 600)

        ThemeStand.shared.waehlen(ThemeKatalog.bernstein, ruhig: ruhig)
        ThemeStand.shared.glassSetzen(true)
        ThemeStand.shared.glassSetzen(false)
        warten()

        XCTAssertGreaterThan(sonde.koerper, koerperVorher, "Der Body läuft mit den neuen Farben erneut")
        XCTAssertEqual(sonde.erschienen, 1, "Die Ansicht bleibt dieselbe")
        XCTAssertEqual(sonde.kennungen.count, 1, "@State bleibt erhalten")
        XCTAssertEqual(sonde.letzterEntwurf, "Bis morgen")
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 600)
    }

    @MainActor func testGlitchStandardBleibtDeckend() {
        let stand = ThemeStand(speicher: testSpeicher())
        let farbe = NSColor(stand.farben.bgBase)
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            XCTAssertEqual(farbe.usingColorSpace(.sRGB)?.alphaComponent, 1)
        }
    }

    @MainActor private func warten() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    }

    @MainActor private func scrollAnsicht(in ansicht: NSView) -> NSScrollView? {
        if let scroll = ansicht as? NSScrollView { return scroll }
        for kind in ansicht.subviews {
            if let treffer = scrollAnsicht(in: kind) { return treffer }
        }
        return nil
    }
}

@MainActor private final class WechselSonde {
    var koerper = 0
    var erschienen = 0
    var kennungen: Set<UUID> = []
    var entwurf: Binding<String>?
    var letzterEntwurf = ""

    func melden(_ kennung: UUID, _ text: String) {
        koerper += 1
        kennungen.insert(kennung)
        letzterEntwurf = text
    }
}

private struct WechselAnsicht: View {
    let sonde: WechselSonde
    @State private var kennung = UUID()
    @State private var text = ""

    var body: some View {
        let _ = sonde.melden(kennung, text)
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0 ..< 80, id: \.self) { Text("Zeile \($0)").foregroundStyle(Theme.textPrimary).frame(height: 40) }
                }
                .frame(maxWidth: .infinity)
            }
            TextField("Nachricht", text: $text)
        }
        .background(Theme.bgBase)
        .onAppear {
            sonde.erschienen += 1
            sonde.entwurf = $text
        }
    }
}

/// Das Thema „Klassisch“: wählbar, ohne Effekte, mit eigener Kopfleiste, Systemschrift und ruhigen Blasen; eine Wahl,
/// die über den Gerätesync in den Speicher kommt, gilt sofort.
nonisolated final class ThemaKlassischTests: XCTestCase {
    @MainActor func testKlassischIstImKatalogUndOhneEffekte() {
        let theme = ThemeKatalog.theme(id: "klassisch")
        XCTAssertEqual(theme.id, "klassisch")
        XCTAssertEqual(theme.name, "Klassisch")
        XCTAssertFalse(theme.effekte)
        XCTAssertTrue(theme.systemSchrift)
        XCTAssertNotNil(theme.kopf)
        XCTAssertNotNil(theme.chatMuster)
        XCTAssertFalse(ThemeKatalog.glitch.systemSchrift, "Glitch behält die Monospace-Überschriften")
        XCTAssertNil(ThemeKatalog.glitch.kopf)
        XCTAssertFalse(theme.name.localizedCaseInsensitiveContains("whatsapp"), "Kein Markenname in der Oberfläche")
    }

    @MainActor func testWahlBleibtNachNeustart() {
        let speicher = testSpeicher("klassisch")
        let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        ThemeStand(speicher: speicher).waehlen(ThemeKatalog.klassisch, ruhig: ruhig)
        XCTAssertEqual(ThemeStand(speicher: speicher).theme.id, "klassisch")
        XCTAssertTrue(RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung()).istAktiv)
    }

    /// The settings sync only writes the store; the look must follow without a restart and without a call.
    @MainActor func testFremdeWahlImSpeicherGiltSofort() {
        let speicher = testSpeicher("klassisch-sync")
        let stand = ThemeStand(speicher: speicher)
        // The in-memory test store (`FluechtigeAblage`) posts no change notification; a real `UserDefaults` posts it
        // synchronously on the writing thread, which is what the sync does on the main thread.
        func schreibe(_ id: String?) {
            if let id { speicher.set(id, forKey: ThemeStand.themeSchluessel) } else { speicher.removeObject(forKey: ThemeStand.themeSchluessel) }
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: speicher)
        }
        XCTAssertEqual(stand.theme.id, "glitch")
        schreibe("klassisch")
        XCTAssertEqual(stand.theme.id, "klassisch", "Die Wahl des anderen Geräts gilt ohne Neustart")
        schreibe("glitch")
        XCTAssertEqual(stand.theme.id, "glitch")
        schreibe("klassisch")
        schreibe(nil)
        XCTAssertEqual(stand.theme.id, "glitch", "Ein gelöschter Eintrag ergibt den Standard")
    }

    @MainActor func testFremdeWahlSchaltetDieEffekteMit() {
        let speicher = testSpeicher("klassisch-ruhig")
        let stand = ThemeStand(speicher: speicher)
        let ruhig = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        speicher.set("klassisch", forKey: ThemeStand.themeSchluessel)
        stand.gespeicherteWahlUebernehmen(ruhig: ruhig)
        XCTAssertTrue(ruhig.istAktiv, "Klassisch zeigt keine Glitch-Effekte")
        XCTAssertFalse(ruhig.schalter, "Der Nutzerwunsch bleibt unberührt")
    }

    func testKopfleisteTraegtTextLesbar() {
        let paare = GlitchKontrast.kopfPaare(ThemeKatalog.klassisch)
        XCTAssertFalse(paare.isEmpty)
        for paar in paare {
            for (text, grund, modus) in [(paar.text.dunkel, paar.grund.dunkel, "dunkel"), (paar.text.hell, paar.grund.hell, "hell")] {
                XCTAssertGreaterThanOrEqual(GlitchKontrast.verhaeltnis(text, grund), GlitchKontrast.minimum, "\(paar.name) \(modus)")
            }
        }
        XCTAssertTrue(GlitchKontrast.kopfPaare(ThemeKatalog.glitch).isEmpty)
    }

    func testBlasenOhneAkzenteUndMitSpitze() {
        let stile = Blasenstile.fuer(theme: "klassisch")
        for stil in [stile.eigen, stile.fremd] {
            XCTAssertFalse(stil.akzente)
            XCTAssertTrue(stil.spitze)
            XCTAssertTrue(stil.schatten)
            XCTAssertNil(stil.rand)
        }
        XCTAssertTrue(Blasenstile.fuer(theme: "glitch").eigen.akzente, "Glitch behält Chat- und Absenderfarben")
    }
}
