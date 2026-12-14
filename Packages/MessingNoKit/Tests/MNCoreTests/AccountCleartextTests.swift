import Foundation
import Testing
@testable import MNCore

@Suite struct AccountCleartextTests {
    private func account(_ raw: String) -> Account {
        Account(serviceID: "custom", displayName: "Labor", url: URL(string: raw))
    }

    @Test func httpsIsAlwaysAllowed() throws {
        _ = try account("https://cloud.example.com").validated()
        _ = try account("https://192.168.1.10").validated()
    }

    @Test func cleartextIsOnlyAllowedForLoopback() {
        #expect(throws: AccountValidationError.insecureURL) {
            try account("http://cloud.example.com").validated()
        }
        #expect(throws: AccountValidationError.insecureURL) {
            try account("http://192.168.1.10").validated()
        }
        #expect(throws: AccountValidationError.insecureURL) {
            try account("http://169.254.169.254").validated()
        }
        #expect(throws: Never.self) { try account("http://127.0.0.1:8080").validated() }
        #expect(throws: Never.self) { try account("http://localhost:8080").validated() }
        #expect(throws: Never.self) { try account("http://[::1]:8080").validated() }
    }

    @Test func normalizedURLKeepsLocalhostForTheLab() {
        #expect(Account.normalizedURL(from: "127.0.0.1:8080")?.absoluteString == "https://127.0.0.1:8080")
        #expect(Account.normalizedURL(from: "localhost")?.host == "localhost")
        #expect(Account.normalizedURL(from: "http://127.0.0.1:8080")?.scheme == "http")
        #expect(Account.normalizedURL(from: "cloud.example.com")?.scheme == "https")
    }

    @Test func loopbackHelperRejectsForeignHosts() {
        #expect(Account.isLoopbackHost("localhost"))
        #expect(Account.isLoopbackHost("app.localhost"))
        #expect(Account.isLoopbackHost("127.0.0.1"))
        #expect(Account.isLoopbackHost("::1"))
        #expect(!Account.isLoopbackHost("127.0.0.1.example.com"))
        #expect(!Account.isLoopbackHost("example.com"))
    }
}
