import Foundation
import MNCore
import Testing
import WebKit
@testable import MNWeb

@Suite struct WebPolicyTests {
    let teams = ServiceCatalog.service(id: "teams")
    let mattermost = ServiceCatalog.service(id: "mattermost")

    @Test func loginPopupsStayInApp() {
        #expect(WebPolicy.route(for: URL(string: "https://login.microsoftonline.com/common/oauth2"), service: teams, accountHost: nil) == .inAppPopup)
        #expect(WebPolicy.route(for: URL(string: "https://accounts.google.com/o/oauth2/v2/auth"), service: teams, accountHost: nil) == .inAppPopup)
        #expect(WebPolicy.route(for: URL(string: "https://appleid.apple.com/auth/authorize"), service: teams, accountHost: nil) == .inAppPopup)
        #expect(WebPolicy.route(for: nil, service: teams, accountHost: nil) == .inAppPopup)
    }

    /// A login popup that a page opens on its own host (`window.open('/auth/callback')`) must keep its opener.
    /// Loading it in the account view — the old rule — cut `window.opener`, so the result never reached the page.
    @Test func scriptPopupOnOwnHostKeepsOpener() {
        #expect(WebPolicy.route(for: URL(string: "https://teams.cloud.microsoft/auth/start"), service: teams,
                                accountHost: nil, trigger: .script) == .inAppPopup)
        #expect(WebPolicy.route(for: URL(string: "https://chat.example.org/auth/callback"), service: mattermost,
                                accountHost: "chat.example.org", trigger: .script) == .inAppPopup)
    }

    @Test func clickedSameServiceLinksStay() {
        #expect(WebPolicy.route(for: URL(string: "https://teams.cloud.microsoft/v2/"), service: teams,
                                accountHost: nil, trigger: .userLink) == .sameView)
        #expect(WebPolicy.route(for: URL(string: "https://chat.orgacard.de/x"), service: mattermost,
                                accountHost: "chat.orgacard.de", trigger: .userLink) == .sameView)
    }

    @Test func foreignLinksOpenInBrowser() {
        #expect(WebPolicy.route(for: URL(string: "https://example.org/article"), service: teams, accountHost: nil) == .externalBrowser)
        #expect(WebPolicy.route(for: URL(string: "mailto:a@b.de"), service: teams, accountHost: nil) == .externalBrowser)
        #expect(WebPolicy.route(for: URL(string: "https://example.org/article"), service: teams,
                                accountHost: nil, trigger: .userLink) == .externalBrowser)
    }
}

@Suite struct WebNotificationTests {
    @Test func parsesHookMessages() {
        let n = WebNotification(message: ["kind": "notification", "title": " Anna ", "body": "Hallo", "tag": "t1"])
        #expect(n == WebNotification(title: "Anna", body: "Hallo", tag: "t1"))
    }

    @Test func rejectsOtherMessages() {
        #expect(WebNotification(message: ["kind": "hookInstalled"]) == nil)
        #expect(WebNotification(message: ["kind": "notification", "title": "  "]) == nil)
        #expect(WebNotification(message: "garbage") == nil)
    }

    @Test func truncatesLongContent() {
        let n = WebNotification(message: ["kind": "notification", "title": String(repeating: "a", count: 500), "body": String(repeating: "b", count: 5000)])
        #expect(n?.title.count == 200)
        #expect(n?.body.count == 1000)
    }
}

@Suite struct PopupNavigationTests {
    let teams = ServiceCatalog.service(id: "teams")

    @Test func ownAndProviderHostsStay() {
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://teams.cloud.microsoft/auth/callback"), service: teams,
                                                accountHost: nil, popupHost: "teams.cloud.microsoft"))
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://accounts.google.com/o/oauth2/v2/auth"), service: teams,
                                                accountHost: nil, popupHost: nil))
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://appleid.apple.com/auth/authorize"), service: teams,
                                                accountHost: nil, popupHost: nil))
    }

    @Test func providerMayWalkItsOwnDomain() {
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://myaccount.google.com/"), service: teams,
                                                accountHost: nil, popupHost: "accounts.google.com"))
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://idmsa.apple.com/auth"), service: teams,
                                                accountHost: nil, popupHost: "appleid.apple.com"))
    }

    /// The popup carries `window.opener` and the account's cookies: a foreign redirect must leave the app.
    @Test func foreignRedirectLeavesThePopup() {
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://evil.example/steal"), service: teams,
                                                 accountHost: nil, popupHost: "accounts.google.com"))
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://example.org/"), service: teams,
                                                 accountHost: nil, popupHost: nil))
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "mailto:a@b.de"), service: teams,
                                                 accountHost: nil, popupHost: "accounts.google.com"))
    }

    /// A captcha or SSO widget in an iframe is not the popup's page: it gets neither opener nor window.
    @Test func subframesAreNeverAForeignDestination() {
        let evil = URL(string: "https://challenges.cloudflare.com/turnstile")
        #expect(WebPolicy.popupNavigation(evil, service: teams, accountHost: nil,
                                          popupHost: "teams.cloud.microsoft", targetIsMainFrame: false) == .allow)
        #expect(WebPolicy.popupNavigation(evil, service: teams, accountHost: nil,
                                          popupHost: "teams.cloud.microsoft", targetIsMainFrame: true) == .leaveToBrowser)
        #expect(WebPolicy.popupNavigation(evil, service: teams, accountHost: nil,
                                          popupHost: "teams.cloud.microsoft", targetIsMainFrame: nil) == .leaveToBrowser)
    }

    /// Only a browser may open these; `file:` would start a local app, `blob:`/`data:` are page-internal.
    @Test func onlyBrowserSchemesLeaveTheApp() {
        #expect(WebPolicy.canOpenExternally(URL(string: "https://example.org/")))
        #expect(WebPolicy.canOpenExternally(URL(string: "http://example.org/")))
        #expect(WebPolicy.canOpenExternally(URL(string: "mailto:a@b.de")))
        #expect(WebPolicy.canOpenExternally(URL(string: "tel:+49123")))
        #expect(!WebPolicy.canOpenExternally(URL(string: "file:///Applications/Calculator.app")))
        #expect(!WebPolicy.canOpenExternally(URL(string: "blob:https://example.org/x")))
        #expect(!WebPolicy.canOpenExternally(URL(string: "data:text/html,<b>x</b>")))
        #expect(!WebPolicy.canOpenExternally(URL(string: "messingno://share")))
    }

    /// `sites.google.com` carries pages written by other people: it must not keep opener and account cookies.
    @Test func providerDomainWalkStopsAtUserContent() {
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://sites.google.com/view/fremd"), service: teams,
                                                 accountHost: nil, popupHost: "accounts.google.com"))
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://docs.google.com/document/d/1"), service: teams,
                                                 accountHost: nil, popupHost: "accounts.google.com"))
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://myaccount.google.com/"), service: teams,
                                                accountHost: nil, popupHost: "accounts.google.com"))
    }

    /// A custom account may itself live on a Google user-content host: its own host must stay.
    @Test func ownHostBeatsTheUserContentList() {
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://mail.google.com/mail/u/0/"), service: nil,
                                                 accountHost: "mail.google.com", popupHost: "mail.google.com"))
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://sites.google.com/view/fremd"), service: nil,
                                                 accountHost: "chat.example.org", popupHost: "accounts.google.com"))
    }

    @Test func bootstrapAndOwnHost() {
        #expect(WebPolicy.allowsPopupNavigation(nil, service: teams, accountHost: nil, popupHost: nil))
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "about:blank"), service: teams, accountHost: nil, popupHost: nil))
        let mattermost = ServiceCatalog.service(id: "mattermost")
        #expect(WebPolicy.allowsPopupNavigation(URL(string: "https://chat.example.org/auth"), service: mattermost,
                                                accountHost: "chat.example.org", popupHost: "chat.example.org"))
        #expect(!WebPolicy.allowsPopupNavigation(URL(string: "https://chat.example.org.evil.example/"), service: mattermost,
                                                 accountHost: "chat.example.org", popupHost: nil))
    }
}

@Suite struct ProviderRefusalTests {
    /// Google's refusal page is the only signal the app reads; the note names the browser and nothing else.
    @Test func googleErrorPageRaisesTheBrowserNote() {
        let hint = WebPolicy.googleRefusalHint(host: "accounts.google.com", title: "Fehler bei der Anmeldung – Google Konten")
        #expect(hint?.contains("Google") == true)
        #expect(WebPolicy.googleRefusalHint(host: "accounts.google.com", title: "Anmelden – Google Konten") == nil)
        #expect(WebPolicy.googleRefusalHint(host: "chat.example.org", title: "Fehler bei der Anmeldung") == nil)
        #expect(WebPolicy.googleRefusalHint(host: nil, title: "Fehler") == nil)
    }
}

@Suite struct PasskeyReportTests {
    @Test func parsesBothOutcomes() {
        #expect(PasskeyReport(message: ["kind": "passkey", "outcome": "ok"], isMainFrame: true)?.outcome == .succeeded)
        #expect(PasskeyReport(message: ["kind": "passkey", "outcome": "failed", "error": "SecurityError"], isMainFrame: true)?.outcome
                == .failed("SecurityError"))
    }

    @Test func ignoresForeignFramesAndOtherMessages() {
        #expect(PasskeyReport(message: ["kind": "passkey", "outcome": "failed", "error": "SecurityError"], isMainFrame: false) == nil)
        #expect(PasskeyReport(message: ["kind": "notification", "title": "x"], isMainFrame: true) == nil)
        #expect(PasskeyReport(message: "garbage", isMainFrame: true) == nil)
        #expect(PasskeyReport(message: ["kind": "passkey", "outcome": "anders"], isMainFrame: true) == nil)
    }

    /// A page restarting its conditional UI aborts the old request: that is no refusal and must stay silent.
    @Test func abortedRequestStaysSilent() {
        #expect(PasskeyReport(outcome: .failed("AbortError")).hint == nil)
    }

    @Test func unknownErrorNameStaysNeutral() {
        #expect(PasskeyReport(message: ["kind": "passkey", "outcome": "failed"], isMainFrame: true)?.outcome == .failed("unbekannt"))
    }

    /// The note names the platform limit only where the error does; a cancel keeps a neutral wording.
    @Test func hintFollowsTheErrorName() {
        #expect(PasskeyReport(outcome: .succeeded).hint == nil)
        #expect(PasskeyReport(outcome: .failed("SecurityError")).hint?.contains("eigene Domains") == true)
        #expect(PasskeyReport(outcome: .failed("NotSupportedError")).hint?.contains("eigene Domains") == true)
        #expect(PasskeyReport(outcome: .failed("NotAllowedError")).hint?.contains("nicht abgeschlossen") == true)
        #expect(PasskeyReport(outcome: .failed("NotAllowedError")).hint?.contains("eigene Domains") == false)
    }
}

@MainActor
@Suite struct PopupRegistryTests {
    private func session() -> WebAccountSession {
        WebAccountSession(account: Account(serviceID: "custom", displayName: "Labor",
                                           url: URL(string: "https://labor.example/")!))
    }

    @Test func knowsItsPopupsAndClosesThemTogether() {
        let session = session()
        let main = WKWebView(frame: .zero)
        let popup = WKWebView(frame: .zero)
        #expect(!session.isPopup(main))
        session.registerPopup(popup, host: "accounts.google.com")
        #expect(session.isPopup(popup))
        #expect(!session.isPopup(main))
        session.closePopups()
        #expect(!session.isPopup(popup))
    }

    @Test func closingOneForgetsOnlyThatPopup() {
        let session = session()
        let first = WKWebView(frame: .zero)
        let second = WKWebView(frame: .zero)
        session.registerPopup(first, host: "teams.cloud.microsoft")
        session.registerPopup(second, host: "teams.cloud.microsoft")
        session.close(first)
        #expect(!session.isPopup(first))
        #expect(session.isPopup(second))
        session.closePopups()
        #expect(!session.isPopup(second))
    }

    /// The header state belongs to the account view; a popup's page must not move it.
    @Test func popupPagesDoNotChangeTheAccountHeader() {
        let session = session()
        let popup = WKWebView(frame: .zero)
        session.registerPopup(popup, host: "accounts.google.com")
        session.webView(popup, didCommit: nil)
        session.webView(popup, didFinish: nil)
        #expect(session.currentURL == nil)
        #expect(session.state == .sleeping)
    }

    /// A passkey note goes through the same message path as the page uses. It must drop an older provider URL:
    /// otherwise "Im Browser öffnen" would open Google after a passkey failure.
    @Test func passkeyMessageReplacesTheProviderURL() {
        let session = session()
        let google = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        session.noteProviderRefusal(at: google, title: "Fehler bei der Anmeldung – Google Konten")
        #expect(session.browserHintURL == google)
        session.handle(["kind": "passkey", "outcome": "failed", "error": "SecurityError"],
                       isMainFrame: true, from: nil)
        #expect(session.browserHint?.contains("eigene Domains") == true)
        #expect(session.browserHintURL == nil)
        #expect(session.passkeyReports == 1)
    }

    /// The browser button must lead to the refused page, not to the account's start page.
    @Test func refusalRemembersThePageForTheBrowser() {
        let session = session()
        let google = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        session.noteProviderRefusal(at: google, title: "Fehler bei der Anmeldung – Google Konten")
        #expect(session.browserHint?.contains("Google") == true)
        #expect(session.browserHintURL == google)
        session.dismissBrowserHint()
        #expect(session.browserHintURL == nil)
    }

    /// The delegate path itself: a foreign main-frame navigation closes the popup and reaches the browser once;
    /// a subframe stays, and a file: URL is dropped instead of starting a local app.
    @Test func foreignPopupNavigationLeavesTheApp() {
        let session = session()
        var geoeffnet: [URL] = []
        session.openExternally = { geoeffnet.append($0) }
        let popup = WKWebView(frame: .zero)
        session.registerPopup(popup, host: "teams.cloud.microsoft")
        let fremd = URL(string: "https://evil.example/x")!
        #expect(session.popupPolicy(fremd, targetIsMainFrame: true, in: popup) == .cancel)
        #expect(!session.isPopup(popup))
        #expect(geoeffnet == [fremd])

        let zweites = WKWebView(frame: .zero)
        session.registerPopup(zweites, host: "teams.cloud.microsoft")
        #expect(session.popupPolicy(fremd, targetIsMainFrame: false, in: zweites) == .allow)
        #expect(session.isPopup(zweites))
        #expect(session.popupPolicy(URL(string: "file:///Applications/Calculator.app")!,
                                    targetIsMainFrame: true, in: zweites) == .cancel)
        #expect(geoeffnet == [fremd]) // file: wird verworfen, nicht geöffnet
        #expect(!session.isPopup(zweites))
    }

    @Test func sleepingClearsThePasskeyNoteAndThePopups() {
        let session = session()
        let popup = WKWebView(frame: .zero)
        session.registerPopup(popup, host: nil)
        session.notePasskey("SecurityError")
        #expect(session.browserHint != nil)
        session.sleep()
        #expect(session.browserHint == nil)
        #expect(!session.isPopup(popup))
    }
}

@Suite struct WebScriptTests {
    /// The hook must reach the account's handler and cover both calls: a refusal can arrive as a rejected
    /// promise or as a synchronous throw, and losing either one leaves the note dark.
    @Test func passkeyHookReachesTheAccountHandler() {
        #expect(WebScripts.passkeyHook.contains("messageHandlers.messingno"))
        #expect(WebScripts.passkeyHook.contains("'create'"))
        #expect(WebScripts.passkeyHook.contains("'get'"))
        #expect(WebScripts.passkeyHook.contains("__messingnoPasskey"))
        #expect(WebScripts.passkeyHook.contains("outcome: 'failed'"))
        #expect(WebScripts.passkeyHook.contains("catch (error)"))
    }

    @Test func notificationHookKeepsItsHandler() {
        #expect(WebScripts.notificationHook.contains("messageHandlers.messingno"))
        #expect(WebScripts.notificationHook.contains("__messingnoHook"))
        // The passkey counter belongs to the passkey hook; a notification must not move it.
        #expect(!WebScripts.notificationHook.contains("__messingnoPasskeySent"))
        #expect(WebScripts.passkeyHook.contains("__messingnoPasskeySent"))
    }
}
