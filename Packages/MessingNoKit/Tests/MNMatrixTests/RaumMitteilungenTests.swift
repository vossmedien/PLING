import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// The notification store the model talks to. A recording one proves which rooms are removed on every read
/// path without UserNotifications, a server or a banner.
@MainActor
private final class AufzeichnendeMitteilungen: RaumMitteilungen {
    private(set) var entfernt: [String] = []

    func entfernen(raum: String) { entfernt.append(raum) }
}

/// Every way a chat becomes read must remove exactly that chat's delivered notifications; a read on another
/// device must remove what the room list no longer shows.
@Suite @MainActor struct RaumMitteilungenTests {
    private let scratch = MitteilungsScratch()

    private func room(_ id: String, unread: Int = 0, notifications: Int = 0, muted: Bool = false,
                      group: Bool = true) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: .telegram, preview: "Erfunden",
                               timestamp: Date(timeIntervalSince1970: 1_000),
                               unread: unread, isDirect: !group, isMuted: muted)
        room.isGroup = group
        room.unreadOnServer = notifications
        return room
    }

    private func inbox(_ rooms: [RoomSummary], store: AufzeichnendeMitteilungen) -> InboxModel {
        let inbox = scratch.inbox()
        inbox.show(rooms)
        inbox.filter = InboxFilterSelection([.unread])
        inbox.raumMitteilungen = store
        #if DEBUG
        inbox.labReadWithoutSession = true
        #endif
        return inbox
    }

    @Test func openingAnUnreadChatLeavesItsNotificationsUntilTheEnd() {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", unread: 2), room("direkt", unread: 1, group: false)], store: store)
        inbox.selectRoom(id: "gruppe")
        // Only the first measurement with the end visible sends the receipt; before that the chat is not read.
        #expect(store.entfernt.isEmpty)
    }

    @Test func openingFromANotificationRemovesThemEvenWithoutAReceipt() {
        // The focused view sends no receipt, but the banner the user tapped is gone.
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", unread: 2)], store: store)
        inbox.selectRoom(id: "gruppe", focusEventID: "ereignis", fromNotification: true)
        #expect(store.entfernt == ["gruppe"])
    }

    @Test func aSearchHitLeavesTheNotifications() {
        // A search hit shows one place; newer messages behind it stay unread and their banners stay too.
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", unread: 2)], store: store)
        inbox.selectRoom(id: "gruppe", focusEventID: "ereignis")
        #expect(store.entfernt.isEmpty)
    }

    @Test func theListActionRemovesItsNotifications() async {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", notifications: 3), room("andere", unread: 1, group: false)], store: store)
        #expect(await inbox.markRead("gruppe"))
        #expect(store.entfernt == ["gruppe"])
    }

    @Test func allAsReadRemovesEveryBadgeChatAndNoMutedOne() async {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", notifications: 2),
                           room("thread", notifications: 4),
                           room("stumm", unread: 9, muted: true),
                           room("direkt", unread: 1, group: false)], store: store)
        let ergebnis = await inbox.markEveryBadgeRead()
        #expect(ergebnis.read == 3)
        #expect(ergebnis.failed == 0)
        #expect(Set(store.entfernt) == ["gruppe", "thread", "direkt"])
        #expect(!store.entfernt.contains("stumm"))
    }

    @Test func snoozeRemovesTheNotifications() async {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", unread: 2)], store: store)
        await inbox.snooze("gruppe", until: Date(timeIntervalSinceNow: 3600))
        #expect(store.entfernt == ["gruppe"])
    }

    @Test func aReadOnAnotherDeviceRemovesThemHere() {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([room("gruppe", unread: 2), room("andere", unread: 1, group: false)], store: store)
        inbox.announceReadTransitions(previous: ["gruppe": room("gruppe", unread: 2),
                                                 "andere": room("andere", unread: 1, group: false)],
                                      next: [room("gruppe"), room("andere", unread: 1, group: false)])
        #expect(store.entfernt == ["gruppe"])
    }

    @Test func aFreshRoomFromAnUnknownListIsNotRemoved() {
        // A push can arrive before the room list knows the room. Nothing proves it read; its banner stays.
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([], store: store)
        inbox.announceReadTransitions(previous: [:], next: [room("frisch", unread: 0)])
        #expect(store.entfernt.isEmpty)
    }

    @Test func aRoomThatStaysUnreadIsNotRemoved() {
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([], store: store)
        inbox.announceReadTransitions(previous: ["gruppe": room("gruppe", unread: 2)],
                                      next: [room("gruppe", notifications: 1)])
        #expect(store.entfernt.isEmpty)
    }

    @Test func anInviteIsNeverRemoved() {
        // An invite has no chat to read; a change of its count must not touch a notification.
        let store = AufzeichnendeMitteilungen()
        let inbox = inbox([], store: store)
        var vorher = room("einladung", unread: 1)
        vorher.isInvite = true
        var nachher = room("einladung")
        nachher.isInvite = true
        inbox.announceReadTransitions(previous: ["einladung": vorher], next: [nachher])
        #expect(store.entfernt.isEmpty)
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class MitteilungsScratch {
    let name = Testsuite.name("messingno.mitteilungstests")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-mitteilungen-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
