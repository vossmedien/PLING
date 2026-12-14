import Foundation
import Testing
import MNCore
import MNTestSupport
@testable import MNMatrix

private func document(_ entries: [String: (Int64, SyncValue?)]) -> SyncedDocument {
    var document = SyncedDocument()
    for (key, entry) in entries { document.entries[key] = SyncedEntry(t: entry.0, v: entry.1) }
    return document
}

@Suite struct GeraetesyncDocumentTests {
    @Test func theNewerStampWinsPerEntryAndLeavesTheOtherEntriesAlone() {
        var local = document(["snooze.!a": (100, .int(1)), "bookmark.$x": (100, .map(["room": .string("!a")]))])
        let remote = document(["snooze.!a": (200, .int(2)), "follow.!b": (150, .bool(true))])
        let changed = local.merge(remote)
        #expect(changed)
        #expect(local.value("snooze.!a") == .int(2))
        #expect(local.value("follow.!b") == .bool(true))
        // An entry the other device did not touch keeps this device's value.
        #expect(local.value("bookmark.$x") != nil)
    }

    @Test func anOlderCopyNeverOverwritesANewerValue() {
        var local = document(["snooze.!a": (200, .int(2))])
        let older = document(["snooze.!a": (100, .int(1))])
        let changed = local.merge(older)
        #expect(!changed)
        #expect(local.value("snooze.!a") == .int(2))
    }

    @Test func equalStampsKeepTheValueAlreadyHere() {
        var local = document(["filterOrder": (100, .list([.string("all")]))])
        let sameAge = document(["filterOrder": (100, .list([.string("unread")]))])
        let changed = local.merge(sameAge)
        #expect(!changed)
        #expect(local.value("filterOrder") == .list([.string("all")]))
    }

    @Test func aRemovalTravelsAsTombstoneAndIsNotUndoneByAnOlderCopy() {
        var local = document(["snooze.!a": (100, .int(1))])
        let removedElsewhere = document(["snooze.!a": (200, nil)])
        let removed = local.merge(removedElsewhere)
        #expect(removed)
        #expect(local.value("snooze.!a") == nil)
        #expect(local.live["snooze.!a"] == nil)
        // A copy from before the removal cannot bring it back.
        let backAgain = local.merge(document(["snooze.!a": (150, .int(1))]))
        #expect(!backAgain)
        #expect(local.value("snooze.!a") == nil)
    }

    @Test func aStampIsNewerThanEverythingSeenEvenWithASlowClock() {
        let local = document(["snooze.!a": (Int64(Date().timeIntervalSince1970 * 1000) + 60_000, .int(1))])
        let stamp = local.nextStamp(now: Date(timeIntervalSince1970: 0))
        #expect(stamp > local.newestStamp)
    }

    @Test func theDocumentSurvivesItsJSONRoundTrip() throws {
        let local = document([
            "snooze.!a": (100, .int(1_700_000_000_000)),
            "follow.!b": (100, .bool(false)),
            "profile.p1": (100, .map(["name": .string("Arbeit"), "networks": .list([.string("slack")])])),
            "filterOrder": (100, .list([.string("all"), .string("unread")])),
        ])
        let data = try JSONEncoder().encode(local)
        let back = try #require(SettingsSync.decode(String(decoding: data, as: UTF8.self)))
        #expect(back == local)
    }

    @Test func aNewerDocumentVersionIsLeftAlone() {
        let text = #"{"v":99,"entries":{"snooze.!a":{"t":1,"v":1}}}"#
        #expect(SettingsSync.decode(text) == nil)
    }

    @Test func theDiffNamesChangesAndRemovals() {
        let old: [String: SyncValue] = ["a": .int(1), "b": .int(2)]
        let new: [String: SyncValue] = ["a": .int(1), "b": .int(3), "c": .bool(true)]
        let changed = SyncDiff.changed(from: old, to: new)
        #expect(changed["a"] == nil)
        #expect(changed["b"] == .some(.int(3)))
        #expect(changed["c"] == .some(.bool(true)))
        let removed = SyncDiff.changed(from: ["d": .int(1)], to: [:])
        #expect(removed.keys.sorted() == ["d"])
        #expect(removed["d"]! == nil)
    }
}

private final class Scratch {
    let name = Testsuite.name("messingno.geraetesync")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }
}

@Suite @MainActor struct GeraetesyncMigrationTests {
    private let scratch = Scratch()

    private func host(device: String = "GERAET-A", bookmarks: @escaping () -> [InboxModel.Bookmark] = { [] })
        -> (SettingsSync.Host, InboxPreferences) {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "prefs.\(UUID().uuidString)")
        return (SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: device,
                                  bookmarks: bookmarks, addBookmark: { _, _, _ in }, removeBookmark: { _ in }), preferences)
    }

    @Test func theFirstStartKeepsLocalOnlyValuesAndTakesTheNewerServerValue() async {
        let (host, preferences) = host()
        let soon = Date().addingTimeInterval(3600)
        preferences.snooze("!nur-lokal", until: soon)
        preferences.link(roomID: "!gleich", toPerson: "@alt:hs")
        preferences.setFollowChoice("!folgen", true)

        // The account already holds a newer person link and a snooze this device never had.
        var remote = SyncedDocument()
        remote.entries["person.!gleich"] = SyncedEntry(t: 500, v: .string("@neu:hs"))
        remote.entries["snooze.!vom-phone"] = SyncedEntry(t: 600, v: .int(Int64(soon.timeIntervalSince1970 * 1000)))
        let remoteText = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)

        var written: String?
        let sync = SettingsSync(host: host, load: { written ?? remoteText }, save: { text in written = text; return true })
        await sync.start()
        await sync.pollNow()
        sync.stop()

        // Server value wins where both carried one; the local-only entries survive and were written back.
        #expect(preferences.personLinks["!gleich"] == "@neu:hs")
        #expect(preferences.followChoices["!folgen"] == true)
        #expect(preferences.isSnoozed("!nur-lokal", now: Date()))
        #expect(preferences.snoozes["!vom-phone"] != nil)
        let saved = try! #require(written)
        #expect(saved.contains("!nur-lokal"))
        #expect(saved.contains("!vom-phone"))
    }

    @Test func aChangeOnThisDeviceGetsANewerStampAndTravels() async {
        let (host, preferences) = host()
        preferences.setFollowChoice("!a", true)
        var remote = SyncedDocument()
        remote.entries["follow.!a"] = SyncedEntry(t: 1, v: .bool(false))
        let remoteText = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)
        var written: String?
        let sync = SettingsSync(host: host, load: { written ?? remoteText }, save: { text in written = text; return true })
        await sync.start() // migration: server (t=1) wins over the local t=0 copy
        #expect(preferences.followChoices["!a"] == false)

        preferences.setFollowChoice("!a", true) // the user changes it here now
        await sync.pollNow()
        sync.stop()

        let saved = try! #require(written)
        let back = try! #require(SettingsSync.decode(saved))
        #expect(back.value("follow.!a") == .bool(true))
        #expect((back.entries["follow.!a"]?.t ?? 0) > 1)
    }

    @Test func aChangeFromTheOtherDeviceArrivesWithoutRestart() async {
        let (host, preferences) = host()
        let remoteText = MutatingRemote()
        let sync = SettingsSync(host: host, load: { remoteText.text }, save: { text in remoteText.text = text; return true })
        await sync.start()
        #expect(preferences.filterOrder.istStandard)

        // The other device dragged "Ungelesen" first.
        var remote = try! #require(SettingsSync.decode(remoteText.text))
        remote.set("filterOrder", .list([InboxFilter.unread, .all, .direct, .groups, .mentions, .followed, .archived]
                                         .map { .string($0.rawValue) }),
                   at: remote.nextStamp() + 10)
        remoteText.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)

        await sync.pollNow()
        sync.stop()
        #expect(preferences.filterOrder.reihenfolge.first == .unread)
    }

    @Test func theDocumentCarriesNoMessageText() async {
        let bookmark = InboxModel.Bookmark(id: "$event", roomID: "!raum", roomName: "Chat",
                                           sender: "Anna", body: "GEHEIMER-NACHRICHTENTEXT",
                                           timestamp: Date(timeIntervalSince1970: 1_000))
        let (base, preferences) = host(bookmarks: { [bookmark] })
        preferences.schedule(ScheduledMessage(roomID: "!raum", text: "GEHEIMER-GEPLANTER-TEXT",
                                              sendAt: Date(timeIntervalSince1970: 2_000), ownerDeviceID: "GERAET-A"))
        preferences.snooze("!raum", until: Date(timeIntervalSince1970: 3_000))
        preferences.link(roomID: "!raum", toPerson: "@anna:hs")

        let sync = SettingsSync(host: base, load: { nil }, save: { _ in true })
        await sync.start()
        sync.stop()
        let values = sync.snapshot()
        let text = String(decoding: try! JSONEncoder().encode(values), as: UTF8.self)
        #expect(!text.contains("GEHEIMER"))
        #expect(text.contains("$event"))
        #expect(text.contains("!raum"))
    }

    @Test func onlyTheOwningDeviceSendsASyncedPlan() {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "scheduled.\(UUID().uuidString)")
        let plan = ScheduledMessage(roomID: "!raum", text: "Text bleibt lokal",
                                    sendAt: Date(timeIntervalSince1970: 1_000), ownerDeviceID: "GERAET-A")
        preferences.schedule(plan)
        #expect(preferences.takeDueScheduled(now: Date(timeIntervalSince1970: 2_000), owner: "GERAET-B").isEmpty)
        #expect(preferences.scheduled.count == 1)
        let sent = preferences.takeDueScheduled(now: Date(timeIntervalSince1970: 2_000), owner: "GERAET-A")
        #expect(sent.map(\.id) == [plan.id])
        #expect(preferences.scheduled.isEmpty)
    }

    @Test func aPlanFromBeforeTheFeatureIsSentByTheFirstCompatibleDevice() {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "scheduled-legacy.\(UUID().uuidString)")
        preferences.schedule(ScheduledMessage(roomID: "!raum", text: "alt", sendAt: Date(timeIntervalSince1970: 1_000)))
        #expect(preferences.takeDueScheduled(now: Date(timeIntervalSince1970: 2_000), owner: "IRGENDEIN").count == 1)
    }
}

/// A stand-in for the account's document that the controller can read and write in the test.
@MainActor private final class MutatingRemote {
    var text: String = String(decoding: try! JSONEncoder().encode(SyncedDocument()), as: UTF8.self)
}

@Suite @MainActor struct RoomReadNotificationTests {
    private let scratch = Scratch()

    private func inbox() -> InboxModel {
        InboxModel(store: MemorySessionStore(),
                   dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-read-\(UUID().uuidString)"),
                   defaults: scratch.defaults,
                   extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    @Test func aReadFromAnotherDeviceNamesExactlyThatRoom() {
        let inbox = inbox()
        var named: [String] = []
        inbox.onRoomRead = { named.append($0) }

        inbox.applyReadMark(roomID: "!a", kind: "read", at: Date(timeIntervalSince1970: 1_000))
        #expect(named == ["!a"])

        // Marking unread is no read: nothing may be removed for it.
        inbox.applyReadMark(roomID: "!b", kind: "unread", at: Date(timeIntervalSince1970: 1_001))
        #expect(named == ["!a"])

        // The same mark again changes nothing and does not fire again.
        inbox.applyReadMark(roomID: "!a", kind: "read", at: Date(timeIntervalSince1970: 1_000))
        #expect(named == ["!a"])
    }

    @Test func theReadMarkReportsTheNewBadgeBeforeTheNotificationHook() {
        let inbox = inbox()
        inbox.showLabRooms([RoomSummary(id: "!a", name: "A", network: .matrix, preview: "", timestamp: Date(), unread: 2)])
        var badgeAtHook: [Int] = []
        inbox.onRoomRead = { _ in badgeAtHook.append(inbox.totalUnread) }
        inbox.applyReadMark(roomID: "!a", kind: "read", at: Date())
        #expect(badgeAtHook == [0])
    }

    @Test func thePusherKeepsAVisibleFallbackForMessages() {
        let data = try! #require(InboxModel.pusherDefaultPayload.data(using: .utf8))
        let json = try! #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let aps = try! #require(json["aps"] as? [String: Any])
        #expect(aps["alert"] != nil)
        #expect((aps["mutable-content"] as? NSNumber)?.intValue == 1)
        // The app's own sound, also when the extension cannot run; iOS falls back to the default without the file.
        #expect(aps["sound"] as? String == "pling.caf")
        // #80: each message push wakes the app, which syncs the message before the user opens the chat.
        #expect((aps["content-available"] as? NSNumber)?.intValue == 1)
    }

    @Test func theBadgeUsesTheCommonRule() {
        let inbox = inbox()
        inbox.showLabRooms([
            RoomSummary(id: "!loud", name: "Laut", network: .matrix, preview: "", timestamp: Date(), unread: 2),
            RoomSummary(id: "!muted", name: "Stumm", network: .matrix, preview: "", timestamp: Date(), unread: 3, isMuted: true),
            RoomSummary(id: "!archiv", name: "Archiv", network: .matrix, preview: "", timestamp: Date(), unread: 4, isArchived: true),
            RoomSummary(id: "!snooze", name: "Später", network: .matrix, preview: "", timestamp: Date(), unread: 5),
        ])
        inbox.preferences.snooze("!snooze", until: Date().addingTimeInterval(3600))
        #expect(inbox.totalUnread == 2)
    }

    @Test func readRoomsAreThoseWithoutABadge() {
        let inbox = inbox()
        inbox.showLabRooms([
            RoomSummary(id: "!read", name: "Gelesen", network: .matrix, preview: "", timestamp: Date(), unread: 0),
            RoomSummary(id: "!unread", name: "Ungelesen", network: .matrix, preview: "", timestamp: Date(), unread: 2),
        ])
        #expect(inbox.readRoomIDs == ["!read"])
    }
}


private final class SharedStore {
    var text: String?
    var saves = 0
    var largest = 0
    var clobberOnSave: Int?
    var clobberText: String?
}

@Suite @MainActor struct GeraetesyncWriteTests {
    private let scratch = Scratch()

    private func makeSync(_ store: SharedStore, device: String = "GERAET-A",
                          readMarks: @escaping () -> [String: (kind: String, at: Date)] = { [:] })
        -> (SettingsSync, InboxPreferences) {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "write.\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: device,
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in },
                                     readMarks: readMarks, applyReadMark: { _, _, _ in })
        let sync = SettingsSync(host: host, load: { store.text }, save: { text in
            store.saves += 1
            store.largest = max(store.largest, text.utf8.count)
            if store.saves == store.clobberOnSave, let clobber = store.clobberText {
                store.text = clobber
            } else {
                store.text = text
            }
            return true
        })
        return (sync, preferences)
    }

    private func text(_ document: SyncedDocument) -> String {
        String(decoding: try! JSONEncoder().encode(document), as: UTF8.self)
    }

    @Test func aConcurrentWriterCannotLoseThisDevicesEntry() async {
        let store = SharedStore()
        let (sync, preferences) = makeSync(store)
        await sync.start()

        let other = SyncedDocument(entries: ["person.!b": SyncedEntry(t: 9_000, v: .string("@b:hs"))])
        store.clobberOnSave = store.saves + 1
        store.clobberText = text(other)

        preferences.setFollowChoice("!a", true)
        await sync.pollNow()
        sync.stop()

        // The save was overwritten, the read-back named the loss, and the merged document went out again.
        let final = try! #require(SettingsSync.decode(store.text ?? ""))
        #expect(final.value("follow.!a") == .bool(true))
        #expect(final.value("person.!b") == .string("@b:hs"))
        #expect(store.saves >= 3)
    }

    @Test func anOverwriteAfterAConfirmedWriteIsRepairedOnTheNextBeat() async {
        let store = SharedStore()
        let (sync, preferences) = makeSync(store)
        await sync.start()
        preferences.setFollowChoice("!a", true)
        await sync.pollNow()
        #expect(SettingsSync.decode(store.text ?? "")?.value("follow.!a") == .bool(true))

        // A later writer replaces the whole document and drops this device's entry.
        let other = SyncedDocument(entries: ["person.!b": SyncedEntry(t: 9_000, v: .string("@b:hs"))])
        store.text = text(other)
        await sync.pollNow()
        sync.stop()

        let final = try! #require(SettingsSync.decode(store.text ?? ""))
        #expect(final.value("follow.!a") == .bool(true))
        #expect(final.value("person.!b") == .string("@b:hs"))
    }

    @Test func aNewerDocumentVersionIsNeverOverwritten() async {
        let store = SharedStore()
        store.text = #"{"v":99,"entries":{"snooze.!a":{"t":1,"v":123}}}"#
        let (sync, preferences) = makeSync(store)
        await sync.start()
        await sync.pollNow()
        sync.stop()

        #expect(store.saves == 0)
        #expect(sync.isPaused)
        #expect(sync.pausedNewerVersion == 99)
        #expect(preferences.snoozes.isEmpty)
    }

    @Test func manyReadMarksStayInsideTheAccountDataBudgetAndDoNotThrash() async {
        var marks: [String: (kind: String, at: Date)] = [:]
        for index in 0..<800 {
            marks["!room-\(index)"] = ("read", Date(timeIntervalSince1970: 1_000 + Double(index)))
        }
        let store = SharedStore()
        let (sync, _) = makeSync(store, readMarks: { marks })
        await sync.start()
        let savesAfterStart = store.saves
        await sync.pollNow()
        sync.stop()

        #expect(store.saves == savesAfterStart) // the pruned marks are not re-added by the next beat
        #expect(store.largest <= Geraetesync.maxBytes)
        let final = try! #require(SettingsSync.decode(store.text ?? ""))
        #expect(final.entries.keys.filter { $0.hasPrefix("reading.") }.count <= Geraetesync.maxReadMarks)
    }
}

/// The status ring uses the same account-data document as the other device settings: the other device's seen
/// story ids arrive there, and both devices union them instead of replacing one another.
@Suite @MainActor struct StatusSeenSyncTests {
    private let scratch = Scratch()

    private func makeSync(_ store: SharedStore, seen: @escaping () -> [String: [String]],
                          apply: @escaping (String, Set<String>) -> Void) -> SettingsSync {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "status.\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: "GERAET-A",
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in },
                                     statusSeen: seen, applyStatusSeen: apply)
        return SettingsSync(host: host, load: { store.text }, save: { text in store.text = text; return true })
    }

    @Test func theOtherDevicesSeenStoryArrivesAndIsUnioned() async {
        let store = SharedStore()
        var local: [String: [String]] = ["!status:hs": ["a"]]
        let sync = makeSync(store, seen: { local }) { roomID, ids in
            local[roomID] = Array(Set(local[roomID] ?? []).union(ids)).sorted()
        }
        var remote = SyncedDocument()
        remote.entries["statusSeen.!status:hs"] = SyncedEntry(t: 500, v: .list([.string("b")]))
        store.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)

        await sync.start()
        await sync.pollNow()
        sync.stop()

        #expect(local["!status:hs"] == ["a", "b"])
        let saved = try! #require(SettingsSync.decode(store.text ?? ""))
        #expect(saved.value("statusSeen.!status:hs")?.listValue?.compactMap(\.stringValue) == ["a", "b"])
    }

    @Test func aLocalSeenStoryTravelsWithoutPictureOrText() async {
        let store = SharedStore()
        let local = ["!status:hs": ["$event:hs"]]
        let sync = makeSync(store, seen: { local }, apply: { _, _ in })
        await sync.start()
        sync.stop()

        let saved = try! #require(SettingsSync.decode(store.text ?? ""))
        #expect(saved.value("statusSeen.!status:hs")?.listValue?.compactMap(\.stringValue) == ["$event:hs"])
        #expect(!(store.text ?? "").contains("Story-Text"))
    }
}

/// Ein gemeinsamer Plingy-Bestwert für Mac und iPhone: höherer gewinnt, Gleichstand behält den früheren Tag, und was
/// offline entstand, geht beim nächsten Sync hinaus.
@Suite @MainActor struct GeraetesyncBestwertTests {
    private let scratch = Scratch()

    private func host(device: String, eintrag: @escaping () -> PlingyBestwertEintrag?,
                      uebernehmen: @escaping (PlingyBestwertEintrag) -> Void) -> SettingsSync.Host {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "prefs.\(UUID().uuidString)")
        return SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: device,
                                 bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in },
                                 spielBestwert: eintrag, applySpielBestwert: uebernehmen)
    }

    @Test func derHoehereWertGewinntUndGleichstandDenFrueherenTag() async {
        var lokal: PlingyBestwertEintrag? = PlingyBestwertEintrag(punkte: 42, geraet: .mac, datum: 1_000)
        let uebernommen = MutatingRemote()
        let host = host(device: "GERAET-A", eintrag: { lokal }, uebernehmen: { eintrag in
            lokal = PlingyBestwertEintrag.zusammenfuehren(lokal, eintrag)
            uebernommen.text = "uebernommen"
        })
        var remote = SyncedDocument()
        remote.entries["spiel.bestwert"] = SyncedEntry(t: 10,
            v: SettingsSync.bestwertWert(PlingyBestwertEintrag(punkte: 42, geraet: .iPhone, datum: 2_000)))
        let remoteText = MutatingRemote()
        remoteText.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)
        let sync = SettingsSync(host: host, load: { remoteText.text }, save: { text in remoteText.text = text; return true })
        await sync.start()
        await sync.pollNow()
        sync.stop()

        // Gleichstand: der frühere Tag (Mac, 1_000) bleibt.
        #expect(lokal?.geraet == .mac)
        #expect(lokal?.punkte == 42)

        // Ein höherer Wert vom iPhone kommt an.
        var besser = try! #require(SettingsSync.decode(remoteText.text))
        besser.set("spiel.bestwert", SettingsSync.bestwertWert(PlingyBestwertEintrag(punkte: 50, geraet: .iPhone, datum: 3_000)),
                   at: besser.nextStamp() + 10)
        remoteText.text = String(decoding: try! JSONEncoder().encode(besser), as: UTF8.self)
        await sync.start()
        await sync.pollNow()
        sync.stop()
        #expect(lokal?.punkte == 50)
        #expect(lokal?.geraet == .iPhone)
    }

    @Test func unplausiblerFremdwertWirdVerworfen() async {
        var lokal: PlingyBestwertEintrag? = PlingyBestwertEintrag(punkte: 42, geraet: .mac, datum: 1_000)
        let host = host(device: "GERAET-A", eintrag: { lokal }, uebernehmen: { eintrag in
            lokal = PlingyBestwertEintrag.zusammenfuehren(lokal, eintrag)
        })
        let falsch = PlingyBestwertEintrag(punkte: 1_000_000_000, geraet: .iPhone, datum: 2_000)
        #expect(SettingsSync.bestwertAus(SettingsSync.bestwertWert(falsch)) == nil,
                "Ein unplausibler Wert wird an der Sync-Grenze verworfen")

        var remote = SyncedDocument()
        remote.entries["spiel.bestwert"] = SyncedEntry(t: 10, v: SettingsSync.bestwertWert(falsch))
        let remoteText = MutatingRemote()
        remoteText.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)
        let sync = SettingsSync(host: host, load: { remoteText.text }, save: { text in remoteText.text = text; return true })
        await sync.start()
        await sync.pollNow()
        sync.stop()
        #expect(lokal?.punkte == 42, "Der manipulierte Wert gewinnt nicht")
    }

    @Test func einOfflineErreichterWertGehtBeimNaechstenSyncHinaus() async {
        var lokal: PlingyBestwertEintrag? = PlingyBestwertEintrag(punkte: 61, geraet: .mac, datum: 9_000)
        let host = host(device: "GERAET-A", eintrag: { lokal }, uebernehmen: { eintrag in
            lokal = PlingyBestwertEintrag.zusammenfuehren(lokal, eintrag)
        })
        var remote = SyncedDocument()
        remote.entries["spiel.bestwert"] = SyncedEntry(t: 10,
            v: SettingsSync.bestwertWert(PlingyBestwertEintrag(punkte: 20, geraet: .iPhone, datum: 1_000)))
        let remoteText = MutatingRemote()
        remoteText.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)
        let sync = SettingsSync(host: host, load: { remoteText.text }, save: { text in remoteText.text = text; return true })
        await sync.start()
        await sync.pollNow()
        sync.stop()

        #expect(lokal?.punkte == 61, "Der höhere lokale Wert behält den Vorrang")
        let gespeichert = try! #require(SettingsSync.decode(remoteText.text))
        let eintrag = try! #require(SettingsSync.bestwertAus(gespeichert.value("spiel.bestwert")))
        #expect(eintrag.punkte == 61)
        #expect(eintrag.geraet == .mac)
    }
}

/// Das gewählte Erscheinungsbild reist zwischen Mac und iPhone: nur die Theme-Id, Glass und Ruhig bleiben je Gerät.
@Suite @MainActor struct GeraetesyncThemeTests {
    private let mac = Scratch()
    private let iphone = Scratch()

    private func sync(_ scratch: Scratch, device: String, remote: MutatingRemote) -> SettingsSync {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "prefs.\(UUID().uuidString)")
        let host = SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: device,
                                     bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in })
        return SettingsSync(host: host, load: { remote.text }, save: { text in remote.text = text; return true })
    }

    @Test func dieWahlEinesGeraetsGiltAufDemAnderenUndUebersteht() async {
        let remote = MutatingRemote()
        mac.defaults.set("klassisch", forKey: SettingsSync.themeKey)
        mac.defaults.set(true, forKey: "messingno.glass")
        let macSync = sync(mac, device: "MAC", remote: remote)
        await macSync.start()

        // Das iPhone hatte noch nie gewählt: es übernimmt die Wahl des Macs.
        let phoneSync = sync(iphone, device: "IPHONE", remote: remote)
        await phoneSync.start()
        #expect(iphone.defaults.string(forKey: SettingsSync.themeKey) == "klassisch")
        #expect(iphone.defaults.object(forKey: "messingno.glass") == nil, "Glass bleibt auf dem Gerät")

        // Zurück auf Glitch am iPhone: der Mac folgt beim nächsten Takt.
        iphone.defaults.set("glitch", forKey: SettingsSync.themeKey)
        await phoneSync.pollNow()
        await macSync.pollNow()
        #expect(mac.defaults.string(forKey: SettingsSync.themeKey) == "glitch")
        macSync.stop()
        phoneSync.stop()

        // Neustart des Macs: die übernommene Wahl bleibt, nichts springt zurück.
        let neuerStart = sync(mac, device: "MAC", remote: remote)
        await neuerStart.start()
        #expect(mac.defaults.string(forKey: SettingsSync.themeKey) == "glitch")
        neuerStart.stop()
        let gespeichert = try! #require(SettingsSync.decode(remote.text))
        #expect(gespeichert.value("theme") == .string("glitch"))
        #expect(gespeichert.entries.keys.allSatisfy { !$0.contains("glass") })
    }
}

/// Der pausierte Plingy-Durchlauf reist über denselben Weg wie der Bestwert: das iPhone pausiert, der Mac setzt fort,
/// das iPhone spielt den anderswo fortgesetzten Stand nicht noch einmal, und ein manipulierter Stand wird verworfen.
@Suite @MainActor struct GeraetesyncSpielstandTests {
    private let scratch = Scratch()

    private func host(device: String, stand: @escaping () -> PlingySpielstand?,
                      uebernehmen: @escaping (PlingySpielstand) -> Void) -> SettingsSync.Host {
        let preferences = InboxPreferences(defaults: scratch.defaults, key: "prefs.\(UUID().uuidString)")
        return SettingsSync.Host(preferences: preferences, defaults: scratch.defaults, deviceID: device,
                                 bookmarks: { [] }, addBookmark: { _, _, _ in }, removeBookmark: { _ in },
                                 spielStand: stand, applySpielStand: uebernehmen)
    }

    private func stand(_ geraet: PlingySpielstand.Geraet, _ zeit: Int64,
                       zustand: PlingySpielstand.Zustand = .pausiert) -> PlingySpielstand {
        PlingySpielstand(kennung: UUID(), saat: 2026, runde: 3, modus: .schwarm, punkte: 120, leben: 2,
                         verdienteSterne: 4, sterneStufen: [:], perks: [], deck: [],
                         waffen: [.stakkato], spiel: nil, schwarm: nil, duell: nil, gewoelbe: nil,
                         geraet: geraet, stand: PlingySpielstand.gueltigAb + zeit, zustand: zustand)
    }

    /// 26.11.2026: Stände von vor der Stichzeit verwirft die Sync-Grenze und die lokale Ablage, auf jedem Gerät.
    @Test func einStandVorDerStichzeitKommtNichtMehrAn() throws {
        var alt = stand(.iPhone, 0)
        alt.stand = PlingySpielstand.gueltigAb - 1
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(alt)) == nil)
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(stand(.iPhone, 0))) != nil)
        let speicher = FluechtigeTestsuite("plingy-stichzeit")
        let defaults = speicher.defaults
        let ablage = PlingySpielstandAblage(defaults: defaults)
        defaults.set(try #require(alt.daten), forKey: PlingySpielstandAblage.schluessel)
        #expect(ablage.lesen() == nil)
        #expect(defaults.data(forKey: PlingySpielstandAblage.schluessel) == nil, "Der alte Stand ist gelöscht")
    }

    @Test func dasIPhonePausiertUndDerMacSetztFort() async {
        // Das iPhone pausiert und schreibt seinen Stand in das Kontodokument.
        var iphoneStand: PlingySpielstand? = stand(.iPhone, 1_000)
        let dokument = MutatingRemote()
        let iphoneSync = SettingsSync(host: host(device: "IPHONE", stand: { iphoneStand }, uebernehmen: { _ in }),
                                      load: { dokument.text },
                                      save: { text in dokument.text = text; return true })
        await iphoneSync.start()
        await iphoneSync.pollNow()
        iphoneSync.stop()

        let gespeichert = try! #require(SettingsSync.decode(dokument.text ?? ""))
        let gereist = try! #require(SettingsSync.spielStandAus(gespeichert.value("spiel.stand")))
        #expect(gereist.geraet == .iPhone)
        #expect(gereist.zustand == .pausiert)

        // Der Mac liest das Dokument und bekommt den pausierten Stand.
        var macStand: PlingySpielstand?
        let macSync = SettingsSync(host: host(device: "MAC", stand: { macStand }, uebernehmen: { macStand = $0 }),
                                   load: { dokument.text },
                                   save: { text in dokument.text = text; return true })
        await macSync.start()
        await macSync.pollNow()
        macSync.stop()
        #expect(macStand?.geraet == .iPhone, "Der Mac übernimmt den pausierten iPhone-Stand")

        // Der Mac setzt fort und pausiert später erneut: sein neuerer Stand reist zurück.
        macStand = stand(.mac, 5_000, zustand: .laeuft)
        let macSync2 = SettingsSync(host: host(device: "MAC", stand: { macStand }, uebernehmen: { _ in }),
                                    load: { dokument.text },
                                    save: { text in dokument.text = text; return true })
        await macSync2.start()
        await macSync2.pollNow()
        macSync2.stop()

        // Das iPhone sieht den neueren laufenden Stand des Macs: anderswo fortgesetzt, nicht doppelt spielen.
        let zusammen = try! #require(PlingySpielstand.zusammenfuehren(lokal: iphoneStand,
                                                                      fremd: SettingsSync.spielStandAus(
                                                                        SettingsSync.decode(dokument.text ?? "")?.value("spiel.stand"))))
        #expect(zusammen.anderswoFortgesetzt)
        #expect(zusammen.stand.geraet == .mac)
        var durchlauf = PlingyDurchlauf(saat: 2026)
        durchlauf.starten()
        durchlauf.alsAnderswoFortgesetztUebernehmen(zusammen.stand)
        #expect(durchlauf.zustand == .pausiert, "Das iPhone spielt den fortgesetzten Stand nicht weiter")
        #expect(durchlauf.spiel == nil)
    }

    /// Review P1: eine Sternstufe 0 oder −1 im Kontodokument ließ `PlingySterne.summe` mit `1...0` abstürzen, auf
    /// jedem Gerät und bei jedem Start. Jetzt kostet eine Nullstufe nichts, und eine negative verwirft den Stand.
    @Test func eineSternstufeNullOderNegativStuerztNichtAb() {
        #expect(PlingySterne.summe([.startLeben: 0, .perkNeuwurf: -1]) == 0)
        #expect(PlingySterne.summe([.startLeben: Int.max]) == PlingySterne.summe([.startLeben: PlingySterne.Vorteil.startLeben.hoechsteStufe]))
        var null = stand(.iPhone, 2_000)
        null.sterneStufen = [.startLeben: 0]
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(null))?.sterneStufen[.startLeben] ?? 0 == 0)
        var negativ = stand(.iPhone, 2_000)
        negativ.sterneStufen = [.startLeben: -1]
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(negativ)) == nil, "negativ wird verworfen")
        var riesig = stand(.iPhone, 2_000)
        riesig.sterneStufen = [.startLeben: Int.max]
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(riesig)) == nil, "über der höchsten Stufe verworfen")
    }

    @Test func einManipulierterStandKommtNichtAn() async {
        var lokal: PlingySpielstand? = stand(.mac, 1_000)
        var falsch = stand(.iPhone, 9_000, zustand: .laeuft)
        falsch.punkte = PlingySpielstand.punkteGrenze + 1
        #expect(SettingsSync.spielStandAus(SettingsSync.spielStandWert(falsch)) == nil,
                "Ein unplausibler Stand wird an der Sync-Grenze verworfen")

        var remote = SyncedDocument()
        remote.entries["spiel.stand"] = SyncedEntry(t: 10, v: SettingsSync.spielStandWert(falsch))
        let dokument = MutatingRemote()
        dokument.text = String(decoding: try! JSONEncoder().encode(remote), as: UTF8.self)
        let sync = SettingsSync(host: host(device: "MAC", stand: { lokal }, uebernehmen: { lokal = $0 }),
                                load: { dokument.text },
                                save: { text in dokument.text = text; return true })
        await sync.start()
        await sync.pollNow()
        sync.stop()
        #expect(lokal?.geraet == .mac, "Der manipulierte Stand verdrängt den lokalen nicht")
    }

    /// #68: pruning, trimming and encoding run off the main thread, from a detached task, and keep the budget.
    @Test func dasSpeicherdokumentEntstehtAbseitsDesHauptthreads() async {
        var groß = SyncedDocument()
        let jetzt = Int64(Date().timeIntervalSince1970 * 1000)
        for i in 0 ..< 400 {
            groß.set("statusSeen.!raum\(i):" + String(repeating: "x", count: 200), .int(jetzt), at: jetzt - Int64(i))
        }
        groß.set("filterOrder", .list([.string("Alle")]), at: jetzt)
        // Compiles only while `gespeichert` is nonisolated: the detached task is off the main actor.
        let dokument = groß
        let (kopie, daten) = await Task.detached { SettingsSync.gespeichert(dokument) }.value
        #expect((daten?.count ?? .max) <= Geraetesync.maxBytes)
        #expect(kopie.entries["filterOrder"] != nil)
        #expect(kopie.entries.count < groß.entries.count)
    }
}
