import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// What a service and a login badge count: exactly the unread chats the list shows after picking that entry.
///
/// The reported bug: a WhatsApp service badge showed 8 while the list showed nothing of it. Three different rules
/// counted the same thing (the badge, the service row, the login row). These tests pin the one shared rule per case:
/// invitations, status feeds, the active focus profile, a second login, a server count only, snooze and archive.
@Suite @MainActor struct DienstBadgeTests {
    private let scratch = DienstBadgeScratch()

    private func room(_ id: String, network: Network = .whatsapp, unread: Int = 0, server: Int = 0,
                      invite: Bool = false, status: Bool = false, archived: Bool = false, muted: Bool = false,
                      marked: Bool = false, loginID: String? = nil,
                      timestamp: Date? = Date(timeIntervalSince1970: 1_700_000_000)) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "Erfunden",
                               unread: unread, isInvite: invite, isArchived: archived, isMuted: muted)
        room.timestamp = timestamp
        room.unreadOnServer = server
        room.isStatusFeed = status
        room.isMarkedUnread = marked
        room.loginID = loginID
        return room
    }

    /// The number the list itself shows: the numbers of its drawn rows, each taken from the row's own display rule
    /// (a muted row shows a dot, an invitation none). Deliberately not `BadgeRule`: the badge is what this is
    /// compared against, so the list side must come from the rows. A room without a loaded message has no row
    /// (`InboxSection.appearsInList`), exactly like the Mac and iPhone lists.
    private func listCount(_ inbox: InboxModel) -> Int {
        inbox.visibleRooms.filter(\.section.appearsInList).reduce(0) { $0 + $1.rowUnread }
    }

    private func service(_ inbox: InboxModel, _ network: Network) {
        inbox.markBridgeLoggedIn(network)
        inbox.markBridgeConnected(network)
    }

    @Test func anInviteDoesNotCountOnTheServiceBadge() {
        // An invitation is a request, not a chat with messages to read; the list already shows it as "Einladung".
        let inbox = scratch.inbox()
        inbox.show([room("einladung", unread: 8, invite: true), room("chat", unread: 2)])
        service(inbox, .whatsapp)
        #expect(inbox.visibleRooms.map(\.id).contains("einladung"))
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 2)
        #expect(inbox.badgeCount == 2)
    }

    @Test func aStatusFeedDoesNotCountOnTheServiceBadge() {
        // Stories are not messages: the list shows them in their own section with a story ring, never as a count.
        let inbox = scratch.inbox()
        inbox.show([room("status", server: 9, status: true), room("chat", server: 3)])
        service(inbox, .whatsapp)
        #expect(inbox.visibleRooms.map(\.id).contains("status"))
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 3)
        #expect(inbox.badgeCount == 3)
    }

    @Test func aRoomOutsideTheActiveProfileIsNotCounted() {
        // The list obeys the focus profile; a badge that counted its hidden rooms showed a number with no row behind it.
        let inbox = scratch.inbox()
        inbox.show([room("arbeit", network: .slack, unread: 2), room("privat", network: .whatsapp, unread: 4)])
        service(inbox, .slack)
        service(inbox, .whatsapp)
        inbox.preferences.updateProfile(FocusProfile(id: "arbeit", name: "Arbeit", networks: [.slack]))
        inbox.preferences.activeProfileID = "arbeit"
        #expect(inbox.visibleRooms.map(\.id) == ["arbeit"])
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 0)
        #expect(inbox.unread(for: ServiceLoginRef(network: .slack)) == 2)
        #expect(inbox.badgeCount == 2)
        #expect(inbox.totalUnread == 2)
    }

    @Test func aSecondLoginCountsOnTheServiceThatShowsIt() {
        // Picking the service shows every login's chats; the service badge must be that sum, the login badge its own.
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ]])
        service(inbox, .whatsapp)
        inbox.show([room("privat", unread: 3, loginID: "a"),
                    room("arbeit", unread: 2, loginID: "b"),
                    room("alt", unread: 1)])
        let ganz = ServiceLoginRef(network: .whatsapp)
        #expect(inbox.unread(for: ganz) == 6)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "a")) == 3)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "b")) == 2)
        // A folder holding service and both logins counts every chat once, never three times.
        #expect(inbox.unread(for: [ganz,
                                   ServiceLoginRef(network: .whatsapp, loginID: "a"),
                                   ServiceLoginRef(network: .whatsapp, loginID: "b")]) == 6)
        inbox.filterService(ganz)
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["privat", "arbeit", "alt"])
        #expect(listCount(inbox) == 6)
    }

    @Test func gemischteAuswahlBindetJedesKontoAnSeinenDienst() {
        let inbox = scratch.inbox()
        for dienst in [Network.slack, .signal] { service(inbox, dienst) }
        inbox.show([room("sa", network: .slack, loginID: "a"), room("sb", network: .slack, loginID: "b"),
                    room("pa", network: .signal, loginID: "a"), room("pb", network: .signal, loginID: "b"),
                    room("p", network: .signal)])
        let slack = ServiceLoginRef(network: .slack, loginID: "a")
        let signal = ServiceLoginRef(network: .signal, loginID: "b")
        inbox.filterService(slack)
        inbox.filterNetwork(.signal, extending: true)
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["sa", "pa", "pb", "p"])
        #expect(inbox.isServiceFiltered(ServiceLoginRef(network: .signal)))
        inbox.filterService(signal, extending: true)
        #expect(Set(inbox.visibleRooms.map(\.id)) == ["sa", "pb"])
        #expect(!inbox.isServiceFiltered(ServiceLoginRef(network: .signal, loginID: "a")))
        inbox.filterService(slack, extending: true)
        #expect(inbox.visibleRooms.map(\.id) == ["pb"])
        inbox.networkFilter = []
        #expect(inbox.visibleRooms.count == 5)
    }

    @Test func abgemeldetesKontoErweitertKeineMehrfachauswahl() {
        let signal = ServiceLoginRef(network: .signal, loginID: "a")
        let slack = ServiceLoginRef(network: .slack, loginID: "a")
        let weitere: Set<ServiceLoginRef> = [signal, ServiceLoginRef(network: .slack, loginID: "b"),
                                              ServiceLoginRef(network: .slack, loginID: "c")]
        var wahl = DienstAuswahl()
        wahl.waehle(slack, erweitern: false)
        wahl.waehle(signal, erweitern: true)
        var nachAbgleich = wahl
        nachAbgleich.bereinige(sichtbar: [.signal, .slack], konten: weitere) { _ in false }
        #expect(nachAbgleich.eintraege == [signal])
        var einzeln = wahl
        einzeln.entferne(.slack, logins: ["a"], einzelkonto: true)
        #expect(einzeln.eintraege == [signal, ServiceLoginRef(network: .slack)])
        wahl.entferne(.slack, logins: ["a"], einzelkonto: false)
        #expect(wahl.eintraege == [signal])
    }

    @Test func spaeteresLesenGiltAuchFuerEineFruehereNachricht() {
        let inbox = scratch.inbox()
        let nachricht = Date(timeIntervalSince1970: 1_700_000_000)
        inbox.show([room("chat", marked: true, timestamp: nachricht)])
        inbox.applyReadMark(roomID: "chat", kind: "unread", at: nachricht.addingTimeInterval(3600))
        // SettingsSync picked a later revision which read the 09:00 message at 10:05.
        inbox.applyReadMark(roomID: "chat", kind: "read", at: nachricht)
        #expect(inbox.readMarkValues()["chat"]?.kind == "read")
        #expect(inbox.readMarkValues()["chat"]?.at == nachricht)
        #expect(inbox.visibleRooms.first?.hasUnread == false)
    }

    @Test func lesemarkeAktualisiertBereitsGeleseneListenUndBadgesSofort() {
        let inbox = scratch.inbox()
        service(inbox, .whatsapp)
        let zeit = Date(timeIntervalSince1970: 1_700_000_000)
        let eintrag = ServiceLoginRef(network: .whatsapp)
        inbox.show([room("alt", server: 3, marked: true, timestamp: zeit),
                    room("neu", unread: 2, timestamp: zeit.addingTimeInterval(10))])
        #expect(listCount(inbox) == 5)
        #expect(inbox.unread(for: eintrag) == 5)
        inbox.applyReadMark(roomID: "alt", kind: "read", at: zeit)
        inbox.applyReadMark(roomID: "neu", kind: "read", at: zeit)
        #expect(listCount(inbox) == 2)
        #expect(inbox.unread(for: eintrag) == 2)
        #expect(inbox.visibleRooms.first { $0.id == "alt" }?.hasUnread == false)
        #expect(inbox.visibleRooms.first { $0.id == "neu" }?.hasUnread == true)
    }

    @Test func waehrendEinerVerschiebungBleibtNurEineZeileJeRaum() {
        let slots = ["b", "a", "b", "c"]
        #expect(Raumliste.eindeutigeIDs(slots, anzahl: 3) == ["b", "a", "c"])
        #expect(Raumliste.eindeutigeIDs(["a", "b", "c"], anzahl: 3) == ["a", "b", "c"])
    }

    @Test func aChatWithOnlyAServerCountReachesTheServiceBadge() {
        // The SDK often reports the newest unread events only in notification_count; the list counts them, so must the badge.
        let inbox = scratch.inbox()
        inbox.show([room("server", server: 3), room("markiert", marked: true)])
        service(inbox, .whatsapp)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 4)
        #expect(inbox.badgeCount == 4)
    }

    @Test func snoozedAndArchivedRoomsStayOutOfBothBadges() {
        let inbox = scratch.inbox()
        inbox.show([room("spaeter", unread: 5), room("archiv", unread: 2, archived: true), room("chat", unread: 1)])
        service(inbox, .whatsapp)
        inbox.preferences.snooze("spaeter", until: Date().addingTimeInterval(3600))
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 1)
        #expect(inbox.badgeCount == 1)
    }

    @Test func everyEntryCountsExactlyTheListItOpens() {
        // The core promise: pick the entry, and the rows the list then shows carry the entry's number.
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ]])
        service(inbox, .whatsapp)
        service(inbox, .telegram)
        inbox.show([
            room("privat", unread: 3, loginID: "a"),
            room("arbeit", server: 2, loginID: "b"),
            room("alt", marked: true),
            room("einladung", unread: 4, invite: true),
            room("status", server: 7, status: true),
            room("stumm", unread: 5, muted: true),
            room("archiv", unread: 6, archived: true),
            room("telegram", network: .telegram, unread: 2),
        ])
        inbox.preferences.snooze("privat", until: Date().addingTimeInterval(3600))
        for entry in inbox.filterableServiceEntries {
            inbox.filterService(entry)
            #expect(inbox.unread(for: entry) == listCount(inbox), "entry \(entry.network.rawValue)/\(entry.loginID ?? "-")")
            inbox.networkFilter = []
            inbox.loginFilter = []
        }
        // Without a filter the app badge is exactly the whole visible list.
        #expect(inbox.badgeCount == listCount(inbox))
        #expect(inbox.totalUnread == inbox.badgeCount)
    }

    @Test func aHeldChatLeavesWhenTheLoginFilterChanges() {
        // A just-read chat stays under the eyes until the list changes. Changing the login is a list change: the row
        // must not stay under a login whose list and badge do not contain it.
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ]])
        service(inbox, .whatsapp)
        inbox.show([room("privat", unread: 1, loginID: "a"), room("arbeit", unread: 1, loginID: "b")])
        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "a"))
        inbox.markRoomReadLocally("privat", keepInList: true)
        #expect(inbox.heldRoomID == "privat")
        #expect(inbox.visibleRooms.map(\.id) == ["privat"])
        inbox.filterService(ServiceLoginRef(network: .whatsapp, loginID: "b"))
        #expect(inbox.heldRoomID == nil)
        #expect(inbox.visibleRooms.map(\.id) == ["arbeit"])
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "b")) == 1)
    }

    @Test func theRowShowsTheSameNumberAsTheBadge() {
        // A chat whose unread lives only in the server's notification count used to be counted with no number in its row.
        let server = room("server", server: 3)
        let marked = room("markiert", marked: true)
        let status = room("status", server: 9, status: true)
        #expect(server.badgeUnread == 3)
        #expect(marked.badgeUnread == 1)
        #expect(status.badgeUnread == 0)
        for room in [server, marked] {
            #expect(room.badgeUnread == BadgeRule.count(for: room, snoozed: { _ in false }))
        }
    }

    @Test func aPushFromAProfileHiddenRoomDoesNotRaiseTheBadge() {
        // The extension cannot recompute the profile; the app leaves it the hidden rooms, so a push cannot raise a
        // number the user cannot find anywhere.
        let state = MitteilungsPush.BadgeState(count: 2, rooms: ["sichtbar"], status: [], muted: [],
                                               ignored: ["versteckt"])
        #expect(MitteilungsPush.pushBadge(saved: state, room: "versteckt") == 2)
        #expect(MitteilungsPush.pushBadge(saved: state, room: "sichtbar") == 2)
        #expect(MitteilungsPush.pushBadge(saved: state, room: "neu") == 3)
    }

    @Test func aReadRoomBehindTheProfileStaysOutOfAPush() {
        // A chat read on another device or in the hidden service: its next push must not count as new. Only unread
        // rooms used to reach the extension's `ignored`, so a read one raised the badge by one.
        let sichtbar = room("sichtbar", network: .slack, unread: 2)
        let gelesen = room("gelesen", unread: 0)
        let state = BadgeRule.state([sichtbar, gelesen], profile: [.slack], snoozed: { _ in false })
        #expect(state.count == 2)
        #expect(state.ignored.contains("gelesen"))
        #expect(state.ignored.contains("sichtbar") == false)
        #expect(MitteilungsPush.pushBadge(saved: state, room: "gelesen") == 2)
        #expect(MitteilungsPush.pushBadge(saved: state, room: "neu") == 3)
    }

    @Test func aRoomWithoutALoadedMessageIsNeitherInTheListNorInTheBadge() {
        // master draws only sections that carry a conversation (`InboxSection.appearsInList`). A room without a
        // loaded message has no row; a badge that counted it would show a number the list never has. The rooms in
        // these tests carry a timestamp like real chats; this one deliberately has none.
        let inbox = scratch.inbox()
        inbox.show([room("ohne", unread: 5, timestamp: nil), room("chat", unread: 3)])
        service(inbox, .whatsapp)
        #expect(inbox.rooms.first { $0.id == "ohne" }?.section == .noMessages)
        #expect(inbox.visibleRooms.filter(\.section.appearsInList).map(\.id) == ["chat"])
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 3)
        #expect(inbox.badgeCount == 3)
        #expect(listCount(inbox) == 3)
    }

    @Test func thePhoneReadsTheAppsOwnBadgeBeforeTheListIsReady() {
        // The iPhone's push fallback before `.ready` reads this number instead of the server's payload count.
        let inbox = scratch.inbox()
        #expect(inbox.lastStoredBadgeCount == nil)
        SharedExtensionSession(keychain: scratch.keychain).saveBadge(
            BadgeRule.state([room("sichtbar", unread: 2), room("stumm", unread: 9, muted: true)],
                            snoozed: { _ in false }))
        #expect(inbox.lastStoredBadgeCount == 2)
    }

    @Test func theMenuBarPopoverListsExactlyTheBadgeChats() {
        // The popover derives its rows from `badgeChats` (`MenuBarView.gezeigteChats`) and shows `badgeUnread`.
        // A snoozed or profile-hidden chat with unread messages must not stand there while it is not in the number.
        let inbox = scratch.inbox()
        inbox.show([
            room("sichtbar", unread: 2),
            room("spaeter", unread: 5),
            room("stumm", unread: 4, muted: true),
            room("archiv", unread: 3, archived: true),
            room("einladung", unread: 9, invite: true),
            room("status", server: 8, status: true),
            room("ohne", unread: 7, timestamp: nil),
            room("arbeit", network: .slack, unread: 6),
        ])
        service(inbox, .whatsapp)
        service(inbox, .slack)
        inbox.preferences.snooze("spaeter", until: Date().addingTimeInterval(3600))
        inbox.preferences.updateProfile(FocusProfile(id: "whatsapp", name: "WhatsApp", networks: [.whatsapp]))
        inbox.preferences.activeProfileID = "whatsapp"

        #expect(inbox.badgeChats.map(\.id) == ["sichtbar"])
        #expect(inbox.badgeChats.reduce(0) { $0 + $1.badgeUnread } == inbox.badgeCount)
        #expect(inbox.totalUnread == 2)
    }

    @Test func aProfileOrSnoozeChangeUpdatesTheBadgesAtOnce() {
        // The Dock/app badge and the extension state were written only when a room changed. Switching the profile or
        // snoozing a chat moved the number on screen only with the next message.
        let inbox = scratch.inbox()
        inbox.show([room("arbeit", network: .slack, unread: 2), room("privat", unread: 4)])
        var meldungen = 0
        inbox.onUnreadChange = { meldungen += 1 }
        #expect(inbox.badgeCount == 6)
        inbox.preferences.updateProfile(FocusProfile(id: "arbeit", name: "Arbeit", networks: [.slack]))
        inbox.preferences.activeProfileID = "arbeit"
        #expect(meldungen == 1)
        #expect(inbox.badgeCount == 2)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 0)
        #expect(BadgeRule.state(inbox.rooms, profile: [.slack], snoozed: { _ in false }).ignored == ["privat"])
        #if os(iOS)
        #expect(scratch.keychain.badge()?.count == 2)
        #endif
        inbox.preferences.snooze("arbeit", until: Date().addingTimeInterval(3600))
        #expect(meldungen == 2)
        #expect(inbox.badgeCount == 0)
        // A second switch to the same profile changes nothing and must not report a change either.
        inbox.preferences.activeProfileID = "arbeit"
        #expect(meldungen == 2)
        // A restart keeps it: fresh preferences from the same store carry profile and snooze, so the badges
        // recompute to the same numbers without a new message.
        let nachNeustart = InboxPreferences(defaults: scratch.defaults)
        #expect(nachNeustart.activeProfileID == "arbeit")
        #expect(nachNeustart.isSnoozed("arbeit"))
        #expect(BadgeRule.state(inbox.rooms, profile: nachNeustart.activeProfile?.networks,
                                snoozed: { nachNeustart.isSnoozed($0) }).count == 0)
    }

    @Test func aLoginOnlyFilterAlsoHoldsAndReleasesTheRow() {
        // The login filter alone restricts the list: a just-read row stays only while that login is shown. Before,
        // `listIsRestricted` ignored the login filter, so the row was not held and the release never ran.
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ]])
        service(inbox, .whatsapp)
        inbox.show([room("privat", unread: 1, loginID: "a"), room("arbeit", unread: 1, loginID: "b")])
        inbox.loginFilter = ["a"]
        #expect(inbox.visibleRooms.map(\.id) == ["privat"])
        inbox.markRoomReadLocally("privat", keepInList: true)
        #expect(inbox.heldRoomID == "privat")
        #expect(inbox.visibleRooms.map(\.id) == ["privat"])
        inbox.loginFilter = ["b"]
        #expect(inbox.heldRoomID == nil)
        #expect(inbox.visibleRooms.map(\.id) == ["arbeit"])
    }

    @Test func theOnePassEntryNumbersMatchEachEntry() {
        // The rail reads all entries in one pass; the number per entry must be the one the single-entry rule gives.
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "Privat"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ]])
        service(inbox, .whatsapp)
        inbox.show([
            room("privat", unread: 3, loginID: "a"),
            room("arbeit", server: 2, loginID: "b"),
            room("alt", marked: true),
            room("einladung", unread: 4, invite: true),
            room("status", server: 7, status: true),
            room("stumm", unread: 5, muted: true),
            room("archiv", unread: 6, archived: true),
        ])
        inbox.preferences.snooze("alt", until: Date().addingTimeInterval(3600))
        let entries = [ServiceLoginRef(network: .whatsapp),
                       ServiceLoginRef(network: .whatsapp, loginID: "a"),
                       ServiceLoginRef(network: .whatsapp, loginID: "b")]
        let werte = BadgeRule.entryCounts(inbox.rooms, profile: inbox.preferences.activeProfile?.networks,
                                          snoozed: { inbox.preferences.isSnoozed($0) })
        for entry in entries {
            #expect(werte[entry] == BadgeRule.count(inbox.rooms, entry: entry,
                                                    profile: inbox.preferences.activeProfile?.networks,
                                                    snoozed: { inbox.preferences.isSnoozed($0) }))
        }
        #expect(werte[ServiceLoginRef(network: .whatsapp)] == 5)
        // The cache the rail reads follows a snooze without a room change.
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 5)
        inbox.preferences.snooze("privat", until: Date().addingTimeInterval(3600))
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 2)
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp, loginID: "a")) == 0)
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class DienstBadgeScratch {
    let name = Testsuite.name("messingno.dienstbadge")
    let keychain = MemoryExtensionKeychain()
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-dienst-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: keychain),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
