import MNMatrix
import MNNotify
import UserNotifications

/// Removes this app's delivered notifications for one chat. The decision which notification belongs to the room is
/// `MNNotify.MitteilungsRaum`, shared with the Mac and the notification service extension: a remote push names its
/// room in `room_id` even when the extension could not set a thread. A foreign app's notifications cannot be removed

@MainActor
struct PhoneMitteilungen: RaumMitteilungen {
    func entfernen(raum roomID: String) {
        Task { await NotificationCleanup.clear(rooms: [roomID]) }
    }
}
