import Foundation
import Network
import Testing
import WebKit
import MNTestSupport
@testable import MNWeb

/// A loopback web server with invented content: the lab page, one content image and one "advertisement" image.
/// Everything stays on this machine; nothing is fetched from the internet.
final class LabHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let userAgent: String?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "messingno.weblabor")
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var page = ""
    private(set) var port: UInt16 = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let assigned = listener.port else {
            listener.cancel()
            throw LabError.serverDidNotStart
        }
        port = assigned.rawValue
    }

    enum LabError: Error { case serverDidNotStart }

    func serve(page html: String) {
        lock.withLock { page = html }
    }

    var requests: [Request] { lock.withLock { recorded } }

    func requestedPaths() -> [String] { requests.map(\.path) }

    func userAgents() -> [String] { requests.compactMap(\.userAgent) }

    func stop() { listener.cancel() }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else { connection.cancel(); return }
            let text = String(decoding: data, as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            let path = lines.first?.components(separatedBy: " ").dropFirst().first ?? "/"
            let agent = lines.first { $0.lowercased().hasPrefix("user-agent:") }
                .map { $0.dropFirst("user-agent:".count).trimmingCharacters(in: .whitespaces) }
            self.lock.withLock { self.recorded.append(Request(path: path, userAgent: agent)) }
            let (status, type, body) = self.response(for: path, html: self.lock.withLock { self.page })
            let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func response(for path: String, html: String) -> (String, String, Data) {
        switch path {
        case "/": ("200 OK", "text/html; charset=utf-8", Data(html.utf8))
        case "/anmeldung": ("200 OK", "text/html; charset=utf-8", Data("<p id=anmeldung>Anmeldung</p>".utf8))
        case "/inhalt/bild.png", "/werbung/banner.png":
            ("200 OK", "image/png", LabHTTPServer.image)
        default: ("404 Not Found", "text/plain", Data("not found".utf8))
        }
    }

    /// A one-pixel PNG; the content does not matter, only whether the request reaches the server.
    static let image = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
}

@MainActor
private final class PageWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func load(_ url: URL, in view: WKWebView) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            view.navigationDelegate = self
            view.load(URLRequest(url: url))
        }
    }

    private func finish() {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
}

@MainActor @Suite(.serialized) struct WebAdBlockLabTests {
    static let page = """
    <!doctype html>
    <html><head><meta charset="utf-8"><title>Pling-Labor</title></head>
    <body>
      <p id="text">Erfundene Seite mit erfundener Werbung.</p>
      <img id="inhalt" src="/inhalt/bild.png" alt="Inhalt">
      <img id="werbung" src="/werbung/banner.png" alt="Werbung">
      <iframe id="anmeldung" src="/anmeldung"></iframe>
      <script>
        window.__lab = { inhalt: false, werbung: false, anmeldung: false, fertig: false };
        const merken = (id, key) => {
          const element = document.getElementById(id);
          element.addEventListener('load', () => { window.__lab[key] = true; pruefen(); });
          element.addEventListener('error', () => { window.__lab[key] = false; pruefen(); });
        };
        merken('inhalt', 'inhalt');
        merken('werbung', 'werbung');
        merken('anmeldung', 'anmeldung');
        const pruefen = () => { window.__lab.fertig = true; };
        setTimeout(pruefen, 1500);
      </script>
    </body></html>
    """

    private func settings(enabled: Bool) -> WebAdBlockSettings {
        let defaults = Testsuite.defaults("weblabor")
        let settings = WebAdBlockSettings(defaults: defaults)
        settings.globalEnabled = enabled
        return settings
    }

    /// Runs a real WKWebView against the local page and returns what loaded, what the server saw and the UA.
    private func run(enabled: Bool) async throws -> (lab: [String: Bool], paths: [String], agents: [String]) {
        let server = try LabHTTPServer()
        defer { server.stop() }
        server.serve(page: Self.page)
        let port = server.port
        let rule: [String: Any] = [
            "trigger": ["url-filter": "^http://127\\.0\\.0\\.1:\(port)/werbung/",
                        "resource-type": ["image", "style-sheet", "script", "font", "media", "raw", "svg-document"]],
            "action": ["type": "block"],
        ]
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let adSettings = settings(enabled: enabled)
        await WebAdBlocker.attach(to: configuration.userContentController, serviceID: "custom",
                                   settings: adSettings, extraRules: [rule])
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        view.customUserAgent = WebUserAgent.current
        let waiter = PageWaiter()
        await waiter.load(URL(string: "http://127.0.0.1:\(port)/")!, in: view)
        let result = try await view.callAsyncJavaScript("""
            return await new Promise((resolve) => {
              const ende = Date.now() + 4000;
              const warten = () => {
                if (window.__lab && window.__lab.fertig) { resolve(window.__lab); return; }
                if (Date.now() > ende) { resolve(window.__lab || {}); return; }
                setTimeout(warten, 50);
              };
              warten();
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        // Give a blocked or allowed image the moment it needs before the server log is read.
        try? await Task.sleep(for: .milliseconds(300))
        let lab = result as? [String: Bool] ?? [:]
        return (lab, server.requestedPaths(), server.userAgents())
    }

    /// A lab page that points at a configurable ad host.
    static func labPage(ad: String) -> String {
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>Pling-Labor</title></head>
        <body>
          <p id="text">Erfundene Seite mit erfundener Werbung.</p>
          <img id="inhalt" src="/inhalt/bild.png" alt="Inhalt">
          <img id="werbung" src="\(ad)" alt="Werbung">
          <script>
            window.__lab = { inhalt: false, werbung: false, anmeldung: false, fertig: false };
            const merken = (id, key) => {
              const element = document.getElementById(id);
              if (!element) return;
              element.addEventListener('load', () => { window.__lab[key] = true; pruefen(); });
              element.addEventListener('error', () => { window.__lab[key] = false; pruefen(); });
            };
            merken('inhalt', 'inhalt');
            merken('werbung', 'werbung');
            merken('anmeldung', 'anmeldung');
            const pruefen = () => { window.__lab.fertig = true; };
            setTimeout(pruefen, 1500);
          </script>
        </body></html>
        """
    }

    /// Runs one page with the given rules and exceptions and reports whether the lists were applied.
    private func run(page: (UInt16) -> String, extraRules: [[String: Any]],
                     exceptions: [String] = [], enabled: Bool = true)
        async throws -> (applied: Bool, lab: [String: Bool], paths: [String]) {
        let server = try LabHTTPServer()
        defer { server.stop() }
        let port = server.port
        server.serve(page: page(port))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let adSettings = settings(enabled: enabled)
        if !exceptions.isEmpty { adSettings.setExceptions(exceptions, forService: "custom") }
        let applied = await WebAdBlocker.attach(to: configuration.userContentController, serviceID: "custom",
                                                settings: adSettings, extraRules: extraRules)
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        view.customUserAgent = WebUserAgent.current
        let waiter = PageWaiter()
        await waiter.load(URL(string: "http://127.0.0.1:\(port)/")!, in: view)
        let result = try await view.callAsyncJavaScript("""
            return await new Promise((resolve) => {
              const ende = Date.now() + 4000;
              const warten = () => {
                if (window.__lab && window.__lab.fertig) { resolve(window.__lab); return; }
                if (Date.now() > ende) { resolve(window.__lab || {}); return; }
                setTimeout(warten, 50);
              };
              warten();
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(400))
        return (applied, result as? [String: Bool] ?? [:], server.requestedPaths())
    }

    @Test(.timeLimit(.minutes(2)))
    func adIsBlockedAndContentLoads() async throws {
        await WebUserAgent.prepare()
        let run = try await run(enabled: true)
        #expect(run.lab["inhalt"] == true, "Das Inhaltsbild muss laden")
        #expect(run.lab["werbung"] == false, "Die erfundene Werbung darf nicht laden")
        #expect(run.paths.contains("/inhalt/bild.png"))
        #expect(!run.paths.contains("/werbung/banner.png"), "Der Werbeabruf darf den Server nie erreichen")
        #expect(run.lab["anmeldung"] == true, "Die Anmeldeseite im Rahmen bleibt erreichbar")
        #expect(run.agents.contains(WebUserAgent.current), "Der Server muss den System-User-Agent sehen")
        #expect(run.agents.allSatisfy { $0.contains("Version/") && $0.contains("Safari/") })
    }

    @Test(.timeLimit(.minutes(2)))
    func switchOffLetsTheSameAdThrough() async throws {
        await WebUserAgent.prepare()
        let run = try await run(enabled: false)
        #expect(run.lab["inhalt"] == true)
        #expect(run.lab["werbung"] == true, "Ohne Schalter muss dieselbe Werbung laden")
        #expect(run.paths.contains("/werbung/banner.png"))
    }

    /// The production rule (same `hostRule` the app compiles) blocks a real third-party request from
    /// another loopback host. This is the case the first lab missed: its frame came from the page's own host.
    @Test(.timeLimit(.minutes(2)))
    func productionRuleBlocksATrueThirdPartyAd() async throws {
        await WebUserAgent.prepare()
        let out = try await run(page: { port in Self.labPage(ad: "http://localhost:\(port)/werbung/banner.png") },
                                extraRules: [WebAdBlocker.hostRule(host: "localhost")])
        #expect(out.applied, "Die Produktionsregel muss von WebKit angenommen werden")
        #expect(out.lab["inhalt"] == true)
        #expect(out.lab["werbung"] == false, "Die Werbung vom zweiten Host darf nicht laden")
        #expect(!out.paths.contains("/werbung/banner.png"), "Der Werbeabruf darf den Server nie erreichen")
    }

    /// Baseline for the test above: without the rule the very same cross-host ad loads, so the block is
    /// proven by the rule and not by a broken URL.
    @Test(.timeLimit(.minutes(2)))
    func withoutTheRuleTheSameCrossHostAdLoads() async throws {
        await WebUserAgent.prepare()
        let out = try await run(page: { port in Self.labPage(ad: "http://localhost:\(port)/werbung/banner.png") },
                                extraRules: [])
        #expect(out.applied)
        #expect(out.lab["werbung"] == true, "Ohne Regel muss die Werbung laden; sonst wäre der Block nicht belegt")
        #expect(out.paths.contains("/werbung/banner.png"))
    }

    /// The login protection as it is built: a page on an exempted domain keeps its resources even though a
    /// production rule matches them, because `ignore-previous-rules` applies to the document domain. WebKit
    /// measures `third-party` against the top-level document, so the resource lives on the second host.
    @Test(.timeLimit(.minutes(2)))
    func protectedLoginPageKeepsItsResources() async throws {
        await WebUserAgent.prepare()
        let out = try await run(
            page: { port in Self.labPage(ad: "http://localhost:\(port)/werbung/banner.png") },
            extraRules: [WebAdBlocker.hostRule(host: "localhost")],
            exceptions: ["127.0.0.1"])
        #expect(out.applied, "Regel und Ausnahme müssen von WebKit angenommen werden")
        #expect(out.paths.contains("/werbung/banner.png"), "Die Ausnahme muss die Ressource der Anmeldeseite freigeben")
    }

    /// The same setup without the exemption stays red: the login page's resource never reaches the server.
    /// This shows the test above really needs the protection, not just a rule that never matches.
    @Test(.timeLimit(.minutes(2)))
    func withoutTheExemptionTheLoginPageResourceIsBlocked() async throws {
        await WebUserAgent.prepare()
        let out = try await run(
            page: { port in Self.labPage(ad: "http://localhost:\(port)/werbung/banner.png") },
            extraRules: [WebAdBlocker.hostRule(host: "localhost")],
            exceptions: [])
        #expect(out.applied)
        #expect(!out.paths.contains("/werbung/banner.png"), "Ohne Ausnahme muss die Ressource geblockt sein")
    }

    /// Two overlapping calls: the older one is held in compilation while the newer one switches the
    /// blocker off. The page must end up unblocked; before the generation counter the older call could
    /// finish last and re-attach its lists.
    @Test(.timeLimit(.minutes(3)))
    func overlappingAttachKeepsTheNewestCall() async throws {
        await WebUserAgent.prepare()
        let server = try LabHTTPServer()
        defer { server.stop() }
        let port = server.port
        let marker = UUID().uuidString
        server.serve(page: Self.labPage(ad: "/werbung/banner.png?i=\(marker)"))
        let rule: [String: Any] = [
            "trigger": ["url-filter": "werbung/banner\\.png\\?i=\(marker)"],
            "action": ["type": "block"],
        ]
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let enabled = settings(enabled: true)
        let disabled = settings(enabled: false)
        WebAdBlocker.clearCache()
        WebAdBlocker.labCompileDelay = .milliseconds(900)
        let gestartet = AttachMarke()
        WebAdBlocker.labAttachStarted = { gestartet.setzen() }
        defer {
            WebAdBlocker.labCompileDelay = nil
            WebAdBlocker.labAttachStarted = nil
        }
        let older = Task {
            await WebAdBlocker.attach(to: configuration.userContentController, serviceID: "custom",
                                      settings: enabled, extraRules: [rule])
        }
        // Wait until the older call has really started; the newer call must then take over.
        let ende = ContinuousClock.now + .seconds(10)
        while !gestartet.gesetzt, ContinuousClock.now < ende {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let newest = await WebAdBlocker.attach(to: configuration.userContentController, serviceID: "custom",
                                               settings: disabled, extraRules: [rule])
        let oldResult = await older.value
        #expect(newest)
        #expect(oldResult)
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        let waiter = PageWaiter()
        await waiter.load(URL(string: "http://127.0.0.1:\(port)/")!, in: view)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(server.requestedPaths().contains("/werbung/banner.png?i=\(marker)"),
                "Der neuere Aufruf (aus) muss gewinnen; die alten Listen dürfen nicht nachträglich greifen")
    }

    /// Compiling with changed exceptions leaves a new identifier; the previous lists must not pile up in
    /// the store. Other prefixes and lists still used by another controller stay untouched.
    @Test(.timeLimit(.minutes(2)))
    func staleRuleListsAreRemoved() async throws {
        let controller = WKUserContentController()
        let adSettings = settings(enabled: true)
        adSettings.setExceptions(["erste-firma.example"], forService: "custom")
        WebAdBlocker.clearCache()
        let first = await WebAdBlocker.attach(to: controller, serviceID: "custom", settings: adSettings)
        #expect(first)
        let firstIDs = WebAdBlocker.applied[ObjectIdentifier(controller)]?.ids ?? []
        #expect(!firstIDs.isEmpty)
        adSettings.setExceptions(["zweite-firma.example"], forService: "custom")
        let second = await WebAdBlocker.attach(to: controller, serviceID: "custom", settings: adSettings)
        #expect(second)
        let secondIDs = WebAdBlocker.applied[ObjectIdentifier(controller)]?.ids ?? []
        #expect(!secondIDs.isEmpty)
        #expect(firstIDs.isDisjoint(with: secondIDs))
        let stored = (try? await WebAdBlocker.store.availableIdentifiers()) ?? []
        for identifier in firstIDs where !secondIDs.contains(identifier) {
            #expect(!stored.contains(identifier), "Alte Regelliste \(identifier) muss aus dem Store entfernt sein")
        }
        for identifier in secondIDs {
            #expect(stored.contains(identifier), "Aktuelle Regelliste \(identifier) muss im Store liegen")
        }
    }
}


/// Set when `attach` starts, so the two overlapping calls get a fixed order without a wall clock.
private final class AttachMarke: @unchecked Sendable {
    private let lock = NSLock()
    private var wert = false

    func setzen() { lock.withLock { wert = true } }
    var gesetzt: Bool { lock.withLock { wert } }
}
