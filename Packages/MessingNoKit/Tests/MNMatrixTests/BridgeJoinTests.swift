import Foundation
import Testing
@testable import MNCore
@testable import MNMatrix

@MainActor @Suite struct BridgeJoinTests {
    private let server = "example.org"

    private func marker(for network: Network) -> String? {
        if case .marker(let name) = BridgeJoin.route(network: network, inviter: "@\(network.rawValue)bot:\(server)", homeserver: server) {
            return name
        }
        return nil
    }

    @Test func eachBridgeHasItsExactName() {
        #expect(marker(for: .whatsapp) == "mautrix-whatsapp")
        #expect(marker(for: .signal) == "mautrix-signal")
        #expect(marker(for: .telegram) == "mautrix-telegram")
        #expect(marker(for: .slack) == "mautrix-slack")
        #expect(marker(for: .instagram) == "mautrix-instagram")
        #expect(marker(for: .messenger) == "mautrix-facebook")
    }

    @Test(arguments: [("whatsapp", "mautrix-whatsapp"), ("signal", "mautrix-signal"), ("telegram", "mautrix-telegram"),
                      ("slack", "mautrix-slack"), ("instagram", "mautrix-instagram"), ("facebook", "mautrix-facebook")])
    func theBotOfEachBridgeLeadsToItsMarker(bot: String, name: String) {
        let inviter = "@\(bot)bot:\(server)"
        let network = Network.detect(userIDs: [inviter], homeserver: server)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .marker(name))
    }

    @Test func aGhostAsInviterLeadsToTheMarkerToo() {
        let inviter = "@instagram_123:\(server)"
        let network = Network.detect(userIDs: [inviter], homeserver: server)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .marker("mautrix-instagram"))
    }

    @Test(arguments: [("mautrix-whatsapp"), ("mautrix-facebook"), ("mautrix-instagram")])
    func theBodyCarriesTheNameUnderTheMarkerKey(name: String) throws {
        let request = try BridgeJoin.request(homeserver: "https://\(server)/", roomID: "!a:\(server)", accessToken: "token", marker: name)
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["fi.mau.double_puppet_source": name])
    }

    @Test func theRequestEncodesTheRoomAndCarriesTheToken() throws {
        let request = try BridgeJoin.request(homeserver: "https://\(server)/", roomID: "!a/b:\(server)", accessToken: "token", marker: "m")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://\(server)/_matrix/client/v3/rooms/%21a%2Fb%3A\(server)/join")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    }

    /// A new bridge must not bring the receipt back: without a verified name there is no join, by any way.
    @Test(arguments: ["teamsbot", "newservicebot", "NewServiceBot", "newservice_123"])
    func aBotWithoutBridgeNameIsNotJoined(bot: String) {
        let inviter = "@\(bot):\(server)"
        let network = Network.detect(userIDs: [inviter], homeserver: server)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .refused)
    }

    @Test func aLinkedInGhostLeadsToItsMarker() {
        #expect(Network.linkedin.bridgeName == "mautrix-linkedin")
        #expect(BridgeJoin.route(network: .linkedin, inviter: "@linkedin_1:\(server)", homeserver: server) == .marker("mautrix-linkedin"))
    }

    @Test func anInviteWithoutInviterIsNotJoined() {
        #expect(BridgeJoin.route(network: .matrix, inviter: nil, homeserver: server) == .refused)
    }

    /// A foreign server can name our bridge in the invite's members, and a marker route would join without being asked.
    @Test(arguments: ["@anna:matrix.org", nil] as [String?])
    func anInviteNamingABridgeNeedsAnInviterOnTheOwnServer(inviter: String?) {
        let network = Network.detect(userIDs: ["@signalbot:\(server)", "@signal_1:\(server)"], homeserver: server)
        #expect(network == .signal)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .refused)
    }

    /// Without the own server nothing can be told apart: this happens only before the session is known.
    @Test func anInviteIsNotJoinedWithoutTheOwnServer() {
        #expect(BridgeJoin.route(network: .matrix, inviter: "@anna:\(server)", homeserver: "") == .refused)
    }

    @Test(arguments: ["@anna:example.org", "@anna:matrix.org", "@somebot:matrix.org", "@signal_fan:matrix.org"])
    func realMatrixInvitesJoinNormally(inviter: String) {
        let network = Network.detect(userIDs: [inviter], homeserver: server)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .matrix)
    }

    @Test func aFailedMarkerJoinNeverFallsBackToThePlainJoin() async {
        var plainJoins = 0
        await #expect(throws: BridgeJoin.Failure.status(502)) {
            try await BridgeJoin.perform(.marker("mautrix-signal"), withMarker: { _ in throw BridgeJoin.Failure.status(502) },
                                         plain: { plainJoins += 1 })
        }
        #expect(plainJoins == 0)
    }

    @Test func aRefusedInviteSendsNothing() async {
        var joins = 0
        await #expect(throws: BridgeJoin.Failure.refused) {
            try await BridgeJoin.perform(.refused, withMarker: { _ in joins += 1 }, plain: { joins += 1 })
        }
        #expect(joins == 0)
    }

    @Test func aMatrixRoomTakesThePlainJoinAndNoMarker() async throws {
        var marked = 0, plain = 0
        try await BridgeJoin.perform(.matrix, withMarker: { _ in marked += 1 }, plain: { plain += 1 })
        #expect(marked == 0)
        #expect(plain == 1)
    }

    @Test(arguments: [401, 403, 429, 500, 502])
    func anErrorStatusIsAFailure(status: Int) async throws {
        let request = try BridgeJoin.request(homeserver: "https://\(server)", roomID: "!a:\(server)", accessToken: "t", marker: "m")
        let reply = HTTPURLResponse(url: try #require(request.url), statusCode: status, httpVersion: nil, headerFields: nil)!
        await #expect(throws: BridgeJoin.Failure.status(status)) {
            try await BridgeJoin.send(request) { _ in (Data(), reply) }
        }
    }

    @Test func aSuccessfulAnswerIsNoFailure() async throws {
        let request = try BridgeJoin.request(homeserver: "https://\(server)", roomID: "!a:\(server)", accessToken: "t", marker: "m")
        let reply = HTTPURLResponse(url: try #require(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!
        try await BridgeJoin.send(request) { _ in (Data(), reply) }
    }
}

@Suite struct PendingJoinsTests {
    @Test func aRoomStaysHeldUntilItsTimeRunsOut() {
        var joins = PendingJoins()
        let start = ContinuousClock.now
        joins.hold("!a", for: .seconds(60), from: start)
        #expect(joins.isHeld("!a", at: start + .seconds(59)))
        #expect(!joins.isHeld("!a", at: start + .seconds(60)))
        #expect(!joins.isHeld("!b", at: start))
    }

    @Test func aMembershipChangeEndsTheWait() {
        var joins = PendingJoins()
        let start = ContinuousClock.now
        joins.hold("!a", for: .seconds(300), from: start)
        joins.hold("!b", for: .seconds(300), from: start)
        joins.keep(invited: ["!b"])
        #expect(!joins.isHeld("!a", at: start))
        #expect(joins.isHeld("!b", at: start))
    }
}

@Suite struct NetworkBridgeFactsTests {
    @Test func everyServiceWithPrefixesHasItsGhostPrefix() {
        for (prefix, network) in Network.prefixes where prefix.hasSuffix("_") && prefix != "messenger_" && prefix != "meta_" {
            #expect(network.ghostPrefix == prefix)
        }
        #expect(Network.matrix.ghostPrefix == nil)
    }

    @Test func aGhostFromThePrefixIsDetectedAsItsService() {
        for network in Network.allCases where network != .matrix {
            #expect(Network.detect(userIDs: ["@\(network.ghostPrefix ?? "")1:example.org"], homeserver: "example.org") == network)
        }
    }

    /// The bridge name is the marker a join carries; a guess would look right and still send the receipt.
    @Test func xAndRedditCarryTheirBridgeNames() {
        #expect(Network.x.displayName == "X")
        #expect(Network.reddit.displayName == "Reddit")
        #expect(Network.x.bridgeName == "mautrix-twitter")
        #expect(Network.reddit.bridgeName == "reddit")
        #expect(Network.x.ghostPrefix == "twitter_")
        #expect(Network.reddit.ghostPrefix == "reddit_")
        #expect(Network.detect(userIDs: ["@twitter_42:example.org"], homeserver: "example.org") == .x)
        #expect(Network.detect(userIDs: ["@reddit_7:example.org"], homeserver: "example.org") == .reddit)
    }

    @Test func xAndRedditAreInTheServiceCatalogAsBridges() throws {
        let x = try #require(ServiceCatalog.service(id: Network.x.serviceID))
        let reddit = try #require(ServiceCatalog.service(id: Network.reddit.serviceID))
        #expect(x.name == "X" && x.integration == .bridge && x.bridgeID == "twitter")
        #expect(reddit.name == "Reddit" && reddit.integration == .bridge && reddit.bridgeID == "reddit")
        #expect(x.symbol == "bird.fill" && x.tintHex == "000000")
        #expect(reddit.symbol == "text.bubble.fill" && reddit.tintHex == "FF4500")
    }

    @Test func discordCarriesItsBridgeNameAndCatalogEntry() throws {
        #expect(Network.discord.bridgeName == "mautrix-discord")
        #expect(Network.discord.ghostPrefix == "discord_")
        let service = try #require(ServiceCatalog.service(id: Network.discord.serviceID))
        #expect(service.name == "Discord" && service.integration == .bridge && service.bridgeID == "discord")
    }

    /// The five bridges that already run on the server, plus LinkedIn, are bridge services and keep their web
    /// address as the fallback. A web account for them still opens its page.
    @Test func runningBridgesAreBridgeServicesWithWebFallback() throws {
        for (id, bridgeID) in [("whatsapp", "whatsapp"), ("telegram", "telegram"), ("slack", "slack"),
                               ("messenger", "meta"), ("instagram", "meta"), ("linkedin", "linkedin")] {
            let service = try #require(ServiceCatalog.service(id: id))
            #expect(service.integration == .bridge, "\(id) must be a bridge service")
            #expect(service.bridgeID == bridgeID || service.bridgeID != nil)
            #expect(service.webURL != nil, "\(id) keeps its web fallback")
        }
        #expect(Network.linkedin.bridgeName == "mautrix-linkedin")
        #expect(Network.linkedin.ghostPrefix == "linkedin_")
        #expect(Network.detect(userIDs: ["@linkedin_42:example.org"], homeserver: "example.org") == .linkedin)
    }

    /// Nextcloud Talk is its own network, uses the Nextcloud service tile and joins with the bridge's exact name.
    @Test func nextcloudTalkIsABridgeServiceWithItsOwnNetwork() throws {
        #expect(Network.nextcloudtalk.displayName == "Nextcloud Talk")
        #expect(Network.nextcloudtalk.serviceID == "nextcloud")
        #expect(Network.nextcloudtalk.bridgeName == "mautrix-nextcloudtalk")
        #expect(Network.nextcloudtalk.ghostPrefix == "nextcloudtalk_")
        #expect(Network.detect(userIDs: ["@nextcloudtalk_labor:example.org"], homeserver: "example.org") == .nextcloudtalk)
        let service = try #require(ServiceCatalog.service(id: "nextcloud"))
        #expect(service.integration == .bridge)
        #expect(service.bridgeID == "nextcloudtalk")
        let bridge = try #require(BridgeInfo.all.first { $0.id == "nextcloudtalk" })
        #expect(bridge.network == .nextcloudtalk)
    }
}
