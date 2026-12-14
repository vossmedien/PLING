import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// Invented rooms, shaped after the counts in docs/BRIDGE-WEG.md.
private let server = "hs.invalid"
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func facts(_ network: Network = .instagram, latest: LatestFact, bridge: BridgeRoomType? = .dm, invite: Bool = false) -> RoomFacts {
    let prefix = network.ghostPrefix ?? "kein_"
    return RoomFacts(homeserver: server, name: "Raum", topic: nil, isInvite: invite, isDirectFlag: false, inviter: nil,
                     heroes: ["@\(prefix)1:\(server)"], serviceMembers: ["@\(prefix)dienst:\(server)"],
                     joinedMembers: 4, memberEstimate: 4, canSend: true, bridgeType: bridge, latest: latest)
}

private func room(_ id: String, _ network: Network = .instagram, latest: LatestFact, invite: Bool = false, unread: Int = 0,
                  pinned: Bool = false) -> RoomSummary {
    var room = RoomSummary(id: id, name: id, network: network, preview: "", unread: unread, isInvite: invite, isFavourite: pinned)
    room.apply(RoomClassifier.classify(facts(network, latest: latest, invite: invite)))
    return room
}

private func message(_ date: Date, own: Bool = false) -> LatestFact {
    .message(LastMessage(date: date, preview: "Hallo", sender: own ? "Du" : "Kontakt", isOwn: own))
}

private func ordered(_ rooms: [RoomSummary]) -> [RoomSummary] {
    InboxOrder.sorted(rooms, section: \.section, date: \.timestamp, id: \.id)
}

@Suite struct RoomActivityTests {
    // MARK: What the room list reports

    private let membership = TimelineItemContent.roomMembership(userId: "@ich:\(server)", userDisplayName: nil, change: .joined, reason: nil)
    private let text = TimelineItemContent.msgLike(content: MsgLikeContent(
        kind: .message(content: MessageContent(msgType: .text(content: TextMessageContent(body: "Hallo", formatted: nil)),
                                               body: "Hallo", isEdited: false, mentions: nil)),
        inReplyTo: nil, threadRoot: nil, threadSummary: nil))

    @Test func aMessageFromTheRoomListGivesTheTime() {
        let fact = LatestFact(.remote(timestamp: 1_000_000, sender: "@a:\(server)", isOwn: false, profile: .unavailable, content: text))
        guard case .message(let message) = fact else { Issue.record("no message"); return }
        #expect(message.date == Date(timeIntervalSince1970: 1000) && message.preview == "Hallo" && !message.isOwn)
        #expect(room("r", latest: fact).activity == .message(message.date))
        #expect(!fact.needsLookUp)
    }

    @Test func aLocalMessageIsTheUsersOwnAndGivesTheTime() {
        let fact = LatestFact(.local(timestamp: 2_000_000, sender: "@ich:\(server)", profile: .unavailable, content: text, state: .isSending))
        let summary = room("r", latest: fact, unread: 3)
        #expect(summary.activity == .message(Date(timeIntervalSince1970: 2000)))
        #expect(summary.isOwnLast && summary.lastSender == "Du" && summary.unread == 0)
    }

    @Test func aJoinGivesNoTimeAndNoPreview() {
        let fact = LatestFact(.remote(timestamp: 3_000_000, sender: "@ich:\(server)", isOwn: true, profile: .unavailable, content: membership))
        #expect(fact == .nonMessage(Date(timeIntervalSince1970: 3000)))
        let summary = room("r", latest: fact, unread: 2)
        #expect(summary.activity == .noMessage && summary.timestamp == nil && summary.preview.isEmpty && summary.lastSender == nil)
        // The first message of a new chat comes before the join: the user's own join hides no badge.
        #expect(!summary.isOwnLast && summary.unread == 2)
        #expect(fact.needsLookUp)
    }

    @Test func anInviteGivesNoTime() {
        let fact = LatestFact(.remoteInvite(timestamp: 4_000_000, inviter: nil, inviterProfile: .unavailable))
        #expect(fact == .invite(Date(timeIntervalSince1970: 4000)))
        #expect(room("r", latest: fact, invite: true).activity == .noMessage)
        #expect(fact.needsLookUp)
    }

    @Test func nothingFromTheRoomListGivesNoTime() {
        #expect(LatestFact(.none) == .none)
        #expect(room("r", latest: .none).activity == .noMessage)
    }

    @Test func whatALookUpFoundCountsLikeAMessage() {
        let found = room("r", latest: message(now.addingTimeInterval(-86_400), own: false))
        #expect(found.activity == .message(now.addingTimeInterval(-86_400)))
        #expect(found.preview == "Hallo" && found.lastSender == "Kontakt")
    }

    // MARK: The word "Einladung"

    @Test func onlyARoomNotJoinedSaysEinladung() {
        #expect(room("r", .messenger, latest: .invite(now), invite: true).rowLine == "Einladung")
        #expect(room("r", .messenger, latest: .none, invite: true).rowLine == "Einladung")
    }

    @Test func aLeftoverInviteInAJoinedRoomSaysNothingOfTheKind() {
        let leftover = room("r", .messenger, latest: .invite(now))
        #expect(!leftover.isInvite && leftover.preview.isEmpty)
        #expect(leftover.rowLine == "Messenger")
        #expect(!leftover.rowLine.contains("Einladung"))
    }

    @Test func aRowNamesTheLastMessage() {
        var group = room("r", .whatsapp, latest: message(now))
        group.isDirect = false
        #expect(group.rowLine == "Kontakt: Hallo")
    }

    // MARK: Sections and order

    @Test func messagesComeNewestFirstThenRoomsWithoutThenHistory() {
        var history = room("verlauf", latest: message(now.addingTimeInterval(-90_000)))
        history.isImported = true
        let rooms = [history, room("leer", latest: .none), room("alt", latest: message(now.addingTimeInterval(-500))),
                     room("beitritt", latest: .nonMessage(now)), room("neu", latest: message(now))]
        #expect(ordered(rooms).map(\.id) == ["neu", "alt", "leer", "beitritt", "verlauf"])
        #expect(ordered(rooms).map(\.section) == [.active, .active, .noMessages, .noMessages, .history])
    }

    @Test func aJoinDoesNotPutARoomInFront() {
        let joined = room("beitritt", latest: .nonMessage(now))
        let active = room("nachricht", latest: message(now.addingTimeInterval(-864_000)))
        #expect(ordered([joined, active]).map(\.id) == ["nachricht", "beitritt"])
    }

    @Test func equalOrMissingTimesStayInTheListOrderOverManyRuns() {
        let same = (0..<12).map { room("gleich\($0)", latest: message(now)) }
        let none = (0..<12).map { room("ohne\($0)", latest: $0.isMultiple(of: 2) ? .none : .nonMessage(now)) }
        let first = ordered(same + none)
        #expect(first.map(\.id) == (same + none).map(\.id))
        var again = first
        for _ in 0..<20 { again = ordered(again) }
        #expect(again.map(\.id) == first.map(\.id))
    }

    @Test func theIdDecidesWhatTheListCannot() {
        let order = InboxOrder.sorted(["b", "a", "a"], section: { _ in .active }, date: { _ in nil }, id: { $0 })
        #expect(order == ["b", "a", "a"])
    }

    @Test func pinnedRowsLeadTheirSectionWhenTheyGetMerged() {
        let rows = [room("neu", latest: message(now)), room("fest", latest: message(now.addingTimeInterval(-9000)), pinned: true)]
        let order = InboxOrder.sorted(rows, section: \.section, isPinned: \.isFavourite, date: \.timestamp, id: \.id)
        #expect(order.map(\.id) == ["fest", "neu"])
    }

    @Test func aPinnedChatAndAStatusFeedStayUpWithoutAMessage() {
        #expect(room("fest", latest: .none, pinned: true).section == .active)
        var status = room("status", .whatsapp, latest: .none)
        status.isStatusFeed = true
        #expect(status.section == .active)
    }

    @Test func theFiltersWorkAcrossTheSections() {
        var rooms = (0..<3).map { room("leer\($0)", latest: .none) } + [room("aktiv", latest: message(now))]
        rooms[1].isDirect = false
        rooms[1].isGroup = true
        #expect(InboxFilter.direct.apply(rooms).map(\.id) == ["leer0", "leer2", "aktiv"])
        #expect(InboxFilter.groups.apply(rooms).map(\.id) == ["leer1"])
        #expect(InboxFilter.groups.apply(rooms).first?.section == .noMessages)
    }

    // MARK: Import

    @Test func aBurstOfJoinsIsNoImport() {
        var rooms = (0..<25).map { room("r\($0)", latest: .nonMessage(now.addingTimeInterval(-7200)), unread: 1) }
        InboxModel.markImported(&rooms, now: now)
        #expect(rooms.allSatisfy { !$0.isImported && $0.section == .noMessages && $0.unread == 1 })
    }

    @Test func aBurstOfInvitesIsNoImportAndLeavesNoWord() {
        // 217 rooms joined with a `.remoteInvite` left over, all from one minute.
        var rooms = (0..<217).map { room("r\($0)", latest: .invite(now.addingTimeInterval(-7200))) }
        InboxModel.markImported(&rooms, now: now)
        #expect(ordered(rooms).count == 217)
        #expect(rooms.allSatisfy { !$0.isImported && $0.section == .noMessages && !$0.rowLine.contains("Einladung") })
    }

    @Test func aBurstOfMessagesStaysAnImport() {
        var rooms = (0..<20).map { room("r\($0)", latest: message(now.addingTimeInterval(-7200)), unread: 5) }
        InboxModel.markImported(&rooms, now: now)
        #expect(rooms.allSatisfy { $0.isImported && $0.section == .history && $0.unread == 0 })
    }

    @Test func importedRoomsWithRealTimesGoByTimeAmongTheChats() {
        let live = room("live", latest: message(now.addingTimeInterval(-3600)))
        // Spread over years, as the Meta import left them.
        var rooms = (0..<30).map { room("import\($0)", latest: message(now.addingTimeInterval(-Double($0 + 1) * 86_400 * 40))) }
        rooms.append(live)
        rooms.append(room("leer", latest: .none))
        InboxModel.markImported(&rooms, now: now)
        let order = ordered(rooms)
        #expect(order.first?.id == "live" && order.last?.id == "leer")
        #expect(order.dropLast().allSatisfy { !$0.isImported && $0.section == .active })
        #expect(order[1].id == "import0" && order[30].id == "import29")
    }

    // MARK: Where a chat opens

    @Test func aRoomOfAJoinBurstOpensByTheServersCountLikeAnyOther() {
        // Before step 3 the burst marked it imported: no badge, and the chat opened at its end.
        var rooms = (0..<25).map { index -> RoomSummary in
            var room = room("r\(index)", latest: .nonMessage(now.addingTimeInterval(-7200)), unread: 2)
            room.unreadOnServer = 300
            return room
        }
        InboxModel.markImported(&rooms, now: now)
        #expect(rooms.allSatisfy { ReadMarker.unreadAtOpen($0) == 300 })
    }

    @Test func aRoomWithoutUnreadOpensAtItsEndWhateverTheServerSays() {
        var read = room("r", latest: message(now.addingTimeInterval(-86_400)))
        read.unreadOnServer = 300
        #expect(ReadMarker.unreadAtOpen(read) == 0)
    }

    @Test func aRoomOfARealImportOpensAtItsEnd() {
        var rooms = (0..<20).map { index -> RoomSummary in
            var room = room("r\(index)", latest: message(now.addingTimeInterval(-7200)), unread: 2)
            room.unreadOnServer = 300
            return room
        }
        InboxModel.markImported(&rooms, now: now)
        #expect(rooms.allSatisfy { ReadMarker.unreadAtOpen($0) == 0 })
    }

    // MARK: Counters

    @Test func theCountersSeparateTheThreeSourcesOfTheWord() {
        var invited = room("a", .messenger, latest: .invite(now), invite: true)
        invited.isDirectOnServer = true
        var leftover = room("b", .messenger, latest: .invite(now))
        leftover.hasLeftoverInvite = true
        var history = room("c", .messenger, latest: message(now))
        history.isImported = true
        let counts = RoomActivityCounts(rooms: [invited, leftover, history, room("d", .messenger, latest: message(now))])
        let row = counts.rows[.messenger]
        #expect(row?.invited == 1 && row?.leftoverInvite == 1 && row?.neither == 2 && row?.directFlag == 1)
        #expect(row?.message == 1 && row?.noMessage == 2 && row?.history == 1)
    }
}
