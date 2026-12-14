import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Rooms for the filter matrix: every property the chips can ask for occurs at least once, alone and together.
private func filterRoom(_ id: String, network: Network = .whatsapp, group: Bool = false, direct: Bool = false,
                        unread: Int = 0, mentions: Int = 0, invite: Bool = false, archived: Bool = false,
                        followed: Bool = false, favourite: Bool = false, name: String? = nil,
                        preview: String = "") -> RoomSummary {
    var room = RoomSummary(id: id, name: name ?? "Raum \(id)", network: network, preview: preview,
                           unread: unread, mentions: mentions, isDirect: direct, isInvite: invite,
                           isFavourite: favourite, isArchived: archived)
    room.isGroup = group
    room.isFollowed = followed
    return room
}

@Suite struct InboxFilterSelectionTests {
    /// What each single filter alone shows. Written out here, not taken from the code under test.
    private static let membership: [InboxFilter: Set<String>] = [
        .groups: ["b", "c", "e", "g", "h"],
        .direct: ["a", "d", "f", "i"],
        .unread: ["a", "b", "g", "i"],
        .mentions: ["b", "g"],
        .followed: ["b", "e", "g"],
        .archived: ["f", "g", "h"],
    ]

    private var rooms: [RoomSummary] {
        [
            filterRoom("a", direct: true, unread: 2, name: "Lena", preview: "Hallo"),
            filterRoom("b", group: true, unread: 1, mentions: 3, followed: true, favourite: true, name: "Team", preview: "Deploy"),
            filterRoom("c", group: true, name: "Familie", preview: "Fotos"),
            filterRoom("d", direct: true, name: "Jonas", preview: "Miete"),
            filterRoom("e", group: true, followed: true, name: "Kanal", preview: "Neu"),
            filterRoom("f", direct: true, archived: true, name: "Alt direkt", preview: "Tschüss"),
            filterRoom("g", group: true, unread: 4, mentions: 1, archived: true, followed: true, name: "Alt Team", preview: "Deploy alt"),
            filterRoom("h", group: true, archived: true, name: "Alt Familie"),
            filterRoom("i", direct: true, invite: true, name: "Einladung"),
        ]
    }

    /// Every subset of the chips, checked against its own rule: archive chooses the bucket, different properties
    /// with AND, groups and direct with OR. 128 combinations, "Alle" included as the empty one.
    @Test func everyCombinationFollowsTheRule() {
        let rooms = rooms
        let all = InboxFilter.allCases
        for bits in 0 ..< (1 << all.count) {
            var chosen = Set<InboxFilter>()
            for (index, filter) in all.enumerated() where bits & (1 << index) != 0 { chosen.insert(filter) }
            let selection = InboxFilterSelection(chosen)

            var expected = Set(rooms.filter { $0.isArchived == chosen.contains(.archived) }.map(\.id))
            let kinds = chosen.intersection([.groups, .direct])
            if !kinds.isEmpty {
                expected.formIntersection(kinds.reduce(into: Set<String>()) { $0.formUnion(Self.membership[$1] ?? []) })
            }
            for filter in chosen where filter != .all && filter != .archived && filter != .groups && filter != .direct {
                expected.formIntersection(Self.membership[filter] ?? [])
            }
            #expect(Set(selection.apply(rooms).map(\.id)) == expected, "Kombination \(selection.key)")
        }
    }

    @Test func unreadAndGroupsCombineWithAnd() {
        let selection = InboxFilterSelection([.unread, .groups])
        #expect(selection.apply(rooms).map(\.id) == ["b"])
    }

    @Test func groupsAndDirectCombineWithOr() {
        // Both kinds chosen means both kinds, not nothing.
        let selection = InboxFilterSelection([.groups, .direct])
        #expect(Set(selection.apply(rooms).map(\.id)) == ["a", "b", "c", "d", "e", "i"])
    }

    @Test func archiveIsItsOwnBucket() {
        #expect(Set(InboxFilterSelection([.archived]).apply(rooms).map(\.id)) == ["f", "g", "h"])
        #expect(InboxFilterSelection([.archived, .unread]).apply(rooms).map(\.id) == ["g"])
        #expect(InboxFilterSelection([.archived, .groups]).apply(rooms).map(\.id) == ["g", "h"])
        // Without the archive chip the archived rooms stay out, whatever else is chosen.
        #expect(InboxFilterSelection([.unread]).apply(rooms).map(\.id) == ["b", "a", "i"])
    }

    @Test func mentionsAndUnreadBothHaveToHold() {
        #expect(InboxFilterSelection([.unread, .mentions]).apply(rooms).map(\.id) == ["b"])
        #expect(InboxFilterSelection([.mentions, .groups]).apply(rooms).map(\.id) == ["b"])
    }

    @Test func followedAndGroupsBothHaveToHold() {
        #expect(InboxFilterSelection([.followed, .groups]).apply(rooms).map(\.id) == ["b", "e"])
        #expect(InboxFilterSelection([.followed, .direct]).apply(rooms).isEmpty)
    }

    @Test func searchStaysWithTheCombination() {
        let selection = InboxFilterSelection([.unread, .groups])
        #expect(selection.apply(rooms, search: "deploy").map(\.id) == ["b"])
        #expect(selection.apply(rooms, search: "miete").isEmpty)
    }

    @Test func pinnedStaysFirst() {
        let selection = InboxFilterSelection([.groups, .direct])
        #expect(selection.apply(rooms).first?.id == "b")
    }

    @Test func choosingTogglesAndAlleLiftsEverything() {
        var selection = InboxFilterSelection()
        #expect(selection.contains(.all))
        selection.choose(.unread)
        selection.choose(.groups)
        #expect(selection.filters == [.unread, .groups])
        #expect(!selection.contains(.all))
        selection.choose(.unread)
        #expect(selection.filters == [.groups])
        selection.choose(.all)
        #expect(selection.isEmpty)
        #expect(selection.contains(.all))
        // "Alle" chosen into a non-empty set also lifts everything.
        var second = InboxFilterSelection([.archived, .mentions])
        second.choose(.all)
        #expect(second.isEmpty)
    }

    @Test func allIsTheEmptyChoiceWhateverTheSetCarries() {
        #expect(InboxFilterSelection([.all]).isEmpty)
        #expect(InboxFilterSelection([.all, .unread]).filters == [.unread])
    }
}

@Suite @MainActor struct InboxFilterModelTests {
    private let scratch = FilterScratch()

    private func room(_ id: String, _ network: Network, group: Bool, direct: Bool = false, unread: Int = 0,
                      archived: Bool = false) -> RoomSummary {
        filterRoom(id, network: network, group: group, direct: direct, unread: unread, archived: archived)
    }

    @Test func selectionCombinesWithServiceAndFocusProfile() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .telegram, group: true, unread: 1),
                    room("b", .slack, group: true, unread: 1),
                    room("c", .slack, group: false, direct: true, unread: 2),
                    room("d", .slack, group: true)])
        inbox.filter = InboxFilterSelection([.unread, .groups])
        #expect(inbox.visibleRooms.map(\.id) == ["a", "b"])
        inbox.networkFilter = [.slack]
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
        inbox.preferences.activeProfileID = "work"
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
        inbox.networkFilter = [.telegram]
        // The focus profile has no Telegram, so the chip shows nothing rather than the wrong service.
        #expect(inbox.visibleRooms.isEmpty)
    }

    @Test func theChoiceSurvivesARestart() {
        let first = scratch.inbox()
        first.show([room("a", .whatsapp, group: true, unread: 2)])
        first.filter = InboxFilterSelection([.unread, .groups])

        let second = scratch.inbox()
        second.show([room("a", .whatsapp, group: true, unread: 2)])
        #expect(second.filter.filters == [.unread, .groups])
        #expect(second.visibleRooms.map(\.id) == ["a"])
    }

    @Test func alleLiftsEveryFilterIncludingArchive() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .whatsapp, group: true, unread: 1), room("b", .whatsapp, group: true, archived: true)])
        inbox.filter = InboxFilterSelection([.archived])
        #expect(inbox.visibleRooms.map(\.id) == ["b"])
        inbox.filter.choose(.all)
        #expect(inbox.filter.isEmpty)
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
    }

    @Test func archivedFilterKeepsSnoozesVisible() {
        let inbox = scratch.inbox()
        inbox.show([room("a", .whatsapp, group: true, archived: true)])
        inbox.preferences.snooze("a", until: Date(timeIntervalSinceNow: 3600))
        inbox.filter = InboxFilterSelection([.archived])
        #expect(inbox.visibleRooms.map(\.id) == ["a"])
        inbox.filter = InboxFilterSelection([.groups])
        #expect(inbox.visibleRooms.isEmpty)
    }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class FilterScratch {
    let name = Testsuite.name("messingno.filtertests")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-filter-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
