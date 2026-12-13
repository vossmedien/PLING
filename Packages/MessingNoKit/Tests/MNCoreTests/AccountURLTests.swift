import Foundation
import MNCore
import Testing

@Suite struct AccountURLTests {
    @Test func loginRequiresAnExplicitSecureServer() {
        #expect(Account.homeserverURL(" https://example.org:8448 ")?.host == "example.org")
        for value in ["example.org", "http://example.org", "https:///empty", "https://demo@example.org",
                      "https://example.org?x=1", "https://example.org/#path"] {
            #expect(Account.homeserverURL(value) == nil)
        }
    }

    @Test func rejectCredentialsBeforeWritingAnyAccount() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = path.appendingPathComponent("accounts.json")
        let repository = FileAccountRepository(fileURL: file)
        defer { try? FileManager.default.removeItem(at: path) }
        let secure = Account(serviceID: "custom", displayName: "Web", url: URL(string: "https://example.org/chat"))
        try repository.save([secure])
        for raw in ["https://demo@example.org", "https://example.org/?access_token=test", "https://example.org/#code=test"] {
            var invalid = secure
            invalid.url = try #require(URL(string: raw))
            #expect(throws: AccountValidationError.insecureURL) { try invalid.validated() }
            #expect(throws: AccountValidationError.insecureURL) { try repository.save([secure, invalid]) }
            #expect(try repository.load() == [secure])
        }
    }
}
