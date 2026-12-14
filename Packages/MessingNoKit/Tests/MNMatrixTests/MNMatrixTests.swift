import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

@Suite struct NetworkDetectionTests {
    @Test(arguments: [
        (["@slack_U123:hs"], Network.slack),
        (["@chris:hs", "@whatsapp_49170:hs"], .whatsapp),
        (["@telegrambot:hs"], .telegram),
        (["@instagram_1234:hs"], .instagram),
        (["@facebook_100:hs"], .messenger),
        (["@alice:matrix.org"], .matrix),
        ([], .matrix),
    ])
    func detects(ids: [String], expected: Network) {
        #expect(Network.detect(userIDs: ids) == expected)
    }

    @Test func aPersonOnAnotherServerIsNoBridgeGhost() {
        #expect(Network.detect(userIDs: ["@signal_fan:matrix.org", "@meta_anna:example.org"], homeserver: "hs") == .matrix)
        #expect(Network.detect(userIDs: ["@signal_fan:matrix.org", "@whatsapp_49170:hs"], homeserver: "hs") == .whatsapp)
    }
}

@Suite struct InboxFilterTests {
    let rooms = [
        RoomSummary(id: "1", name: "Lena", network: .whatsapp, preview: "Hallo", unread: 2, isDirect: true),
        RoomSummary(id: "2", name: "#general", network: .slack, preview: "Deploy ist durch"),
        RoomSummary(id: "3", name: "Familie", network: .telegram, preview: "Fotos", isInvite: true),
    ]

    @Test func filters() {
        #expect(InboxFilter.all.apply(rooms).count == 3)
        #expect(InboxFilter.unread.apply(rooms).map(\.id) == ["1", "3"])
        #expect(InboxFilter.direct.apply(rooms).map(\.id) == ["1"])
    }

    @Test func searchesNameAndPreview() {
        #expect(InboxFilter.all.apply(rooms, search: "deploy").map(\.id) == ["2"])
        #expect(InboxFilter.all.apply(rooms, search: " LENA ").map(\.id) == ["1"])
    }

    @Test func previewLinePrefixesSenderInGroups() {
        var group = rooms[1]
        group.lastSender = "Jonas"
        #expect(group.previewLine == "Jonas: Deploy ist durch")
        var dm = rooms[0]
        dm.lastSender = "Lena"
        #expect(dm.previewLine == "Hallo")
    }
}

@Suite struct SessionStoreTests {
    @Test func memoryStoreRoundTrip() throws {
        let store = MemorySessionStore()
        #expect(store.load() == nil)
        let s = StoredSession(homeserverURL: "https://hs", userID: "@a:hs", deviceID: "D", accessToken: "t", refreshToken: nil)
        try store.save(s)
        #expect(store.load() == s)
        store.clear()
        #expect(store.load() == nil)
    }
}

@Suite struct NotifyRuleTests {
    let now = Date()

    func room(unread: Int, ago: TimeInterval, sender: String = "Anna") -> RoomSummary {
        RoomSummary(id: "r", name: "R", network: .slack, preview: "x", lastSender: sender, timestamp: now.addingTimeInterval(-ago), unread: unread)
    }

    @Test func notifiesForFreshIncomingMessage() {
        #expect(InboxModel.shouldNotify(room(unread: 2, ago: 5), previous: room(unread: 1, ago: 300), now: now))
    }

    @Test func ignoresBackfilledHistoryOwnMessagesAndUnchanged() {
        #expect(!InboxModel.shouldNotify(room(unread: 50, ago: 86_400), previous: nil, now: now))
        #expect(!InboxModel.shouldNotify(room(unread: 2, ago: 5, sender: "Du"), previous: room(unread: 1, ago: 300), now: now))
        let same = room(unread: 3, ago: 5)
        #expect(!InboxModel.shouldNotify(same, previous: same, now: now))
    }
}

@Suite struct SearchParsingTests {
    @Test func parsesSearchResponse() throws {
        let json = """
        {"search_categories":{"room_events":{"count":2,"results":[
          {"rank":1,"result":{"event_id":"$a","room_id":"!r","sender":"@slack_u1:hs","origin_server_ts":1793370000000,"type":"m.room.message","content":{"msgtype":"m.text","body":"NDA bitte"}},"context":{"profile_info":{"@slack_u1:hs":{"displayname":"Dominika"}}}},
          {"rank":1,"result":{"event_id":"$b","room_id":"!r","sender":"@x:hs","origin_server_ts":1,"type":"m.room.message","content":{}}}
        ]}}}
        """
        let hits = try MessageSearch.parse(Data(json.utf8))
        #expect(hits.count == 1)
        #expect(hits.first?.body == "NDA bitte")
        #expect(hits.first?.roomID == "!r")
        #expect(hits.first?.senderName == "Dominika")
    }
}

@Suite struct OrganisationTests {
    let rooms = [
        RoomSummary(id: "a", name: "Anna", network: .whatsapp, preview: "", unread: 1, isDirect: true),
        RoomSummary(id: "b", name: "Team", network: .slack, preview: "", mentions: 2, isFavourite: true),
        RoomSummary(id: "c", name: "Alt", network: .slack, preview: "", isArchived: true),
    ]

    @Test func pinnedFirstArchivedHidden() {
        #expect(InboxFilter.all.apply(rooms).map(\.id) == ["b", "a"])
        #expect(InboxFilter.archived.apply(rooms).map(\.id) == ["c"])
        #expect(InboxFilter.mentions.apply(rooms).map(\.id) == ["b"])
    }

    @Test func peopleAreMatchedAcrossNetworks() {
        let dms = [
            RoomSummary(id: "1", name: "Noël Sabosch", network: .slack, preview: "", timestamp: Date(), isDirect: true),
            RoomSummary(id: "2", name: "noel sabosch", network: .whatsapp, preview: "", timestamp: Date(timeIntervalSinceNow: -60), isDirect: true),
            RoomSummary(id: "3", name: "Christian Voss (you)", network: .slack, preview: "", isDirect: true),
        ]
        let people = PersonIndex.people(from: dms)
        let noel = people.first { $0.key == "noel sabosch" }
        #expect(noel?.rooms.map(\.id) == ["1", "2"])
        #expect(PersonIndex.key(for: "Christian Voss (you)") == "christian voss")
        #expect(PersonIndex.people(from: dms, links: ["3": "noel sabosch"]).first { $0.key == "noel sabosch" }?.rooms.count == 3)
    }

    @MainActor @Test func snoozeAndScheduleBecomeDue() {
        let defaults = Testsuite.defaults("mn-test")
        let prefs = InboxPreferences(defaults: defaults)
        let now = Date()
        prefs.snooze("r", until: now.addingTimeInterval(60))
        #expect(prefs.isSnoozed("r", now: now))
        #expect(prefs.takeDueSnoozes(now: now).isEmpty)
        #expect(prefs.takeDueSnoozes(now: now.addingTimeInterval(61)) == ["r"])
        prefs.schedule(ScheduledMessage(roomID: "r", text: "hi", sendAt: now.addingTimeInterval(10)))
        #expect(prefs.takeDueScheduled(now: now, owner: "G").isEmpty)
        #expect(prefs.takeDueScheduled(now: now.addingTimeInterval(11), owner: "G").map(\.text) == ["hi"])
        // persisted across instances
        prefs.snooze("x", until: now.addingTimeInterval(3600))
        #expect(InboxPreferences(defaults: defaults).isSnoozed("x", now: now))
    }
}

@Suite struct NotificationSourceTests {
    @Test func namesServiceKindAndGroup() {
        var group = RoomSummary(id: "!g", name: "Familie", network: .whatsapp, preview: "")
        group.isGroup = true
        #expect(group.notificationSource == "WhatsApp · Gruppe · Familie")

        let direct = RoomSummary(id: "!d", name: "Anna", network: .signal, preview: "", isDirect: true)
        #expect(direct.notificationSource == "Signal · Direkt")

        var broadcast = RoomSummary(id: "!b", name: "WhatsApp Status", network: .whatsapp, preview: "")
        broadcast.isStatusFeed = true
        broadcast.isGroup = true
        #expect(broadcast.notificationSource == "WhatsApp · Broadcast")
    }

    @Test func extensionCopyEndsWithTheSession() throws {
        let keychain = MemoryExtensionKeychain()
        let shared = SharedExtensionSession(keychain: keychain)
        shared.saveNotificationSources(["!g": "WhatsApp · Gruppe · Familie"])
        let data = try #require(keychain.read(account: SharedExtensionSession.sourcesAccount))
        #expect(try JSONDecoder().decode([String: String].self, from: data) == ["!g": "WhatsApp · Gruppe · Familie"])
        shared.clear()
        #expect(keychain.isEmpty)
    }
}
