import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Which rooms a logout takes with it, and which rooms a network left behind without a login. Invented rooms only.
@Suite @MainActor struct BridgeAccountCleanupTests {
    private func room(_ id: String, _ network: Network, loginID: String? = nil, spaceLoginID: String? = nil,
                      isLoginSpace: Bool = false, hasBridgeFacts: Bool = true) -> BridgeCleanupRoom {
        BridgeCleanupRoom(id: id, network: network, loginID: loginID, spaceLoginID: spaceLoginID,
                          isLoginSpace: isLoginSpace, hasBridgeFacts: hasBridgeFacts)
    }

    private let a = BridgeLogin(network: .whatsapp, loginID: "login-a")
    private let b = BridgeLogin(network: .whatsapp, loginID: "login-b")

    @Test func aSoleLoginOwnsEveryRoomOfItsNetwork() {
        let rooms = [
            room("!space", .whatsapp, spaceLoginID: "login-a", isLoginSpace: true),
            room("!chat", .whatsapp, loginID: "login-a"),
            room("!legacy", .whatsapp),
            room("!admin", .whatsapp),
            room("!telegram", .telegram),
        ]
        let targets = BridgeCleanupRule.rooms(of: a, among: rooms, loginsOfNetwork: [a])
        // Also a room without a login fact and the login's space go; another service stays.
        #expect(targets == ["!space", "!chat", "!legacy", "!admin"])
    }

    @Test func aSoleLoginDoesNotTakeAnotherLoginsRooms() {
        let rooms = [
            room("!b1", .whatsapp, loginID: "login-b"),
            room("!space-b", .whatsapp, spaceLoginID: "login-b", isLoginSpace: true),
            room("!legacy", .whatsapp),
        ]
        // A room or space that names another login belongs to that account, even when the in-memory list has not
        // caught up yet (review R4-1).
        #expect(BridgeCleanupRule.rooms(of: a, among: rooms, loginsOfNetwork: [a]) == ["!legacy"])
    }

    @Test func withTwoLoginsOnlyTheAttributedRoomsGo() {
        let rooms = [
            room("!space-a", .whatsapp, spaceLoginID: "login-a", isLoginSpace: true),
            room("!space-b", .whatsapp, spaceLoginID: "login-b", isLoginSpace: true),
            room("!a1", .whatsapp, loginID: "login-a"),
            room("!b1", .whatsapp, loginID: "login-b"),
            room("!legacy", .whatsapp),
        ]
        let targets = BridgeCleanupRule.rooms(of: a, among: rooms, loginsOfNetwork: [a, b])
        // The other account's chats and an unattributed room stay: guessing could delete the wrong account.
        #expect(targets == ["!space-a", "!a1"])
    }

    @Test func anOrphanIsHiddenButOnlyAProvenOneIsLeft() {
        let proven = room("!chat", .instagram)
        let unproven = room("!ghost", .instagram, hasBridgeFacts: false)
        let matrix = room("!matrix", .matrix)
        #expect(BridgeCleanupRule.isOrphan(proven, networkHasLogin: false))
        #expect(BridgeCleanupRule.isOrphan(unproven, networkHasLogin: false))
        #expect(!BridgeCleanupRule.isOrphan(matrix, networkHasLogin: false))
        #expect(!BridgeCleanupRule.isOrphan(proven, networkHasLogin: true))
        // A room the bridge itself wrote may be left; a foreign/plain one is only hidden.
        #expect(BridgeCleanupRule.mayLeave(proven))
        #expect(!BridgeCleanupRule.mayLeave(unproven))
        #expect(!BridgeCleanupRule.mayLeave(matrix))
    }

    @Test func theCleanupStateSurvivesStorage() throws {
        var state = BridgeCleanupState()
        state.pendingRemovals["!a"] = "whatsapp"
        state.hiddenOrphans["!b"] = "instagram"
        let back = try JSONDecoder().decode(BridgeCleanupState.self, from: JSONEncoder().encode(state))
        #expect(back == state)
        #expect(back.hides("!a"))
        #expect(back.hides("!b"))
        #expect(!back.hides("!c"))
    }

    @Test func aLoggedOutLoginTakesItsRoomsOutOfTheInbox() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        var roomA = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "")
        roomA.loginID = "login-a"
        var roomB = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "")
        roomB.loginID = "login-b"
        var legacy = RoomSummary(id: "!legacy", name: "Alt", network: .whatsapp, preview: "")
        legacy.loginID = nil
        inbox.labSeed(rooms: [roomA, roomB, legacy], bridge: [
            "!spaceA": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp",
                                      loginID: "login-a", children: ["!a"]),
            "!a": BridgeRoomInfo(type: .dm),
            "!b": BridgeRoomInfo(type: .dm),
            "!legacy": BridgeRoomInfo(type: .dm),
        ])
        // A is gone from the bridge: its chat and its space go, B's chat stays.
        inbox.takeBridgeLogins(["whatsapp": [b]])
        #expect(!inbox.rooms.contains { $0.id == "!a" })
        #expect(inbox.rooms.contains { $0.id == "!b" })
        // With B as the only login the room without a login fact belongs to B, instead of disappearing with A.
        #expect(inbox.rooms.first { $0.id == "!legacy" }?.loginID == "login-b")
    }

    @Test func aRoomWithoutLoginFactGoesWithTheSoleLogin() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.takeBridgeLogins(["whatsapp": [a]])
        var legacy = RoomSummary(id: "!legacy", name: "Alt", network: .whatsapp, preview: "")
        legacy.loginID = nil
        var other = RoomSummary(id: "!telegram", name: "T", network: .telegram, preview: "")
        other.loginID = nil
        inbox.labSeed(rooms: [legacy, other], bridge: ["!legacy": BridgeRoomInfo(type: .dm)])
        // The sole login is logged out: a room from before the spaces (no login fact) goes too.
        inbox.takeBridgeLogins(["whatsapp": []])
        #expect(!inbox.rooms.contains { $0.id == "!legacy" })
        #expect(inbox.rooms.contains { $0.id == "!telegram" })
    }

    @Test func aLoginSpaceItselfIsPartOfTheLogout() {
        let rooms = [
            room("!space", .whatsapp, spaceLoginID: "login-a", isLoginSpace: true),
            room("!a1", .whatsapp, loginID: "login-a"),
            room("!b1", .whatsapp, loginID: "login-b"),
        ]
        let targets = BridgeCleanupRule.rooms(of: a, among: rooms, loginsOfNetwork: [a, b])
        #expect(targets.contains("!space"))
        #expect(!targets.contains("!b1"))
    }

    /// Slack has no login spaces: its rooms are attributed through the team ID in `m.bridge`. A logout must use the
    /// same attribution the list shows, or it removes nothing (review finding F1).
    @Test func slackRoomsFollowTheirTeamID() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        let t1 = BridgeLogin(network: .slack, loginID: "T1-U1")
        let t2 = BridgeLogin(network: .slack, loginID: "T2-U2")
        inbox.takeBridgeLogins(["slack": [t1, t2]])
        let r1 = RoomSummary(id: "!t1", name: "T1", network: .slack, preview: "")
        let r2 = RoomSummary(id: "!t2", name: "T2", network: .slack, preview: "")
        inbox.labSeed(rooms: [r1, r2], bridge: [
            "!t1": BridgeRoomInfo(type: .unspecified, ref: BridgeRoomRef(networkID: "T1")),
            "!t2": BridgeRoomInfo(type: .unspecified, ref: BridgeRoomRef(networkID: "T2")),
        ])
        #expect(await inbox.labCleanupTargets(for: t2) == Set(["!t2"]))
        #expect(await inbox.labCleanupTargets(for: t1) == Set(["!t1"]))
    }

    /// Disconnecting a whole service takes every room of it, also old stock no login claims and with two logins
    /// (review finding F2).
    @Test func aServiceDisconnectTakesEveryRoomOfTheNetwork() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        var roomA = RoomSummary(id: "!a", name: "A", network: .whatsapp, preview: "")
        roomA.loginID = "login-a"
        var roomB = RoomSummary(id: "!b", name: "B", network: .whatsapp, preview: "")
        roomB.loginID = "login-b"
        var legacy = RoomSummary(id: "!legacy", name: "Alt", network: .whatsapp, preview: "")
        legacy.loginID = nil
        let telegram = RoomSummary(id: "!telegram", name: "T", network: .telegram, preview: "")
        inbox.labSeed(rooms: [roomA, roomB, legacy, telegram], bridge: ["!legacy": BridgeRoomInfo(type: .dm)])
        #expect(await inbox.labDisconnectTargets(.whatsapp) == Set(["!a", "!b", "!legacy"]))
    }

    /// A refused leave stays remembered and visible, and the next retry removes it (review finding F5).
    @Test func aFailedLeaveStaysRememberedAndIsRetried() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.labSeedCleanup(pending: ["!a": "whatsapp/login-a"])
        inbox.labLeaveFailure = { $0 == "!a" }
        await inbox.labRetryPendingRemovals()
        #expect(inbox.labCleanup.pending == 1)
        #expect(inbox.errorMessage?.contains("1 Chat") == true)
        // The server accepts the next attempt: the room is gone and no message stays.
        inbox.labLeaveFailure = nil
        await inbox.labRetryPendingRemovals()
        #expect(inbox.labCleanup.pending == 0)
        #expect(inbox.errorMessage == nil)
    }

    /// A switch from A to B must not take B's unattributed room with it (review finding 3): the sole-login rule only
    /// applies when the service is left without any login.
    @Test func aSwitchFromAToBKeepsTheNewLoginsRoom() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.takeBridgeLogins(["whatsapp": [a]])
        var legacy = RoomSummary(id: "!legacy", name: "Alt", network: .whatsapp, preview: "")
        legacy.loginID = nil
        inbox.labSeed(rooms: [legacy], bridge: ["!legacy": BridgeRoomInfo(type: .dm)])
        inbox.takeBridgeLogins(["whatsapp": [b]])
        #expect(inbox.rooms.contains { $0.id == "!legacy" })
        #expect(inbox.rooms.first?.loginID == "login-b")
    }

    /// A login that is back owns its rooms again; what a previous run owed it is no longer a removal (finding F4).
    @Test func aReturningLoginReleasesItsPendingRemoval() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        inbox.takeBridgeLogins(["whatsapp": []])
        inbox.labSeedCleanup(pending: ["!a": "whatsapp/login-a"], hidden: ["!o": "whatsapp"])
        inbox.takeBridgeLogins(["whatsapp": [a]])
        #expect(inbox.labCleanup.pending == 0)
        #expect(inbox.labCleanup.hidden == 0)
    }

    /// The bridge answer is committed only together with the login list (review R3-1/R4-3). The check reads the
    /// state while a later bridge answers: WhatsApp already answered, but the list must not be committed yet.
    @Test func bridgeAnswersAreCommittedAfterTheLoginList() async {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-abmelden"))
        final class Box: @unchecked Sendable {
            var whatsappAnswered = false
            var checked = false
            var seen: Set<String> = []
        }
        let box = Box()
        inbox.bridgeLoginAnswer = { bridge in
            switch bridge.network {
            case .whatsapp:
                box.whatsappAnswered = true
                return .success([BridgeLogin(network: .whatsapp, loginID: "login-a")])
            case .signal where box.whatsappAnswered:
                box.checked = true
                box.seen = await MainActor.run { inbox.labBridgeAnswers }
                return nil
            default:
                return nil
            }
        }
        await inbox.refreshBridgeAvailability()
        #expect(box.checked)
        #expect(!box.seen.contains("whatsapp"))
        #expect(inbox.labBridgeAnswers.contains("whatsapp"))
    }
}
