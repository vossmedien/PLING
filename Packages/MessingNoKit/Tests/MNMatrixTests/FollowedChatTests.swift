import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func room(_ id: String, _ network: Network = .whatsapp, detected: Bool = false, group: Bool = true,
                  archived: Bool = false) -> RoomSummary {
    var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "", isArchived: archived)
    room.isGroup = group
    room.isFollowedByDetection = detected
    return room
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class Scratch {
    let name = Testsuite.name("messingno.tests")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-followed-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }
}

@Suite struct FollowedChatDetectionTests {
    private func detect(direct: Bool = false, invite: Bool = false, status: Bool = false, canSend: Bool? = true, members: Int = 12) -> Bool {
        FollowedChat.detect(isDirect: direct, isInvite: invite, isStatusFeed: status, canSend: canSend, members: members)
    }

    @Test func aGroupWithoutWritePermissionIsFollowedWhateverItsSize() {
        #expect(detect(canSend: false, members: 2))
    }

    @Test func aSmallGroupTheUserCanWriteInIsNot() {
        #expect(!detect())
    }

    @Test func unknownPowerLevelsAreNoSign() {
        #expect(!detect(canSend: nil))
    }

    @Test func sizeAloneCounts() {
        #expect(detect(members: FollowedChat.largeGroupMembers))
        #expect(!detect(members: FollowedChat.largeGroupMembers - 1))
        #expect(detect(canSend: nil, members: FollowedChat.largeGroupMembers))
    }

    @Test func directChatsInvitesAndStatusFeedsNeverCount() {
        #expect(!detect(direct: true, canSend: false, members: 500))
        #expect(!detect(invite: true, canSend: false, members: 500))
        #expect(!detect(status: true, canSend: false, members: 500))
    }

    @Test func theUsersChoiceWinsBothWays() {
        #expect(FollowedChat.resolve(detected: false, choice: true))
        #expect(!FollowedChat.resolve(detected: true, choice: false))
        #expect(FollowedChat.resolve(detected: true, choice: nil))
    }
}

@Suite @MainActor struct FollowedChatInboxTests {
    private let scratch = Scratch()

    @Test func theFilterShowsFollowedChatsOnlyAndKeepsThemInGroups() {
        let inbox = scratch.inbox()
        inbox.show([room("a", detected: true), room("b"), room("c", detected: true, archived: true)])
        inbox.filter = .followed
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
        inbox.filter = .groups
        #expect(inbox.visibleRooms.map(\.id) == ["a", "b"])
    }

    @Test func aChoiceSetsAndRemovesIt() {
        let inbox = scratch.inbox()
        inbox.show([room("a"), room("b", detected: true)])
        inbox.setFollowed("a", true)
        inbox.setFollowed("b", false)
        #expect(inbox.rooms.map(\.isFollowed) == [true, false])
        #expect(inbox.preferences.followChoices == ["a": true, "b": false])

        inbox.setFollowed("a", false)
        inbox.setFollowed("b", true)
        #expect(inbox.rooms.map(\.isFollowed) == [false, true])
        #expect(inbox.preferences.followChoices.isEmpty) // back in line with the detection, nothing left to keep
    }

    @Test func aChoiceSurvivesTheNextRefresh() {
        let inbox = scratch.inbox()
        inbox.show([room("a")])
        inbox.setFollowed("a", true)
        inbox.show([room("a")])
        #expect(inbox.rooms[0].isFollowed)
    }

    @Test func aChoiceSurvivesARestart() {
        let first = scratch.inbox()
        first.show([room("a"), room("b", detected: true)])
        first.setFollowed("a", true)
        first.setFollowed("b", false)

        let second = scratch.inbox()
        second.show([room("a"), room("b", detected: true)])
        #expect(second.rooms.map(\.isFollowed) == [true, false])
    }

    /// Loading itself used to save a half-filled copy, so what the first restart still showed the second one lost.
    @Test func loadingDoesNotOverwriteWhatItLoads() {
        let first = InboxPreferences(defaults: scratch.defaults)
        first.setFollowChoice("a", true)
        first.link(roomID: "a", toPerson: "lena")
        first.activeProfileID = "work"

        for _ in 1...3 {
            let next = InboxPreferences(defaults: scratch.defaults)
            #expect(next.followChoices == ["a": true])
            #expect(next.personLinks == ["a": "lena"])
            #expect(next.activeProfileID == "work")
        }
    }

    @Test func signingOutForgetsTheChoices() async {
        let inbox = scratch.inbox()
        inbox.show([room("a")])
        inbox.setFollowed("a", true)
        await inbox.logout()
        #expect(inbox.preferences.followChoices.isEmpty)
        #expect(scratch.inbox().preferences.followChoices.isEmpty)
    }

    @Test func preferencesSavedBeforeThisFeatureStillLoad() throws {
        let defaults = scratch.defaults
        let until = Date(timeIntervalSince1970: 2_000_000_000)
        let old = try JSONSerialization.data(withJSONObject: [
            "snoozes": ["!a:hs": until.timeIntervalSinceReferenceDate], "scheduled": [], "profiles": [], "personLinks": ["!a:hs": "lena"],
        ])
        defaults.set(old, forKey: "messingno.inbox.preferences")
        let preferences = InboxPreferences(defaults: defaults)
        #expect(preferences.snoozes["!a:hs"] == until)
        #expect(preferences.personLinks["!a:hs"] == "lena")
        #expect(preferences.followChoices.isEmpty)
    }
}

@Suite @MainActor struct ServiceFilterTests {
    private let scratch = Scratch()

    @Test func onlyServicesSetUpAreOffered() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram), room("b", .matrix)])
        // Only an active and connected service appears; a login without a connection is not enough.
        inbox.markBridgeLoggedIn(.signal)
        inbox.markBridgeConnected(.signal)
        inbox.markBridgeLoggedIn(.telegram)
        #expect(inbox.filterableNetworks == [.telegram, .signal])
    }

    @Test func theFocusProfileNarrowsTheServices() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram), room("b", .slack)])
        inbox.markBridgeLoggedIn(.telegram)
        inbox.markBridgeLoggedIn(.slack)
        inbox.preferences.activeProfileID = "work"
        #expect(inbox.filterableNetworks == [.slack])
    }

    @Test func theCurrentFilterStaysLiftable() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram), room("b", .slack)])
        inbox.markBridgeLoggedIn(.telegram)
        inbox.markBridgeLoggedIn(.slack)
        inbox.networkFilter = [.telegram]
        inbox.preferences.activeProfileID = "work"
        // A service outside the profile no longer stays in the row only because it is filtered; the empty list
        // offers "Alle Chats zeigen", which lifts the filter.
        #expect(inbox.filterableNetworks == [.slack])
        inbox.clearListFilters()
        #expect(inbox.networkFilter.isEmpty)
        #expect(!inbox.visibleRooms.isEmpty)
    }

    @Test func messageHitsFollowTheServiceFilter() {
        let hit = { (roomID: String) in
            SearchHit(id: "$" + roomID, roomID: roomID, senderID: "@x:hs", senderName: "x", body: "miete", timestamp: Date(timeIntervalSince1970: 0))
        }
        let hits = [hit("a"), hit("b"), hit("unbekannt")]
        var rooms = [room("a", .telegram), room("b", .slack)]
        rooms[1].loginID = "arbeit"
        var wahl = DienstAuswahl()
        #expect(wahl.treffer(hits, in: rooms).map(\.roomID) == ["a", "b", "unbekannt"])
        wahl.netze = [.telegram]
        #expect(wahl.treffer(hits, in: rooms).map(\.roomID) == ["a"])
        wahl.netze = [.telegram, .slack]
        #expect(wahl.treffer(hits, in: rooms).map(\.roomID) == ["a", "b"])
        wahl.waehle(ServiceLoginRef(network: .slack, loginID: "privat"), erweitern: true)
        #expect(wahl.treffer(hits, in: rooms).map(\.roomID) == ["a"])
    }

    @Test func aServiceFilterCombinesWithTheOtherFilters() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram, detected: true), room("b", .slack, detected: true), room("c", .telegram)])
        inbox.networkFilter = [.telegram]
        #expect(inbox.visibleRooms.map(\.id) == ["a", "c"])
        inbox.filter = .followed
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
    }
}
