import Foundation
import Testing
import MNCore
import MNTestSupport
@testable import MNMatrix

/// The six review findings each get a check here; every rule lives in one place so the row, menu bar and Dock
/// cannot drift apart again.
@Suite(.timeLimit(.minutes(2))) @MainActor struct ReviewFixes2Tests {
    private let suite = Testsuite.name("messingno.review2")

    private func inbox(_ rooms: [RoomSummary]) -> InboxModel {
        let defaults = Testsuite.defaults(name: suite)
        let inbox = InboxModel(store: MemorySessionStore(nil),
                               dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-review2-\(UUID().uuidString)"),
                               defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
        inbox.showLabRooms(rooms)
        return inbox
    }

    @Test func mentionsOnlyAndMutedKeepTheirMessageCountWithoutAServerCount() {
        // A mentions-only room has unread messages but notification_count 0. The server count is only the shared
        // source for an all-messages room.
        #expect(RoomUnread.effectiveUnread(messages: 3, notifications: 0, mentions: 0, markedUnread: false,
                                           muted: false, mode: .mentions) == 3)
        #expect(RoomUnread.effectiveUnread(messages: 3, notifications: 0, mentions: 0, markedUnread: false,
                                           muted: false, mode: .mute) == 3)
        #expect(RoomUnread.effectiveUnread(messages: 3, notifications: 0, mentions: 0, markedUnread: false,
                                           muted: false, mode: .all) == 0)
        var room = RoomSummary(id: "!mentions", name: "Nur Erwähnungen", network: .telegram, preview: "", unread: 3)
        room.unreadMode = .mentions
        #expect(room.hasUnread)

        // The two-client case: a receipt from the other device clears the row although the server count stays 0.
        var read = room
        read.unread = 0
        #expect(RoomUnread.becameRead(previous: [room.id: room], next: [read]) == [room.id])
    }

    @Test func theRoomListLoadAppliesThePolicyMode() {
        var policy = NotificationPolicy()
        policy.set(.group, in: .telegram, on: false) // mentions-only rule (underride)
        var room = RoomSummary(id: "!t", name: "Gruppe", network: .telegram, preview: "")
        room.isGroup = true
        room.unreadMessages = 2
        room.unreadOnServer = 0
        InboxModel.applyUnreadMode(to: &room, policy: policy)
        #expect(room.unreadMode == .mentions)
        #expect(room.unread == 2)

        var lautlos = NotificationPolicy()
        lautlos.set(.telegram, on: false) // override rule
        InboxModel.applyUnreadMode(to: &room, policy: lautlos)
        #expect(room.unreadMode == .mute)
    }

    @Test func menuBarAndDockAgreeOnTheBadgeRule() {
        // A row carrying only a mention must not raise one number and leave the other at zero.
        var mention = RoomSummary(id: "!m", name: "Erwähnung", network: .telegram, preview: "")
        mention.mentions = 2
        let box = inbox([mention])
        #expect(box.totalUnread == box.badgeCount)
        #expect(box.totalUnread == 0)
    }

    @Test func videoStillHasASizeCeiling() {
        #expect(VideoBild.maxVorschauBytes == 25 * 1024 * 1024)
        #expect(VideoBild.standbildErlaubt(mediaSize: 20 * 1024 * 1024))
        #expect(!VideoBild.standbildErlaubt(mediaSize: 30 * 1024 * 1024))
        // The list only marks the row; the film is fetched by the visible row, not by the room-list refresh.
        let preview = InboxModel.StatusPreview(image: nil, isVideo: true, duration: 4, unseen: 1, total: 1)
        #expect(preview.needsVideoFrame)
        // A failed attempt (too large, timeline unavailable) is not repeated for the same feed version.
        let version = Date(timeIntervalSince1970: 1_000)
        #expect(!StatusStoryState.sollStandbildLaden(needsFrame: true, version: version, failedVersion: version))
        #expect(StatusStoryState.sollStandbildLaden(needsFrame: true, version: version.addingTimeInterval(1),
                                                    failedVersion: version))
        #expect(!StatusStoryState.sollStandbildLaden(needsFrame: false, version: version, failedVersion: nil))
    }

    @Test func seenStoriesAreBoundedPerRoomAndInTotal() {
        let known = Dictionary(uniqueKeysWithValues: (0..<5).map { room in
            ("!status-\(room)", (0..<80).map { "event-\(room)-\($0)" })
        })
        let seen = Set(known.values.flatMap { $0 })
        let values = StatusStoryState.begrenzteSeen(bekannte: known, seen: seen)
        #expect(values.values.allSatisfy { $0.count <= StatusStoryState.maxSeenPerRoom })
        #expect(values.values.reduce(0) { $0 + $1.count } <= StatusStoryState.maxSeenTotal)
        #expect(StatusStoryState.aktuelleSeen(seen, bekannte: ["!status-0": ["neu"]]).isEmpty)
        // A room whose timeline did not open this round keeps its seen ids; only a known feed is pruned.
        #expect(StatusStoryState.aktuelleSeen(["alt", "neu"], bekannte: ["!status-0": ["neu"]],
                                              behalte: ["alt"]) == ["alt", "neu"])

        // A budget cut drops status entries before a bookmark or a scheduled message would go.
        var document = SyncedDocument()
        for index in 0..<40 { document.entries["reading.!room-\(index)"] = SyncedEntry(t: Int64(index), v: .map(["kind": .string("read")])) }
        document.entries["statusSeen.!status"] = SyncedEntry(t: 100, v: .list([.string("event")]))
        document.trim(toBytes: 1)
        #expect(document.entries["statusSeen.!status"] == nil)
    }

    @Test func roomDisplayNameIsCleanedAtOnePlace() {
        var room = RoomSummary(id: "!fremd", name: "Zeile\nmit\u{7}Steuerung\u{202E}", network: .whatsapp, preview: "")
        #expect(room.displayName == "Zeile mitSteuerung")
        room.name = String(repeating: "a", count: 300)
        #expect(room.displayName.count == 200)
    }

    @Test func theDecryptedVideoIsRemovedAfterSuccessFailureAndCancellation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-video-\(UUID().uuidString)")
        func anlegen() throws { try Data("film".utf8).write(to: url) }

        try anlegen()
        let erfolg = await VideoBild.entferneNachGebrauch(url) { "standbild" }
        #expect(erfolg == "standbild")
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try anlegen()
        let leer: String? = await VideoBild.entferneNachGebrauch(url) { nil }
        #expect(leer == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try anlegen()
        struct Fehler: Error {}
        var geworfen = false
        do {
            let _: String = try await VideoBild.entferneNachGebrauch(url) { throw Fehler() }
        } catch {
            geworfen = true
        }
        #expect(geworfen)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try anlegen()
        // Work that runs until it is stopped: the test cancels it once it has really started.
        let (gestartet, melden) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            await VideoBild.entferneNachGebrauch(url) {
                melden.yield()
                return await Warten.bisAbbruch()
            }
        }
        #expect(await Warten.ereignis(in: gestartet) != nil)
        task.cancel()
        #expect(await task.value, "Die Arbeit endete nicht durch den Abbruch")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func anUnreadChatIsNotReadBeforeTheEndIsVisible() {
        // Opening sends nothing by itself: leaving an only-started chat keeps it unread and its menu offers
        // "Als gelesen markieren".
        var room = RoomSummary(id: "!angelesen", name: "Angelesen", network: .telegram, preview: "")
        room.isGroup = true
        room.unread = 2
        room.unreadOnServer = 2
        #expect(room.isNew)
        #expect(ChatActionCapability.showsMarkRead(hasUnread: room.hasUnread, inNew: room.isNew))
    }

    @Test func openingAnUnreadChatDoesNotMarkItRead() {
        var room = RoomSummary(id: "!offen", name: "Offen", network: .telegram, preview: "")
        room.isGroup = true
        room.unread = 2
        room.unreadOnServer = 2
        let box = inbox([room])
        box.labReadWithoutSession = true
        box.selectRoom(id: room.id)
        #expect(box.rooms.first?.hasUnread == true)
        let order = InboxRowOrder()
        let buckets = order.arranged(box.visibleRooms, id: \.id, held: false, context: "alle",
                                     bucket: { $0.isNew ? 0 : 1 })
        #expect(buckets.first(where: { $0.row.id == room.id })?.bucket == 0)

        // The end became visible, the receipt was confirmed: only now does the row leave "Neu".
        box.markRoomReadLocally(room.id)
        #expect(box.rooms.first?.hasUnread == false)
        let nachher = order.arranged(box.visibleRooms, id: \.id, held: false, context: "alle",
                                     bucket: { $0.isNew ? 0 : 1 })
        #expect(nachher.first(where: { $0.row.id == room.id })?.bucket == 1)
    }

    @Test func oneReceiptDecisionServesSingleAndBatchReads() {
        #expect(ReadReceiptDecision.accepted(sdk: false, fallback: true))
        #expect(ReadReceiptDecision.accepted(sdk: true, fallback: false))
        #expect(!ReadReceiptDecision.accepted(sdk: false, fallback: false))
    }
}
