import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// #72, user report 16.11.2026: the open Slack folder (four workspaces and a web account) kept showing Nextcloud Talk,
/// and a second row "Direkt / Gruppen" doubled the filter row. Invented IDs and names only.
@Suite @MainActor struct OrdnerWahlTests {
    private let scratch = OrdnerScratch()

    private static let slackLogins = ["TA1-U1", "TA2-U2", "TA3-U3", "TA4-U4"]
    /// The folder as the rail stores it: four Slack logins plus one web account.
    private static let slackOrdner = slackLogins.map { "service:slack:\($0)" } + ["account:5D06FB8F-0000-4000-8000-000000000001"]

    private func room(_ id: String, _ network: Network, loginID: String?, kind: RoomKind) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "Erfunden",
                               timestamp: Date())
        room.loginID = loginID
        room.roomKind = kind
        room.isDirect = kind == .direct
        room.isGroup = kind != .direct
        return room
    }

    /// Slack with four workspaces and Nextcloud Talk with one login, each with chats of several kinds.
    private func inbox() -> InboxModel {
        let inbox = scratch.inbox()
        for network in [Network.slack, .nextcloudtalk] {
            inbox.markBridgeLoggedIn(network)
            inbox.markBridgeConnected(network)
        }
        inbox.labSeedLogins([
            "slack": Self.slackLogins.map { BridgeLogin(network: .slack, loginID: $0, remoteName: "Arbeit \($0)") },
            "nextcloudtalk": [BridgeLogin(network: .nextcloudtalk, loginID: "nc1", remoteName: "Cloud")],
        ])
        inbox.show([
            room("!kanal", .slack, loginID: "TA1-U1", kind: .channel),
            room("!dm", .slack, loginID: "TA2-U2", kind: .direct),
            room("!gruppe", .slack, loginID: "TA3-U3", kind: .group),
            room("!nc-dm", .nextcloudtalk, loginID: "nc1", kind: .direct),
            room("!nc-gruppe", .nextcloudtalk, loginID: "nc1", kind: .group),
        ])
        return inbox
    }

    @Test func aFolderOfOneServiceStandsForThatService() {
        #expect(InboxModel.ordnerDienst(Self.slackOrdner) == .slack)
        #expect(InboxModel.ordnerDienst(["service:slack", "service:slack:TA1-U1"]) == .slack)
        // Several services or web accounts alone are a collection: opening it selects nothing.
        #expect(InboxModel.ordnerDienst(["service:slack:TA1-U1", "service:nextcloudtalk:nc1"]) == nil)
        #expect(InboxModel.ordnerDienst(["account:5D06FB8F-0000-4000-8000-000000000001", "messages"]) == nil)
    }

    /// The reported state: Nextcloud Talk chosen, then the Slack folder opened. The list shows Slack, nothing else.
    @Test func openingTheSlackFolderShowsSlackInsteadOfTheEarlierService() {
        let inbox = inbox()
        inbox.filterService(ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1"))
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["!nc-dm", "!nc-gruppe"])

        inbox.oeffneOrdner(Self.slackOrdner)
        #expect(inbox.networkFilter == [.slack])
        #expect(inbox.loginFilter.isEmpty)
        #expect(!inbox.isServiceFiltered(ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1")))
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["!kanal", "!dm", "!gruppe"])
    }

    /// A workspace chosen inside the folder stays chosen when the folder opens again.
    @Test func aChoiceInsideTheFolderStays() {
        let inbox = inbox()
        inbox.filterService(ServiceLoginRef(network: .slack, loginID: "TA2-U2"))
        inbox.oeffneOrdner(Self.slackOrdner)
        #expect(inbox.loginFilter == ["TA2-U2"])
        #expect(inbox.visibleRooms.map(\.id) == ["!dm"])
    }

    /// Two folders of one service: each shows its own workspaces, and a workspace of the other folder gives way.
    @Test func aFolderOfSomeWorkspacesShowsJustThose() {
        let inbox = inbox()
        let arbeit = ["service:slack:TA1-U1", "service:slack:TA2-U2"]
        let privat = ["service:slack:TA3-U3", "service:slack:TA4-U4"]
        inbox.oeffneOrdner(arbeit)
        #expect(inbox.networkFilter == [.slack])
        #expect(inbox.loginFilter == ["TA1-U1", "TA2-U2"])
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["!kanal", "!dm"])

        inbox.filterService(ServiceLoginRef(network: .slack, loginID: "TA1-U1"))
        inbox.oeffneOrdner(privat)
        #expect(inbox.loginFilter == ["TA3-U3", "TA4-U4"])
        #expect(inbox.visibleRooms.map(\.id) == ["!gruppe"])

        // A folder with the service's own entry stands for the whole service: a workspace chosen in it stays, another
        // service gives way to all of Slack.
        inbox.oeffneOrdner(["service:slack", "service:slack:TA1-U1"])
        #expect(inbox.loginFilter == ["TA3-U3", "TA4-U4"])
        inbox.filterService(ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1"))
        inbox.oeffneOrdner(["service:slack", "service:slack:TA1-U1"])
        #expect(inbox.networkFilter == [.slack])
        #expect(inbox.loginFilter.isEmpty)
    }

    /// A kind still switched on after the service changed stays visible as a chip, so it can be switched off.
    @Test func aKindLeftOnStaysVisible() {
        let inbox = inbox()
        inbox.filterService(ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1"))
        inbox.kindFilter = [.channel]
        #expect(inbox.zusatzRaumarten == [.channel])
        #expect(inbox.visibleRooms.isEmpty)
        inbox.toggleRoomKind(.channel)
        #expect(inbox.zusatzRaumarten.isEmpty)
        #expect(inbox.visibleRooms.count == 2)
    }

    /// The "Nachrichten" tile is no service: opening the Slack folder leaves it for Slack.
    @Test func openingTheFolderLeavesTheMessagesTile() {
        let inbox = inbox()
        inbox.networkFilter = [.slack]
        inbox.imOnly = true
        inbox.oeffneOrdner(Self.slackOrdner)
        #expect(!inbox.imOnly)
        #expect(inbox.networkFilter == [.slack])
    }

    /// One filter row: a service whose kinds are direct chats and groups adds no chip, since "Direkt" and "Gruppen"
    /// stand in the row already. Slack adds "Kanäle" only.
    @Test func theFilterRowAddsOnlyKindsItDoesNotHave() {
        let inbox = inbox()
        inbox.filterService(ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1"))
        #expect(inbox.availableRoomKinds(for: ServiceLoginRef(network: .nextcloudtalk, loginID: "nc1")) == [.direct, .group])
        #expect(inbox.zusatzRaumarten.isEmpty)

        inbox.oeffneOrdner(Self.slackOrdner)
        #expect(inbox.zusatzRaumarten == [.channel])
        inbox.toggleRoomKind(.channel)
        #expect(inbox.visibleRooms.map(\.id) == ["!kanal"])
        inbox.toggleRoomKind(.channel)
        #expect(inbox.visibleRooms.count == 3)

        // No single service: no kind chip.
        inbox.networkFilter = []
        #expect(inbox.zusatzRaumarten.isEmpty)
    }
}

private final class OrdnerScratch {
    let name = Testsuite.name("messingno.ordnerwahl")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-ordner-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
