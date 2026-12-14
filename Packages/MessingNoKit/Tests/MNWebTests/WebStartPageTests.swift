import Foundation
import MNCore
import Testing
@testable import MNWeb

@Suite struct WebStartPageTests {
    @Test func accountAddressWinsOverTheCatalog() {
        let own = Account(serviceID: "custom", displayName: "Eigene Wolke", url: URL(string: "https://labor.invalid/talk")!)
        #expect(WebStartPage.target(for: own) == URL(string: "https://labor.invalid/talk"))
    }

    @Test func catalogAddressIsTheFallback() {
        let teams = Account(serviceID: "teams", displayName: "Teams")
        #expect(WebStartPage.target(for: teams) == ServiceCatalog.service(id: "teams")?.webURL)
        #expect(ServiceCatalog.service(id: "nextcloud")?.webURL == nil) // Talk address comes with the account
    }

    @Test func samePageIgnoresSlashQueryAndScheme() {
        let start = URL(string: "https://teams.cloud.microsoft")!
        #expect(WebStartPage.isAtStart(current: URL(string: "https://teams.cloud.microsoft/")!, start: start))
        #expect(WebStartPage.isAtStart(current: URL(string: "http://teams.cloud.microsoft/?x=1#y")!, start: start))
        #expect(!WebStartPage.isAtStart(current: URL(string: "https://teams.cloud.microsoft/v2/")!, start: start))
        #expect(!WebStartPage.isAtStart(current: URL(string: "https://example.org/")!, start: start))
        #expect(!WebStartPage.isAtStart(current: nil, start: start))
        #expect(!WebStartPage.isAtStart(current: start, start: nil))
    }

    @Test func aDifferentPortIsADifferentPage() {
        let start = URL(string: "http://127.0.0.1:8080/apps/spreed/")!
        #expect(WebStartPage.isAtStart(current: URL(string: "http://127.0.0.1:8080/apps/spreed")!, start: start))
        #expect(!WebStartPage.isAtStart(current: URL(string: "http://127.0.0.1:9090/apps/spreed")!, start: start))
    }

    @Test func homeTargetFollowsTheResolvedTalkAddress() {
        let account = Account(serviceID: "custom", displayName: "Wolke", url: URL(string: "https://wolke.invalid/")!)
        let talk = URL(string: "https://wolke.invalid/apps/spreed/")!
        #expect(WebStartPage.isAtStart(current: talk, start: talk))
        #expect(!WebStartPage.isAtStart(current: URL(string: "https://wolke.invalid/apps/spreed/raum/1")!, start: talk))
    }
}
