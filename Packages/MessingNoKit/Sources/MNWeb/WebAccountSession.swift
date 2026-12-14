#if os(macOS)
import AppKit
import MNCore
import Observation
import WebKit

/// Runtime of one web account: an isolated WKWebView whose website data store is keyed by the account id,
/// so cookies, local storage and IndexedDB survive restarts and never mix between accounts.
@MainActor @Observable
public final class WebAccountSession: NSObject {
    public enum State: Equatable {
        case sleeping
        case loading
        case ready
        case failed(String)
    }

    public private(set) var account: Account
    public private(set) var state: State = .sleeping
    public private(set) var unreadCount = 0
    public private(set) var pageTitle = ""
    public private(set) var lastActive = Date()
    /// The page that is actually open, so the header knows whether it already shows the start page.
    public private(set) var currentURL: URL?
    /// Set when a page's WebAuthn call failed because the service is not one of the app's associated domains.
    /// The host shows the documented fallback: open the page in the system browser.
    public private(set) var browserHint: String?
    /// The page the browser fallback should open. A refusal inside a login popup must open that page, not the
    /// account's start page.
    public private(set) var browserHintURL: URL?
    /// Counts passkey messages that reached the app (before the view check). Lab evidence only.
    public private(set) var passkeyReports = 0
    /// Observed so hosts re-attach the view after `wake()`.
    public private(set) var webView: WKWebView?
    /// What the account's main page last showed about its sign-in (`WebAnmeldeRegel`). Kept while it sleeps and
    /// across starts, so a logout by the service stays visible until the person signs in again.
    public internal(set) var anmeldung: WebAnmeldeStand

    /// Called for every page notification (after the per-account toggle is applied by the caller).
    @ObservationIgnored public var onNotification: ((WebAccountSession, WebNotification) -> Void)?
    /// Called when a page opens an in-app popup (login/OAuth/calls). The host presents it in a window.
    @ObservationIgnored public var onPopup: ((WebAccountSession, WKWebView) -> Void)?
    @ObservationIgnored public var onUnreadChange: ((WebAccountSession) -> Void)?
    /// The service whose account identity this page names (`DienstKennung.quelle`), set by the host. Nil: none read.
    @ObservationIgnored public var kennungNetzwerk: String?
    /// The account identity the page named, normalised. Held in memory only; never logged or shown.
    @ObservationIgnored public private(set) var kontoKennung: String?
    /// Called when the page named a (new) account identity.
    @ObservationIgnored public var onKontoKennung: ((WebAccountSession) -> Void)?
    /// Called when the sign-in state changed, with the state before and whether the change is news: a loss of a
    /// sign-in that stood at least `WebAnmeldeRegel.meldeSchwelle`. The host posts the notice then.
    @ObservationIgnored public var onAnmeldung: ((WebAccountSession, WebAnmeldeStand, Bool) -> Void)?
    /// Since when the current sign-in is confirmed. Memory only: a sign-in known from the last run counts as old.
    @ObservationIgnored var angemeldetSeit: Date?
    /// The clock of the reporting threshold; tests replace it.
    @ObservationIgnored var uhr: () -> Date = Date.init
    @ObservationIgnored let anmeldeMerker: WebAnmeldeMerker
    /// The main page's address; a web app changes it without a new navigation (history API), so it is watched.
    @ObservationIgnored private var urlObservation: NSKeyValueObservation?

    @ObservationIgnored private var titleObservation: NSKeyValueObservation?
    /// Title watches of the login popups: Google's refusal page appears there, not in the account view.
    @ObservationIgnored private var popupTitleObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// Login/OAuth popups of this account. They share the account store and stay linked to their opener, so
    /// their host is remembered and every later navigation is checked against it.
    @ObservationIgnored private var popupViews: [(view: WKWebView, host: String?)] = []

    /// Recognises a Nextcloud behind a custom address that does not name it. The lab replaces this to answer
    /// without a server; the app's own probe only reads the public `status.php`.
    @ObservationIgnored public var nextcloudProbe: (URL) async -> Bool = { await NextcloudTalkProbe.isNextcloud(at: $0) }
    @ObservationIgnored private var probedNextcloud = false
    /// The page this session finally opened, so `reload` repeats the Talk route instead of the base address.
    @ObservationIgnored private var resolvedStart: URL?

    public init(account: Account, anmeldeMerker: WebAnmeldeMerker = .standard) {
        self.account = account
        self.anmeldeMerker = anmeldeMerker
        self.anmeldung = anmeldeMerker.stand(account.id)
    }

    /// True for a window this session opened through `window.open`, not for the account's own view.
    /// The distinction matters on close: a popup may take its window down, the account view never may.
    public func isPopup(_ view: WKWebView) -> Bool {
        popupViews.contains { $0.view === view }
    }

    /// Remembers a login popup with the host it started on. The delegate calls this when a page opens a window;
    /// the bookkeeping is what keeps `isPopup`, the navigation check and the close rules honest.
    func registerPopup(_ view: WKWebView, host: String?) {
        popupViews.append((view, host?.lowercased()))
    }

    public func update(account: Account) {
        let uaChanged = account.userAgent != self.account.userAgent || account.serviceID != self.account.serviceID
        let serviceChanged = account.serviceID != self.account.serviceID
        self.account = account
        if uaChanged { applyUserAgent() }
        if serviceChanged { Task { await applyPrivacySettings() } }
    }

    /// WhatsApp Web and others reject WebKit's bare user agent; the app presents the system's Safari string.
    public static var safariUserAgent: String { WebUserAgent.current }

    public static func dataStore(for accountID: UUID) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: accountID)
    }

    /// The store a new view gets. Tests replace it, so a woken test account leaves nothing on disk.
    @ObservationIgnored var datenspeicher: @MainActor (UUID) -> WKWebsiteDataStore = {
        WebAccountSession.dataStore(for: $0)
    }

    /// Creates the web view (if sleeping) and loads the start page.
    @discardableResult
    public func wake() -> WKWebView { wecke(start: account.startURL) }

    /// `wake()` with the page to open, so a new view can start on the resolved start page (a Talk address).
    @discardableResult
    private func wecke(start: URL?) -> WKWebView {
        lastActive = Date()
        if let webView { return webView }
        browserHint = nil
        browserHintURL = nil
        let config = WKWebViewConfiguration()
        config.websiteDataStore = datenspeicher(account.id)
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.notificationHook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.passkeyHook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(WeakScriptHandler(self), name: WebScripts.messageHandler)
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.kurztonHook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // Embedded players (an Instagram reel, a YouTube film) follow the same remembered sound as native videos.
        config.userContentController.addUserScript(
            WKUserScript(source: WebScripts.videoTonHook, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                         in: WebScripts.videoTonWelt))
        config.userContentController.addScriptMessageHandler(VideoTonHandler(), contentWorld: WebScripts.videoTonWelt,
                                                             name: WebScripts.videoTonHandler)
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = WebUserAgent.resolved(accountOverride: account.userAgent,
                                                     serviceDefault: account.service?.userAgentOverride)
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = self
        view.uiDelegate = self
        view.setAccessibilityLabel(account.displayName)
        titleObservation = view.observe(\.title, options: [.new]) { [weak self] view, _ in
            let title = view.title ?? ""
            Task { @MainActor in self?.titleChanged(title) }
        }
        urlObservation = view.observe(\.url, options: [.new]) { [weak self] view, _ in
            let url = view.url
            Task { @MainActor in
                guard let self, self.webView === view else { return }
                self.pruefeAnmeldung(url)
            }
        }
        webView = view
        guard let url = start else {
            state = .failed("Für dieses Konto fehlt die Adresse.")
            return view
        }
        state = .loading
        let serviceID = account.serviceID
        // The first page must not load before the lists are attached, or its ads would slip through once. The
        // Nextcloud probe runs after that, so a detected Talk page also loads with the lists in place.
        Task { [weak self, weak view] in
            guard let view else { return }
            await WebAdBlocker.attach(to: view.configuration.userContentController, serviceID: serviceID)
            guard let self, self.webView === view else { return }
            self.loadStart(url, in: view)
        }
        return view
    }

    /// Opens the start page. A custom address that says nothing about its product asks `status.php` first, so an
    /// existing Nextcloud account lands in Talk; every other account loads straight away.
    private func loadStart(_ url: URL, in view: WKWebView) {
        resolvedStart = url
        guard account.serviceID == "custom", !probedNextcloud,
              !NextcloudTalk.looksLikeNextcloud(url) else {
            view.load(URLRequest(url: url))
            return
        }
        probedNextcloud = true
        let probe = nextcloudProbe
        Task { @MainActor [weak self] in
            let isNextcloud = await probe(url)
            guard let self, self.webView === view else { return }
            let target = isNextcloud ? (NextcloudTalk.talkURL(for: url) ?? url) : url
            self.resolvedStart = target
            view.load(URLRequest(url: target))
        }
    }

    /// Releases the web view and its web content process. The data store (login) stays on disk.
    public func sleep() {
        titleObservation = nil
        urlObservation = nil
        ausstehendeAnmeldung = nil // a sleeping page confirms nothing
        closePopups()
        browserHint = nil
        browserHintURL = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: WebScripts.messageHandler)
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        currentURL = nil
        state = .sleeping
    }

    /// Closes every login popup of this account. Called when the account sleeps or is removed, so a stale
    /// login window never outlives its opener.
    public func closePopups() {
        for popup in popupViews { close(popup.view) }
        popupViews.removeAll()
    }

    /// Closes one popup. Also called when the host's window is closed by the person, so the list cannot keep
    /// a dead view (and `isPopup` cannot answer true for it later).
    public func close(_ popup: WKWebView) {
        popupViews.removeAll { $0.view === popup }
        popupTitleObservations[ObjectIdentifier(popup)] = nil
        popup.stopLoading()
        popup.uiDelegate = nil
        popup.navigationDelegate = nil
        popup.window?.close()
    }

    /// "Neu laden". A second press within `neuAnsichtFenster` replaces the view on the same address: a view whose
    /// painting broke stays white through `reload()`, only a new view shows the page again (#74, #75). A single press
    /// keeps the view, its `sessionStorage` and history.
    public func reload() {
        browserHint = nil
        browserHintURL = nil
        guard let webView else { wake(); return }
        let jetzt = uhr()
        defer { letztesNeuladen = jetzt }
        if let vorher = letztesNeuladen, jetzt.timeIntervalSince(vorher) < Self.neuAnsichtFenster {
            let ziel = webView.url ?? startURL
            sleep()
            wecke(start: ziel)
            return
        }
        state = .loading
        if webView.url == nil, let url = resolvedStart ?? account.startURL { webView.load(URLRequest(url: url)) } else { webView.reload() }
    }

    static let neuAnsichtFenster: TimeInterval = 10
    @ObservationIgnored private var letztesNeuladen: Date?

    public func markActive() { lastActive = Date() }

    /// "Neu anmelden": opens the service's start page, which without session leads to its sign-in. Wakes a sleeping
    /// account; signs nothing out and touches no stored data. An awake account starts on a new view: a view whose
    /// painting broke stayed white through `load` and `reload` although the page was there, and only a new view
    /// showed it again (issue #74). The data store, and with it the sign-in, is the same.
    public func neuAnmelden() {
        lastActive = Date()
        browserHint = nil
        browserHintURL = nil
        guard webView != nil else { wake(); return }
        guard let url = startURL else { return }
        sleep()
        wecke(start: url)
    }

    /// How long an address must stay before its state counts. Web apps first open their app address and only then
    /// send a page without session to the sign-in by script; counting that first address flipped the state to
    /// signed in and back on every wake, with a notice each time (review of #73). The other way round, a signed-in
    /// page may pass the sign-in host on its way back to the app; counting that address reported a logout that
    /// never happened (issue #74).
    @ObservationIgnored public var anmeldeBestaetigung: Duration = .seconds(5)
    /// The state the address showed and waits for confirmation, with the number of the check it came from.
    @ObservationIgnored var ausstehendeAnmeldung: (nummer: Int, stand: WebAnmeldeStand)?
    @ObservationIgnored var anmeldePruefungen = 0
    /// True while the main page still loads; replaceable in tests. A view without page loads nothing.
    @ObservationIgnored var seiteLaedt: (() -> Bool)?
    /// The page went on from a waiting sign-in page to another own page. If it is still there when the wait ends,
    /// the sign-in page was a pass (the silent sign-in of a service without app address), not a logout.
    @ObservationIgnored var anmeldeseiteVerlassen = false

    /// The page the home button opens: the account's own address, or the catalog address, after the Nextcloud
    /// probe has resolved Talk. Never a second, hard-wired URL.
    public var startURL: URL? { resolvedStart ?? account.startURL }

    /// True when the view already shows the start page, so the home button can be disabled.
    public var isAtStartPage: Bool { WebStartPage.isAtStart(current: currentURL, start: startURL) }

    /// Loads the service's start page. Wakes a sleeping account, which opens the same page through `wake()`.
    public func goHome() {
        lastActive = Date()
        guard let webView else { wake(); return }
        guard let url = startURL, !isAtStartPage else { return }
        state = .loading
        webView.load(URLRequest(url: url))
    }

    /// Re-reads the user agent after the account or its service changed.
    private func applyUserAgent() {
        webView?.customUserAgent = WebUserAgent.resolved(accountOverride: account.userAgent,
                                                         serviceDefault: account.service?.userAgentOverride)
    }

    /// Attaches or removes the ad lists and reloads, so a changed switch reaches the loaded page.
    public func applyPrivacySettings() async {
        guard let webView else { return }
        await WebAdBlocker.attach(to: webView.configuration.userContentController, serviceID: account.serviceID)
        if webView.url != nil { webView.reload() }
    }

    public func dismissBrowserHint() {
        browserHint = nil
        browserHintURL = nil
    }

    /// Applies a passkey outcome to the note. `nil` means the last request succeeded and clears the note.
    /// A passkey note always points at the account's own page, so an older provider URL must not survive:
    /// otherwise "Im Browser öffnen" would open Google after a passkey failure.
    func notePasskey(_ errorName: String?) {
        browserHint = PasskeyReport(outcome: errorName.map { .failed($0) } ?? .succeeded).hint
        browserHintURL = nil
    }

    /// Opens a page in the system browser. The default is the app's only way out; tests replace it to record.
    @ObservationIgnored public var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// The documented fallback for passkeys and for providers that refuse embedded web views: the page runs in
    /// the system browser, where the platform authenticator is available. The resulting session belongs to the
    /// browser, not to this account's store — the app says so instead of pretending otherwise.
    public func openCurrentPageInBrowser() {
        let url = browserHintURL ?? webView?.url ?? account.startURL
        guard WebPolicy.canOpenExternally(url), let url else { return }
        openExternally(url)
    }

    /// True if the account should be put to sleep now according to its setting.
    public func shouldSleep(now: Date = Date(), isSelected: Bool) -> Bool {
        guard !isSelected, webView != nil, let minutes = account.sleepAfterMinutes else { return false }
        return now.timeIntervalSince(lastActive) >= Double(minutes) * 60
    }

    /// Lab only: an invented unread counter for the rail pictures. Never called by the app.
    public func labSetzeUngelesen(_ anzahl: Int) { unreadCount = anzahl }

    // MARK: Account identity

    /// Reads the page's own account identity, nothing else: one cookie or one `localStorage` value the service keeps
    /// for the signed-in account (`DienstKennung`). Runs in the app's own script world, so the page cannot answer
    /// for it; no chat, contact or other page content is read.
    public func leseKontoKennung() {
        guard let netzwerk = kennungNetzwerk, let quelle = DienstKennung.quelle(netzwerk: netzwerk) else { return }
        let id = account.id
        let view = webView
        Task { [weak self] in
            let gelesen = await Self.leseKennung(quelle, netzwerk: netzwerk, accountID: id, webView: view)
            guard let self, let kennung = gelesen, kennung != self.kontoKennung else { return }
            self.kontoKennung = kennung
            self.onKontoKennung?(self)
        }
    }

    /// The normalised identity at `quelle`. A cookie is read from the account's own store (its domain is the
    /// service's) and needs no page; a `localStorage` value needs the loaded page and counts only on one of the
    /// service's exact hosts (review R2-2).
    public static func leseKennung(_ quelle: DienstKennung.Quelle, netzwerk: String, accountID: UUID,
                                   webView: WKWebView?) async -> String? {
        switch quelle {
        case .cookie(let name, let domains):
            let cookies = await dataStore(for: accountID).httpCookieStore.allCookies()
            let wert = cookies.first { cookie in
                cookie.name == name && domains.contains { domain in
                    let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    return host == domain || host.hasSuffix("." + domain)
                }
            }?.value
            return DienstKennung.ausWeb(netzwerk: netzwerk, wert: wert)
        case .localStorage(let schluessel):
            guard let webView, DienstKennung.gehoertZumDienst(netzwerk: netzwerk, host: webView.url?.host) else { return nil }
            // Main frame only. The host comes back from the same run, so a page that navigated meanwhile is not read
            // as the service's page.
            let skript = "return [window.location.host, window.localStorage.getItem(schluessel)];"
            let antwort = try? await webView.callAsyncJavaScript(skript, arguments: ["schluessel": schluessel],
                                                                 in: nil, contentWorld: .defaultClient)
            guard let paar = antwort as? [Any], paar.count == 2 else { return nil }
            return DienstKennung.ausWeb(netzwerk: netzwerk, wert: paar[1] as? String, host: paar[0] as? String)
        }
    }

    private func titleChanged(_ title: String) {
        pageTitle = title
        // A sign-in by QR code changes no address, only the page: until the identity is known, each new title asks.
        if kontoKennung == nil { leseKontoKennung() }
        noteProviderRefusal(at: webView?.url, title: title)
        if let count = UnreadParser.count(fromTitle: title), count != unreadCount {
            unreadCount = count
            onUnreadChange?(self)
        }
    }

    /// Google's OAuth policy forbids embedded web views; its page then shows an error instead of the login. The
    /// app cannot repair that, so it names the way the platform leaves: the system browser. The title is the only
    /// signal the app reads — the page content stays untouched. The login runs in a popup, so that page is checked
    /// too, and the note remembers it: "Im Browser öffnen" must lead to Google, not to the service's start page.
    func noteProviderRefusal(at url: URL?, title: String) {
        guard let hint = WebPolicy.googleRefusalHint(host: url?.host, title: title) else { return }
        browserHint = hint
        browserHintURL = url
    }

    fileprivate func received(_ message: WKScriptMessage) {
        handle(message.body, isMainFrame: message.frameInfo.isMainFrame, from: message.webView)
    }

    /// The one path for page messages: a passkey report for the account's own page, everything else a
    /// notification. Separate from `WKScriptMessage` so the branches can be exercised without WebKit.
    func handle(_ body: Any, isMainFrame: Bool, from view: WKWebView?) {
        if let dict = body as? [String: Any], dict["kind"] as? String == "passkey" { passkeyReports += 1 }
        if let report = PasskeyReport(message: body, isMainFrame: isMainFrame), view === webView {
            // Only the account's own page may report this: a popup on a provider domain must not raise the note.
            switch report.outcome {
            case .succeeded: notePasskey(nil)
            case .failed(let name): notePasskey(name)
            }
            return
        }
        // Only the service's own page may raise notifications, not embedded third-party frames (ads, widgets).
        guard isMainFrame, let notification = WebNotification(message: body) else { return }
        onNotification?(self, notification)
    }
}

extension WebAccountSession: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // The account view owns the header state; a popup's page must not change it.
        guard webView === self.webView else { return }
        currentURL = webView.url
        pruefeAnmeldung(webView.url)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return } // a popup's page is not the account's state
        currentURL = webView.url
        state = .ready
        pruefeAnmeldung(webView.url)
        leseKontoKennung()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        fail(error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        fail(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit killed the content process (memory pressure or crash): reload instead of showing a blank page.
        webView.reload()
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    /// A popup keeps the opener link and the account's cookies, so it may only navigate where the login belongs.
    /// Anything else goes to the system browser and the popup closes — otherwise any redirect could read the
    /// service session and steer the opener page.
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(popupPolicy(navigationAction.request.url,
                                    targetIsMainFrame: navigationAction.targetFrame?.isMainFrame,
                                    in: webView))
    }

    /// A popup's main-frame navigation to a foreign destination leaves the app and closes the popup. Separated
    /// from the delegate so the action and the close can be exercised without a real `WKNavigationAction`.
    func popupPolicy(_ url: URL?, targetIsMainFrame: Bool?, in webView: WKWebView) -> WKNavigationActionPolicy {
        guard isPopup(webView) else { return .allow }
        let popupHost = popupViews.first { $0.view === webView }?.host
        let decision = WebPolicy.popupNavigation(url, service: account.service, accountHost: account.startURL?.host,
                                                 popupHost: popupHost, targetIsMainFrame: targetIsMainFrame)
        guard decision == .leaveToBrowser else { return .allow }
        // Only a browser may open these; `file:` would start a local app, `blob:`/`data:` are page-internal.
        if WebPolicy.canOpenExternally(url), let url { openExternally(url) }
        close(webView)
        return .cancel
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = DownloadSaver.shared
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = DownloadSaver.shared
    }

    private func fail(_ error: Error) {
        let nsError = error as NSError
        // Cancelled navigations (redirects, user clicks) are not failures.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return } // frame load interrupted (download)
        state = .failed(nsError.localizedDescription)
    }
}

extension WebAccountSession: WKUIDelegate {
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let trigger: PopupTrigger = navigationAction.navigationType == .linkActivated ? .userLink : .script
        let route = WebPolicy.route(for: navigationAction.request.url, service: account.service,
                                    accountHost: account.startURL?.host, trigger: trigger)
        switch route {
        case .externalBrowser:
            // Only what a browser may open; `file:` would start a local app from a page's redirect.
            if WebPolicy.canOpenExternally(navigationAction.request.url),
               let url = navigationAction.request.url { openExternally(url) }
            return nil
        case .sameView:
            webView.load(navigationAction.request)
            return nil
        case .inAppPopup:
            // The configuration WebKit hands over shares the account's content controller, so the ad lists
            // attached to the account also apply here, and it is wired to the opener: same process pool, same
            // data store, working `window.opener`. It must be used unchanged — a copy would cut the OAuth callback.
            let width = windowFeatures.width?.doubleValue ?? 520
            let height = windowFeatures.height?.doubleValue ?? 680
            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: max(360, width), height: max(420, height)),
                                  configuration: configuration)
            popup.customUserAgent = WebUserAgent.resolved(accountOverride: account.userAgent,
                                                          serviceDefault: account.service?.userAgentOverride)
            popup.allowsBackForwardNavigationGestures = true
            popup.uiDelegate = self
            popup.navigationDelegate = self
            popup.setAccessibilityLabel(account.displayName)
            registerPopup(popup, host: navigationAction.request.url?.host)
            popupTitleObservations[ObjectIdentifier(popup)] = popup.observe(\.title, options: [.new]) { [weak self, weak popup] view, _ in
                let title = view.title ?? ""
                Task { @MainActor in self?.noteProviderRefusal(at: popup?.url, title: title) }
            }
            onPopup?(self, popup)
            return popup
        }
    }

    public func webViewDidClose(_ webView: WKWebView) {
        // A page may close its own popup. The account's view is embedded in the app window, so a page calling
        // `window.close()` there must never take the app window down.
        guard isPopup(webView) else { return }
        close(webView)
    }

    public func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .prompt // macOS asks the user once per app via the camera/microphone usage descriptions
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert()
        alert.messageText = account.displayName
        alert.informativeText = message
        alert.runModal()
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = account.displayName
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Abbrechen")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Avoids the retain cycle WKUserContentController creates with its message handlers.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var session: WebAccountSession?
    init(_ session: WebAccountSession) { self.session = session }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { session?.received(message) }
    }
}

/// Answers a page's video players with the remembered sound and stores a change the user made there. Holds no
/// session: the value belongs to the device, not to one account.
@MainActor
final class VideoTonHandler: NSObject, WKScriptMessageHandlerWithReply {
    private let speicher: VideoTonSpeicher

    init(speicher: VideoTonSpeicher = VideoTonSpeicher()) {
        self.speicher = speicher
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        (antwort(auf: message.body), nil)
    }

    /// A report with valid values is stored first; every message is answered with what is remembered now.
    func antwort(auf body: Any) -> Any? {
        if let ton = VideoTon(seite: body) { speicher.merken(ton) }
        return speicher.gemerkt?.fuerSeite
    }
}

/// Saves downloads to ~/Downloads without overwriting existing files.
final class DownloadSaver: NSObject, WKDownloadDelegate {
    static let shared = DownloadSaver()

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var target = downloads.appendingPathComponent(suggestedFilename)
        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = downloads.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {}
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {}
}
#endif
