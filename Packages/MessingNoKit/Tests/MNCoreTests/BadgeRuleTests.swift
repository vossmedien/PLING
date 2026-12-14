import Testing
@testable import MNCore

@Suite struct BadgeRuleTests {
    @Test func mutedArchivedStatusInviteAndSnoozedStayOut() {
        let rooms: [BadgeRule.Room] = [
            .init(unread: 3),
            .init(unread: 2, isMuted: true),
            .init(unread: 4, isArchived: true),
            .init(unread: 5, isStatusFeed: true),
            .init(unread: 6, isInvite: true),
            .init(unread: 7, isSnoozed: true),
            .init(unread: 0),
        ]
        #expect(BadgeRule.count(rooms) == 3)
    }

    @Test func readChatsCountNothing() {
        #expect(BadgeRule.count([.init(unread: 0), .init(unread: 0, isMuted: false)]) == 0)
    }

    @Test func theMenuBarAndTheDockShareOneTotal() {
        // The Mac computes this once for the menu bar label and the Dock: the badge rule's rooms plus the web
        // accounts' own counters. A second addition in either place would let the two numbers drift apart.
        #expect(BadgeRule.total(matrix: 3, web: [2, 4]) == 9)
        #expect(BadgeRule.total(matrix: 3, web: []) == 3)
        #expect(BadgeRule.total(matrix: 0, web: [0, 0]) == 0)
        // A broken source may not subtract from the other's number.
        #expect(BadgeRule.total(matrix: -1, web: [-2]) == 0)
    }
}
