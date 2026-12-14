import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func bridgeEvent(_ content: String, key: String = "fi.mau.bridge://whatsapp/1") -> String {
    #"{"type": "m.bridge", "state_key": "\#(key)", "sender": "@whatsappbot:hs.invalid", "content": \#(content)}"#
}

private func childEvent(_ roomID: String) -> String {
    #"{"type": "m.space.child", "state_key": "\#(roomID)", "sender": "@whatsappbot:hs.invalid", "content": {"via": ["hs.invalid"]}}"#
}

private func emptyChildEvent(_ roomID: String) -> String {
    #"{"type": "m.space.child", "state_key": "\#(roomID)", "sender": "@whatsappbot:hs.invalid", "content": {}}"#
}

private func noViaChildEvent(_ roomID: String) -> String {
    #"{"type": "m.space.child", "state_key": "\#(roomID)", "sender": "@whatsappbot:hs.invalid", "content": {"via": []}}"#
}

private func room(_ events: String...) -> String {
    #"{"membership": "join", "required_state": [\#(events.joined(separator: ","))]}"#
}

private func answer(_ rooms: [String: String]) -> Data {
    let body = rooms.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
    return Data(#"{"pos": "1", "lists": {"bridge": {"count": \#(rooms.count)}}, "rooms": {\#(body)}}"#.utf8)
}

private func decoded(_ rooms: [String: String]) throws -> BridgeRoomIndex {
    try BridgeRoomFetch.decode(answer(rooms)).rooms
}

/// A personal filtering space exactly as bridgev2 writes it: `channel.id` fixed, `channel.receiver` the login ID,
/// `protocol.id` the bridge's network. Invented IDs and names only.
private func loginSpace(_ loginID: String, protocolID: String = "whatsapp", children: [String]) -> String {
    let content = #"{"protocol": {"id": "\#(protocolID)"}, "channel": {"id": "__personal_filtering_space__", "receiver": "\#(loginID)"}, "com.beeper.room_type.v2": "personal_filtering_space"}"#
    let events = [bridgeEvent(content)] + children.map(childEvent)
    return #"{"membership": "join", "required_state": [\#(events.joined(separator: ","))]}"#
}

private func chatRoom() -> String {
    room(bridgeEvent(#"{"protocol": {"id": "whatsapp"}, "channel": {"id": "491700000001@s.whatsapp.net"}, "com.beeper.room_type.v2": "dm"}"#))
}

/// A login space with arbitrary child events, for the added and removed cases.
private func spaceWith(_ loginID: String, events: [String]) -> String {
    let content = #"{"protocol": {"id": "whatsapp"}, "channel": {"id": "__personal_filtering_space__", "receiver": "\#(loginID)"}, "com.beeper.room_type.v2": "personal_filtering_space"}"#
    let all = [bridgeEvent(content)] + events
    return #"{"membership": "join", "required_state": [\#(all.joined(separator: ","))]}"#
}

@Suite @MainActor struct MehrfachkontenTests {
    @Test func aLoginSpaceNamesItsRooms() throws {
        let index = try decoded([
            "!spaceA": loginSpace("login-a", children: ["!a1", "!a2"]),
            "!spaceB": loginSpace("login-b", children: ["!b1"]),
            "!a1": chatRoom(), "!a2": chatRoom(), "!b1": chatRoom(),
            "!legacy": chatRoom(),
        ])
        #expect(index.loginID(of: "!a1") == "login-a")
        #expect(index.loginID(of: "!a2") == "login-a")
        #expect(index.loginID(of: "!b1") == "login-b")
        // A room in no login's space keeps the old entry: no login, not a guessed one.
        #expect(index.loginID(of: "!legacy") == nil)
        // The space is not a chat and never belongs to itself.
        #expect(index.isLoginSpace("!spaceA"))
        #expect(index.loginID(of: "!spaceA") == nil)
        #expect(index.loginSpaces.map(\.loginID).sorted() == ["login-a", "login-b"])
        #expect(index.loginSpaces.first { $0.loginID == "login-a" }?.protocolID == "whatsapp")
    }

    @Test func aRoomInTwoSpacesKeepsOneStableLogin() throws {
        let rooms = [
            "!spaceA": loginSpace("login-a", children: ["!shared"]),
            "!spaceB": loginSpace("login-b", children: ["!shared"]),
            "!shared": chatRoom(),
        ]
        let first = try decoded(rooms).loginID(of: "!shared")
        let second = try decoded(Dictionary(uniqueKeysWithValues: rooms.reversed())).loginID(of: "!shared")
        #expect(first != nil)
        #expect(first == second)
    }

    @Test func anOldStoredIndexKeepsWorkingWithoutLoginFacts() throws {
        // The shape before this change: types and unbridged only, no login map, no space keys.
        let old = Data(#"{"types": {"!wa": "dm"}, "unbridged": ["!matrix"]}"#.utf8)
        let index = try JSONDecoder().decode(BridgeRoomIndex.self, from: old)
        #expect(index.type(of: "!wa") == .dm)
        #expect(index.loginID(of: "!wa") == nil)
        #expect(index.knows("!matrix"))
    }

    @Test func theRoomToLoginMapSurvivesStorage() throws {
        let index = try decoded([
            "!space": loginSpace("login-a", children: ["!chat"]),
            "!chat": chatRoom(),
        ])
        let stored = try JSONEncoder().encode(index)
        let back = try JSONDecoder().decode(BridgeRoomIndex.self, from: stored)
        #expect(back.loginID(of: "!chat") == "login-a")
        #expect(back.isLoginSpace("!space"))
    }

    @Test func aNameIsShortenedButNeverEmpty() {
        #expect(BridgeLogin.shortened("+49 162 2838535") == "…8535")
        #expect(BridgeLogin.shortened("vossmedien.slack.com") == "vossmedien")
        #expect(BridgeLogin.shortened("Christian Voss") == "Christian V…")
        #expect(BridgeLogin.shortened("Team") == "Team")
        #expect(BridgeLogin.shortened("mail@example.org") == "mail")
        #expect(BridgeLogin.shortened("") == nil)
        #expect(BridgeLogin.shortened(nil) == nil)
        let login = BridgeLogin(network: .whatsapp, loginID: "491622838535", remoteName: "+491622838535")
        #expect(login.shortName == "…8535")
        #expect(login.displayName == "WhatsApp · …8535")
        // A number has no letters: the last two digits keep two accounts apart.
        #expect(login.badge == "35")
        var renamed = login
        renamed.customName = "Privat"
        #expect(renamed.shortName == "Privat")
        #expect(renamed.badge == "PR")
    }

    @Test func anEntryMatchesItsOwnRoomsOnly() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a"),
            BridgeLogin(network: .whatsapp, loginID: "login-b"),
        ]])
        var direct = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "")
        direct.loginID = "login-a"
        var other = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "")
        other.loginID = "login-b"
        var legacy = RoomSummary(id: "!c", name: "C", network: .whatsapp, preview: "")
        legacy.loginID = nil
        var telegram = RoomSummary(id: "!d", name: "D", network: .telegram, preview: "")
        telegram.loginID = "login-a"

        let a = ServiceLoginRef(network: .whatsapp, loginID: "login-a")
        let ganz = ServiceLoginRef(network: .whatsapp)
        #expect(inbox.loginMatches(a, direct))
        #expect(!inbox.loginMatches(a, other))
        // With two logins a room without attribution stays with the login-less entry, not with a guess.
        #expect(!inbox.loginMatches(a, legacy))
        #expect(!inbox.loginMatches(a, telegram))
        #expect(inbox.loginMatches(ganz, direct))
        #expect(inbox.loginMatches(ganz, other))
        #expect(inbox.loginMatches(ganz, legacy))
        #expect(!inbox.loginMatches(ganz, telegram))
    }

    @Test func oneLoginIsItsOwnServiceEntryAndTwoBecomeTwo() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "+491622838535")]])
        var room = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "")
        room.loginID = "login-a"
        inbox.labSeed(rooms: [room], bridge: [:])
        // Even a single login is its own entry now: that is what makes a Slack workspace a service.
        #expect(inbox.serviceEntries == [ServiceLoginRef(network: .whatsapp, loginID: "login-a")])

        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "+491622838535"),
            BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit"),
        ]])
        let entries = inbox.serviceEntries
        #expect(entries == [ServiceLoginRef(network: .whatsapp, loginID: "login-a"),
                            ServiceLoginRef(network: .whatsapp, loginID: "login-b")])
        var legacy = RoomSummary(id: "!old", name: "Alt", network: .whatsapp, preview: "")
        legacy.loginID = nil
        inbox.labSeed(rooms: [room, legacy], bridge: [:])
        // Old rooms without a login stay with the old entry, so nothing disappears after the change.
        #expect(inbox.serviceEntries.contains(ServiceLoginRef(network: .whatsapp)))
    }

    @Test func theFilterShowsOnlyTheChosenLogin() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "+491622838535"),
            BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit"),
        ]])
        var a = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "", timestamp: Date(), unread: 3)
        a.loginID = "login-a"
        var b = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "", timestamp: Date(), unread: 2)
        b.loginID = "login-b"
        inbox.labSeed(rooms: [a, b], bridge: [:])

        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "login-b"))
        #expect(inbox.visibleRooms.map(\.id) == ["!b"])
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "login-a")) == 3)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "login-b")) == 2)

        // A second press lifts the filter; the whole service entry is the way back to all of its logins.
        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "login-b"))
        #expect(inbox.visibleRooms.count == 2)
        inbox.filterService(ServiceLoginRef(network: .whatsapp))
        #expect(inbox.visibleRooms.count == 2)
    }

    /// User report 4.11.2026 (build 1086): logins the bridge still lists from older sign-ins showed as services
    /// without chats. A login without a chat of its own is no service until its first chat arrives; one connected
    /// while the app runs shows at once (`DienstDatenbasisKachelnTests`).
    @Test func aLoginWithoutChatsBecomesAServiceWithItsFirstRoom() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "+491622838535"),
            BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit"),
        ]])
        var a = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "")
        a.loginID = "login-a"
        inbox.labSeed(rooms: [a], bridge: [:])
        inbox.markBridgeLoggedIn(.whatsapp)
        inbox.markBridgeConnected(.whatsapp)
        #expect(!inbox.filterableServiceEntries.contains(ServiceLoginRef(network: .whatsapp, loginID: "login-b")))
        var b = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "")
        b.loginID = "login-b"
        inbox.labSeed(rooms: [a, b], bridge: [:])
        #expect(inbox.filterableServiceEntries.contains(ServiceLoginRef(network: .whatsapp, loginID: "login-b")))
    }

    @Test func aRenamedLoginKeepsItsNameForTheFilter() {
        let defaults = Testsuite.defaults("mn-mehrfach")
        let inbox = InboxModel(defaults: defaults)
        inbox.takeBridgeLogins(["whatsapp": [BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "+491622838535")]])
        let login = inbox.logins(for: .whatsapp)[0]
        inbox.labSeedLoginNames([login.key: "Privat"])
        #expect(inbox.logins(for: .whatsapp).first?.shortName == "Privat")
    }

    // MARK: - Review findings

    @Test func aRemovedSpaceChildNoLongerCounts() throws {
        let space = spaceWith("login-a", events: [
            childEvent("!kept"),
            emptyChildEvent("!removed"),   // content {} is how the bridge takes a chat out of the space
            noViaChildEvent("!removed2"),  // an empty via cannot be joined by
        ])
        let index = try decoded(["!space": space, "!kept": chatRoom(), "!removed": chatRoom(), "!removed2": chatRoom()])
        #expect(index.loginID(of: "!kept") == "login-a")
        #expect(index.loginID(of: "!removed") == nil)
        #expect(index.loginID(of: "!removed2") == nil)
    }

    @Test func aFetchedSpaceTakesAwayWhatItNoLongerLists() throws {
        var index = try decoded([
            "!spaceA": loginSpace("login-a", children: ["!room"]),
            "!room": chatRoom(),
        ])
        #expect(index.loginID(of: "!room") == "login-a")
        // Same space in the answer, room no longer its child: the fetched list is the truth.
        index.merge(try decoded([
            "!spaceA": loginSpace("login-a", children: []),
            "!room": chatRoom(),
        ]), asked: ["!spaceA", "!room"])
        #expect(index.loginID(of: "!room") == nil)
    }

    @Test func aRoomThatMovesToAnotherLoginFollowsTheFetch() throws {
        var index = try decoded([
            "!spaceA": loginSpace("login-a", children: ["!room"]),
            "!spaceB": loginSpace("login-b", children: []),
            "!room": chatRoom(),
        ])
        #expect(index.loginID(of: "!room") == "login-a")
        index.merge(try decoded([
            "!spaceA": loginSpace("login-a", children: []),
            "!spaceB": loginSpace("login-b", children: ["!room"]),
            "!room": chatRoom(),
        ]), asked: ["!spaceA", "!spaceB", "!room"])
        #expect(index.loginID(of: "!room") == "login-b")
    }

    @Test func aSpaceThatWasNotInTheAnswerKeepsItsRooms() throws {
        var index = try decoded([
            "!spaceA": loginSpace("login-a", children: ["!room"]),
            "!room": chatRoom(),
        ])
        // Login A's space was not part of this answer: nothing may forget its room yet.
        index.merge(try decoded(["!room": chatRoom()]), asked: ["!room"])
        #expect(index.loginID(of: "!room") == "login-a")
    }

    @Test func aFailedWhoamiDoesNotEmptyTheLoginList() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        // No answer for this bridge (whoami failed): the last known list stays.
        inbox.takeBridgeLogins([:])
        #expect(inbox.logins(for: .whatsapp).count == 2)
        // A bridge that really answered with no logins clears them.
        inbox.takeBridgeLogins(["whatsapp": []])
        #expect(inbox.logins(for: .whatsapp).isEmpty)
    }

    @Test func unreadIsNotCountedTwiceAcrossTheEntries() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit"),
        ]])
        var a = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "", timestamp: Date(), unread: 2)
        a.loginID = "login-a"
        var b = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "", timestamp: Date(), unread: 3)
        b.loginID = "login-b"
        var old = RoomSummary(id: "!old", name: "Alt", network: .whatsapp, preview: "", timestamp: Date(), unread: 1)
        old.loginID = nil
        inbox.labSeed(rooms: [a, b, old], bridge: [:])

        let whole = inbox.unread(for: ServiceLoginRef(network: .whatsapp))
        let loginA = inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "login-a"))
        let loginB = inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "login-b"))
        // Picking the whole service shows every login's chats, so its badge is that sum. The login entries count
        // their own; a folder holds both and counts each chat once (see `unread(for: [ServiceLoginRef])`).
        #expect(whole == 6)
        #expect(loginA == 2)
        #expect(loginB == 3)
        #expect(inbox.unread(for: [ServiceLoginRef(network: .whatsapp),
                                   ServiceLoginRef(network: .whatsapp, loginID: "login-a"),
                                   ServiceLoginRef(network: .whatsapp, loginID: "login-b")]) == 6)
    }

    @Test func aSingleRemainingLoginLosesItsFilter() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "login-b"))
        #expect(inbox.loginFilter == ["login-b"])
        // A is logged out: only one login is left and is represented by the service entry.
        inbox.takeBridgeLogins(["whatsapp": [b]])
        #expect(inbox.loginFilter.isEmpty)
        #expect(inbox.isServiceFiltered(ServiceLoginRef(network: .whatsapp)))
    }

    @Test func twoEqualNamesStayApart() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.takeBridgeLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Arbeit"),
            BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit"),
        ]])
        #expect(inbox.logins(for: .whatsapp).map(\.shortName) == ["Arbeit", "Arbeit 2"])
    }

    @Test func foreignTextIsCleanedEverywhere() {
        let login = BridgeLogin(network: .whatsapp, loginID: "login-a",
                                remoteName: "Bo\nse\u{202E}Name")
        #expect(!login.shortName.contains("\n"))
        #expect(!login.shortName.unicodeScalars.contains { $0.value == 0x202E })
        let long = String(repeating: "x", count: 80)
        let decoded = BridgeLoginNames.decode(#"{"whatsapp/login-a": "\#(long)", "unsinn": "Wert", "whatsapp/": "leer"}"#)
        #expect(decoded["whatsapp/login-a"]?.count == BridgeLoginNames.nameLimit)
        #expect(decoded["unsinn"] == nil)
        #expect(decoded["whatsapp/"] == nil)
        // A deleted name travels as an empty tombstone, not as a missing key.
        let encoded = BridgeLoginNames.encode(["whatsapp/login-a": ""])
        #expect(encoded.map { BridgeLoginNames.decode($0)["whatsapp/login-a"] == "" } == true)
    }

    @Test func aFailedWhoamiKeepsKnownLoginsAndAddsTheSpaceLogin() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        inbox.labSeed(rooms: [], bridge: [
            "!spaceC": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp",
                                      loginID: "login-c", children: []),
        ])
        inbox.bridgeLoginAnswer = { bridge in
            bridge.network == .whatsapp ? .failure(URLError(.notConnectedToInternet)) : nil
        }
        await inbox.refreshBridgeAvailability()
        // The failed answer must not replace A and B by the space login alone.
        #expect(Set(inbox.logins(for: .whatsapp).map(\.loginID)) == ["login-a", "login-b", "login-c"])
    }

    @Test func aLoggedOutLoginTakesItsRoomsWithIt() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b", remoteName: "Arbeit")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        var room = RoomSummary(id: "!room", name: "Alt", network: .whatsapp, preview: "", timestamp: Date(), unread: 2)
        room.loginID = "login-a"
        inbox.labSeed(rooms: [room], bridge: [
            "!spaceA": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp",
                                      loginID: "login-a", children: ["!room"]),
            "!room": BridgeRoomInfo(type: .dm),
        ])
        #expect(inbox.loginForRoom("!room") == "login-a")
        // A is gone from the bridge: its room leaves the inbox instead of falling back to the service entry.
        inbox.takeBridgeLogins(["whatsapp": [b]])
        #expect(!inbox.rooms.contains { $0.id == "!room" })
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 0)
    }

    @Test func deletingANameTravelsAsTombstone() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-mehrfach"))
        inbox.labSeedLogins(["whatsapp": [BridgeLogin(network: .whatsapp, loginID: "login-a", remoteName: "Privat")]])
        inbox.labSeedLoginNames(["whatsapp/login-a": "Privat"])
        var written: String?
        inbox.loginNameWriter = { _, body in written = body; return true }
        let login = inbox.logins(for: .whatsapp)[0]
        await inbox.renameLogin(login, to: "")
        // The deletion leaves the device as an empty tombstone, not as a missing key.
        let body = try? #require(written)
        #expect(BridgeLoginNames.decode(body)["whatsapp/login-a"] == "")
        // A device that still holds the old name merges the tombstone in: the deletion wins.
        let merged = InboxModel.mergeLoginNames(local: ["whatsapp/login-a": ""],
                                                remote: ["whatsapp/login-a": "Alt"])
        #expect(merged["whatsapp/login-a"] == "")
    }

    @Test func namesAreKeptPerMatrixAccount() {
        let defaults = Testsuite.defaults("mn-mehrfach")
        BridgeLoginNames.saveLocal(["whatsapp/login-a": "Privat"], defaults, account: "@eins:lab")
        #expect(BridgeLoginNames.loadLocal(defaults, account: "@eins:lab") == ["whatsapp/login-a": "Privat"])
        #expect(BridgeLoginNames.loadLocal(defaults, account: "@zwei:lab").isEmpty)
    }
}
