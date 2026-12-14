import Foundation
import Testing
@testable import MNWeb

@Suite struct SameSiteRedirectGuardTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func redirectsStayOnTheSite() {
        let base = url("https://cloud.example.com/status.php")
        #expect(SameSiteRedirectGuard.allowsRedirect(from: base, to: url("https://cloud.example.com/login")))
        #expect(SameSiteRedirectGuard.allowsRedirect(from: base, to: url("https://talk.cloud.example.com/login")))
    }

    @Test func foreignHostsAreRejected() {
        let base = url("https://cloud.example.com/status.php")
        #expect(!SameSiteRedirectGuard.allowsRedirect(from: base, to: url("https://evil.example.com/status.php")))
        #expect(!SameSiteRedirectGuard.allowsRedirect(from: base, to: url("https://cloud.example.com.evil.example/status.php")))
        #expect(!SameSiteRedirectGuard.allowsRedirect(from: base, to: url("http://169.254.169.254/latest/meta-data")))
    }

    @Test func httpsNeverDowngrades() {
        let base = url("https://cloud.example.com/status.php")
        #expect(!SameSiteRedirectGuard.allowsRedirect(from: base, to: url("http://cloud.example.com/status.php")))
        // The loopback lab may stay on plain HTTP.
        let lab = url("http://127.0.0.1:8080/status.php")
        #expect(SameSiteRedirectGuard.allowsRedirect(from: lab, to: url("http://127.0.0.1:8080/login")))
    }
}
