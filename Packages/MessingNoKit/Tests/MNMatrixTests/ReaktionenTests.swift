import MNCore
import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@Suite struct ReaktionsregelTests {
    @Test func serviceDefaultsKeepOneReactionAtFourServices() {
        for network in [Network.whatsapp, .signal, .messenger, .instagram] {
            let regel = Reaktionsregel.regel(network: network, bridge: nil)
            #expect(regel.umfang == .eine, "\(network)")
            #expect(regel.hinweis?.contains(network.displayName) == true)
        }
        for network in [Network.telegram, .slack, .matrix] {
            #expect(Reaktionsregel.regel(network: network, bridge: nil).umfang == .mehrere, "\(network)")
        }
    }

    @Test func bridgeCanDenyReactions() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: false))
        let regel = Reaktionsregel.regel(network: .whatsapp, bridge: bridge)
        #expect(regel.umfang == .keine)
        #expect(!regel.verfuegbar)
        #expect(regel.hinweis?.contains("keine Reaktionen") == true)
    }

    @Test func bridgeCountOneMeansReplace() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 1))
        let regel = Reaktionsregel.regel(network: .telegram, bridge: bridge)
        #expect(regel.umfang == .eine)
        #expect(regel.hoechstens == 1)
    }

    @Test func bridgeCountAboveOneStaysSeveral() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 3))
        let regel = Reaktionsregel.regel(network: .telegram, bridge: bridge)
        #expect(regel.umfang == .mehrere)
        #expect(regel.hinweis?.contains("3") == true)
    }

    @Test func allowedListRestrictsTheBarAndSaysSo() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 3,
                                                                 allowedReactions: ["👍", "❤️", "😂"]))
        let regel = Reaktionsregel.regel(network: .telegram, bridge: bridge)
        #expect(regel.erlaubte == ["👍", "❤️", "😂"])
        #expect(regel.erlaubt("👍"))
        #expect(!regel.erlaubt("🍕"))
        #expect(regel.hinweis?.contains("👍 ❤️ 😂") == true)
    }

    @Test func missingFeatureFlagKeepsTheServiceDefault() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures())
        #expect(Reaktionsregel.regel(network: .whatsapp, bridge: bridge).umfang == .eine)
        #expect(Reaktionsregel.regel(network: .telegram, bridge: bridge).umfang == .mehrere)
    }

    @Test func readsReactionFlagsFromTheBridgeEvent() {
        let content: [String: Any] = [
            "reaction": "partial",
            "reaction_count": 1,
            "allowed_reactions": ["👍", "❤️"],
            "custom_emoji_reactions": true,
        ]
        let features = BridgeRoomFetch.features(in: content)
        #expect(features.reaction == true)
        #expect(features.reactionCount == 1)
        #expect(features.allowedReactions == ["👍", "❤️"])
        #expect(features.customEmojiReactions == true)
    }

    @Test func unsupportedReactionLevelReadsAsNo() {
        let content: [String: Any] = ["reaction": "unsupported"]
        #expect(BridgeRoomFetch.features(in: content).reaction == false)
    }

    @Test func storedIndexFromBeforeKeepsItsRooms() throws {
        let alt = #"{"type":"dm","userBlocked":false,"messageRequest":false}"#
        let info = try JSONDecoder().decode(BridgeRoomInfo.self, from: Data(alt.utf8))
        #expect(info.features == nil)
        #expect(info.type == .dm)
    }
}

@Suite struct ReaktionsgrenzenTests {
    @Test func baseAllowanceCoversItsSkinTones() {
        let regel = Reaktionsregel(umfang: .mehrere, erlaubte: ["👍"])
        #expect(regel.erlaubt("👍"))
        #expect(regel.erlaubt("👍🏽"))
        #expect(!regel.erlaubt("❤️"))
    }

    @Test func aToneSpecificAllowanceDoesNotCoverTheBase() {
        let regel = Reaktionsregel(umfang: .mehrere, erlaubte: ["👍🏽"])
        #expect(regel.erlaubt("👍🏽"))
        #expect(!regel.erlaubt("👍"))
        #expect(!regel.erlaubt("👍🏿"))
    }

    @Test func variationSelectorDoesNotDecideTheAllowance() {
        #expect(Reaktionsregel(umfang: .mehrere, erlaubte: ["❤"]).erlaubt("❤️"))
        #expect(Reaktionsregel(umfang: .mehrere, erlaubte: ["❤️"]).erlaubt("❤"))
    }
}

@MainActor
@Suite struct ReaktionssendeTests {
    private struct Sendefehler: LocalizedError {
        var errorDescription: String? { "Netz weg" }
    }

    @Test func aFailedSendIsReportedAndNotCounted() async {
        var gezaehlt: [String] = []
        let meldung = await Reaktionssende.ausfuehren(schluessel: "👍", eigeneVorher: false,
                                                      senden: { _ in throw Sendefehler() },
                                                      zaehlen: { gezaehlt.append($0) })
        #expect(meldung == "Reaktion nicht gesendet: Netz weg")
        #expect(gezaehlt.isEmpty)
    }

    @Test func aNewPickCountsAndRemovingDoesNot() async {
        var gezaehlt: [String] = []
        let neu = await Reaktionssende.ausfuehren(schluessel: "👍", eigeneVorher: false,
                                                  senden: { _ in }, zaehlen: { gezaehlt.append($0) })
        #expect(neu == nil)
        #expect(gezaehlt == ["👍"])

        let entfernt = await Reaktionssende.ausfuehren(schluessel: "👍", eigeneVorher: true,
                                                       senden: { _ in }, zaehlen: { gezaehlt.append($0) })
        #expect(entfernt == nil)
        #expect(gezaehlt == ["👍"])
    }
}

@MainActor
@Suite struct ReaktionenAbmeldenTests {
    @Test func signingOutRemovesTheDeviceFrequency() async throws {
        let suite = Testsuite.name("reaktionen-abmelden")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let haeufigkeit = Reaktionshaeufigkeit(defaults: defaults)
        haeufigkeit.zaehlen("👍")
        #expect(defaults.object(forKey: Reaktionshaeufigkeit.schluessel) != nil)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-reaktionen-\(UUID().uuidString)")
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {})).mitEigenenCaches()
        await inbox.logout()

        #expect(defaults.object(forKey: Reaktionshaeufigkeit.schluessel) == nil)
    }
}

/// The same allowed set the UI shows is enforced in the send path. A disallowed new reaction is refused before the
/// network; removing an own reaction stays possible.
@Suite @MainActor struct ReaktionsfreigabeImModellTests {
    private func modell(_ bridge: BridgeRoomInfo?, netzwerk: Network = .whatsapp) -> ConversationModel {
        let summary = RoomSummary(id: "!labor", name: "Labor", network: netzwerk, preview: "")
        return ConversationModel(labRoomID: "!labor", summary: summary, rows: [], bridge: bridge)
    }

    private func nachricht(eigene: [String] = []) -> ChatMessage {
        ChatMessage(id: "n1", eventID: "n1", senderID: "@mira:labor", senderName: "Mira", body: "Hallo",
                    kind: .text, timestamp: Date(), isOwn: false,
                    reactions: eigene.map { .init(key: $0, count: 1, mine: true) })
    }

    @Test func aDisallowedNewReactionIsRejectedBeforeTheNetwork() async {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 1,
                                                                allowedReactions: ["👍"]))
        let model = modell(bridge)
        await model.toggleReaction("😂", on: nachricht())
        #expect(model.errorMessage?.contains("👍") == true)
    }

    @Test func anAllowedReactionReachesTheSendPath() async {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 1,
                                                                allowedReactions: ["👍"]))
        let model = modell(bridge)
        await model.toggleReaction("👍", on: nachricht())
        // The lab model has no timeline, so the rule passed and only the send path is missing.
        #expect(model.errorMessage?.contains("noch nicht reagieren") == true)
    }

    @Test func removingAnOwnReactionStaysAllowed() async {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: true, reactionCount: 1,
                                                                allowedReactions: ["👍"]))
        let model = modell(bridge)
        await model.toggleReaction("😂", on: nachricht(eigene: ["😂"]))
        #expect(model.errorMessage?.contains("noch nicht reagieren") == true)
    }

    /// „Du“ leads once, also when the own bridge login set the reaction; unknown members keep their localpart (#106).
    @Test func namesWhoReacted() {
        let model = modell(nil)
        model.eigeneGhosts = ["@whatsapp_ich:labor"]
        let fremd = ChatMessage.Reaction(key: "👍", count: 2, mine: false, senders: ["@mira:labor", "@tom:labor"])
        #expect(model.reaktionsNamen(fremd) == ["mira", "tom"])
        let eigen = ChatMessage.Reaction(key: "👍", count: 3, mine: true, senders: ["@mira:labor", "Du", "@whatsapp_ich:labor"])
        #expect(model.reaktionsNamen(eigen) == ["Du", "mira"])
        #expect(model.reaktionsNamen(.init(key: "👍", count: 1, mine: false)).isEmpty)
    }

    @Test func aRoomWithoutReactionsIsRejected() async {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(reaction: false))
        let model = modell(bridge)
        await model.toggleReaction("👍", on: nachricht())
        #expect(model.errorMessage?.contains("keine Reaktionen") == true)
    }
}
