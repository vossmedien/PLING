import Foundation

/// What a delivered notification says about its chat, as plain values: the system thread, the room of a pushed
/// message and the target of a local one. Keeping it plain lets the mapping be tested without UserNotifications.
public struct Mitteilungsherkunft: Equatable, Sendable {
    /// `UNNotificationContent.threadIdentifier`: the room of a chat, the account of a web page.
    public let thread: String
    /// `userInfo["room_id"]` of a pushed message.
    public let roomID: String?
    /// `userInfo["kind"]` of a local notification: `"room"` or `"web"`.
    public let kind: String?
    /// `userInfo["id"]` of a local notification: the room for `kind == "room"`, the account for `"web"`.
    public let id: String?

    public init(thread: String = "", roomID: String? = nil, kind: String? = nil, id: String? = nil) {
        self.thread = thread
        self.roomID = roomID
        self.kind = kind
        self.id = id
    }
}

/// The one place that tells which chat a delivered notification belongs to. The app and the notification service
/// extension remove notifications by this answer; a notification without a chat (web account, daily digest,
/// account-wide count) gets none and is never removed by reading a chat.
public enum MitteilungsRaum {
    /// The chat's room, nil for a notification that names no chat. The pushed `room_id` is the strongest name: the
    /// extension writes it into the payload and it survives even when the thread was never set (no shared session, an
    /// older delivery). A local notification names the room in its target. The thread is the fallback, and for a web
    /// page it is the account — such a notification never belongs to a chat.
    public static func raum(_ herkunft: Mitteilungsherkunft) -> String? {
        if herkunft.kind == "web" { return nil }
        if let room = herkunft.roomID, !room.isEmpty { return room }
        if herkunft.kind == "room", let room = herkunft.id, !room.isEmpty { return room }
        return herkunft.thread.isEmpty ? nil : herkunft.thread
    }
}
