import Foundation
import Testing
@testable import MNNotify

/// Lesestand-Filter (#48): a chat read on another device clears the iPhone's notifications through the extension, and
/// the count-only push itself stays off the screen once Apple grants the filtering entitlement. All payloads, room ids
/// and counts here are invented, in the form Sygnal sends them (`server/sygnal/test_lesestand.py`).
@Suite struct MitteilungFilterTests {
    private typealias Filter = NotificationCleanup.Lesestandfilter

    /// The repository root, from this file's place in `Packages/MessingNoKit/Tests/MNNotifyTests`.
    private static let wurzel = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static func plist(_ werte: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: werte, format: .xml, options: 0)
    }

    // MARK: Switch and entitlement

    @Test func theSwitchIsOnOnlyForExactlyTrue() throws {
        #expect(Filter.aktiv(plist: nil) == false)
        #expect(Filter.aktiv(plist: Data("kein plist".utf8)) == false)
        #expect(Filter.aktiv(plist: try Self.plist([:])) == false)
        #expect(Filter.aktiv(plist: try Self.plist(["aktiv": false])) == false)
        #expect(Filter.aktiv(plist: try Self.plist(["aktiv": "true"])) == false)
        #expect(Filter.aktiv(plist: try Self.plist(["aktiv": true])) == true)
    }

    /// The switch and the entitlement are set together or not at all: a switch without the entitlement would make
    /// Sygnal send visible pushes that iOS then shows; an entitlement without the switch changes nothing visible but
    /// leaves the clean-up on the background push. Today both are off, which is the build that behaves as before.
    @Test func switchAndEntitlementAgreeInTheRepository() throws {
        let schalter = try Data(contentsOf: Self.wurzel.appendingPathComponent("NotificationService/MitteilungFilter.plist"))
        let berechtigungen = try Data(contentsOf: Self.wurzel.appendingPathComponent(
            "NotificationService/NotificationService.entitlements"))
        let werte = try #require(try PropertyListSerialization.propertyList(from: berechtigungen, format: nil) as? [String: Any])
        let filterBerechtigung = (werte["com.apple.developer.usernotifications.filtering"] as? Bool) == true
        #expect(Filter.aktiv(plist: schalter) == filterBerechtigung)
    }

    @Test func theAppReadsTheExtensionsSwitchFromPlugIns() throws {
        let plugIns = FileManager.default.temporaryDirectory.appendingPathComponent("mitteilungfilter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: plugIns) }
        #expect(Filter.aktiv(plugIns: nil) == false)
        #expect(Filter.aktiv(plugIns: plugIns) == false) // no extension at all
        // Another extension without the switch file does not count.
        try FileManager.default.createDirectory(at: plugIns.appendingPathComponent("Andere.appex"),
                                                withIntermediateDirectories: true)
        let appex = plugIns.appendingPathComponent("Erweiterung.appex")
        try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
        try Self.plist(["aktiv": false]).write(to: appex.appendingPathComponent("MitteilungFilter.plist"))
        #expect(Filter.aktiv(plugIns: plugIns) == false)
        try Self.plist(["aktiv": true]).write(to: appex.appendingPathComponent("MitteilungFilter.plist"))
        #expect(Filter.aktiv(plugIns: plugIns) == true)
    }

    // MARK: What the extension hands over

    /// Without the entitlement every silence stays empty content, exactly as before #48.
    @Test func withoutTheFilterEverySilenceStaysAsBefore() {
        #expect(Filter.stille(nenntNachricht: false, filterAktiv: false) == .leer)
        #expect(Filter.stille(nenntNachricht: true, filterAktiv: false) == .leer)
    }

    /// With the entitlement only a push that names no message (the count-only push) is dropped; a message push that
    /// shows nothing (pause, repeat) hands over its original alert, which is what iOS showed for empty content before.
    @Test func withTheFilterOnlyAPushWithoutMessageIsDropped() {
        #expect(Filter.stille(nenntNachricht: false, filterAktiv: true) == .leer)
        #expect(Filter.stille(nenntNachricht: true, filterAktiv: true) == .original)
    }

    @Test func aCountOnlyPushRunningOutOfTimeShowsNothingAMessageAlwaysSomething() {
        #expect(NotificationCleanup.NotificationExpiry.showsNothing(isBadgeOnly: true))
        #expect(!NotificationCleanup.NotificationExpiry.showsNothing(isBadgeOnly: false))
        let leer = NotificationCleanup.NotificationExpiry.ergaenzt(title: "", body: "")
        #expect(leer.title == "Neue Nachricht" && leer.body == "Neue Nachricht")
    }

    // MARK: Invented payloads, as Sygnal sends them

    /// The visible count-only push for a filtering pusher: neutral alert, mutable-content, no event, no room.
    private static var lesestandPush: [AnyHashable: Any] {
        ["aps": ["alert": ["title": "Pling", "body": "Auf einem anderen Gerät gelesen"], "mutable-content": 1],
         "unread_count": 2]
    }
    /// The background count-only push older builds keep.
    private static var hintergrundPush: [AnyHashable: Any] { ["aps": ["content-available": 1], "unread_count": 0] }
    /// A message push: always visible, never taken for a count update.
    private static var nachrichtPush: [AnyHashable: Any] {
        ["aps": ["alert": ["title": "Neue Nachricht", "body": "Neue Nachricht"], "sound": "pling.caf", "mutable-content": 1],
         "event_id": "$labor-ereignis-1", "room_id": "!labor-a:example.org", "unread_count": 3]
    }

    @Test func theVisibleCountOnlyPushIsACountUpdate() {
        #expect(NotificationCleanup.isBadgeOnly(Self.lesestandPush))
        #expect(NotificationCleanup.unreadCount(Self.lesestandPush) == 2)
        #expect(NotificationCleanup.isBadgeOnly(Self.hintergrundPush))
        #expect(NotificationCleanup.unreadCount(Self.hintergrundPush) == 0)
    }

    @Test func aMessagePushIsNeverACountUpdate() {
        #expect(!NotificationCleanup.isBadgeOnly(Self.nachrichtPush))
        var ohneRaum = Self.nachrichtPush
        ohneRaum["room_id"] = nil
        #expect(!NotificationCleanup.isBadgeOnly(ohneRaum))
    }

    /// Unpatched Sygnal 0.17.0 builds a count-only notification as a bare badge without `unread_count`; the extension
    /// cannot tell it apart and clears nothing. The patch routes it through the event-id-only form instead.
    @Test func aBareBadgeIsNoCountUpdate() {
        #expect(!NotificationCleanup.isBadgeOnly(["aps": ["badge": 0]]))
    }

    // MARK: Clearing the room

    /// Read on the Mac: chat A is at zero, chat B still unread. A's notifications go, B's stay, a web notification
    /// without a room stays.
    @Test func theReadRoomLosesItsNotificationsTheOthersStay() throws {
        let zaehler = ["!labor-a:example.org": 0, "!labor-b:example.org": 2]
        guard case .rooms(let gelesen) = NotificationCleanup.roomsToClear(counts: zaehler) else {
            Issue.record("counts known, rooms expected"); return
        }
        #expect(gelesen == ["!labor-a:example.org"])
        let zugestellt = [("a1", "!labor-a:example.org"), ("b1", "!labor-b:example.org"), ("a2", "!labor-a:example.org"),
                          ("web", nil)].map { NotificationCleanup.Delivered(id: $0.0, roomID: $0.1) }
        #expect(Set(NotificationCleanup.identifiers(for: gelesen, in: zugestellt)) == ["a1", "a2"])
    }

    /// A message that arrived after the read: the room's count is above zero again, its notification stays.
    @Test func aLaterMessageKeepsItsNotification() {
        guard case .rooms(let gelesen) = NotificationCleanup.roomsToClear(counts: ["!labor-a:example.org": 1]) else {
            Issue.record("counts known, rooms expected"); return
        }
        #expect(gelesen.isEmpty)
    }

    /// Without the server's counts (no session, no network) nothing is removed on a guess.
    @Test func withoutCountsNothingIsRemoved() {
        #expect(NotificationCleanup.roomsToClear(counts: nil) == .badgeOnly)
    }

    // MARK: Pusher marker

    private static let basis = #"{"aps":{"alert":{"title":"Neue Nachricht","body":"Neue Nachricht"},"sound":"pling.caf","mutable-content":1}}"#

    @Test func withoutTheFilterThePusherPayloadStaysByteForByte() {
        #expect(Filter.pusherPayload(Self.basis, filterAktiv: false) == Self.basis)
        #expect(Filter.pusherPayload("kein json", filterAktiv: true) == "kein json")
    }

    @Test func withTheFilterThePusherPayloadCarriesTheMarkerAndKeepsItsAlert() throws {
        let text = Filter.pusherPayload(Self.basis, filterAktiv: true)
        let werte = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(werte[Filter.pusherKennzeichen] as? Int == 1)
        #expect(Filter.pusherKennzeichen == "org.example.pling.lesestand") // MN_LESESTAND_KEY in the Sygnal patch
        let aps = try #require(werte["aps"] as? [String: Any])
        #expect(aps["mutable-content"] as? Int == 1 && aps["sound"] as? String == "pling.caf")
        #expect((aps["alert"] as? [String: String])?["title"] == "Neue Nachricht")
    }
}
