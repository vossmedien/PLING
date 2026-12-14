import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// What the list shows as unread, keeps after reading and offers to mark as read.
///
/// These are the rules behind the reported bugs: a chat read from "Ungelesen" dropped the user into an empty
/// list, groups offered no "Als gelesen markieren", and a group's read state was unreliable because its unread
/// events can live in `notificationCount` or `isMarkedUnread` alone.
@Suite struct RoomUnreadTests {
    private func room(_ id: String, unread: Int = 0, notifications: Int = 0, mentions: Int = 0,
                      markedUnread: Bool = false, group: Bool = true, timestamp: Date? = nil) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: .telegram, preview: "Erfunden",
                               timestamp: timestamp, unread: unread, mentions: mentions, isDirect: !group)
        room.isGroup = group
        room.unreadOnServer = notifications
        room.isMarkedUnread = markedUnread
        return room
    }

    @Test func messageCountWinsTheBadge() {
        #expect(RoomUnread.count(messages: 4, notifications: 9, mentions: 2, markedUnread: true) == 4)
    }

    @Test func groupWithOnlyNotificationCountIsUnread() {
        // A group whose newest unread events are thread replies or reactions reports no interesting message.
        #expect(RoomUnread.count(messages: 0, notifications: 3, mentions: 0, markedUnread: false) == 3)
        #expect(room("g", notifications: 3).hasUnread)
    }

    @Test func explicitUnreadFlagIsUnread() {
        // "Als ungelesen markieren" on another client sets only this flag; a receipt does not clear it.
        #expect(RoomUnread.count(messages: 0, notifications: 0, mentions: 0, markedUnread: true) == 1)
        let flagged = room("g", markedUnread: true)
        #expect(flagged.hasUnread)
        #expect(InboxFilter.unread.matches(flagged))
    }

    @Test func mentionAloneIsUnread() {
        #expect(RoomUnread.count(messages: 0, notifications: 0, mentions: 2, markedUnread: false) == 2)
    }

    @Test func nothingUnreadWithoutACount() {
        let r = room("g")
        #expect(RoomUnread.count(messages: 0, notifications: 0, mentions: 0, markedUnread: false) == 0)
        #expect(!r.hasUnread)
    }

    @Test func negativeCountsNeverCreateABadge() {
        #expect(RoomUnread.count(messages: -1, notifications: -2, mentions: -3, markedUnread: false) == 0)
    }

    @Test func theUnreadFilterTakesAGroupWithOnlyANotificationCount() {
        // This was the empty-list/absent-action case: the filter and the actions read `unread` alone.
        let flagged = room("g", notifications: 2)
        #expect(InboxFilter.unread.matches(flagged))
        #expect(InboxFilterSelection([.unread]).apply([flagged]).map(\.id) == ["g"])
    }

    @Test func watermarkWithoutMessageTimeDoesNotHide() {
        let watermark = Date(timeIntervalSince1970: 1_000)
        // No message time: a warning-free comparison is impossible. The room stays unread instead of being
        // hidden forever, so a later thread or reaction event becomes visible again.
        var ohneZeit = room("a")
        ohneZeit.unread = 2
        ohneZeit.unreadOnServer = 1
        #expect(!RoomUnread.countsAsRead(ohneZeit, watermark: watermark))
        #expect(!RoomUnread.applyWatermark(to: &ohneZeit, watermark: watermark))
        #expect(ohneZeit.hasUnread)
        var alterEintrag = room("b", timestamp: Date(timeIntervalSince1970: 900))
        alterEintrag.unread = 1
        #expect(RoomUnread.countsAsRead(alterEintrag, watermark: watermark))
        var neuerEintrag = room("c", timestamp: Date(timeIntervalSince1970: 1_100))
        neuerEintrag.unread = 1
        #expect(!RoomUnread.countsAsRead(neuerEintrag, watermark: watermark))
        #expect(!RoomUnread.countsAsRead(room("d"), watermark: nil))
    }

    @Test func aWatermarkHitClearsEverySourceOfUnread() {
        // The server refills notificationCount and the explicit flag on every sync. A watermark that only cleared
        // `unread` would put the just-read group back into "Ungelesen".
        let stamp = Date(timeIntervalSince1970: 1_000)
        var room = room("gruppe", timestamp: stamp)
        room.unread = 3
        room.unreadOnServer = 5
        room.isMarkedUnread = true
        room.mentions = 2
        #expect(RoomUnread.applyWatermark(to: &room, watermark: stamp))
        #expect(!room.hasUnread)
        #expect(!InboxFilter.unread.matches(room))
        #expect(room.unread == 0)
        #expect(room.unreadOnServer == 0)
        #expect(!room.isMarkedUnread)
        #expect(room.mentions == 0)
    }

    @Test func aReadOnAnotherDeviceIsSeenAsRead() {
        // What the refresh sees: the same group, unread before, read now. No local action took place.
        let vorher = room("gruppe", notifications: 2)
        let nachher = room("gruppe")
        #expect(RoomUnread.becameRead(previous: ["gruppe": vorher], next: [nachher]) == ["gruppe"])
        // A room that stays unread, and one that was never unread, do not count.
        #expect(RoomUnread.becameRead(previous: ["a": vorher], next: [room("a", unread: 1)]).isEmpty)
        #expect(RoomUnread.becameRead(previous: ["a": room("a")], next: [room("a")]).isEmpty)
    }

    @Test func bridgedGroupsSendThePublicReceipt() {
        // The public m.read is the only way the provider's own app learns about the read and removes its banner.
        #expect(ReadReceiptRule.type(for: Network.telegram) == .read)
        #expect(ReadReceiptRule.type(for: Network.whatsapp) == .read)
        #expect(ReadReceiptRule.type(for: Network.slack) == .read)
        // An unbridged Matrix group stays private: nobody sees a read state there.
        #expect(ReadReceiptRule.type(for: Network.matrix) == .readPrivate)
        #expect(ReadReceiptRule.type(for: nil) == .readPrivate)
        // A followed/broadcast chat never shows a read state to its service; private still syncs own devices.
        #expect(ReadReceiptRule.type(for: Network.telegram, followed: true) == .readPrivate)
        #expect(ReadReceiptRule.type(for: Network.whatsapp, followed: true) == .readPrivate)
    }
}

@Suite @MainActor struct ListeLesenModelTests {
    private let scratch = FilterScratch()

    private func room(_ id: String, unread: Int = 0, notifications: Int = 0, group: Bool = true,
                      timestamp: Date? = nil) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: .telegram, preview: "Erfunden",
                               timestamp: timestamp, unread: unread, isDirect: !group)
        room.isGroup = group
        room.unreadOnServer = notifications
        return room
    }

    @Test func aReadChatStaysInTheUnreadListUntilTheListChanges() {
        let inbox = scratch.inbox()
        inbox.show([room("a", unread: 1), room("b", unread: 1)])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.visibleRooms.map(\.id) == ["a", "b"])
        inbox.markRoomReadLocally("a", keepInList: true)
        // "a" is read but stays under the eyes, so leaving the message never lands in an empty list.
        #expect(inbox.visibleRooms.map(\.id).contains("a"))
        #expect(inbox.heldRoomID == "a")
        // The next list change lets it go.
        inbox.filter.choose(.unread) // lift the filter
        #expect(inbox.heldRoomID == nil)
        inbox.releaseHeldRoom()
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
    }

    @Test func leavingTheListDropsTheHeldRow() {
        let inbox = scratch.inbox()
        inbox.show([room("a", unread: 1)])
        inbox.filter = InboxFilterSelection([.unread])
        inbox.markRoomReadLocally("a", keepInList: true)
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
        inbox.releaseHeldRoom()
        #expect(inbox.visibleRooms.isEmpty)
    }

    @Test func noHoldWithoutARestrictedList() {
        let inbox = scratch.inbox()
        inbox.show([room("a", unread: 1)])
        inbox.markRoomReadLocally("a", keepInList: true)
        #expect(inbox.heldRoomID == nil)
    }

    @Test func theSameListStateKeepsTheHeldRow() {
        // Opening the inbox sets `imOnly = false` and `networkFilter = []` again. A property observer fires on any
        // assignment, and a no-op one must not drop the row the user just read.
        let inbox = scratch.inbox()
        inbox.show([room("a", unread: 1)])
        inbox.filter = InboxFilterSelection([.unread])
        inbox.markRoomReadLocally("a", keepInList: true)
        #expect(inbox.heldRoomID == "a")
        inbox.imOnly = false
        inbox.networkFilter = []
        inbox.search = ""
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.heldRoomID == "a")
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
    }

    @Test func aRoomWithoutMessagesIsReachableThroughSearch() {
        // A group without a loaded message has no row in the plain list; the search must still reach it, because
        // "Neue Nachricht" can only create direct chats.
        let inbox = scratch.inbox()
        var group = room("gruppe")
        group.isGroup = true
        let direct = room("direkt", group: false)
        inbox.show([group, direct])
        #expect(inbox.listedRooms.isEmpty)
        inbox.search = "gru"
        let treffer = inbox.listedRooms
        #expect(treffer.map(\.id) == ["gruppe"])
        if let erster = treffer.first {
            #expect(InboxSection.drawn(erster.section, searching: inbox.isSearching) == .active)
        }
        inbox.search = "direkt"
        #expect(inbox.listedRooms.map(\.id) == ["direkt"])
        inbox.search = ""
        #expect(inbox.listedRooms.isEmpty)
    }

    @Test func anEmptyFilterAlwaysHasTheWayBack() {
        let inbox = scratch.inbox()
        inbox.show([room("a", unread: 1)])
        inbox.filter = InboxFilterSelection([.unread])
        inbox.search = "gibtesnicht"
        #expect(inbox.visibleRooms.isEmpty)
        inbox.clearListFilters()
        #expect(inbox.filter.isEmpty)
        #expect(inbox.search.isEmpty)
        #expect(inbox.networkFilter.isEmpty)
        #expect(!inbox.imOnly)
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
    }

    @Test func theBatchTakesAGroupWithOnlyANotificationCount() {
        // Before, `badgeChats` asked for `unread > 0` and skipped exactly these groups.
        let inbox = scratch.inbox()
        inbox.show([room("gruppe", notifications: 2, timestamp: Date(timeIntervalSince1970: 1_000)),
                    room("direkt", unread: 1, group: false, timestamp: Date(timeIntervalSince1970: 1_000))])
        #expect(Set(inbox.badgeChats.map(\.id)) == ["gruppe", "direkt"])
    }

    @Test func aGroupIsMarkableAsReadInTheList() {
        let inbox = scratch.inbox()
        let gruppe = room("gruppe", notifications: 3)
        inbox.show([gruppe])
        // The affordances both platforms render: the row menu and the iPhone swipe ask this.
        #expect(inbox.rooms.first?.hasUnread == true)
        #expect(inbox.chatActions(for: "gruppe").contains { $0.action == .markRead && $0.isAvailable })
    }

    @Test func markingReadClearsTheExplicitFlag() {
        let inbox = scratch.inbox()
        var gruppe = room("gruppe")
        gruppe.isMarkedUnread = true
        inbox.show([gruppe])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.visibleRooms.map(\.id) == ["gruppe"])
        inbox.markRoomReadLocally("gruppe")
        #expect(inbox.rooms.first?.hasUnread == false)
        #expect(inbox.rooms.first?.isMarkedUnread == false)
        #expect(inbox.visibleRooms.isEmpty)
    }

    @Test func markingReadDropsTheServerCountToo() {
        // The notification count is part of `hasUnread`; leaving it would keep the group in "Ungelesen" until sync.
        let inbox = scratch.inbox()
        inbox.show([room("gruppe", notifications: 3)])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.visibleRooms.map(\.id) == ["gruppe"])
        inbox.markRoomReadLocally("gruppe")
        #expect(inbox.rooms.first?.unreadOnServer == 0)
        #expect(inbox.visibleRooms.isEmpty)
    }

    @Test func aReadOnlyChannelLeavesNewAfterReading() {
        // Telegram broadcast channel: only puppets write, the user reads along. Reading it removes it from "Neu"
        // through the same rule as a group; a later sync with the old server counts stays read.
        let stamp = Date(timeIntervalSince1970: 2_000)
        let inbox = scratch.inbox()
        var channel = room("kanal", unread: 5, notifications: 5)
        channel.timestamp = stamp
        channel.isFollowed = true
        inbox.show([channel])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.rooms.first?.isNew == true)
        inbox.markRoomReadLocally("kanal")
        #expect(inbox.rooms.first?.hasUnread == false)
        #expect(inbox.rooms.first?.isNew == false)
        #expect(inbox.visibleRooms.isEmpty)

        var sync = channel
        sync.unreadOnServer = 5
        sync.isMarkedUnread = true
        #expect(RoomUnread.applyWatermark(to: &sync, watermark: stamp))
        #expect(!sync.hasUnread)
        #expect(!sync.isNew)
    }

    @Test func channelAndGroupUseTheSameNewSource() {
        let stamp = Date(timeIntervalSince1970: 2_000)
        var group = room("gruppe", unread: 3, notifications: 3)
        group.timestamp = stamp
        group.isGroup = true
        var channel = group
        channel.isFollowed = true
        #expect(channel.hasUnread == group.hasUnread)
        #expect(channel.isNew == group.isNew)
        #expect(InboxFilterSelection([.unread]).apply([channel]).map(\.id) == ["gruppe"])
        #expect(InboxFilterSelection([.unread]).apply([group]).map(\.id) == ["gruppe"])
    }

    @Test func markingReadWithoutAMessageTimeLeavesNoWatermark() {
        // A group whose newest events are thread replies or reactions has no message time. Reading it must not
        // install a watermark that would hide every later unread event forever.
        let inbox = scratch.inbox()
        inbox.show([room("gruppe", notifications: 2)])
        inbox.filter = InboxFilterSelection([.unread])
        #expect(inbox.visibleRooms.map(\.id) == ["gruppe"])
        inbox.markRoomReadLocally("gruppe")
        #expect(inbox.readWatermarks["gruppe"] == nil)

        // A later thread/reaction unread arrives: the group is visible again.
        inbox.show([room("gruppe", notifications: 3)])
        #expect(inbox.rooms.first?.hasUnread == true)
        #expect(inbox.visibleRooms.map(\.id) == ["gruppe"])
    }
}

/// The app icon follows the list, never the server's notification_count.
@Suite struct BadgeRuleTests {
    private func room(_ id: String, unread: Int = 0, notifications: Int = 0, muted: Bool = false,
                      archived: Bool = false, status: Bool = false, invite: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: .whatsapp, preview: "",
                               timestamp: Date(timeIntervalSince1970: 1_000),
                               unread: unread, isInvite: invite, isArchived: archived, isMuted: muted)
        room.unreadOnServer = notifications
        room.isStatusFeed = status
        return room
    }

    @Test func onlyTheListsUnreadRoomsCount() {
        let rooms = [room("direkt", unread: 3),
                     room("gruppe", notifications: 4),
                     room("status", notifications: 9, status: true),
                     room("stumm", unread: 5, muted: true),
                     room("archiv", unread: 2, archived: true),
                     room("einladung", unread: 1, invite: true),
                     room("spaeter", unread: 7)]
        let state = BadgeRule.state(rooms, snoozed: { $0 == "spaeter" })
        #expect(state.count == 7) // 3 + 4, nothing from status, mute, archive, invite or snooze
        #expect(state.rooms == ["direkt", "gruppe"])
        #expect(state.status == ["status"])
        #expect(state.muted == ["stumm"])
    }

    @Test func aMutedChannelIsNotNewAndNotOnTheIcon() {
        // Muted = silent, like WhatsApp/Telegram: a quiet dot in the list, no number, no "Neu", no badge.
        var channel = room("kanal", unread: 4, muted: true)
        channel.isFollowed = true
        channel.timestamp = Date(timeIntervalSince1970: 2_000)
        #expect(!channel.isNew)
        #expect(channel.showsUnreadDot)
        #expect(!channel.showsMentionHighlight) // a channel never highlights a mention
        let state = BadgeRule.state([channel], snoozed: { _ in false })
        #expect(state.count == 0)
        #expect(state.muted.contains("kanal"))
        // A push for the muted room must not raise the saved count.
        #expect(MitteilungsPush.pushBadge(saved: state, room: "kanal") == 0)

        // Unmuting returns it to "Neu" and to the badge.
        channel.isMuted = false
        #expect(channel.isNew)
        #expect(!channel.showsUnreadDot)
        #expect(BadgeRule.state([channel], snoozed: { _ in false }).count == 4)
    }

    @Test func aMutedGroupHighlightsADirectMentionButNotTheBadge() {
        var group = room("gruppe", unread: 2, muted: true)
        group.mentions = 1
        group.timestamp = Date(timeIntervalSince1970: 2_000)
        #expect(!group.isNew)
        #expect(group.showsUnreadDot)
        #expect(group.showsMentionHighlight)
        #expect(BadgeRule.state([group], snoozed: { _ in false }).count == 0)
    }

    @Test func serverCountZeroWinsForANonMutedRoom() {
        // The server receipt from another device clears the count while the SDK's message count still lags.
        #expect(RoomUnread.effectiveUnread(messages: 2, notifications: 0, mentions: 0, markedUnread: false, muted: false) == 0)
        // A muted room keeps its messages for the quiet dot; an explicit flag always counts.
        #expect(RoomUnread.effectiveUnread(messages: 2, notifications: 0, mentions: 0, markedUnread: false, muted: true) == 2)
        #expect(RoomUnread.effectiveUnread(messages: 0, notifications: 0, mentions: 0, markedUnread: true, muted: false) == 1)
        #expect(RoomUnread.effectiveUnread(messages: 2, notifications: 3, mentions: 0, markedUnread: false, muted: false) == 2)
    }

    @Test func aStatusFeedIsNeverUnread() {
        // The server counts a status/broadcast feed; the list and the badge never do.
        var status = room("status", notifications: 9)
        status.isStatusFeed = true
        #expect(!status.hasUnread)
        #expect(!InboxFilter.unread.matches(status))
        #expect(InboxFilterSelection([.unread]).apply([status]).isEmpty)
        #expect(BadgeRule.state([status], snoozed: { _ in false }).count == 0)
    }

    @Test func aLocallyReadRoomDoesNotReturnWithTheServerCount() {
        // Room A from the report: server count 18, but the app read it. The push must not put 18 on the icon.
        let saved = MitteilungsPush.BadgeState(count: 0, rooms: [], status: ["status"])
        #expect(MitteilungsPush.pushBadge(saved: saved, room: "gelesen") == 1)
        #expect(MitteilungsPush.pushBadge(saved: saved, room: "status") == 0)
    }

    @Test func aCountedRoomKeepsTheAppsTotalAndANewOneAddsOne() {
        let saved = MitteilungsPush.BadgeState(count: 3, rooms: ["gruppe"], status: ["status"])
        #expect(MitteilungsPush.pushBadge(saved: saved, room: "gruppe") == 3)
        #expect(MitteilungsPush.pushBadge(saved: saved, room: "neu") == 4)
        #expect(MitteilungsPush.pushBadge(saved: saved, room: "status") == 3)
        #expect(MitteilungsPush.pushBadge(saved: nil, room: "neu") == nil)
    }

    @Test func theBadgeStateSurvivesTheKeychainRoundTrip() throws {
        let state = MitteilungsPush.BadgeState(count: 7, rooms: ["a", "b"], status: ["s"])
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(MitteilungsPush.BadgeState.self, from: data) == state)
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class FilterScratch {
    let name = Testsuite.name("messingno.listelesen")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-liste-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
