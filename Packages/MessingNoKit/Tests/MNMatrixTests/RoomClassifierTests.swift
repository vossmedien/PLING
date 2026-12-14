import Foundation
import Testing
@testable import MNMatrix

/// Invented rooms, shaped after the counts in docs/BRIDGE-WEG.md.
private let server = "hs.invalid"

private func facts(_ network: Network = .whatsapp, joined: Int, ghosts: Int = 1, service: Int = 1, topic: String? = nil, name: String = "Raum",
                   bridge: BridgeRoomType? = nil, direct: Bool = false, invite: Bool = false, canSend: Bool? = true) -> RoomFacts {
    let prefix = network.ghostPrefix ?? "kein_"
    let serviceMembers = (0..<service).map { "@\(prefix)dienst\($0):\(server)" }
    return RoomFacts(homeserver: server, name: name, topic: topic, isInvite: invite, isDirectFlag: direct, inviter: nil,
                     heroes: (0..<ghosts).map { "@\(prefix)\($0):\(server)" }, serviceMembers: serviceMembers,
                     joinedMembers: joined, memberEstimate: joined, canSend: canSend, bridgeType: bridge)
}

private func summary(_ facts: RoomFacts, id: String = "!raum", unread: Int = 0) -> RoomSummary {
    var room = RoomSummary(id: id, name: facts.name, network: .matrix, preview: "", unread: unread, mentions: unread, isInvite: facts.isInvite)
    room.apply(RoomClassifier.classify(facts))
    return room
}

private func kind(_ facts: RoomFacts) -> ChatKind { RoomClassifier.classify(facts).kind }

@Suite struct RoomClassifierTests {
    // MARK: One fixture per service

    @Test func aWhatsAppDirectChatIsFoundByTheDirectFilter() {
        // Two ghosts, only the bot among the service members: the count alone says group, the topic and m.bridge do not.
        for bridge in [BridgeRoomType.dm, nil] {
            let room = summary(facts(.whatsapp, joined: 4, ghosts: 2, topic: "WhatsApp private chat", bridge: bridge))
            #expect(room.network == .whatsapp)
            #expect(room.isDirect && !room.isGroup)
            #expect(InboxFilter.direct.apply([room]) == [room])
            #expect(InboxFilter.groups.apply([room]).isEmpty)
            #expect(room.notificationSource == "WhatsApp · Direkt")
        }
    }

    @Test func aWhatsAppGroupWithOneGhostStaysAGroup() {
        #expect(kind(facts(.whatsapp, joined: 3, ghosts: 1, bridge: .unspecified)) == .group)
    }

    @Test func aWhatsAppStatusRoomIsAFeedWithoutABadge() {
        let byTopic = summary(facts(.whatsapp, joined: 3, topic: "WhatsApp status updates from your contacts"), unread: 4)
        let byName = summary(facts(.whatsapp, joined: 3, name: "WhatsApp Status Broadcast"), unread: 4)
        for room in [byTopic, byName] {
            #expect(room.isStatusFeed)
            #expect(room.unread == 0 && room.mentions == 0)
        }
        let readOnly = facts(.whatsapp, joined: 300, topic: "WhatsApp status updates from your contacts", bridge: .unspecified, canSend: false)
        #expect(!summary(readOnly).isFollowedByDetection)
    }

    @Test func anInstagramDirectChatWithFourMembersIsDirect() {
        let room = summary(facts(.instagram, joined: 4, ghosts: 2, service: 2, bridge: .dm))
        #expect(room.isDirect && !room.isGroup)
        #expect(InboxFilter.direct.apply([room]) == [room])
    }

    @Test func aMessengerGroupInTheShapeOfADirectChatIsAGroup() {
        let room = summary(facts(.messenger, joined: 4, ghosts: 2, service: 2, bridge: .unspecified))
        #expect(room.isGroup && !room.isDirect)
        #expect(InboxFilter.direct.apply([room]).isEmpty)
        #expect(room.notificationSource == "Messenger · Gruppe · Raum")
    }

    @Test func anInviteIsNeverAFollowedChat() {
        let room = summary(facts(.messenger, joined: 300, ghosts: 2, service: 1, invite: true, canSend: false))
        #expect(room.isInvite)
        #expect(!room.isFollowedByDetection)
    }

    @Test func aSignalNoteToSelfIsDirect() {
        #expect(kind(facts(.signal, joined: 3, ghosts: 1, bridge: .dm)) == .direct)
    }

    @Test func aLargeSignalGroupIsAGroupAndFollowedOnlyByTheExistingRule() {
        let large = summary(facts(.signal, joined: 621, ghosts: 3, bridge: .unspecified))
        #expect(large.isGroup)
        #expect(large.isFollowedByDetection)
        let small = summary(facts(.signal, joined: 21, ghosts: 3, bridge: .unspecified))
        #expect(small.isGroup)
        #expect(!small.isFollowedByDetection)
    }

    @Test func aTelegramSpaceCountsAsGroupShouldItEverArrive() {
        #expect(kind(facts(.telegram, joined: 4, bridge: .space)) == .group)
    }

    @Test func aSlackGroupDMIsAGroup() {
        #expect(kind(facts(.slack, joined: 4, ghosts: 2, bridge: .groupDM)) == .group)
    }

    // MARK: Order of the rules

    @Test func mBridgeOutranksEveryOtherSign() {
        #expect(kind(facts(.whatsapp, joined: 4, ghosts: 2, topic: "private chat", bridge: .groupDM, direct: true)) == .group)
        #expect(kind(facts(.whatsapp, joined: 30, ghosts: 20, bridge: .dm)) == .direct)
    }

    @Test func aFollowedChatNeedsToBeAGroup() {
        #expect(!summary(facts(.telegram, joined: 40, ghosts: 3, bridge: .dm, canSend: false)).isFollowedByDetection)
        #expect(summary(facts(.telegram, joined: 40, ghosts: 3, bridge: .unspecified, canSend: false)).isFollowedByDetection)
    }

    @Test func mDirectDecidesWithoutMBridge() {
        #expect(kind(facts(.matrix, joined: 5, ghosts: 0, service: 0, direct: true)) == .direct)
    }

    @Test func withoutMBridgeABridgedRoomFallsBackOnTopicAndCount() {
        #expect(kind(facts(.whatsapp, joined: 4, ghosts: 2, topic: "WhatsApp Private Chat")) == .direct)
        #expect(kind(facts(.instagram, joined: 4, ghosts: 2, service: 2)) == .direct)
        #expect(kind(facts(.whatsapp, joined: 5, ghosts: 3)) == .group)
    }

    /// Why the fallback is not enough, and the index has to tell these apart: docs/BRIDGE-WEG.md, finding D.
    @Test func withoutMBridgeASmallGroupStillLooksDirect() {
        #expect(kind(facts(.messenger, joined: 4, ghosts: 2, service: 2)) == .direct)
        #expect(kind(facts(.messenger, joined: 4, ghosts: 2, service: 2, bridge: .unspecified)) == .group)
    }

    @Test func unknownMembersAreNoHintForADirectChat() {
        #expect(kind(facts(.whatsapp, joined: 0, ghosts: 1, service: 0)) == .other)
    }

    @Test func theFallbackIsForBridgedRoomsOnly() {
        let topic = "our private chat"
        #expect(kind(facts(.matrix, joined: 2, ghosts: 0, service: 0, topic: topic)) == .other)
        #expect(kind(facts(.matrix, joined: 3, ghosts: 0, service: 0, topic: topic)) == .group)
    }

    @Test func aGhostOfAnotherServerIsNotABridge() {
        var room = facts(.matrix, joined: 2, ghosts: 0, service: 0, topic: "private chat")
        room.heroes = ["@signal_fan:anderer.invalid"]
        let result = RoomClassifier.classify(room)
        #expect(result.network == .matrix)
        #expect(result.kind == .other)
    }

    @Test func theInviterNamesTheNetworkOfAnEmptyInvite() {
        var room = facts(.matrix, joined: 0, ghosts: 0, service: 0, invite: true)
        room.inviter = "@instagrambot:\(server)"
        #expect(RoomClassifier.classify(room).network == .instagram)
    }

    // MARK: The whole inbox

    /// The numbers of the comparison table, with m.bridge known, through the filters of the inbox.
    @Test func everyServiceAddsUpToItsPortals() {
        let portals: [(Network, direct: Int, group: Int, smallGroups: Int)] = [
            (.messenger, 20, 8, 5), (.instagram, 215, 2, 1), (.whatsapp, 171, 27, 2), (.signal, 2, 2, 0), (.telegram, 2, 13, 2),
        ]
        var rooms: [RoomSummary] = []
        var index = BridgeRoomIndex()
        for (network, direct, group, smallGroups) in portals {
            for number in 0..<direct {
                let id = "!\(network.rawValue)-d\(number)"
                index.set(.dm, for: id)
                rooms.append(summary(facts(network, joined: 4, ghosts: 2, bridge: .dm), id: id))
            }
            for number in 0..<group {
                let id = "!\(network.rawValue)-g\(number)"
                index.set(.unspecified, for: id)
                // The 10 groups with at most one foreign ghost look like direct chats by their members.
                let shape = number < smallGroups ? facts(network, joined: 4, ghosts: 2, service: 2, bridge: .unspecified)
                    : facts(network, joined: 9, ghosts: 7, bridge: .unspecified)
                rooms.append(summary(shape, id: id))
            }
        }
        let counts = BridgeRoomCounts(rooms: rooms, index: index)
        for (network, direct, group, _) in portals {
            let onService = rooms.filter { $0.network == network }
            #expect(InboxFilter.direct.apply(onService).count == direct, "\(network)")
            #expect(InboxFilter.groups.apply(onService).count == group, "\(network)")
            #expect(counts.rows[network] == .init(direct: direct, group: group, followed: 0, withoutBridgeType: 0), "\(network)")
        }
    }

    @Test func theCountSeparatesRoomsWithoutMBridge() {
        var index = BridgeRoomIndex()
        index.set(.dm, for: "!a")
        index.set(nil, for: "!b")
        let rooms = [summary(facts(.signal, joined: 4, ghosts: 2, bridge: .dm), id: "!a"),
                     summary(facts(.signal, joined: 3, ghosts: 2), id: "!b"),
                     summary(facts(.signal, joined: 300, ghosts: 9, bridge: .unspecified), id: "!c")]
        #expect(BridgeRoomCounts(rooms: rooms, index: index).rows[.signal] == .init(direct: 2, group: 1, followed: 1, withoutBridgeType: 2))
    }
}
