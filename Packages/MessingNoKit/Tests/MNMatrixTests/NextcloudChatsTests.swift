import Foundation
import Testing
@testable import MNCore
@testable import MNMatrix

/// Nextcloud Talk showed no chats although the bridge had created six portals (7.11.2026). Invented rooms only.
/// Cause: the bridge imports no history, so every portal is empty, and the list draws no room without a message.
private let server = "hs.invalid"

private func talkRoom(_ id: String, latest: LatestFact = .none, invite: Bool = false, network: Network = .nextcloudtalk) -> RoomSummary {
    let prefix = network.ghostPrefix ?? "kein_"
    let facts = RoomFacts(homeserver: server, name: "Konversation \(id)", topic: nil, isInvite: invite, isDirectFlag: false,
                          inviter: "@\(network.rawValue)bot:\(server)", heroes: ["@\(prefix)abc-users-anna:\(server)"],
                          serviceMembers: ["@\(network.rawValue)bot:\(server)"], joinedMembers: 3, memberEstimate: 3,
                          canSend: true, bridgeType: nil, latest: latest)
    var room = RoomSummary(id: id, name: id, network: network, preview: "", isInvite: invite)
    room.apply(RoomClassifier.classify(facts))
    return room
}

@Suite struct NextcloudChatsTests {
    // Case 4: the first event is only a join or a bridge notice. Case 3: the room is empty at the start.
    @Test(arguments: [LatestFact.none, .nonMessage(Date(timeIntervalSince1970: 1_800_000_000)),
                      .invite(Date(timeIntervalSince1970: 1_800_000_000))])
    func aJoinedTalkRoomWithoutAMessageIsListed(latest: LatestFact) {
        let room = talkRoom("t", latest: latest)
        #expect(room.network == .nextcloudtalk && room.timestamp == nil)
        #expect(room.section == .active && room.section.appearsInList)
        #expect(room.rowLine == "Nextcloud Talk")
    }

    @Test func aTalkRoomWithAMessageKeepsItsPlaceAbovePlainOnes() {
        let message = LatestFact.message(LastMessage(date: Date(timeIntervalSince1970: 1_800_000_000), preview: "Hallo",
                                                     sender: "Anna", isOwn: false))
        let rooms = [talkRoom("leer"), talkRoom("mit", latest: message)]
        let order = InboxOrder.sorted(rooms, section: \.section, date: \.timestamp, id: \.id)
        #expect(order.map(\.id) == ["mit", "leer"])
    }

    @Test func otherServicesStillKeepEmptyRoomsOutOfTheList() {
        for network in Network.allCases where network != .nextcloudtalk && network != .matrix {
            #expect(talkRoom("r", network: network).section == .noMessages)
        }
    }

    @Test func anInviteNeverGetsARow() {
        #expect(talkRoom("i", invite: true).section == .noMessages)
    }

    // Case 1: the invites of the Talk bridge are joined like those of the other bridges, with the verified name.
    @Test(arguments: ["@nextcloudtalkbot:hs.invalid", "@nextcloudtalk_abc-users-anna:hs.invalid"])
    func aTalkInviteFromTheOwnBridgeIsJoinedWithItsMarker(inviter: String) {
        let network = Network.detect(userIDs: [inviter], homeserver: server)
        #expect(network == .nextcloudtalk)
        #expect(BridgeJoin.route(network: network, inviter: inviter, homeserver: server) == .marker("mautrix-nextcloudtalk"))
    }

    @Test func aTalkInviteFromAForeignServerIsNotJoined() {
        let network = Network.detect(userIDs: ["@nextcloudtalkbot:\(server)"], homeserver: server)
        #expect(BridgeJoin.route(network: network, inviter: "@nextcloudtalkbot:evil.invalid", homeserver: server) == .refused)
    }

    // Case 2: a Talk room no known login names is not an orphan on a guess.
    @Test func aTalkRoomWithoutAKnownLoginIsNotHiddenWithoutProof() {
        #expect(!BridgeCleanupRule.waiseBelegt(login: nil, fremd: false, dienstBeendet: false, bekannteLogins: [], belegt: { _ in true }))
        #expect(!BridgeCleanupRule.waiseBelegt(login: nil, fremd: false, dienstBeendet: false,
                                               bekannteLogins: ["nextcloudtalk/abc"], belegt: { _ in false }))
    }
}
