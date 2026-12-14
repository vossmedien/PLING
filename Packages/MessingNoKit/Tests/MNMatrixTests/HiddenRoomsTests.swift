import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// A logout only hides its rooms: the server keeps them, and the same login gets them back (see `HiddenBridgeRooms`).
@MainActor @Suite struct HiddenRoomsTests {
    private let suite = Testsuite.name("hiddenrooms")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-hiddenrooms-\(UUID().uuidString)")

    private struct EmptyStore: SessionStore {
        let session: StoredSession?
        init(_ session: StoredSession? = nil) { self.session = session }
        func load() -> StoredSession? { session }
        func save(_ session: StoredSession) throws {}
        func clear() {}
    }

    private var session: StoredSession {
        StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                      accessToken: "erfunden", refreshToken: nil)
    }

    private func inbox(_ defaults: UserDefaults) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return InboxModel(store: EmptyStore(session), dataDirectory: directory, defaults: defaults,
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }

    private func room(_ id: String, network: Network = .signal, preview: String = "Hallo") -> RoomSummary {
        RoomSummary(id: id, name: "Raum \(id)", network: network, preview: preview)
    }

    @Test func hidesOnlyTheNamedLoginAndReleasesItAgain() {
        let key = HiddenBridgeRooms.key(network: .signal, loginID: "eins")
        var hidden = HiddenBridgeRooms()
        hidden.hide(["!a", "!b"], by: key)
        #expect(hidden.hides("!a"))
        #expect(hidden.hides("!a", by: key))
        #expect(!hidden.hides("!c"))
        hidden.hide(["!c"], by: HiddenBridgeRooms.key(network: .telegram, loginID: "zwei"))
        let released = hidden.reveal(loginKey: key)
        #expect(released)
        #expect(!hidden.hides("!a"))
        #expect(hidden.hides("!c"))
        hidden.forget(["!c"])
        #expect(hidden.roomIDs.isEmpty)
    }

    /// The persisted list survives a restart and a later list refresh, so a logged-out account does not reappear.
    @Test func aLogoutHidesItsRoomsAcrossARestart() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let login = BridgeLogin(network: .signal, loginID: "eins")
        let first = try inbox(defaults)
        first.bridgeLoginAnswer = { _ in .success([]) }
        first.bridgeLogoutAnswer = { _, _ in }
        first.takeBridgeLogins(["signal": [login]])
        first.show([room("!a"), room("!b"), room("!telegram", network: .telegram)])

        await first.logout(login)

        #expect(first.rooms.map(\.id) == ["!telegram"])
        // Nothing is queued for leaving: a logout only hides.
        #expect(first.labCleanup.pending == 0)
        #expect(first.hiddenRooms.hides("!a"))
        #expect(first.hiddenRooms.hides("!b"))
        #expect(!first.hiddenRooms.hides("!telegram"))
        #expect(first.logins(for: .signal).isEmpty)

        // A restart reads the same list and must still keep the rooms out, also when a sync offers them again.
        let second = try inbox(defaults)
        #expect(second.hiddenRooms.hides("!a"))
        second.show([room("!a"), room("!b"), room("!telegram", network: .telegram)])
        #expect(second.rooms.map(\.id) == ["!telegram"])
    }

    /// The same account answers again: its rooms return. A second account of the service keeps its own chats.
    @Test func theSameLoginGetsItsRoomsBack() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let login = BridgeLogin(network: .signal, loginID: "eins")
        let inbox = try inbox(defaults)
        inbox.takeBridgeLogins(["signal": [login]])
        inbox.show([room("!a")])
        inbox.hiddenRooms.hide(["!a"], by: HiddenBridgeRooms.key(network: .signal, loginID: "eins"))
        inbox.show([room("!a")])
        #expect(inbox.rooms.isEmpty)

        inbox.takeBridgeLogins(["signal": [login, BridgeLogin(network: .signal, loginID: "zwei")]])

        #expect(!inbox.hiddenRooms.hides("!a"))
        inbox.show([room("!a"), room("!zwei")])
        #expect(inbox.rooms.map(\.id).sorted() == ["!a", "!zwei"])
    }

    /// Two logins the bridge drops at once keep their own keys: the return of one brings back only its own chats.
    @Test func twoDroppedLoginsReturnOneByOne() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        var roomA = room("!a", network: .whatsapp)
        roomA.loginID = "login-a"
        var roomB = room("!b", network: .whatsapp)
        roomB.loginID = "login-b"
        inbox.labSeed(rooms: [roomA, roomB, room("!alt", network: .whatsapp)], bridge: [
            "!spaceA": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp", loginID: "login-a", children: ["!a"]),
            "!spaceB": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp", loginID: "login-b", children: ["!b"]),
        ])

        inbox.takeBridgeLogins(["whatsapp": []])
        #expect(inbox.hiddenRooms.hides("!a", by: HiddenBridgeRooms.key(network: .whatsapp, loginID: "login-a")))
        #expect(inbox.hiddenRooms.hides("!b", by: HiddenBridgeRooms.key(network: .whatsapp, loginID: "login-b")))
        // A room nothing attributes goes at once too, under the whole service, not only at the next start.
        #expect(inbox.hiddenRooms.hides("!alt", by: "whatsapp/"))
        #expect(inbox.labCleanup.pending == 0)

        #expect(!inbox.rooms.contains { $0.id == "!a" || $0.id == "!b" || $0.id == "!alt" })

        inbox.takeBridgeLogins(["whatsapp": [a]])
        #expect(!inbox.hiddenRooms.hides("!a"))
        #expect(!inbox.hiddenRooms.hides("!alt"))
        #expect(inbox.hiddenRooms.hides("!b"))
        #expect(inbox.hiddenRooms.hides("!spaceB"))
    }

    /// "Trennen" of a whole service with two logins: every room is hidden under the login it belongs to, nothing is
    /// queued for leaving, and each returning login brings back only its own chats.
    @Test func disconnectingAServiceHidesPerLoginAndLeavesNothing() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.bridgeLoginAnswer = { _ in .success([]) }
        let loggedOut = LoggedOut()
        inbox.bridgeLogoutAnswer = { _, id in await loggedOut.add(id) }
        let a = BridgeLogin(network: .whatsapp, loginID: "login-a")
        let b = BridgeLogin(network: .whatsapp, loginID: "login-b")
        inbox.takeBridgeLogins(["whatsapp": [a, b]])
        inbox.labSeed(rooms: [room("!a", network: .whatsapp), room("!b", network: .whatsapp),
                              room("!alt", network: .whatsapp), room("!signal")], bridge: [
            "!spaceA": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp", loginID: "login-a", children: ["!a"]),
            "!spaceB": BridgeRoomInfo(type: .personalFilteringSpace, protocolID: "whatsapp", loginID: "login-b", children: ["!b"]),
        ])

        await inbox.disconnect(.whatsapp)

        #expect(await loggedOut.ids.sorted() == ["login-a", "login-b"])
        #expect(inbox.labCleanup.pending == 0)
        #expect(inbox.hiddenRooms.hides("!a", by: "whatsapp/login-a"))
        #expect(inbox.hiddenRooms.hides("!b", by: "whatsapp/login-b"))
        #expect(inbox.hiddenRooms.hides("!alt", by: "whatsapp/"))
        #expect(inbox.rooms.map(\.id) == ["!signal"])

        inbox.takeBridgeLogins(["whatsapp": [b]])
        #expect(inbox.hiddenRooms.hides("!a"))
        #expect(!inbox.hiddenRooms.hides("!b"))
        #expect(!inbox.hiddenRooms.hides("!alt"))
    }

    /// With one login, "Trennen" keeps unattributed rooms with that login, as a logout of it does: another account
    /// of the service must not get them.
    @Test func disconnectingASingleLoginServiceKeepsItsRoomsWithThatLogin() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.bridgeLoginAnswer = { _ in .success([]) }
        inbox.bridgeLogoutAnswer = { _, _ in }
        inbox.takeBridgeLogins(["signal": [BridgeLogin(network: .signal, loginID: "eins")]])
        inbox.labSeed(rooms: [room("!alt")])

        await inbox.disconnect(.signal)

        #expect(inbox.hiddenRooms.hides("!alt", by: "signal/eins"))
        inbox.takeBridgeLogins(["signal": [BridgeLogin(network: .signal, loginID: "zwei")]])
        #expect(inbox.hiddenRooms.hides("!alt"))
    }

    /// "Entfernen und Daten löschen" for a service that is already logged out: the hidden chats are now left, and
    /// the hidden note goes with them.
    @Test func removingALoggedOutServiceLeavesItsHiddenRooms() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.bridgeLoginAnswer = { _ in .success([]) }
        inbox.bridgeLogoutAnswer = { _, _ in }
        inbox.takeBridgeLogins(["signal": [BridgeLogin(network: .signal, loginID: "eins")]])
        inbox.labSeed(rooms: [room("!a"), room("!b")])
        await inbox.disconnect(.signal)
        #expect(inbox.labCleanup.pending == 0)
        #expect(inbox.logins(for: .signal).isEmpty)
        // The leave is refused, so the queue shows what the removal attempted.
        inbox.labLeaveFailure = { _ in true }

        await inbox.removeLoggedOutService(.signal)

        #expect(inbox.labCleanup.pending == 2)
        #expect(!inbox.hiddenRooms.hides("!a"))
        #expect(!inbox.hiddenRooms.hides("!b"))
        #expect(inbox.rooms.isEmpty)
    }

    /// The device still shows "Getrennt", but the account signed in again elsewhere: the bridge reports a login. The
    /// removal stops before anything happens: no logout, no leave, and the chats come back under the login.
    @Test func aLoggedOutServiceThatIsBackElsewhereIsNotRemoved() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let login = BridgeLogin(network: .signal, loginID: "eins")
        let bridge = BridgeAnswer()
        inbox.bridgeLoginAnswer = { info in info.network == .signal ? .success(bridge.logins) : .success([]) }
        let loggedOut = LoggedOut()
        inbox.bridgeLogoutAnswer = { _, id in await loggedOut.add(id) }
        inbox.takeBridgeLogins(["signal": [login]])
        inbox.labSeed(rooms: [room("!a"), room("!b")])
        await inbox.disconnect(.signal)
        #expect(await loggedOut.ids == ["eins"])
        #expect(inbox.hiddenRooms.hides("!a"))
        // Meanwhile on another device: the same account is logged in again.
        bridge.logins = [login]
        inbox.labLeaveFailure = { _ in Issue.record("a room was left"); return true }

        await inbox.removeLoggedOutService(.signal)

        #expect(await loggedOut.ids == ["eins"])
        #expect(inbox.labCleanup.pending == 0)
        #expect(!inbox.hiddenRooms.hides("!a"))
        #expect(inbox.logins(for: .signal).map(\.loginID) == ["eins"])
        #expect(inbox.connectedServices.contains(.signal))
        #expect(inbox.errorMessage?.contains("wieder angemeldet") == true)
    }

    /// Without an answer from the bridge the removal of a logged-out service does nothing at all.
    @Test func aLoggedOutServiceIsNotRemovedWithoutABridgeAnswer() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.bridgeLoginAnswer = { _ in .success([]) }
        inbox.bridgeLogoutAnswer = { _, _ in }
        inbox.takeBridgeLogins(["signal": [BridgeLogin(network: .signal, loginID: "eins")]])
        inbox.labSeed(rooms: [room("!a")])
        await inbox.disconnect(.signal)
        inbox.bridgeLoginAnswer = { _ in nil }

        await inbox.removeLoggedOutService(.signal)

        #expect(inbox.labCleanup.pending == 0)
        #expect(inbox.hiddenRooms.hides("!a"))
        #expect(inbox.errorMessage?.contains("nicht bestätigt") == true)
    }

    private final class BridgeAnswer: @unchecked Sendable {
        var logins: [BridgeLogin] = []
    }

    private actor LoggedOut {
        var ids: [String] = []
        func add(_ id: String) { ids.append(id) }
    }

    /// Old stock: a logout before this change queued its rooms for leaving. The next start hides them instead.
    @Test func queuedLogoutRemovalsBecomeHiddenRooms() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        var old = BridgeCleanupState()
        old.pendingRemovals = ["!a": "signal/eins", "!b": "signal/"]
        defaults.set(try JSONEncoder().encode(old), forKey: "messingno.bridgeCleanup.v1")
        let first = try inbox(defaults)
        #expect(first.hiddenRooms.hides("!a", by: "signal/eins"))
        #expect(first.hiddenRooms.hides("!b", by: "signal/"))
        let saved = try #require(defaults.data(forKey: "messingno.bridgeCleanup.v1"))
        #expect(try JSONDecoder().decode(BridgeCleanupState.self, from: saved).pendingRemovals.isEmpty)
        // Once per account: a later explicit removal is not turned into hiding again.
        var later = BridgeCleanupState()
        later.pendingRemovals = ["!c": "signal/zwei"]
        defaults.set(try JSONEncoder().encode(later), forKey: "messingno.bridgeCleanup.v1")
        let again = try inbox(defaults)
        #expect(!again.hiddenRooms.hides("!c"))
    }

    /// A crash in the middle of the migration: whatever was written, the next start finishes it and never finds the
    /// mark set while the queue still holds the logout's rooms (the startup retry would leave them).
    @Test(arguments: [InboxModel.MigrationStep.hiddenSaved, .queueSaved])
    func anInterruptedMigrationIsRepeatedAndLeavesNothing(_ step: InboxModel.MigrationStep) throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let mark = "messingno.logoutHidesOnly.v1"
        let first = try inbox(defaults)
        // Old stock as a build before this change left it: queued logout removals and no mark.
        defaults.removeObject(forKey: mark)
        first.labSeedCleanup(pending: ["!a": "signal/eins", "!b": "whatsapp"])

        first.migrateLogoutRemovalsToHiding(crashAfter: step)

        // The process ends here. The mark is not stored, so the work is not considered done.
        #expect(!defaults.bool(forKey: mark))
        let second = try inbox(defaults)
        #expect(defaults.bool(forKey: mark))
        #expect(second.labCleanup.pending == 0)
        #expect(second.hiddenRooms.hides("!a", by: "signal/eins"))
        // An interim build stored the bare service; it is kept as the whole-service key, which a login releases.
        #expect(second.hiddenRooms.hides("!b", by: "whatsapp/"))
        second.takeBridgeLogins(["whatsapp": [BridgeLogin(network: .whatsapp, loginID: "neu")]])
        #expect(!second.hiddenRooms.hides("!b"))
    }

    /// The explicit removal drops the hidden note as well, so nothing stays behind for a later login.
    @Test func anExplicitRemovalForgetsTheHiddenNote() {
        var hidden = HiddenBridgeRooms()
        hidden.hide(["!a"], by: HiddenBridgeRooms.key(network: .discord, loginID: "eins"))
        hidden.forget(["!a"])
        #expect(hidden.roomIDs.isEmpty)
        hidden.hide(["!b"], by: HiddenBridgeRooms.key(network: .discord, loginID: "eins"))
        hidden.forget(network: .discord)
        #expect(hidden.roomIDs.isEmpty)
    }
}
