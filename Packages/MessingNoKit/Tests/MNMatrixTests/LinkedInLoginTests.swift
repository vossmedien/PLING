import Foundation
import Testing
@testable import MNMatrix

/// The provisioning answer of the LinkedIn bridge, invented for the lab: three request-header fields of its
/// cookie login. No server, no LinkedIn account and no real cookie is involved.
private final class LinkedInProvisioningStub: URLProtocol {
    static let step = """
    {"type":"cookies","login_id":"login-labor","step_id":"fi.mau.linkedin.cookies",
     "instructions":"Enter a JSON object with your cookies, or a cURL command copied from browser devtools.",
     "cookies":{"url":"https://www.linkedin.com/login","fields":[
       {"id":"cookie_header","required":true,"sources":[{"type":"request_header","name":"Cookie"}]},
       {"id":"x_li_track","required":true,"sources":[{"type":"request_header","name":"x-li-track"}]},
       {"id":"x_li_page_instance","required":true,"sources":[{"type":"request_header","name":"x-li-page-instance"}]}
     ]}}
    """

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let body: String
        if path.hasSuffix("/login/flows") {
            body = #"{"flows":[{"id":"cookies","name":"Cookies","description":"Log in with LinkedIn cookies"}]}"#
        } else if path.contains("/login/start/cookies") {
            body = Self.step
        } else {
            body = "{}"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor @Suite struct LinkedInLoginTests {
    @Test func theCookieFlowAppearsAsAFormWithInventedAnswers() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkedInProvisioningStub.self]
        var client = BridgeProvisioningClient(homeserver: URL(string: "https://hs.example.org")!,
                                               bridge: "linkedin",
                                               userID: "@labor:hs.example.org",
                                               accessToken: "labor-token")
        client.session = URLSession(configuration: configuration)

        let bridge = try #require(BridgeInfo.all.first { $0.id == "linkedin" })
        #expect(bridge.network == .linkedin)
        #expect(bridge.webDomains.contains("linkedin.com"))

        let model = BridgeLoginModel(bridge: bridge, client: client)
        await model.begin()
        // The sign-in window serves these headers itself; the hand form stays as the fallback below it.
        guard case .webLogin(let request) = model.phase else {
            Issue.record("Erwartet wurde das Anmeldefenster, war: \(model.phase)")
            return
        }
        #expect(request.headers.map(\.header) == ["cookie", "x-li-track", "x-li-page-instance"])
        model.useManualForm()
        guard case .input(let prompt, let fields) = model.phase else {
            Issue.record("Erwartet wurde das Eingabeformular, war: \(model.phase)")
            return
        }
        #expect(prompt?.contains("linkedin.com") == true)
        #expect(fields.map(\.id) == ["cookie_header", "x_li_track", "x_li_page_instance"])
        let allRequired = fields.allSatisfy { $0.isRequired }
        #expect(allRequired)
        // The full Cookie header is a session: the form must not show it in clear text.
        #expect(fields.first { $0.id == "cookie_header" }?.isSecret == true)
    }
}
