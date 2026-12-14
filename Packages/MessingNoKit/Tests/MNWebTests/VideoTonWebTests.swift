import Foundation
import MNCore
import MNTestSupport
import Testing
import WebKit
@testable import MNWeb

/// Das Skript der Web-Konten in einem echten WKWebView: ein Video übernimmt beim Start den gemerkten Ton, und eine
/// Änderung der Seite ohne Nutzergeste überschreibt ihn nicht.
@MainActor @Suite(.serialized) struct VideoTonWebTests {
    private static let seite = "<!doctype html><html><body><video id=\"v\"></video></body></html>"

    private func ansicht(_ speicher: VideoTonSpeicher) async -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.videoTonHook, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                         in: WebScripts.videoTonWelt))
        config.userContentController.addScriptMessageHandler(VideoTonHandler(speicher: speicher),
                                                             contentWorld: WebScripts.videoTonWelt,
                                                             name: WebScripts.videoTonHandler)
        let view = WKWebView(frame: .zero, configuration: config)
        let warter = HTMLWarter()
        await warter.lade(Self.seite, in: view)
        return view
    }

    @Test func videoStartetMitDemGemerktenTon() async throws {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("video-ton-web"))
        speicher.merken(VideoTon(lautstaerke: 0.25, stumm: true))
        let view = await ansicht(speicher)
        let ergebnis = try await view.callAsyncJavaScript("""
            const v = document.getElementById('v');
            v.dispatchEvent(new Event('play'));
            await new Promise((fertig) => {
              const pruefen = () => { if (v.muted && Math.abs(v.volume - 0.25) < 0.001) { fertig(); } };
              v.addEventListener('volumechange', pruefen);
              pruefen();
            });
            return { volume: v.volume, muted: v.muted };
            """, contentWorld: .page) as? [String: Any]
        #expect(ergebnis?["muted"] as? Bool == true)
        #expect(abs((ergebnis?["volume"] as? Double ?? 0) - 0.25) < 0.001)
    }

    @Test func aenderungDerSeiteOhneGesteBleibtUngemerkt() async throws {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("video-ton-web"))
        speicher.merken(VideoTon(lautstaerke: 0.8, stumm: false))
        let view = await ansicht(speicher)
        let gemeldet = try await view.callAsyncJavaScript("""
            const v = document.getElementById('v');
            await new Promise((fertig) => {
              v.addEventListener('volumechange', () => setTimeout(fertig, 0), { once: true });
              v.muted = true;
            });
            return window.__plingVideoTonZustand.gemeldet;
            """, contentWorld: WebScripts.videoTonWelt) as? Int
        #expect(gemeldet == 0, "Ein Feed, der sich selbst stummschaltet, ist keine Wahl des Nutzers")
        #expect(speicher.gemerkt == VideoTon(lautstaerke: 0.8, stumm: false))
    }

    @Test func autoplayBehaeltDieStummschaltungDerSeite() async throws {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("video-ton-web"))
        speicher.merken(VideoTon(lautstaerke: 0.5, stumm: false))
        let view = await ansicht(speicher)
        let ergebnis = try await view.callAsyncJavaScript("""
            const v = document.getElementById('v');
            v.muted = true;
            v.dispatchEvent(new Event('play'));
            await new Promise((fertig) => {
              const pruefen = () => { if (Math.abs(v.volume - 0.5) < 0.001) { fertig(); } };
              v.addEventListener('volumechange', pruefen);
              pruefen();
            });
            return { volume: v.volume, muted: v.muted };
            """, contentWorld: .page) as? [String: Any]
        #expect(ergebnis?["muted"] as? Bool == true, "Ein Feed-Autoplay bekommt keinen Ton, nur die Lautstärke")
        #expect(abs((ergebnis?["volume"] as? Double ?? 0) - 0.5) < 0.001)
    }

    @Test func seiteErreichtHandlerUndZustandNicht() async throws {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("video-ton-web"))
        let view = await ansicht(speicher)
        let sicht = try await view.callAsyncJavaScript("""
            const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.plingVideoTon;
            return { handler: !!h, zustand: typeof window.__plingVideoTonZustand !== 'undefined' };
            """, contentWorld: .page) as? [String: Any]
        #expect(sicht?["handler"] as? Bool == false, "Fremdframes und Seite dürfen den Ton nicht setzen")
        #expect(sicht?["zustand"] as? Bool == false)
        let eigen = try await view.callAsyncJavaScript("return typeof window.__plingVideoTonZustand !== 'undefined';",
                                                       contentWorld: WebScripts.videoTonWelt) as? Bool
        #expect(eigen == true, "Das Skript läuft in seiner eigenen Welt")
    }

    @Test func handlerMerktGueltigeMeldungUndAntwortetMitDemStand() {
        let speicher = VideoTonSpeicher(defaults: Testsuite.defaults("video-ton-handler"))
        let handler = VideoTonHandler(speicher: speicher)
        #expect(handler.antwort(auf: [String: Any]()) == nil, "Vor der ersten Wahl gibt es nichts anzuwenden")
        let antwort = handler.antwort(auf: ["volume": 0.4, "muted": true]) as? [String: Any]
        #expect(antwort?["muted"] as? Bool == true)
        #expect(speicher.gemerkt == VideoTon(lautstaerke: 0.4, stumm: true))
        _ = handler.antwort(auf: ["volume": "laut", "muted": false])
        #expect(speicher.gemerkt == VideoTon(lautstaerke: 0.4, stumm: true), "Ungültiges bleibt ohne Wirkung")
    }
}

@MainActor
final class HTMLWarter: NSObject, WKNavigationDelegate {
    private var fortsetzung: CheckedContinuation<Void, Never>?

    func lade(_ html: String, in view: WKWebView) async {
        await withCheckedContinuation { fortsetzung in
            self.fortsetzung = fortsetzung
            view.navigationDelegate = self
            view.loadHTMLString(html, baseURL: URL(string: "https://labor.invalid/"))
        }
    }

    private func fertig() {
        fortsetzung?.resume()
        fortsetzung = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { fertig() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fertig() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fertig() }
}
