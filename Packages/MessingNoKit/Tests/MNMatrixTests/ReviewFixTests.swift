import Foundation
import MatrixRustSDK
import MNCore
import Testing
import MNTestSupport
@testable import MNMatrix

private func message(_ id: String, own: Bool = false, at seconds: TimeInterval = 0) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: id, senderID: own ? "@ich:hs" : "@anna:hs", senderName: own ? "Ich" : "Anna",
                         body: "Text", kind: .text, timestamp: Date(timeIntervalSince1970: seconds), isOwn: own))
}

@Suite struct ReadMarkerTests {
    let day = TimelineRow.day(Date(timeIntervalSince1970: 0))

    @Test func noUnreadMeansNoAnchorAndAChatOpeningAtItsEnd() {
        let rows = [day, message("a"), message("b")]
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 0) == nil)
        #expect(ReadMarker.place(in: rows, before: nil) == rows)
    }

    @Test func countsOnlyIncomingMessagesBackwards() {
        let rows = [message("a"), message("b"), message("ich", own: true), message("c")]
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 1) == "c")
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 2) == "b")
    }

    @Test func waitsWhileTooFewMessagesAreLoaded() {
        #expect(ReadMarker.firstUnreadID(in: [message("a")], unread: 3) == nil)
    }

    @Test func staysAheadOfTheDayDividerOfItsMessage() {
        let placed = ReadMarker.place(in: [message("a"), day, message("b")], before: "b")
        #expect(placed.map(\.id) == ["a", "read-marker", day.id, "b"])
    }

    @Test func anAnchorThatLeftTheTimelinePlacesNothing() {
        let rows = [message("a")]
        #expect(ReadMarker.place(in: rows, before: "weg") == rows)
    }

    private func own(_ id: String, readBy: [Lesequittung] = []) -> TimelineRow {
        .message(ChatMessage(id: id, eventID: id, senderID: "@ich:hs", senderName: "Ich", body: "Text", kind: .text,
                             timestamp: Date(timeIntervalSince1970: 0), isOwn: true, readBy: readBy))
    }

    @Test func theServerSaysHowManyOnceTheSDKSaysAny() {
        var room = RoomSummary(id: "!r", name: "r", network: .whatsapp, preview: "", unread: 2)
        room.unreadOnServer = 40
        #expect(ReadMarker.unreadAtOpen(room) == 40)
        room.isImported = true
        #expect(ReadMarker.unreadAtOpen(room) == 2)
        room.isImported = false
        room.unread = 0
        #expect(ReadMarker.unreadAtOpen(room) == 0)
    }

    @Test func aReceiptCoversEverythingAboveIt() {
        var rows = [own("a"), own("b"), message("c"),
                    own("d", readBy: [Lesequittung(userID: "@anna:x", timestamp: nil)]), own("e")]
        ReadSpread.apply(to: &rows)
        let read = rows.map { row -> [String] in if case .message(let m) = row { m.readBy.map(\.userID) } else { [] } }
        #expect(read == [["@anna:x"], ["@anna:x"], [], ["@anna:x"], []])
    }

    @Test func twoReadersAddUpAboveTheLaterOne() {
        var rows = [own("a", readBy: [Lesequittung(userID: "@bob:x", timestamp: nil)]),
                    own("b", readBy: [Lesequittung(userID: "@anna:x", timestamp: nil)])]
        ReadSpread.apply(to: &rows)
        guard case .message(let first) = rows[0] else { fatalError() }
        #expect(first.readBy.map(\.userID) == ["@anna:x", "@bob:x"])
    }
}

@Suite struct ReadReceiptRuleTests {
    @Test func matrixRoomsStayPrivate() {
        #expect(ReadReceiptRule.type(for: .matrix) == .readPrivate)
    }

    @Test(arguments: [Network.whatsapp, .signal, .telegram, .slack, .instagram, .messenger])
    func bridgedRoomsKeepTheReceiptTheBridgeForwards(network: Network) {
        #expect(ReadReceiptRule.type(for: network) == .read)
    }

    @Test func aRoomOfUnknownOriginStaysPrivate() {
        #expect(ReadReceiptRule.type(for: nil) == .readPrivate)
    }
}

@Suite struct ConversationSelectionTests {
    @Test func theSameLiveChatStaysOpen() {
        #expect(InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil), forRoom: "r", focusEventID: nil))
    }

    @Test func toTheNewestMessagesLeavesASearchHit() {
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: "$hit"), forRoom: "r", focusEventID: nil))
    }

    @Test func aSearchHitOpensEvenInTheChatAlreadyOpen() {
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil), forRoom: "r", focusEventID: "$hit"))
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: "$a"), forRoom: "r", focusEventID: "$b"))
    }

    @Test func anotherRoomOrNoConversationOpens() {
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil), forRoom: "s", focusEventID: nil))
        #expect(!InboxModel.keepsOpenConversation(nil, forRoom: "r", focusEventID: nil))
        // A silent warm-up/assistant timeline is never kept for a normal open (no receipt would ever follow).
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil, silentOpen: true),
                                                 forRoom: "r", focusEventID: nil, silentOpen: false))
        #expect(!InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil, silentOpen: false),
                                                 forRoom: "r", focusEventID: nil, silentOpen: true))
        #expect(InboxModel.keepsOpenConversation((roomID: "r", focusEventID: nil, silentOpen: true),
                                                 forRoom: "r", focusEventID: nil, silentOpen: true))
    }
}

@Suite struct ImportBurstTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func manyChatsActiveRightNowAreNoImport() {
        let timestamps = Array(repeating: now.addingTimeInterval(-30), count: 6)
        #expect(InboxModel.importBurstMinute(of: timestamps, now: now) == nil)
    }

    @Test func anOldMinuteWithManyChatsIsAnImport() {
        let old = now.addingTimeInterval(-7200)
        let expected = Int(old.timeIntervalSince1970 / 60)
        #expect(InboxModel.importBurstMinute(of: Array(repeating: old, count: 20), now: now) == expected)
    }

    @Test func unreadChatsFromTheSameMinuteKeepTheirBadgeLaterOn() {
        let old = now.addingTimeInterval(-7200)
        #expect(InboxModel.importBurstMinute(of: Array(repeating: old, count: 19), now: now) == nil)
    }
}

@Suite struct SyncRestartTests {
    @Test func delayDoublesUpToAMinute() {
        #expect((0...7).map(InboxModel.syncRestartDelay) == [2, 4, 8, 16, 32, 60, 60, 60])
    }
}

@Suite struct NotificationRoomTests {
    @Test func aNamedRoomIsAGroup() {
        #expect(NotificationRoom.groupName(roomName: "Projektteam", topic: nil, sender: "Anna") == "Projektteam")
    }

    @Test func aRoomNamedAfterTheSenderIsDirect() {
        #expect(NotificationRoom.groupName(roomName: "anna", topic: nil, sender: "Anna") == nil)
    }

    @Test func aBridgedDirectChatIsMarkedInTheTopic() {
        #expect(NotificationRoom.groupName(roomName: "Anna Beispiel", topic: "WhatsApp private chat", sender: "A.") == nil)
    }

    @Test func aRoomWithoutNameIsDirect() {
        #expect(NotificationRoom.groupName(roomName: nil, topic: nil, sender: "Anna") == nil)
        #expect(NotificationRoom.groupName(roomName: "  ", topic: nil, sender: "Anna") == nil)
    }
}

@Suite struct AttachmentNameTests {
    let directory = URL(fileURLWithPath: "/tmp/mn-test")

    @Test func aSenderCannotLeaveTheTemporaryDirectory() {
        for name in ["../../Library/LaunchAgents/x.plist", "/etc/x.plist", "a:b/x.plist"] {
            let url = ConversationModel.temporaryURL(forAttachmentNamed: name, in: directory)
            #expect(url.deletingLastPathComponent().path == directory.path)
            #expect(url.lastPathComponent.hasSuffix("x.plist"))
        }
    }

    #if os(macOS)
    @Test func anAttachmentCountsAsADownloadForGatekeeper() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-quarantine-\(UUID().uuidString)")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        ConversationModel.markAsDownload(url)
        #expect(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }
    #endif

    @Test func aNameWithoutContentStillGivesAFile() {
        let url = ConversationModel.temporaryURL(forAttachmentNamed: "//", in: directory)
        #expect(url.deletingLastPathComponent().path == directory.path)
    }
}

/// Everything runs against a memory keychain, private defaults and a private directory:
/// no test may reach the keychain, the notification center or the donations of the user.
@MainActor @Suite struct SignOutTests {
    let suite = Testsuite.name("messingno.tests")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-signout-\(UUID().uuidString)")
    let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                accessToken: "erfunden", refreshToken: nil)

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    private func cleanup(_ calls: Calls) -> SignOutCleanup {
        SignOutCleanup(removeDonations: { calls.add("donations") },
                       removeNotifications: { calls.add("notifications") },
                       removeTemporaryMedia: { calls.add("media") })
    }

    @Test func removesEverythingTheAccountLeftOnTheDevice() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let keychain = MemoryExtensionKeychain()
        let shared = SharedExtensionSession(keychain: keychain)
        shared.save(homeserver: "https://hs.invalid", accessToken: "erfunden")
        shared.saveNotification(roomID: "!r", eventID: "$r1", title: "Anna", body: "Erfundener Klartext")
        shared.saveNotificationSources(["!r": "WhatsApp · Direkt"])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = MemorySessionStore(session)
        let calls = Calls()
        let inbox = InboxModel(store: store, dataDirectory: directory, defaults: defaults,
                               extensionSession: shared, signOutCleanup: cleanup(calls)).mitEigenenCaches()
        let bookmarked = ChatMessage(id: "$a", eventID: "$a", senderID: "@anna:hs", senderName: "Anna", body: "Erfunden",
                                     kind: .text, timestamp: Date(), isOwn: false)
        inbox.toggleBookmark(bookmarked, roomID: "!r", roomName: "Anna")
        inbox.saveDraft("Entwurf", for: "!r")
        inbox.preferences.schedule(ScheduledMessage(roomID: "!r", text: "Geplant", sendAt: Date()))
        #expect(!inbox.bookmarks.isEmpty)

        await inbox.logout()

        #expect(keychain.isEmpty)
        #expect(shared.notification(roomID: "!r", eventID: "$r1") == nil)
        #expect(store.load() == nil)
        #expect(calls.all == ["donations", "notifications", "media"])
        #expect(inbox.bookmarks.isEmpty)
        #expect(inbox.preferences.scheduled.isEmpty)
        #expect(inbox.state == .signedOut)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("messingno") {
            #expect(!"\(value)".contains("Erfunden") && !"\(value)".contains("Entwurf"), "\(key)")
        }
        let reopened = InboxModel(store: store, dataDirectory: directory, defaults: defaults,
                                  extensionSession: shared, signOutCleanup: cleanup(calls)).mitEigenenCaches()
        #expect(reopened.bookmarks.isEmpty)
        #expect(reopened.draft(for: "!r").isEmpty)
    }

    private func inbox(signedIn: Bool, _ defaults: UserDefaults) -> InboxModel {
        InboxModel(store: MemorySessionStore(signedIn ? session : nil), dataDirectory: directory, defaults: defaults,
                   extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: cleanup(Calls())).mitEigenenCaches()
    }

    private let due = ScheduledMessage(roomID: "!unbekannt", text: "Erfunden", sendAt: Date(timeIntervalSinceNow: -60))

    @Test func aDueMessageThatCannotGoOutStaysScheduled() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(signedIn: true, defaults)
        inbox.preferences.schedule(due)

        await inbox.sendDueScheduled()

        #expect(inbox.preferences.scheduled == [due])
    }

    @Test func nothingLeavesWithoutAConnection() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(signedIn: true, defaults)
        inbox.preferences.schedule(due)
        #expect(inbox.state != .ready)

        await inbox.tick()

        #expect(inbox.preferences.scheduled == [due])
    }

    @Test func aSignOutDuringTheSendKeepsTheMessageGone() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(signedIn: false, defaults)
        inbox.preferences.schedule(due)

        await inbox.sendDueScheduled()

        #expect(inbox.preferences.scheduled.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aServerThatNeverAnswersDoesNotHoldUpTheSignOut() async {
        // The work ends only when the test opens its gate, after `finishing` returned; no five-second sleep stands in
        // for "never" (a loaded run let that sleep end before the 50 ms limit fired). Waiting for the work would hang
        // here until the time limit.
        let marke = FertigMarke()
        let (tor, oeffnen) = AsyncStream<Void>.makeStream()
        await InboxModel.finishing(within: .milliseconds(50)) {
            for await _ in tor {}
            marke.setzen()
        }
        #expect(!marke.gesetzt, "die Abmeldung wartete auf die nie endende Arbeit")
        oeffnen.finish()
    }

    @Test func onlyTheMediaThisAppGeneratedIsRemoved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString
        let own = ["mn-\(id)-brief.pdf", "mn-frame-\(id).mp4", "mn-speech-\(id).m4a",
                   "mn-share-\(id)-bericht.pdf", "messingno-\(id).m4a",
                   "foto-\(id).jpg", "video-\(id).mov", "kamera-\(id).jpg"]
        let foreign = ["mn-notizen.txt", "foto-urlaub.jpg", "video-\(id.prefix(8)).mov", "messingno-glitchlab"]
        for name in own + foreign { try Data().write(to: directory.appendingPathComponent(name)) }
        let sdkOrdner = directory.appendingPathComponent("mn-medien", isDirectory: true)
        try FileManager.default.createDirectory(at: sdkOrdner, withIntermediateDirectories: true)
        try Data("klartext".utf8).write(to: sdkOrdner.appendingPathComponent("temp.bin"))

        SignOutCleanup.removeMedia(in: directory)

        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == foreign.sorted())
        #expect(!FileManager.default.fileExists(atPath: sdkOrdner.path))
    }

    @Test func aLegacyShareFolderIsRemoved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ordner = directory.appendingPathComponent("mn-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let datei = ordner.appendingPathComponent("bericht.pdf")
        try Data("erfunden".utf8).write(to: datei)

        SignOutCleanup.removeMedia(in: directory)

        #expect(!FileManager.default.fileExists(atPath: datei.path))
        #expect(!FileManager.default.fileExists(atPath: ordner.path))
    }

    /// An edited copy of a picture is decrypted content like every other temporary file: it must not outlive a
    /// sign-out or a restart after a crash (#41).
    @Test func anEditedPictureCopyIsRemoved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ordner = directory.appendingPathComponent(BildExport.ordnerpraefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let datei = ordner.appendingPathComponent("Foto bearbeitet.jpg")
        try Data("erfunden".utf8).write(to: datei)
        let fremd = directory.appendingPathComponent(BildExport.ordnerpraefix + "notizen", isDirectory: true)
        try FileManager.default.createDirectory(at: fremd, withIntermediateDirectories: true)

        SignOutCleanup.removeMedia(in: directory)

        #expect(!FileManager.default.fileExists(atPath: ordner.path))
        #expect(FileManager.default.fileExists(atPath: fremd.path))
    }

    @Test func aFailedFetchNamesOnlyWhatItCanTellApart() {
        #expect(ConversationModel.medienFehler(fuer: URLError(.cannotConnectToHost)) == .netz)
        #expect(ConversationModel.medienFehler(fuer: ClientError.MatrixApi(kind: .connectionTimeout, code: "M_UNKNOWN",
                                                                          msg: "erfunden", details: nil)) == .netz)
        #expect(ConversationModel.medienFehler(fuer: NSError(domain: NSCocoaErrorDomain,
                                                             code: NSFileWriteUnknownError)) == .schreiben)
        #expect(ConversationModel.medienFehler(fuer: NSError(domain: "erfunden", code: 7)) == .unbekannt)
        #expect(ConversationModel.medienFehler(fuer: MedienFehler.zuGross) == .zuGross)
    }
}

@MainActor @Suite struct InboxFeedbackTests {
    private let suite = Testsuite.name("messingno.tests")
    private let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                        accessToken: "erfunden", refreshToken: nil)

    private func inbox(_ defaults: UserDefaults) -> InboxModel {
        InboxModel(store: MemorySessionStore(session),
                   dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-feedback-\(UUID().uuidString)"),
                   defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    @Test func aFavouriteArchiveOrMuteThatCannotBeDoneSaysSo() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)

        await inbox.setFavourite("!unbekannt", true)
        #expect(inbox.errorMessage == "Chat konnte nicht angeheftet werden.")
        await inbox.setArchived("!unbekannt", true)
        #expect(inbox.errorMessage == "Chat konnte nicht archiviert werden.")
        await inbox.setMuted("!unbekannt", true)
        #expect(inbox.errorMessage == "Chat konnte nicht stummgeschaltet werden.")
    }

    @Test func aRejectedLoginAsksForANewSignInUntilSignedOut() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)

        inbox.sessionRejected()

        #expect(inbox.needsSignIn)
        #expect(inbox.state == .offline("Deine Anmeldung ist abgelaufen. Melde dich neu an."))

        await inbox.logout()

        #expect(!inbox.needsSignIn)
        #expect(inbox.state == .signedOut)
    }

    @Test func theTokenEndingWithTheSignOutIsNoRejection() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        await inbox.logout()

        inbox.sessionRejected()

        #expect(!inbox.needsSignIn)
    }
}

@Suite struct NewMessagesSeparatorTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.locale = Locale(identifier: "de_DE")
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func sameDayNamesTheClockTime() {
        let now = date(11, 1, 16, 0)
        #expect(NewMessagesSeparator.label(since: date(11, 1, 14, 32), now: now, calendar: calendar) == "Neu seit 14:32")
    }

    @Test func yesterdayHasItsOwnWording() {
        let now = date(11, 1, 9, 0)
        #expect(NewMessagesSeparator.label(since: date(10, 31, 22, 5), now: now, calendar: calendar) == "Neu seit gestern")
    }

    @Test func olderDaysCarryTheirDate() {
        let now = date(11, 1, 16, 0)
        #expect(NewMessagesSeparator.label(since: date(10, 24, 8, 0), now: now, calendar: calendar) == "Neu seit 24. 10.")
        #expect(NewMessagesSeparator.label(since: calendar.date(from: DateComponents(year: 2025, month: 12, day: 24))!,
                                           now: now, calendar: calendar) == "Neu seit 24. 12. 2025")
    }

    @Test func withoutAReadMessageTheMarkerStillSpeaks() {
        #expect(NewMessagesSeparator.label(since: nil) == "Neue Nachrichten")
    }

    @Test func theMarkerNamesTheNewestMessageAboveIt() {
        let rows: [TimelineRow] = [
            .message(ChatMessage(id: "a", eventID: "a", senderID: "@anna:hs", senderName: "Anna", body: "Text", kind: .text,
                                 timestamp: date(11, 1, 14, 32), isOwn: false)),
            .readMarker,
            .message(ChatMessage(id: "b", eventID: "b", senderID: "@anna:hs", senderName: "Anna", body: "Text", kind: .text,
                                 timestamp: date(11, 1, 15, 0), isOwn: false)),
        ]
        let index = rows.firstIndex(where: { $0.id == "read-marker" })!
        #expect(ReadMarker.lastRead(in: rows, before: index) == date(11, 1, 14, 32))
        #expect(ReadMarker.lastRead(in: rows, before: 0) == nil)
    }
}

/// Set by the never-ending work if it ever reached its end, readable after the limit returned.
private final class FertigMarke: @unchecked Sendable {
    private let lock = NSLock()
    private var wert = false

    func setzen() { lock.withLock { wert = true } }
    var gesetzt: Bool { lock.withLock { wert } }
}
