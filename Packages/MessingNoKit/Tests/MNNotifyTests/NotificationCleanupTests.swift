import Foundation
import Testing
@testable import MNNotify
import MNMatrix

private func delivered(_ values: [(String, String?)]) -> [NotificationCleanup.Delivered] {
    values.map { NotificationCleanup.Delivered(id: $0.0, roomID: $0.1) }
}

@Suite struct NotificationCleanupTests {
    @Test func onlyTheReadRoomsNotificationsAreNamed() {
        let list = delivered([("note-a", "!raum-a"), ("note-b", "!raum-b"), ("web", nil), ("note-a2", "!raum-a")])
        let ids = NotificationCleanup.identifiers(for: ["!raum-a"], in: list)
        #expect(Set(ids) == ["note-a", "note-a2"])
    }

    @Test func aRoomWithoutNotificationsNamesNothing() {
        let list = delivered([("note-b", "!raum-b")])
        #expect(NotificationCleanup.identifiers(for: ["!raum-a"], in: list).isEmpty)
    }

    @Test func aWebAccountNotificationWithoutRoomStays() {
        let list = delivered([("web", nil), ("note-a", "!raum-a")])
        #expect(NotificationCleanup.identifiers(for: ["!raum-a"], in: list) == ["note-a"])
    }

    @Test func aCountOnlyPushIsRecognised() {
        #expect(NotificationCleanup.isBadgeOnly(["unread_count": 0]))
        #expect(NotificationCleanup.isBadgeOnly(["unread_count": 3]))
        #expect(NotificationCleanup.isBadgeOnly(["counts": ["unread": 0]]))
        let message: [AnyHashable: Any] = ["room_id": "!a", "event_id": "$e", "unread_count": 1]
        #expect(message["event_id"] != nil)
        #expect(message["room_id"] != nil)
        #expect(!NotificationCleanup.isBadgeOnly(message))
        let roomOnly: [AnyHashable: Any] = ["room_id": "!a"]
        #expect(!NotificationCleanup.isBadgeOnly(roomOnly))
        #expect(!NotificationCleanup.isBadgeOnly([:]))
    }

    @Test func onlyRoomsTheServerConfirmsAsReadAreCleared() {
        #expect(NotificationCleanup.roomsToClear(counts: nil) == .badgeOnly)
        #expect(NotificationCleanup.roomsToClear(counts: ["!a": 0, "!b": 2]) == .rooms(["!a"]))
        #expect(NotificationCleanup.roomsToClear(counts: ["!a": 0, "!b": 0]) == .rooms(["!a", "!b"]))
        // A late count-only push must not delete a message that arrived afterwards.
        #expect(NotificationCleanup.roomsToClear(counts: ["!neu": 1, "!alt": 0]) == .rooms(["!alt"]))
    }

    /// A-06: the expiry fills only what is empty, with the function the extension calls (`ergaenzt`).
    @Test func aMessageExpiryStillShowsSomething() {
        #expect(!NotificationCleanup.NotificationExpiry.showsNothing(isBadgeOnly: false))
        let leer = NotificationCleanup.NotificationExpiry.ergaenzt(title: "", body: "")
        #expect(leer.title == "Neue Nachricht" && leer.body == "Neue Nachricht")
        let halb = NotificationCleanup.NotificationExpiry.ergaenzt(title: "Kontakt 1", body: "")
        #expect(halb.title == "Kontakt 1" && halb.body == "Neue Nachricht")
        let voll = NotificationCleanup.NotificationExpiry.ergaenzt(title: "Kontakt 1", body: "Erfunden")
        #expect(voll.title == "Kontakt 1" && voll.body == "Erfunden")
    }

    @Test func aCountExpiryShowsNothing() {
        #expect(NotificationCleanup.NotificationExpiry.showsNothing(isBadgeOnly: true))
    }

    /// A-06: the extension's expiry goes through `ergaenzt` and no dead helper stays behind. A source check, because
    /// the extension target has no unit tests of its own.
    @Test func theExtensionExpiryUsesTheTestedRule() throws {
        let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let nse = try String(contentsOf: wurzel.appendingPathComponent("NotificationService/NotificationService.swift"),
                             encoding: .utf8)
        let ablauf = try #require(nse.range(of: "func serviceExtensionTimeWillExpire()"))
        let rumpf = nse[ablauf.upperBound...].prefix(900)
        #expect(rumpf.contains("NotificationExpiry.ergaenzt("))
        let kern = try String(contentsOf: wurzel.appendingPathComponent(
            "Packages/MessingNoKit/Sources/MNNotify/NotificationCleanup.swift"), encoding: .utf8)
        #expect(!kern.contains("fallbackTitle") && !kern.contains("fallbackBody"))
    }

    @Test func theUnreadCountIsReadFromBothGateways() {
        #expect(NotificationCleanup.unreadCount(["unread_count": 4]) == 4)
        #expect(NotificationCleanup.unreadCount(["unread_count": NSNumber(value: 0)]) == 0)
        #expect(NotificationCleanup.unreadCount(["counts": ["unread": 2]]) == 2)
        #expect(NotificationCleanup.unreadCount(["counts": ["unread": NSNumber(value: 7)]]) == 7)
        #expect(NotificationCleanup.unreadCount([:]) == nil)
    }

    @Test func aPushBeforeReadyUsesTheAppsOwnNumberOnly() {
        // The server's payload count ignores mute, archive, snooze and the profile; the icon must keep the app's own
        // last number instead. Without one (never run on this device) the icon stays as it is.
        #expect(NotificationCleanup.badgeBeforeReady(stored: 3) == 3)
        #expect(NotificationCleanup.badgeBeforeReady(stored: 0) == 0)
        #expect(NotificationCleanup.badgeBeforeReady(stored: -2) == 0)
        #expect(NotificationCleanup.badgeBeforeReady(stored: nil) == nil)
    }
}

/// Review R3-M1: an out-of-date lowering `{0, 2}`, the chat read meanwhile, then F1 and F2 arrive (server 2). The
/// lowered number goes to the icon only; which chats are read comes from the raw counts, so F1 and F2 stay.
@Suite struct ZaehlerPushTests {
    @Test func veralteteSenkungLoeschtKeineMitteilung() {
        let veraltet = MitteilungsPush.BadgeState(count: 0, rooms: [], status: [],
                                                  gesenkt: ["!a": .init(zahl: 0, server: 2)])
        let roh = ["!a": 2, "!b": 0]
        // The clearing the extension does: raw counts, only the room at zero is read.
        #expect(NotificationCleanup.roomsToClear(counts: roh) == .rooms(["!b"]), "F1 und F2 bleiben")
        // The lowering would have said zero here; it must not reach the clearing.
        let gesenkt = MitteilungsPush.gesenkt(roh, saved: veraltet)
        #expect(gesenkt["!a"] == 0)
        #expect(NotificationCleanup.roomsToClear(counts: gesenkt) != NotificationCleanup.roomsToClear(counts: roh),
                "mit den gesenkten Zahlen wäre die Mitteilung weg")
    }
}
