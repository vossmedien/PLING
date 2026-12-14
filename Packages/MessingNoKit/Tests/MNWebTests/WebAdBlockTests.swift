import Foundation
import MNCore
import Testing
import WebKit
import MNTestSupport
@testable import MNWeb

@Suite struct WebUserAgentTests {
    @Test func macOSStringNamesSystemSafariAndEngine() {
        let ua = WebUserAgent.make(platform: .macOS, osVersion: .init(majorVersion: 27, minorVersion: 0, patchVersion: 1),
                                   safariVersion: "27.0", webKitVersion: "605.1.15")
        #expect(ua == "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15")
        #expect(!ua.contains("17.4"))
    }

    @Test func iPhoneStringUsesPhoneTokenAndMobileSafari() {
        let ua = WebUserAgent.make(platform: .iOS, osVersion: .init(majorVersion: 18, minorVersion: 6, patchVersion: 0),
                                   safariVersion: "18.6", webKitVersion: "605.1.15")
        #expect(ua.contains("(iPhone; CPU iPhone OS 18_6 like Mac OS X)"))
        #expect(ua.contains("Version/18.6 Mobile/15E148 Safari/604.1"))
        #expect(!ua.contains("Macintosh"))
    }

    @Test func safariVersionFollowsTheSystem() {
        #expect(WebUserAgent.safariVersion(osVersion: .init(majorVersion: 27, minorVersion: 0, patchVersion: 1)) == "27.0")
        #expect(WebUserAgent.safariVersion(osVersion: .init(majorVersion: 26, minorVersion: 2, patchVersion: 0)) == "26.2")
        #expect(WebUserAgent.safariVersion(osVersion: .init(majorVersion: 15, minorVersion: 6, patchVersion: 0)) == "18.6")
        #expect(WebUserAgent.safariVersion(osVersion: .init(majorVersion: 14, minorVersion: 4, patchVersion: 0)) == "17.4")
        #expect(WebUserAgent.safariVersion(osVersion: .init(majorVersion: 27, minorVersion: 0, patchVersion: 0),
                                           installedSafari: "27.0.1") == "27.0.1")
    }

    @Test func engineVersionIsReadFromTheEngineString() {
        let engine = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/620.1.16 (KHTML, like Gecko)"
        #expect(WebUserAgent.webKitVersion(in: engine) == "620.1.16")
        #expect(WebUserAgent.webKitVersion(in: "kein User Agent") == nil)
    }

    @MainActor @Test func overrideBeatsServiceAndSystem() {
        #expect(WebUserAgent.resolved(accountOverride: "Erfundener Browser/1.0", serviceDefault: "Dienst/2.0") == "Erfundener Browser/1.0")
        #expect(WebUserAgent.resolved(accountOverride: "  ", serviceDefault: "Dienst/2.0") == "Dienst/2.0")
        #expect(WebUserAgent.resolved(accountOverride: nil, serviceDefault: nil) == WebUserAgent.current)
        #expect(WebUserAgent.current.contains("Safari/"))
        #expect(WebUserAgent.current.contains("Version/"))
    }
}

@MainActor @Suite struct WebAdBlockRuleTests {
    @Test func sourceIsBundledWithLicenceAndStand() throws {
        let source = try #require(WebAdBlocker.source())
        #expect(source.version >= 1)
        #expect(!source.stand.isEmpty)
        #expect(source.lizenz.contains("MIT"))
        #expect(source.hosts.contains("doubleclick.net"))
        #expect(source.hosts.contains("googlesyndication.com"))
        // Login and captcha hosts never belong in a block list.
        for protected in ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "hcaptcha.com"] {
            #expect(!source.hosts.contains(protected))
        }
    }

    @Test func splitKeepsEveryRuleAndRepeatsExceptions() throws {
        let hosts = (1...1205).map { "werbung\($0).example" }
        let lists = WebAdBlocker.encodedLists(hosts: hosts, exceptions: ["eigene-firma.de"])
        #expect(lists.count == 3)
        var rules = 0
        for list in lists {
            let decoded = try #require(try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [[String: Any]])
            #expect(decoded.count <= WebAdBlocker.rulesPerList + 1)
            let ignore = decoded.filter { ($0["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules" }
            #expect(ignore.count == 1)
            let domains = (ignore.first?["trigger"] as? [String: Any])?["if-domain"] as? [String] ?? []
            #expect(domains.contains("*eigene-firma.de"))
            #expect(domains.contains("*accounts.google.com"))
            #expect(domains.contains("*idmsa.apple.com"))
            // The exception has to come after the block rules of its list.
            #expect(decoded.last?["action"] as? [String: Any] != nil)
            #expect((decoded.last?["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")
            rules += decoded.count - ignore.count
        }
        #expect(rules == hosts.count)
    }

    @Test func ruleMatchesTheHostAndItsSubdomainsButStaysThirdParty() throws {
        let rule = WebAdBlocker.hostRule(host: "doubleclick.net")
        let trigger = try #require(rule["trigger"] as? [String: Any])
        #expect(trigger["url-filter"] as? String == "^https?://([^/]+\\.)?doubleclick\\.net[:/]")
        #expect((trigger["resource-type"] as? [String])?.contains("document") == true)
        #expect(trigger["load-type"] as? [String] == ["third-party"])
        #expect((rule["action"] as? [String: Any])?["type"] as? String == "block")
    }

    @Test func disabledServiceGetsNoLists() {
        let defaults = Testsuite.defaults("adblock-test")
        let settings = WebAdBlockSettings(defaults: defaults)
        #expect(settings.isEnabled(forService: "slack"))
        settings.setEnabled(false, forService: "slack")
        #expect(!settings.isEnabled(forService: "slack"))
        #expect(settings.isEnabled(forService: "teams"))
        settings.globalEnabled = false
        #expect(!settings.isEnabled(forService: "teams"))
        let reloaded = WebAdBlockSettings(defaults: defaults)
        #expect(!reloaded.globalEnabled)
        #expect(reloaded.isEnabled(forService: "slack") == false)
        #expect(WebAdBlockSettings.normalizedDomain(" https://Kundenportal.de/pfad ") == "kundenportal.de")
        #expect(WebAdBlockSettings.normalizedDomain("*.firma.de") == "firma.de")
        #expect(WebAdBlockSettings.normalizedDomain("keine domain") == nil)
    }

    @Test func cacheIdentifierFollowsTheRuleContent() {
        let one = WebAdBlocker.identifier(index: 0, json: "[]")
        #expect(one == WebAdBlocker.identifier(index: 0, json: "[]"))
        #expect(one != WebAdBlocker.identifier(index: 0, json: "[{}]"))
        #expect(one != WebAdBlocker.identifier(index: 1, json: "[]"))
    }

    @Test func exceptionListStaysWithinTheWebKitDomainLimit() {
        let many = (1...80).map { "kunde\($0).example" }
        let host = "doubleclick.net"
        let lists = WebAdBlocker.encodedLists(hosts: [host], exceptions: many)
        let data = Data(lists[0].utf8)
        let decoded = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        let domains = (decoded.last?["trigger"] as? [String: Any])?["if-domain"] as? [String] ?? []
        #expect(domains.count <= 100)
        #expect(domains.contains("*accounts.google.com"))
        #expect(domains.contains("*kunde1.example"))
        // The settings layer caps what a person can type, so the rule stays valid too.
        let defaults = Testsuite.defaults("adblock-cap")
        let settings = WebAdBlockSettings(defaults: defaults)
        settings.setExceptions(many, forService: "custom")
        #expect(settings.exceptions(forService: "custom").count == 50)
    }

    /// The real WebKit has to accept the bundled rules; an invalid resource type would fail the whole list.
    @Test func bundledRulesCompile() async throws {
        let source = try #require(WebAdBlocker.source())
        let lists = WebAdBlocker.encodedLists(hosts: source.hosts, exceptions: [])
        let store: WKContentRuleListStore = WKContentRuleListStore.default()
        for (index, json) in lists.enumerated() {
            let identifier = "messingno-test-\(index)-\(UUID().uuidString)"
            let list = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json)
            #expect(list != nil)
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }
}
