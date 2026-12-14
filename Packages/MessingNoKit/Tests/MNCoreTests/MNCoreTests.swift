import Foundation
import Testing
@testable import MNCore

@Suite struct UnreadParserTests {
    @Test(arguments: [
        ("(13) Nachrichten | LinkedIn", 13),
        ("(8) Instagram • Nachrichten", 8),
        ("[3] Mattermost", 3),
        ("WhatsApp (4)", 4),
        ("Slack (2 neue)", 2),
        ("(1) Chat | Townhall | Microsoft Teams", 1),
        ("* general (Channel) - Amyla - Slack", 1),
        ("Telegram", 0),
        ("Meeting (2024)", 0),
        ("2026 - Planung", 0),
        ("5 • WhatsApp", 5),
    ])
    func parsesTitles(title: String, expected: Int) {
        #expect(UnreadParser.count(fromTitle: title) == expected)
    }

    @Test func emptyTitleIsUnknown() {
        #expect(UnreadParser.count(fromTitle: "") == nil)
    }
}

@Suite struct AccountTests {
    @Test func validationTrimsAndRequiresName() throws {
        let ok = try Account(serviceID: "slack", displayName: "  Amyla  ").validated()
        #expect(ok.displayName == "Amyla")
        #expect(throws: AccountValidationError.emptyName) { try Account(serviceID: "slack", displayName: "  ").validated() }
    }

    @Test func selfHostedServiceNeedsHTTPSURL() {
        #expect(throws: AccountValidationError.missingURL) { try Account(serviceID: "mattermost", displayName: "Orga").validated() }
        #expect(throws: AccountValidationError.insecureURL) {
            try Account(serviceID: "mattermost", displayName: "Orga", url: URL(string: "http://chat.example.com")).validated()
        }
    }

    @Test func normalizesURLs() {
        #expect(Account.normalizedURL(from: "chat.orgacard.de")?.absoluteString == "https://chat.orgacard.de")
        #expect(Account.normalizedURL(from: "https://x.example.com/team") != nil)
        // Loopback is the one place where the app accepts a bare host without a dot (lab).
        #expect(Account.normalizedURL(from: "localhost")?.host == "localhost")
        #expect(Account.normalizedURL(from: "intranet") == nil)
        #expect(Account.normalizedURL(from: "  ") == nil)
    }

    @Test func repositoryRoundTrip() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mn-\(UUID().uuidString)/accounts.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let repo = FileAccountRepository(fileURL: file)
        #expect(try repo.load().isEmpty)
        let accounts = [Account(serviceID: "slack", displayName: "A"), Account(serviceID: "teams", displayName: "B", sleepAfterMinutes: 15)]
        try repo.save(accounts)
        #expect(try repo.load() == accounts)
    }
}

@Suite struct ServiceCatalogTests {
    @Test func idsAreUnique() {
        #expect(Set(ServiceCatalog.all.map(\.id)).count == ServiceCatalog.all.count)
    }
}
