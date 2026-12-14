import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// What the sidebar and the iPhone service row may show. One façade for both: `sidebarNetworks`.
/// Only an active bridge login **and** a connected bridge appear; separated, logged-out or merely configured
/// services stay in Settings › Dienste.
@Suite @MainActor struct SidebarServicesTests {
    private let scratch = SidebarScratch()

    private func room(_ id: String, network: Network) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "Erfunden")
        room.isGroup = true
        return room
    }

    @Test func activeAndConnectedStays() {
        let inbox = scratch.inbox()
        inbox.markBridgeLoggedIn(.discord)
        inbox.markBridgeConnected(.discord)
        #expect(inbox.sidebarNetworks.contains(.discord))
        #expect(inbox.filterableNetworks.contains(.discord))
    }

    @Test func connectedWithoutActiveLoginIsHiddenOnceKnown() {
        let inbox = scratch.inbox()
        // The bridge is reachable/configured but has no active login: settings only, once the state is known.
        inbox.markBridgeConnected(.slack)
        inbox.markBridgeLoggedOut(.slack)
        #expect(!inbox.sidebarNetworks.contains(.slack))
        #expect(!inbox.filterableNetworks.contains(.slack))
    }

    @Test func loggedInWithoutConnectionIsHidden() {
        let inbox = scratch.inbox()
        inbox.markBridgeLoggedIn(.slack)
        #expect(!inbox.sidebarNetworks.contains(.slack))
        #expect(!inbox.filterableNetworks.contains(.slack))
    }

    @Test func separatedWithRoomsIsHiddenButChatsStayInAll() {
        let inbox = scratch.inbox()
        inbox.markBridgeConnected(.discord)
        inbox.markBridgeLoggedOut(.discord)
        inbox.show([room("!discord:hs", network: .discord)])
        #expect(!inbox.sidebarNetworks.contains(.discord))
        #expect(!inbox.filterableNetworks.contains(.discord))
        #expect(inbox.rooms.contains { $0.network == .discord })
    }

    @Test func aFallingFilterIsReset() {
        let inbox = scratch.inbox()
        inbox.markBridgeLoggedIn(.discord)
        inbox.markBridgeConnected(.discord)
        inbox.filterService(ServiceLoginRef(network: .discord))
        #expect(inbox.networkFilter == [.discord])
        inbox.markBridgeLoggedOut(.discord)
        #expect(inbox.networkFilter.isEmpty)
        #expect(inbox.loginFilter.isEmpty)
    }

    @Test func aRegisteredLoginShowsWithItsRooms() {
        let inbox = scratch.inbox()
        inbox.labSeedLogins([Network.telegram.rawValue: [
            BridgeLogin(network: .telegram, loginID: "a"),
            BridgeLogin(network: .telegram, loginID: "b"),
        ]])
        var first = room("!a:hs", network: .telegram)
        first.loginID = "a"
        var second = room("!b:hs", network: .telegram)
        second.loginID = "b"
        inbox.show([first, second])
        inbox.markBridgeLoggedIn(.telegram)
        inbox.markBridgeConnected(.telegram)
        let entries = inbox.filterableServiceEntries
        #expect(entries == [ServiceLoginRef(network: .telegram, loginID: "a"),
                            ServiceLoginRef(network: .telegram, loginID: "b")])
        // A login whose last chat went is no service any more, also while the bridge still reports it (user report
        // 4.11.2026: services without chats); it returns with its next chat.
        inbox.show([first])
        #expect(inbox.filterableServiceEntries == [ServiceLoginRef(network: .telegram, loginID: "a")])
        inbox.show([first, second])
        #expect(inbox.filterableServiceEntries == entries)
        inbox.takeBridgeLogins(["telegram": [BridgeLogin(network: .telegram, loginID: "a")]])
        // The remaining login owns the room, so it needs no login-less entry any more (docs/MEHRFACHKONTEN.md,
        // "Abmelden": a sole login takes its unattributed rooms with it).
        #expect(inbox.filterableServiceEntries == [ServiceLoginRef(network: .telegram, loginID: "a")])
    }

    @Test func anOutageKeepsTheLastConfirmedServiceAndItsFilter() async {
        let inbox = scratch.inbox()
        inbox.markBridgeConnected(.whatsapp)
        inbox.show([room("!wa:hs", network: .whatsapp)])
        inbox.bridgeLoginAnswer = { bridge in
            bridge.network == .whatsapp ? .success([BridgeLogin(network: .whatsapp, loginID: "a")]) : nil
        }
        await inbox.refreshBridgeAvailability()
        inbox.filterService(ServiceLoginRef(network: .whatsapp))
        #expect(inbox.sidebarNetworks.contains(.whatsapp))

        // A failed whoami/flow answer is unknown, not logged out: the tile and the filter stay.
        inbox.bridgeLoginAnswer = { _ in .failure(NSError(domain: "offline", code: 1)) }
        await inbox.refreshBridgeAvailability()
        #expect(inbox.sidebarNetworks.contains(.whatsapp))
        #expect(inbox.networkFilter == [.whatsapp])

        // The confirmed state survives a restart before the first refresh.
        let restart = scratch.inbox()
        #expect(restart.sidebarNetworks.contains(.whatsapp))
    }

    @Test func theStartPathLoadsBridgeStatusOnEveryPlatform() async {
        // Before the shared start path the iPhone never filled `loggedInBridges`, so a connected service
        // without local rooms was invisible although the Mac showed it.
        let inbox = scratch.inbox()
        inbox.show([room("!wa:hs", network: .whatsapp)])
        inbox.markBridgeConnected(.whatsapp)
        inbox.bridgeLoginAnswer = { bridge in
            bridge.network == .whatsapp ? .success([BridgeLogin(network: .whatsapp, loginID: "a")]) : nil
        }
        await inbox.refreshBridgeStatusIfNeeded()
        #expect(inbox.sidebarNetworks.contains(.whatsapp))
        #expect(inbox.filterableNetworks.contains(.whatsapp))
    }

    @Test func anEmptyMigrationKeyAndAFailedAnswerKeepServicesVisible() async {
        // First start after this build: no loggedInBridges key yet, only the persisted connected bridges.
        let alt = scratch.inbox()
        alt.markBridgeConnected(.discord)
        alt.show([room("!discord:hs", network: .discord)])
        let neu = scratch.inbox()
        neu.bridgeLoginAnswer = { _ in .failure(NSError(domain: "offline", code: 1)) }
        await neu.refreshBridgeStatusIfNeeded()
        #expect(neu.sidebarNetworks.contains(.discord))
        #expect(neu.filterableNetworks.contains(.discord))
        #expect(neu.disconnectedNetworks.isEmpty)
    }

    @Test func aSecondForegroundCallWithinAMinuteAsksOnce() async {
        let inbox = scratch.inbox()
        let zaehler = AnfrageZaehler()
        inbox.bridgeLoginAnswer = { _ in
            await zaehler.erhoehe()
            return nil
        }
        await inbox.refreshBridgeStatusIfNeeded()
        let nachStart = await zaehler.wert
        await inbox.refreshBridgeStatusIfNeeded()
        #expect(await zaehler.wert == nachStart)
        await inbox.refreshBridgeStatusIfNeeded(force: true)
        #expect(await zaehler.wert > nachStart)
    }

    @Test func settingsSeeSeparatedServicesWithRooms() {
        let inbox = scratch.inbox()
        inbox.markBridgeConnected(.discord)
        inbox.markBridgeLoggedOut(.discord)
        inbox.show([room("!discord:hs", network: .discord)])
        #expect(inbox.disconnectedNetworks == [.discord])
        #expect(!inbox.sidebarNetworks.contains(.discord))
        // A merely configured bridge is not "lost"; it belongs to the connect list.
        inbox.markBridgeConnected(.slack)
        #expect(!inbox.disconnectedNetworks.contains(.slack))
    }

    @Test func settingsKeepALoggedInServiceWithoutVisibleRooms() {
        let inbox = scratch.inbox()
        inbox.markBridgeLoggedIn(.discord)
        #expect(inbox.connectedServices.contains(.discord))
        #expect(!inbox.sidebarNetworks.contains(.discord)) // no connection/room in the sidebar
        #expect(!inbox.disconnectedNetworks.contains(.discord))
    }

    @Test func theRowAndTheRailShareOneList() {
        let inbox = scratch.inbox()
        inbox.markBridgeLoggedIn(.signal)
        inbox.markBridgeConnected(.signal)
        inbox.markBridgeConnected(.slack)
        inbox.show([room("!slack:hs", network: .slack)])
        #expect(Set(inbox.filterableNetworks) == Set(inbox.sidebarNetworks))
        #expect(Set(inbox.sidebarNetworks) == [.signal])
        // A connected bridge without login and a merely deployed bridge stay out.
        #expect(!inbox.sidebarNetworks.contains(.slack))
        #expect(!inbox.sidebarNetworks.contains(.discord))
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class SidebarScratch {
    let name = Testsuite.name("messingno.sidebar")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-sidebar-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}

private actor AnfrageZaehler {
    private(set) var wert = 0
    func erhoehe() { wert += 1 }
}
