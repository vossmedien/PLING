import Foundation

/// The one rule for the app badge: what counts as unread for the badge, on the Mac, on the iPhone and in the
/// notification extension. A chat that is muted, archived, a status feed, an invite or snoozed on this device is not
/// part of the number the user sees.
public enum BadgeRule {
    public struct Room: Equatable, Sendable {
        public let unread: Int
        public let isMuted: Bool
        public let isArchived: Bool
        public let isInvite: Bool
        public let isStatusFeed: Bool
        public let isSnoozed: Bool

        public init(unread: Int, isMuted: Bool = false, isArchived: Bool = false, isInvite: Bool = false,
                    isStatusFeed: Bool = false, isSnoozed: Bool = false) {
            self.unread = unread
            self.isMuted = isMuted
            self.isArchived = isArchived
            self.isInvite = isInvite
            self.isStatusFeed = isStatusFeed
            self.isSnoozed = isSnoozed
        }
    }

    public static func counts(_ room: Room) -> Bool {
        room.unread > 0 && !room.isMuted && !room.isArchived && !room.isInvite && !room.isStatusFeed && !room.isSnoozed
    }

    public static func count(_ rooms: [Room]) -> Int {
        rooms.reduce(0) { sum, room in counts(room) ? sum + room.unread : sum }
    }

    /// The one total for the menu bar and the Dock: the inbox's counted rooms plus the web accounts' own unread
    /// counters. Both places must use this sum instead of adding their own; the web accounts are no rooms and have
    /// no `BadgeRule` state of their own, their page title carries the number.
    public static func total(matrix: Int, web: [Int]) -> Int {
        web.reduce(max(0, matrix)) { $0 + max(0, $1) }
    }
}
