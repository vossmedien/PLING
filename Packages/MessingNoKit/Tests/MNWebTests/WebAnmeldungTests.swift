import Foundation
import MNCore
import MNTestSupport
import Testing
import WebKit
@testable import MNWeb

/// Issue #73: Slack ended a web account's session on its side, and Pling still said "Web-Konto angemeldet" because
/// an account existed. The addresses below are the ones the services answered with on 16.11.2026 for a page without
/// session (empty, non-persistent store) and the app pages a signed-in account reaches.
@Suite struct WebAnmeldeRegelTests {
    private func stand(_ adresse: String?, _ dienst: String, konto: String? = nil) -> WebAnmeldeStand? {
        WebAnmeldeRegel.stand(url: adresse.flatMap(URL.init(string:)), serviceID: dienst, kontoHost: konto)
    }

    @Test func slacksSignInPageIsSignedOutItsClientSignedIn() {
        #expect(stand("https://app.slack.com/workspace-signin", "slack") == .abgemeldet)
        #expect(stand("https://slack.com/signin#/signin", "slack") == .abgemeldet)
        #expect(stand("https://slack.com/get-started#/landing", "slack") == .abgemeldet)
        #expect(stand("https://app.slack.com/client/T0LABOR/C0LABOR", "slack") == .angemeldet)
    }

    @Test func observedRedirectsOfOtherServicesAreSignedOut() {
        #expect(stand("https://www.instagram.com/accounts/login/?next=%2Fdirect%2Finbox%2F", "instagram") == .abgemeldet)
        #expect(stand("https://www.linkedin.com/login", "linkedin") == .abgemeldet)
        #expect(stand("https://www.fiverr.com/login", "fiverr") == .abgemeldet)
        #expect(stand("https://x.com/i/jf/onboarding/web", "x") == .abgemeldet)
        #expect(stand("https://x.com/i/flow/login", "x") == .abgemeldet)
        #expect(stand("https://login.xing.com/", "xing") == .abgemeldet)
        #expect(stand("https://login.kleinanzeigen.de/u/login/identifier", "kleinanzeigen") == .abgemeldet)
        #expect(stand("https://discord.com/login", "discord") == .abgemeldet)
        #expect(stand("https://login.microsoftonline.com/common/oauth2", "teams") == .abgemeldet)
    }

    @Test func appPagesAreSignedIn() {
        #expect(stand("https://www.instagram.com/direct/inbox/", "instagram") == .angemeldet)
        #expect(stand("https://www.linkedin.com/messaging/", "linkedin") == .angemeldet)
        #expect(stand("https://x.com/messages", "x") == .angemeldet)
        #expect(stand("https://discord.com/channels/@me", "discord") == .angemeldet)
        #expect(stand("https://www.xing.com/chats", "xing") == .angemeldet)
    }

    /// A page that keeps its address without session is no proof: "angemeldet" would be the old lie again.
    @Test func pagesWithoutSignalStayUnknown() {
        #expect(stand("https://web.whatsapp.com/", "whatsapp") == .unbekannt)
        #expect(stand("https://web.telegram.org/a", "telegram") == .unbekannt)
        #expect(stand("https://teams.cloud.microsoft/", "teams") == .unbekannt)
        #expect(stand("https://www.reddit.com/chat", "reddit") == .unbekannt)
        #expect(stand("https://discord.com/app", "discord") == .unbekannt)
        #expect(stand("https://www.messenger.com/", "messenger") == .unbekannt)
    }

    /// Only the start of the path names a sign-in page: a channel or profile that contains the word is none.
    @Test func signInWordsDeeperInThePathAreNoSignIn() {
        #expect(stand("https://discord.com/channels/123/onboarding", "discord") == .angemeldet)
        #expect(stand("https://www.reddit.com/user/login", "reddit") == .unbekannt)
        #expect(stand("https://www.linkedin.com/in/login-labor", "linkedin") == .unbekannt)
    }

    /// An identity provider counts only for the service that sends its page there; a Google link opened in Slack
    /// is no sign-out of Slack.
    @Test func identityProvidersCountOnlyForTheirService() {
        #expect(stand("https://accounts.google.com/v3/signin", "slack") == nil)
        #expect(stand("https://login.microsoftonline.com/common", "slack") == nil)
        #expect(stand("https://auth.openai.com/log-in", "chatgpt") == .abgemeldet)
    }

    /// An account's own address owns itself, not its company's site next to it, nor a public Talk link.
    @Test func ownAddressIsNarrow() {
        #expect(stand("https://www.labor.invalid/login", "mattermost", konto: "chat.labor.invalid") == nil)
        #expect(stand("https://wolke.labor.invalid/call/abc123", "custom", konto: "wolke.labor.invalid") == .unbekannt)
        #expect(stand("https://wolke.labor.invalid/messages/", "custom", konto: "wolke.labor.invalid") == .unbekannt)
    }

    /// A link the person followed inside the account view, to another site, changes nothing.
    @Test func foreignPagesSayNothing() {
        #expect(stand("https://beispiel.invalid/login", "slack") == nil)
        #expect(stand("https://slack.com.beispiel.invalid/signin", "slack") == nil)
        #expect(stand(nil, "slack") == nil)
        #expect(stand("file:///login", "custom", konto: "labor.invalid") == nil)
    }

    @Test func selfHostedChatsUseTheAccountsOwnAddress() {
        #expect(stand("https://chat.labor.invalid/login", "mattermost", konto: "chat.labor.invalid") == .abgemeldet)
        #expect(stand("https://chat.labor.invalid/team/channels/town-square", "mattermost",
                      konto: "chat.labor.invalid") == .angemeldet)
        #expect(stand("https://wolke.labor.invalid/index.php/login?redirect_url=x", "custom",
                      konto: "wolke.labor.invalid") == .abgemeldet)
        #expect(stand("https://wolke.labor.invalid/apps/spreed/", "custom", konto: "wolke.labor.invalid") == .angemeldet)
        #expect(stand("https://anderswo.invalid/apps/spreed/", "custom", konto: "wolke.labor.invalid") == nil)
    }

    @Test func onlyALossOfASignInIsNews() {
        #expect(WebAnmeldeRegel.meldet(vorher: .angemeldet, neu: .abgemeldet))
        #expect(!WebAnmeldeRegel.meldet(vorher: .unbekannt, neu: .abgemeldet)) // never signed in: no loss
        #expect(!WebAnmeldeRegel.meldet(vorher: .abgemeldet, neu: .abgemeldet))
        #expect(!WebAnmeldeRegel.meldet(vorher: .abgemeldet, neu: .angemeldet))
    }
}

@Suite struct WebAnmeldeMerkerTests {
    @Test func remembersTheStateWordPerAccountAndForgetsIt() {
        let defaults = Testsuite.defaults("web-anmeldung")
        let merker = WebAnmeldeMerker(defaults: defaults)
        let a = UUID(), b = UUID()
        #expect(merker.stand(a) == .unbekannt)
        merker.merke(.angemeldet, konto: a)
        merker.merke(.abgemeldet, konto: b)
        let wieder = WebAnmeldeMerker(defaults: defaults)
        #expect(wieder.stand(a) == .angemeldet)
        #expect(wieder.stand(b) == .abgemeldet)
        wieder.vergiss(a)
        #expect(wieder.stand(a) == .unbekannt)
        #expect(wieder.stand(b) == .abgemeldet)
        // Only state words are stored: no address, cookie or token.
        let gespeichert = defaults.dictionary(forKey: "messingno.web.anmeldestand") as? [String: String]
        #expect(gespeichert == [b.uuidString: "abgemeldet"])
    }
}

#if os(macOS)
@MainActor
@Suite struct WebAnmeldungSessionTests {
    private func session(_ merker: WebAnmeldeMerker, id: UUID = UUID(), dienst: String = "slack") -> WebAccountSession {
        let session = WebAccountSession(account: Account(id: id, serviceID: dienst, displayName: "Labor"),
                                        anmeldeMerker: merker)
        // The confirmation is driven by the test; the timer must not run in between.
        session.anmeldeBestaetigung = .seconds(3600)
        return session
    }

    /// What the timer does once the address stayed: confirm the waiting state.
    private func bestaetige(_ session: WebAccountSession) {
        if let nummer = session.ausstehendeAnmeldung?.nummer { session.bestaetigeAnmeldung(nummer) }
    }

    /// Review of #73: a signed-out Slack page first opens `/client` and only then goes to the sign-in by script. That
    /// address must not count as a sign-in, or every wake reported a new logout.
    @Test func anAppAddressThatRedirectsToTheSignInIsNoSignIn() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-flattern"))
        let id = UUID()
        merker.merke(.abgemeldet, konto: id)
        let wach = session(merker, id: id)
        var meldungen = 0
        wach.onAnmeldung = { _, _, melden in if melden { meldungen += 1 } }
        for _ in 0..<3 { // three wakes
            wach.pruefeAnmeldung(URL(string: "https://app.slack.com/client"))
            let wartend = wach.ausstehendeAnmeldung?.nummer
            wach.pruefeAnmeldung(URL(string: "https://app.slack.com/workspace-signin"))
            if let wartend { wach.bestaetigeAnmeldung(wartend) } // the late timer of the first address
        }
        #expect(wach.anmeldung == .abgemeldet)
        #expect(meldungen == 0)
        #expect(merker.stand(id) == .abgemeldet)
    }

    /// Review round 2 of #73: a script slower than the confirmation reaches the sign-in only after the app page was
    /// taken as signed in. A sign-in that stood only seconds is no loss worth a notice on every wake.
    @Test func aSlowRedirectAfterAShortSignInPostsNoNotice() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-langsam"))
        let id = UUID()
        merker.merke(.abgemeldet, konto: id)
        let wach = session(merker, id: id)
        var jetzt = Date(timeIntervalSince1970: 1_800_000_000)
        wach.uhr = { jetzt }
        var meldungen = 0
        wach.onAnmeldung = { _, _, melden in if melden { meldungen += 1 } }
        for _ in 0..<3 {
            wach.pruefeAnmeldung(URL(string: "https://app.slack.com/client"))
            bestaetige(wach) // the timer ran out before the script moved on
            #expect(wach.anmeldung == .angemeldet)
            jetzt += 8
            wach.pruefeAnmeldung(URL(string: "https://app.slack.com/workspace-signin"))
            bestaetige(wach) // the sign-in page stayed
            #expect(wach.anmeldung == .abgemeldet)
            jetzt += 600
        }
        #expect(wach.anmeldung == .abgemeldet)
        #expect(meldungen == 0)
    }

    @Test func deeperSignInSteps() {
        let regel = { (adresse: String, dienst: String) in
            WebAnmeldeRegel.stand(url: URL(string: adresse), serviceID: dienst, kontoHost: nil)
        }
        #expect(regel("https://www.linkedin.com/uas/login?session_redirect=x", "linkedin") == .abgemeldet)
        #expect(regel("https://www.linkedin.com/checkpoint/lg/login", "linkedin") == .abgemeldet)
        #expect(regel("https://www.instagram.com/challenge/action/", "instagram") == .abgemeldet)
        #expect(regel("https://www.instagram.com/accounts/onetap/", "instagram") == .abgemeldet)
    }

    /// Review of #73: Teams has no app address; after a new sign-in its own page clears the signed-out state.
    @Test func aServiceWithoutAppAddressLeavesSignedOutAfterANewSignIn() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-teams"))
        let teams = session(merker, dienst: "teams")
        teams.pruefeAnmeldung(URL(string: "https://login.microsoftonline.com/common/oauth2"))
        #expect(teams.anmeldung == .unbekannt) // not before the address stayed
        bestaetige(teams)
        #expect(teams.anmeldung == .abgemeldet)
        teams.pruefeAnmeldung(URL(string: "https://teams.cloud.microsoft/"))
        #expect(teams.anmeldung == .abgemeldet) // not before the address stayed
        bestaetige(teams)
        #expect(teams.anmeldung == .unbekannt)
        // An own page while signed in does not lower a known sign-in.
        let slack = session(merker)
        slack.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR"))
        bestaetige(slack)
        slack.pruefeAnmeldung(URL(string: "https://slack.com/help"))
        bestaetige(slack)
        #expect(slack.anmeldung == .angemeldet)
    }

    /// The Amyla case: signed in, then the service's sign-in page. One change is reported, with the state before.
    @Test func aLogoutByTheServiceIsReportedOnceAndSurvivesARestart() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-sitzung"))
        let id = UUID()
        let erste = session(merker, id: id)
        var meldungen: [(WebAnmeldeStand, WebAnmeldeStand, Bool)] = []
        erste.onAnmeldung = { s, vorher, melden in meldungen.append((vorher, s.anmeldung, melden)) }
        var jetzt = Date(timeIntervalSince1970: 1_800_000_000)
        erste.uhr = { jetzt }
        #expect(erste.anmeldung == .unbekannt)
        erste.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR"))
        bestaetige(erste)
        erste.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR/C0LABOR"))
        jetzt += 3600 // signed in for an hour, as Amyla was
        erste.pruefeAnmeldung(URL(string: "https://app.slack.com/workspace-signin"))
        #expect(erste.anmeldung == .angemeldet) // not before the address stayed
        bestaetige(erste)
        erste.pruefeAnmeldung(URL(string: "https://slack.com/signin")) // a further sign-in page is no second loss
        bestaetige(erste)
        #expect(meldungen.count == 2)
        #expect(meldungen.map(\.2) == [false, true]) // the sign-in is no news, its loss is
        #expect(erste.anmeldung == .abgemeldet)

        // After a restart the rail knows it before the page wakes.
        let zweite = session(merker, id: id)
        #expect(zweite.anmeldung == .abgemeldet)
        // A foreign page in between keeps the state; the app page after a new sign-in clears it.
        zweite.pruefeAnmeldung(URL(string: "https://beispiel.invalid/"))
        #expect(zweite.anmeldung == .abgemeldet)
        zweite.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR"))
        bestaetige(zweite)
        #expect(zweite.anmeldung == .angemeldet)
        #expect(merker.stand(id) == .angemeldet)
    }

    /// The new "Slack Web" account (#73) never signed in: it shows as signed out, but no loss is reported.
    @Test func aNeverSignedInAccountIsSignedOutWithoutNotice() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-neu"))
        let neu = session(merker)
        var gemeldet = false
        neu.onAnmeldung = { _, _, melden in gemeldet = melden }
        neu.pruefeAnmeldung(URL(string: "https://app.slack.com/workspace-signin"))
        bestaetige(neu)
        #expect(neu.anmeldung == .abgemeldet)
        #expect(!gemeldet)
    }

    /// Issue #74: Kleinanzeigen reported a logout while the account was signed in. A signed-in page that passes the
    /// sign-in host on its way back to the app is no logout; the same address is one once the page stayed there.
    @Test func passingTheSignInHostIsNoLogout() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-durchlauf"))
        let id = UUID()
        let konto = session(merker, id: id, dienst: "kleinanzeigen")
        var jetzt = Date(timeIntervalSince1970: 1_800_000_000)
        konto.uhr = { jetzt }
        var meldungen = 0
        konto.onAnmeldung = { _, _, melden in if melden { meldungen += 1 } }
        konto.pruefeAnmeldung(URL(string: "https://www.kleinanzeigen.de/m-nachrichten.html"))
        bestaetige(konto)
        #expect(konto.anmeldung == .angemeldet)
        jetzt += 3600

        konto.pruefeAnmeldung(URL(string: "https://www.kleinanzeigen.de/m-einloggen-sso.html?targetUrl=/m-nachrichten.html"))
        konto.pruefeAnmeldung(URL(string: "https://login.kleinanzeigen.de/authorize?client_id=labor"))
        let durchlauf = konto.ausstehendeAnmeldung?.nummer
        konto.pruefeAnmeldung(URL(string: "https://www.kleinanzeigen.de/m-nachrichten.html"))
        if let durchlauf { konto.bestaetigeAnmeldung(durchlauf) } // the late timer of the passed address
        bestaetige(konto)
        #expect(konto.anmeldung == .angemeldet)
        #expect(meldungen == 0)
        #expect(merker.stand(id) == .angemeldet)

        jetzt += 3600
        konto.pruefeAnmeldung(URL(string: "https://login.kleinanzeigen.de/u/login/identifier"))
        #expect(konto.anmeldung == .angemeldet) // not before the address stayed
        bestaetige(konto)
        #expect(konto.anmeldung == .abgemeldet)
        #expect(meldungen == 1)
    }

    /// Review of #74: a logout that leads over an own step to a sign-in host the rule does not know. The own step
    /// must not take the waiting logout back, or the account stayed "signed in" for good.
    @Test func aLogoutOverAnOwnStepToAForeignSignInStillCounts() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-zwischenschritt"))
        let wolke = session(merker)
        var jetzt = Date(timeIntervalSince1970: 1_800_000_000)
        wolke.uhr = { jetzt }
        var meldungen = 0
        wolke.onAnmeldung = { _, _, melden in if melden { meldungen += 1 } }
        wolke.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR"))
        bestaetige(wolke)
        #expect(wolke.anmeldung == .angemeldet)
        jetzt += 3600

        wolke.pruefeAnmeldung(URL(string: "https://app.slack.com/workspace-signin"))
        wolke.pruefeAnmeldung(URL(string: "https://app.slack.com/sso/weiter")) // own step, says nothing
        wolke.pruefeAnmeldung(URL(string: "https://idp.labor.example/authorize")) // foreign host, says nothing
        bestaetige(wolke)
        #expect(wolke.anmeldung == .abgemeldet)
        #expect(meldungen == 1)

        // An app address waiting for its confirmation is still dropped by another own page, as before.
        let neu = session(merker)
        neu.pruefeAnmeldung(URL(string: "https://app.slack.com/client/T0LABOR"))
        neu.pruefeAnmeldung(URL(string: "https://app.slack.com/sso/weiter"))
        #expect(neu.ausstehendeAnmeldung?.nummer == nil)
        #expect(neu.anmeldung == .unbekannt)
    }

    /// Second review of #74: Teams has no app address. Its silent sign-in passes the identity provider and is back
    /// on an own page within the confirmation; that return is no logout. The provider page that stays is one.
    @Test func aSilentSignInOfAServiceWithoutAppAddressIsNoLogout() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-still"))
        let id = UUID()
        let teams = session(merker, id: id, dienst: "teams")
        for _ in 0..<3 { // three wakes
            teams.pruefeAnmeldung(URL(string: "https://teams.cloud.microsoft/"))
            teams.pruefeAnmeldung(URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"))
            teams.pruefeAnmeldung(URL(string: "https://teams.cloud.microsoft/v2/"))
            bestaetige(teams)
            #expect(teams.anmeldung == .unbekannt)
        }
        #expect(merker.stand(id) == .unbekannt)

        teams.pruefeAnmeldung(URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"))
        bestaetige(teams)
        #expect(teams.anmeldung == .abgemeldet)
    }

    /// Review of #74: the timer is now the only way to "signed out"; without it no account were ever signed out.
    @Test(.timeLimit(.minutes(2))) func theSignInPageCountsOnceItsTimerRanOut() async {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-timer"))
        let konto = WebAccountSession(account: Account(serviceID: "kleinanzeigen", displayName: "Labor"),
                                      anmeldeMerker: merker)
        konto.anmeldeBestaetigung = .milliseconds(1)
        konto.pruefeAnmeldung(URL(string: "https://login.kleinanzeigen.de/u/login/identifier"))
        #expect(konto.anmeldung == .unbekannt)
        #expect(await Warten.bis { konto.anmeldung == .abgemeldet })
        #expect(konto.ausstehendeAnmeldung?.nummer == nil)
    }

    /// Issue #76: a sign-in address the page is still loading through counts only once the page stands; a slow pass
    /// on a busy Mac is no logout. A page that never stops loading counts after the bounded rounds.
    @Test func aStillLoadingPageStartsTheWaitOver() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-laedt"))
        let konto = WebAccountSession(account: Account(serviceID: "kleinanzeigen", displayName: "Labor"),
                                      anmeldeMerker: merker)
        konto.anmeldeBestaetigung = .seconds(3600) // the timers never fire; the test runs the ends of the wait
        var laedt = true
        konto.seiteLaedt = { laedt }
        konto.pruefeAnmeldung(URL(string: "https://login.kleinanzeigen.de/u/login/identifier"))
        let nummer = konto.ausstehendeAnmeldung?.nummer ?? -1
        konto.bestaetigeAnmeldung(nummer)
        #expect(konto.anmeldung == .unbekannt) // still loading: the wait starts over
        #expect(konto.ausstehendeAnmeldung?.nummer == nummer)
        konto.bestaetigeAnmeldung(nummer, runde: WebAccountSession.anmeldeVerlaengerungen)
        #expect(konto.anmeldung == .abgemeldet) // the last round counts although the page still loads
        laedt = false
    }

    @Test func aStandingPageCountsAtTheFirstEnd() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-steht"))
        let konto = WebAccountSession(account: Account(serviceID: "kleinanzeigen", displayName: "Labor"),
                                      anmeldeMerker: merker)
        konto.anmeldeBestaetigung = .seconds(3600)
        konto.seiteLaedt = { false }
        konto.pruefeAnmeldung(URL(string: "https://login.kleinanzeigen.de/u/login/identifier"))
        if let nummer = konto.ausstehendeAnmeldung?.nummer { konto.bestaetigeAnmeldung(nummer) }
        #expect(konto.anmeldung == .abgemeldet)
    }

    /// Issue #74: the page was loaded but the view stayed white, through "Neu laden" too; only a new view showed it.
    /// Signing in again therefore never reuses the awake view.
    @Test func signingInAgainStartsOnANewView() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-anmeldung-neue-ansicht"))
        let konto = WebAccountSession(account: Account(serviceID: "custom", displayName: "Labor",
                                                       url: URL(string: "about:blank")!), anmeldeMerker: merker)
        konto.datenspeicher = { _ in .nonPersistent() }
        konto.nextcloudProbe = { _ in false }
        konto.neuAnmelden() // asleep: wakes
        weak var alt = konto.webView // weak: the released view must not live on and load after the test
        #expect(alt != nil)
        #expect(konto.state == .loading)

        konto.neuAnmelden() // awake: a new view, the old one is released
        #expect(konto.webView != nil)
        #expect(konto.webView !== alt)
        #expect(konto.state == .loading)
        konto.sleep()
        #expect(konto.webView == nil)
    }

    /// Issue #75: a single "Neu laden" keeps the view; a second press shortly after replaces it, as a white view only
    /// heals on a new one.
    @Test func aSecondReloadSoonAfterStartsOnANewView() {
        let merker = WebAnmeldeMerker(defaults: Testsuite.defaults("web-neuladen-neue-ansicht"))
        let konto = WebAccountSession(account: Account(serviceID: "custom", displayName: "Labor",
                                                       url: URL(string: "about:blank")!), anmeldeMerker: merker)
        konto.datenspeicher = { _ in .nonPersistent() }
        konto.nextcloudProbe = { _ in false }
        var jetzt = Date(timeIntervalSince1970: 1_000)
        konto.uhr = { jetzt }
        _ = konto.wake()
        weak var erste = konto.webView
        konto.reload()
        #expect(konto.webView === erste) // the first press reloads in place
        jetzt += WebAccountSession.neuAnsichtFenster + 1
        konto.reload()
        #expect(konto.webView === erste) // long after: in place again
        jetzt += 2
        konto.reload()
        #expect(konto.webView != nil)
        #expect(konto.webView !== erste) // soon after: a new view
        konto.sleep()
    }
}
#endif
