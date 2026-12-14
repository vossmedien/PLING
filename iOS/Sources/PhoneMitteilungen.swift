import MNMatrix
import MNNotify
import UserNotifications

/// Removes this app's delivered notifications for one chat. The decision which notification belongs to the room is
/// `MNNotify.MitteilungsRaum`, shared with the Mac and the notification service extension: a remote push names its
/// room in `room_id` even when the extension could not set a thread. A foreign app's notifications cannot be removed
/// from here; the public `m.read` receipt is the way that reaches the provider's own app (docs/MITTEILUNGEN.md).
@MainActor
struct PhoneMitteilungen: RaumMitteilungen {
    func entfernen(raum roomID: String) {
        Task { await NotificationCleanup.clear(rooms: [roomID]) }
    }
}
