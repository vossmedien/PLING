import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Every Slack workspace is its own service, also when the bridge creates no personal filtering space: the bridge's
/// own identifiers carry the team (`<team>-<user>`, portal `m.bridge.network.id` = team portal). The room-kind
/// switch, the service entries and the automatic Slack folder follow from that. Invented IDs only.
@Suite @MainActor struct SlackWorkspacesTests {
    private let scratch = SlackScratch()

    private func login(_ team: String, _ user: String, name: String) -> BridgeLogin {
        BridgeLogin(network: .slack, loginID: "\(team)-\(user)", remoteName: name)
    }

    private func room(_ id: String, network: Network = .slack, loginID: String?, kind: RoomKind,
                      unread: Int = 0) -> RoomSummary {
        // A timestamp makes it a list row, like a real bridged chat; the badge rule counts only rows.
        var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "Erfunden",
                               timestamp: Date().addingTimeInterval(-60))
        room.loginID = loginID
        room.roomKind = kind
        room.isDirect = kind == .direct
        room.isGroup = kind != .direct
        room.unread = unread
        return room
    }

    // MARK: Attribution

    @Test func aTeamNamesExactlyOneLogin() {
        let logins = [login("TA1", "U1", name: "A"), login("TA2", "U2", name: "B")]
        #expect(LoginAttribution.login(forTeam: "TA1", logins: logins) == "TA1-U1")
        #expect(LoginAttribution.login(forTeam: "TA2", logins: logins) == "TA2-U2")
    }

    @Test func anUnknownOrSharedTeamStaysUnassigned() {
        let logins = [login("TA1", "U1", name: "A"), login("TA1", "U2", name: "B")]
        // Two logins of one team cannot be told apart by the team alone: no guess.
        #expect(LoginAttribution.login(forTeam: "TA1", logins: logins) == nil)
        #expect(LoginAttribution.login(forTeam: "TA9", logins: logins) == nil)
        #expect(LoginAttribution.login(forTeam: nil, logins: logins) == nil)
        #expect(LoginAttribution.login(forTeam: "", logins: logins) == nil)
    }

    @Test func theKindsFollowTheBridgeType() {
        #expect(RoomKind.of(network: .slack, bridgeType: .dm, isDirect: true, isGroup: false) == .direct)
        #expect(RoomKind.of(network: .slack, bridgeType: .groupDM, isDirect: false, isGroup: true) == .group)
        // A Slack channel carries no type in m.bridge.
        #expect(RoomKind.of(network: .slack, bridgeType: .unspecified, isDirect: false, isGroup: true) == .channel)
        // Every other bridge's group is a group, not a channel.
        #expect(RoomKind.of(network: .whatsapp, bridgeType: .unspecified, isDirect: false, isGroup: true) == .group)
        // A room that is neither direct nor a group is never counted as a direct chat.
        #expect(RoomKind.of(network: .whatsapp, bridgeType: nil, isDirect: false, isGroup: false) == .group)
    }

    // MARK: Entries

    @Test func everyWorkspaceIsItsOwnEntry() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        let b = login("TA2", "U2", name: "Zweite")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a, b]])
        #expect(inbox.serviceEntries.contains(ServiceLoginRef(network: .slack, loginID: a.loginID)))
        #expect(inbox.serviceEntries.contains(ServiceLoginRef(network: .slack, loginID: b.loginID)))
        // No combined entry while every room is attributed.
        #expect(!inbox.serviceEntries.contains(ServiceLoginRef(network: .slack)))
    }

    @Test func oneLoginIsStillItsOwnService() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a]])
        #expect(inbox.serviceEntries == [ServiceLoginRef(network: .slack, loginID: a.loginID)])
    }

    @Test func unassignedRoomsKeepTheCombinedEntry() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        let b = login("TA2", "U2", name: "Zweite")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a, b]])
        inbox.show([room("!alt", loginID: nil, kind: .channel)])
        #expect(inbox.serviceEntries.contains(ServiceLoginRef(network: .slack)))
    }

    @Test func aWorkspaceWithoutRoomsWaitsForItsFirstRoom() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a]])
        // Known from an earlier run and still without a room: no tile (user report 4.11.2026). A workspace connected
        // while the app runs shows at once with "Chats folgen" (`DienstDatenbasisKachelnTests`).
        #expect(inbox.filterableServiceEntries.isEmpty)
        inbox.show([room("!r", loginID: a.loginID, kind: .channel)])
        #expect(inbox.filterableServiceEntries == [ServiceLoginRef(network: .slack, loginID: a.loginID)])
    }

    // MARK: Filtering and kinds

    @Test func choosingAWorkspaceKeepsItsRoomsAlsoWithoutASpace() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        let b = login("TA2", "U2", name: "Zweite")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a, b]])
        inbox.show([
            room("!a-kanal", loginID: a.loginID, kind: .channel, unread: 2),
            room("!a-dm", loginID: a.loginID, kind: .direct, unread: 1),
            room("!b-kanal", loginID: b.loginID, kind: .channel),
        ])
        inbox.filterService(ServiceLoginRef(network: .slack, loginID: a.loginID))
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["!a-kanal", "!a-dm"])
        #expect(inbox.unread(for: ServiceLoginRef(network: .slack, loginID: a.loginID)) == 3)
    }

    @Test func oneLoginHoldsItsUnattributedRooms() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a]])
        // The only login owns every room of its service, also one no space or team claims: that is what makes a
        // logout take old stock with it (docs/MEHRFACHKONTEN.md, "Abmelden").
        inbox.show([room("!kanal", loginID: nil, kind: .channel, unread: 4)])
        inbox.applyLoginMapping()
        let loginEntry = ServiceLoginRef(network: .slack, loginID: a.loginID)
        let serviceEntry = ServiceLoginRef(network: .slack)
        #expect(inbox.loginMatches(loginEntry, inbox.rooms[0]))
        #expect(!inbox.serviceEntries.contains(serviceEntry))
        #expect(inbox.unread(for: loginEntry) == 4)
        inbox.filterService(loginEntry)
        #expect(inbox.visibleRooms.map(\.id) == ["!kanal"])
    }

    @Test func theKindSwitchNarrowsOneService() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a]])
        inbox.show([
            room("!kanal", loginID: a.loginID, kind: .channel),
            room("!dm", loginID: a.loginID, kind: .direct),
            room("!gruppe", loginID: a.loginID, kind: .group),
        ])
        inbox.filterService(ServiceLoginRef(network: .slack, loginID: a.loginID))
        #expect(inbox.availableRoomKinds(for: ServiceLoginRef(network: .slack, loginID: a.loginID))
                == [.direct, .channel, .group])
        inbox.toggleRoomKind(.channel)
        #expect(inbox.visibleRooms.map(\.id) == ["!kanal"])
        inbox.toggleRoomKind(.channel)
        // The press that would empty the switch shows every kind again.
        inbox.kindFilter = []
        #expect(inbox.visibleRooms.count == 3)
    }

    @Test func anotherServiceStartsOnEveryKind() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.markBridgeLoggedIn(.whatsapp)
        inbox.markBridgeConnected(.whatsapp)
        inbox.labSeedLogins(["slack": [a], "whatsapp": [BridgeLogin(network: .whatsapp, loginID: "W1", remoteName: "Privat")]])
        inbox.filterService(ServiceLoginRef(network: .slack, loginID: a.loginID))
        inbox.toggleRoomKind(.channel)
        #expect(inbox.kindFilter == [.channel])
        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "W1"))
        #expect(inbox.kindFilter.isEmpty)
    }

    @Test func leavingTheServiceLiftsTheKindSwitch() {
        let inbox = scratch.inbox()
        let a = login("TA1", "U1", name: "Erste")
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.labSeedLogins(["slack": [a]])
        inbox.filterService(ServiceLoginRef(network: .slack, loginID: a.loginID))
        inbox.toggleRoomKind(.channel)
        #expect(inbox.kindFilter == [.channel])
        // No service selected: a stale kind would filter the whole inbox without a visible switch.
        inbox.networkFilter = []
        #expect(inbox.kindFilter.isEmpty)
    }

    @Test func aFifthWorkspaceArrivesAtRuntime() {
        let inbox = scratch.inbox()
        let teams = ["TA1", "TA2", "TA3", "TA4"]
        var logins = teams.enumerated().map { login($0.element, "U\($0.offset + 1)", name: "Werkstatt \($0.offset + 1)") }
        inbox.markBridgeLoggedIn(.slack)
        inbox.markBridgeConnected(.slack)
        inbox.takeBridgeLogins(["slack": logins])
        inbox.show(logins.enumerated().map { offset, login in
            room("!kanal-\(offset)", loginID: login.loginID, kind: .channel, unread: offset + 1)
        })
        // The model creates the folder, not a view.
        #expect(inbox.railLayout.folders.first { $0.name == "Slack" }?.slotIDs.count == 4)

        // The bridge reports a fifth login while the app runs. Its rooms arrive before the space mapping, so only
        // the bridge's team ID names the workspace.
        let fuenfter = login("TA5", "U5", name: "Neuer Workspace")
        logins.append(fuenfter)
        inbox.takeBridgeLogins(["slack": logins])
        inbox.labSeed(rooms: inbox.rooms + [
            room("!kanal-5", loginID: nil, kind: .channel, unread: 9),
            room("!dm-5", loginID: nil, kind: .direct, unread: 2),
        ], bridge: [
            "!kanal-5": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "TA5")),
            "!dm-5": BridgeRoomInfo(ref: BridgeRoomRef(networkID: "TA5")),
        ])
        inbox.applyLoginMapping()

        // Own service, all rooms attributed, no restart and no manual step.
        let neuerEintrag = ServiceLoginRef(network: .slack, loginID: fuenfter.loginID)
        #expect(inbox.serviceEntries.contains(neuerEintrag))
        #expect(inbox.filterableServiceEntries.contains(neuerEintrag))
        #expect(inbox.rooms.filter { $0.loginID == fuenfter.loginID }.count == 2)
        inbox.filterService(neuerEintrag)
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["!kanal-5", "!dm-5"])
        #expect(inbox.availableRoomKinds(for: neuerEintrag) == [.direct, .channel])
        #expect(inbox.unread(for: neuerEintrag) == 11)

        // The model put the new login into the existing folder; no view and no manual step was needed.
        #expect(inbox.railLayout.folders.first { $0.name == "Slack" }?.slotIDs.contains(slotID(neuerEintrag)) == true)
        #expect(inbox.railLayout.folders.first { $0.name == "Slack" }?.slotIDs.count == 5)
    }

    private func slotID(_ entry: ServiceLoginRef) -> String {
        entry.loginID.map { RailSlot.login(entry.network, $0).id } ?? RailSlot.service(entry.network).id
    }

    @Test func aSlackChannelWithoutTypeIsNeverDirect() {
        // A Slack channel carries no type in m.bridge. Few known members must not turn it into a direct chat.
        let channel = RoomFacts(homeserver: "hs.invalid", name: "#kanal", topic: nil, isInvite: false, isDirectFlag: false,
                                inviter: nil, heroes: ["@slack_U1:hs.invalid"], serviceMembers: ["@slackbot:hs.invalid"],
                                joinedMembers: 2, memberEstimate: 2, canSend: true, bridgeType: nil)
        let klassifiziert = RoomClassifier.classify(channel)
        #expect(klassifiziert.kind == .group)
        #expect(klassifiziert.roomKind == .channel)

        // m.direct still makes a Slack room a direct chat; its DMs also carry `dm`.
        let directFlag = RoomFacts(homeserver: "hs.invalid", name: "Kontakt", topic: nil, isInvite: false, isDirectFlag: true,
                                   inviter: nil, heroes: [], serviceMembers: [], joinedMembers: 0, memberEstimate: 0,
                                   canSend: true, bridgeType: nil)
        #expect(RoomClassifier.classify(directFlag).roomKind == .direct)
        let dm = RoomFacts(homeserver: "hs.invalid", name: "Kontakt", topic: nil, isInvite: false, isDirectFlag: false,
                           inviter: nil, heroes: [], serviceMembers: [], joinedMembers: 2, memberEstimate: 2,
                           canSend: true, bridgeType: .dm)
        #expect(RoomClassifier.classify(dm).roomKind == .direct)
        let groupDM = RoomFacts(homeserver: "hs.invalid", name: "Kleingruppe", topic: nil, isInvite: false, isDirectFlag: false,
                                inviter: nil, heroes: [], serviceMembers: [], joinedMembers: 3, memberEstimate: 3,
                                canSend: true, bridgeType: .groupDM)
        #expect(RoomClassifier.classify(groupDM).roomKind == .group)
    }

    @Test func twoWritersNeverCreateTwoSlackFolders() {
        let slots = ["service:slack:TA1-U1", "service:slack:TA2-U2"]
        let a = RailLayout(defaults: scratch.defaults)
        let b = RailLayout(defaults: scratch.defaults)
        a.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        // The second instance was created before the first wrote; its own read must still find the folder.
        b.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        let neu = RailLayout(defaults: scratch.defaults)
        #expect(neu.folders.filter { $0.name == "Slack" }.count == 1)
        #expect(neu.folders.first { $0.name == "Slack" }?.slotIDs == slots)
    }

    @Test func aRenamedSlackFolderStaysDissolved() {
        let layout = scratch.layout()
        let slots = ["service:slack:TA1-U1", "service:slack:TA2-U2"]
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        let id = layout.folders.first { $0.name == "Slack" }!.id
        layout.rename(id, to: "Meine Teams")
        layout.deleteFolder(id)
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        #expect(layout.folders.isEmpty)
    }

    @Test func dissolvingThroughTheRailKeepsTheFolderDissolved() {
        let layout = scratch.layout()
        let slots = ["service:slack:TA1-U1", "service:slack:TA2-U2"]
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        // The rail dissolves a folder by taking its own state over, not by calling deleteFolder.
        layout.adopt(orderIDs: slots, folders: [], collapsed: [])
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        #expect(layout.folders.isEmpty)
    }

    @Test func anOldSingleEntrySlotBecomesTheLoginSlot() {
        let inbox = scratch.inbox()
        inbox.takeBridgeLogins(["slack": [login("TA1", "U1", name: "Werkstatt")]])
        let defaults = scratch.defaults
        defaults.set("service:slack,service:whatsapp", forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"11111111-1111-1111-1111-111111111111","name":"Slack","slotIDs":["service:slack"]}]"#,
                     forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)
        layout.migrateSlots(inbox.canonicalSlotID)
        #expect(layout.orderIDs == ["service:slack:TA1-U1", "service:whatsapp"])
        #expect(layout.folders.isEmpty, "der Ein-Dienst-Ordner aus dem Altbestand löst sich auf")
    }

    // MARK: Rail layout

    @Test func aWorkspaceTheUserPulledOutIsNotCollectedAgain() {
        let layout = scratch.layout()
        let slots = ["service:slack:TA1-U1", "service:slack:TA2-U2", "service:whatsapp"]
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        let folder = layout.folders.first { $0.name == "Slack" }
        // Pulling one workspace out leaves a single service behind: the folder dissolves there and stays dissolved,
        // so the next bridge answer does not collect the pulled-out workspace again.
        layout.removeSlot("service:slack:TA2-U2", from: folder!.id)
        layout.setOrder(layout.orderIDs + ["service:slack:TA2-U2"])
        #expect(layout.folders.isEmpty)
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        #expect(layout.folders.isEmpty, "der aufgelöste Dienstordner wird nicht neu gebaut")
    }

    @Test func aDissolvedSlackFolderStaysDissolved() {
        let layout = scratch.layout()
        let slots = ["service:slack:TA1-U1", "service:slack:TA2-U2"]
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        let folder = layout.folders.first { $0.name == "Slack" }
        layout.deleteFolder(folder!.id)
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName, slotIDs: slots)
        #expect(layout.folders.isEmpty)
    }

    @Test func aNewWorkspaceJoinsTheExistingFolder() {
        let layout = scratch.layout()
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName,
                                   slotIDs: ["service:slack:TA1-U1", "service:slack:TA2-U2"])
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName,
                                   slotIDs: ["service:slack:TA1-U1", "service:slack:TA2-U2", "service:slack:TA3-U3"])
        #expect(layout.folders.first { $0.name == "Slack" }?.slotIDs.last == "service:slack:TA3-U3")
    }

    @Test func theLayoutSurvivesAReload() {
        let layout = scratch.layout()
        layout.ensureServiceFolder(for: .slack, name: RailLayout.slackFolderName,
                                   slotIDs: ["service:slack:TA1-U1", "service:slack:TA2-U2"])
        let folder = layout.folders.first { $0.name == "Slack" }!
        layout.toggleCollapsed(folder.id)
        let neu = RailLayout(defaults: scratch.defaults)
        #expect(neu.folders.first { $0.name == "Slack" }?.id == folder.id)
        #expect(neu.isCollapsed(folder.id))
    }
}

private final class SlackScratch {
    let name = Testsuite.name("messingno.slack")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func layout() -> RailLayout { RailLayout(defaults: defaults) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-slack-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
