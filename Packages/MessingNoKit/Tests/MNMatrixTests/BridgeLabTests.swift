import Foundation
import Testing
@testable import MNMatrix

/// Drives the real `BridgeLoginModel` against a locally running bridge. Skipped unless the lab names a
/// homeserver, a user and a token: a normal test run must not pretend to have checked a real bridge.
///
/// ```
/// MN_LAB_HOMESERVER=http://127.0.0.1:28110 MN_LAB_USER=@labuser:xrd-lab.local \
/// MN_LAB_TOKEN=<token> swift test --filter BridgeLabTests
/// ```
@MainActor @Suite struct BridgeLabTests {
    private nonisolated static var lab: (homeserver: URL, user: String, token: String)? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["MN_LAB_HOMESERVER"], let homeserver = URL(string: raw),
              let user = env["MN_LAB_USER"], let token = env["MN_LAB_TOKEN"] else { return nil }
        return (homeserver, user, token)
    }

    private func model(_ bridgeID: String) throws -> BridgeLoginModel {
        let lab = try #require(Self.lab)
        let bridge = try #require(BridgeInfo.all.first { $0.id == bridgeID })
        let client = BridgeProvisioningClient(homeserver: lab.homeserver, bridge: bridgeID,
                                              userID: lab.user, accessToken: lab.token)
        return BridgeLoginModel(bridge: bridge, client: client)
    }

    /// mautrix-twitter at `d4c7abc`: the flow list and the hand form for X's two cookies.
    @Test(.enabled(if: BridgeLabTests.lab != nil))
    func xReachesItsCookieFormOnTheRunningBridge() async throws {
        let model = try model("twitter")
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else {
            Issue.record("kein Flow-Angebot: \(model.phase)"); return
        }
        #expect(flows.map(\.id) == ["cookies", "password"])
        await model.choose(try #require(flows.first { $0.id == "cookies" }))
        guard case .input(let prompt, let fields) = model.phase else {
            Issue.record("kein Cookie-Formular: \(model.phase)"); return
        }
        #expect(fields.map(\.id) == ["ct0", "auth_token"])
        #expect(fields.map(\.label) == ["Cookie „ct0“", "Cookie „auth_token“"])
        #expect(prompt?.contains("x.com") == true)
        model.cancel()
    }

    /// beeper/reddit at `62e8dec`: one flow, so the bridge goes straight to username and password.
    @Test(.enabled(if: BridgeLabTests.lab != nil))
    func redditReachesItsPasswordFormOnTheRunningBridge() async throws {
        let model = try model("reddit")
        await model.begin()
        guard case .input(let prompt, let fields) = model.phase else {
            Issue.record("kein Passwortformular: \(model.phase)"); return
        }
        #expect(fields.map(\.id) == ["username", "password"])
        #expect(fields.map(\.label) == ["Benutzername", "Passwort"])
        #expect(prompt?.contains("Reddit") == true)
        model.cancel()
    }

    /// mautrix-discord at `786d320`: QR and email/password, while the token flows stay hidden.
    @Test(.enabled(if: BridgeLabTests.lab != nil))
    func discordReachesItsLoginFormsOnTheRunningBridge() async throws {
        let model = try model("discord")
        await model.begin()
        guard case .chooseFlow(let flows) = model.phase else {
            Issue.record("kein Flow-Angebot: \(model.phase)"); return
        }
        #expect(flows.map(\.id) == ["qr", "machine"])
        await model.choose(try #require(flows.first { $0.id == "machine" }))
        let fields: [BridgeLoginModel.Field]
        if case .input(_, let shown) = model.phase { fields = shown } else {
            Issue.record("kein Passwortformular: \(model.phase)"); return
        }
        #expect(fields.map(\.id) == ["username_or_phone", "password"])
        model.cancel()
    }
}
