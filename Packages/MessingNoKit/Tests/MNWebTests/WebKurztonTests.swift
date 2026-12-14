import AppKit
import Testing
import WebKit
@testable import MNWeb

/// Ein kurzer Ton einer Seite darf die Play-Taste nicht behalten (#108). Geprüft wird im echten WKWebView: Nach dem
/// Ende ist das Element wirklich stumm, die Seite liest weiter „nicht stumm“, und beim nächsten Abspielen klingt es.
/// Den tatsächlichen Stand eines Elements zeigt eine eigene Skriptwelt, in der die Hülle der Seite nicht gilt.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WebKurztonTests {
    private static let echt = WKContentWorld.world(name: "kurzton-pruefung")

    /// A nearly silent mono WAV with 8000 samples per second.
    private static func wav(sekunden: Double) -> String {
        let anzahl = Int(sekunden * 8000)
        var daten = Data()
        func zahl<T: FixedWidthInteger>(_ wert: T) { withUnsafeBytes(of: wert.littleEndian) { daten.append(contentsOf: $0) } }
        daten.append(Data("RIFF".utf8)); zahl(UInt32(36 + anzahl * 2)); daten.append(Data("WAVEfmt ".utf8))
        zahl(UInt32(16)); zahl(UInt16(1)); zahl(UInt16(1)); zahl(UInt32(8000)); zahl(UInt32(16000)); zahl(UInt16(2)); zahl(UInt16(16))
        daten.append(Data("data".utf8)); zahl(UInt32(anzahl * 2))
        for stelle in 0..<anzahl { zahl(Int16(stelle % 2 == 0 ? 2 : -2)) }
        return "data:audio/wav;base64," + daten.base64EncodedString()
    }

    /// WebKit plays nothing in a view without a window, so the view sits in one outside the screen.
    private func ansicht(sekunden: Double) async -> (view: WKWebView, fenster: NSWindow) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // The unwrapped getter, for elements that only the page can reach.
        config.userContentController.addUserScript(WKUserScript(
            source: "window.__echtStumm = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted').get;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.kurztonHook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), configuration: config)
        _ = NSApplication.shared
        let fenster = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 200, height: 100), styleMask: .borderless,
                               backing: .buffered, defer: false)
        fenster.isReleasedWhenClosed = false
        fenster.contentView = view
        fenster.orderBack(nil)
        await HTMLWarter().lade("<!doctype html><audio id=\"a\" src=\"\(Self.wav(sekunden: sekunden))\"></audio>", in: view)
        return (view, fenster)
    }

    private func stumm(_ view: WKWebView, _ welt: WKContentWorld) async throws -> Bool? {
        try await view.callAsyncJavaScript("return document.getElementById('a').muted;", contentWorld: welt) as? Bool
    }

    /// Records the real mute state at every start, so no assertion races the end of a short sound.
    private func horche(_ view: WKWebView) async throws {
        _ = try await view.callAsyncJavaScript("""
            const a = document.getElementById('a');
            window.__starts = [];
            a.addEventListener('playing', () => window.__starts.push(a.muted));
            """, contentWorld: Self.echt)
    }

    private func starts(_ view: WKWebView) async throws -> [Bool]? {
        try await view.callAsyncJavaScript("return window.__starts;", contentWorld: Self.echt) as? [Bool]
    }

    private static let spielen = """
        const a = document.getElementById('a');
        const bis = (art) => new Promise((fertig) => a.addEventListener(art, fertig, { once: true }));
        let ende = bis('ended');
        await a.play();

        """

    @Test func kurzerTonGibtDieTasteFreiUndKlingtWieder() async throws {
        let (view, fenster) = await ansicht(sekunden: 0.3)
        defer { fenster.close() }
        try await horche(view)
        for _ in 0..<2 {
            _ = try await view.callAsyncJavaScript(Self.spielen + "await ende;", contentWorld: .page)
            #expect(try await stumm(view, Self.echt) == true, "Danach belegt er die Play-Taste nicht mehr")
            #expect(try await stumm(view, .page) == false, "Die Seite merkt davon nichts")
        }
        #expect(try await starts(view) == [false, false], "Beim Abspielen ist der Ton jedes Mal hörbar")
    }

    @Test func eigeneStummschaltungDerSeiteBleibt() async throws {
        let (view, fenster) = await ansicht(sekunden: 0.3)
        defer { fenster.close() }
        try await horche(view)
        _ = try await view.callAsyncJavaScript(
            Self.spielen + "await ende; a.muted = true; ende = bis('ended'); await a.play(); await ende;", contentWorld: .page)
        #expect(try await stumm(view, .page) == true)
        #expect(try await starts(view) == [false, true], "Eine stummgeschaltete Seite bleibt auch beim Abspielen stumm")
    }

    @Test func umschaltenDerSeiteWecktDenRuhendenTonNicht() async throws {
        let (view, fenster) = await ansicht(sekunden: 0.3)
        defer { fenster.close() }
        _ = try await view.callAsyncJavaScript(Self.spielen + "await ende; a.muted = true; a.muted = false;", contentWorld: .page)
        #expect(try await stumm(view, .page) == false)
        #expect(try await stumm(view, Self.echt) == true, "Erst das Abspielen macht ihn wieder hörbar")
    }

    /// Ein `new Audio()` außerhalb des Dokuments startet per `autoplay` ohne `play()`: hörbar und genau einmal.
    @Test func autoplayAusserhalbDesDokumentsKlingtGenauEinmal() async throws {
        let (view, fenster) = await ansicht(sekunden: 0.3)
        defer { fenster.close() }
        let ergebnis = try await view.callAsyncJavaScript("""
            const a = new Audio(document.getElementById('a').src);
            const bis = (el, art) => new Promise((fertig) => el.addEventListener(art, fertig, { once: true }));
            const starts = [];
            a.addEventListener('playing', () => starts.push(window.__echtStumm.call(a)));
            let ende = bis(a, 'ended');
            await a.play();
            await ende;
            ende = bis(a, 'ended');
            a.autoplay = true;
            a.src = a.src;
            await ende;
            // A second sound as the clock: an unwanted repeat of the first would have started by its end.
            const uhr = new Audio(a.src);
            ende = bis(uhr, 'ended');
            await uhr.play();
            await ende;
            return { starts, danach: window.__echtStumm.call(a) };
            """, contentWorld: .page) as? [String: Any]
        #expect(ergebnis?["starts"] as? [Bool] == [false, false])
        #expect(ergebnis?["danach"] as? Bool == true)
    }

    @Test func laengereWiedergabeBehaeltDieTaste() async throws {
        let (view, fenster) = await ansicht(sekunden: 6)
        defer { fenster.close() }
        _ = try await view.callAsyncJavaScript(Self.spielen + "const pause = bis('pause'); a.pause(); await pause;",
                                               contentWorld: .page)
        #expect(try await stumm(view, Self.echt) == false, "Musik und Sprachnachrichten bleiben per Taste steuerbar")
    }
}
