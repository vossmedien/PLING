import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

private final class StubHandle: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

/// A chat that holds nothing: only the cursor and the paging count are of interest.
private final class StubTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var seiten = 0
    var paginateAufrufe: Int { lock.withLock { seiten } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { StubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool {
        lock.withLock { seiten += 1 }
        return true
    }
    override func markAsRead(receiptType: ReceiptType) async throws {}
}

private final class StubRoom: Room, @unchecked Sendable {
    let timeline = StubTimeline()
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { StubHandle() }
}

private func nachricht(_ id: String, at sekunden: TimeInterval) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: id, senderID: "@anna:hs", senderName: "Anna", body: "Text", kind: .text,
                         timestamp: Date(timeIntervalSince1970: sekunden), isOwn: false))
}

@MainActor
@Suite(.timeLimit(.minutes(2))) struct Korrektur5Tests {
    /// Leaving the chat bumps the build generation, so a caller that asks later would wait for a build that will
    /// never come. Its continuation must not park: nothing resumes it, and the task would hold the chat for good.
    @Test func eineWartestelleNachDemAbbruchLaeuftDurchUndGibtDasModellFrei() async {
        let (fertig, probe) = await spaeteWartestelle()

        #expect(fertig)
        guard fertig else { return } // a parked task still holds the chat; the probe would only wait out the boundary
        // Own function, own frame: only after it returns can a weak probe prove the chat is free. The task that held
        // it is released on its own schedule, so the probe is polled; a chat that stays held fails at the boundary.
        #expect(await Warten.bis { probe() == nil })
    }

    /// The host pattern: a task awaits the chat and keeps holding it until the call returns.
    private func spaeteWartestelle() async -> (Bool, () -> ConversationModel?) {
        let chat = ConversationModel(room: StubRoom(), client: nil, ownUserID: "@ich:hs", summary: nil)
        let probe = { [weak chat] in chat }
        chat.abbrechen()

        // Wait for the continuation itself, as an event: a parked one never resumes and the wait ends at the hang
        // boundary instead (awaiting the task's value would outlive even the suite's time limit).
        let (durch, melden) = AsyncStream.makeStream(of: Void.self)
        let warten = Task {
            await chat.warteAufAufbau()
            melden.yield()
        }
        let fertig = await Warten.ereignis(in: durch) != nil
        _ = warten
        return (fertig, probe)
    }

    /// The reading position follows what the view draws. `bild` runs one publication ahead of `rows`; a probe that
    /// read it saw a new first message before its height existed and jumped a page.
    @Test func dieErsteNachrichtKommtAusDemAngezeigtenStand() {
        let zeilen: [TimelineRow] = [.day(Date(timeIntervalSince1970: 0)), nachricht("a", at: 1), nachricht("b", at: 2)]
        let chat = ConversationModel(room: StubRoom(), client: nil, ownUserID: "@ich:hs", summary: nil, startZeilen: zeilen)

        #expect(chat.rows.count == 3)
        #expect(chat.ersteNachrichtID == "a")
    }

    /// The remembered window spares the first paint and counts as what the reader sees: a chat that opens with
    /// forty rows does not fetch another page on top of them.
    @Test func mitGemerktemFensterLaedtDerChatNichtNach() async {
        let room = StubRoom()
        let fenster = (0 ..< 40).map { nachricht("m\($0)", at: TimeInterval($0)) }
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, startZeilen: fenster)

        await chat.open()

        #expect(chat.rows.count == 40)
        #expect(chat.loadedRows.isEmpty) // the window is display, not loaded timeline
        #expect(room.timeline.paginateAufrufe == 0)
    }

    /// The other side of the same decision: without a window the chat fetches the first page as before.
    @Test func ohneFensterLaedtDerChatEineSeiteNach() async {
        let room = StubRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil)

        await chat.open()

        #expect(room.timeline.paginateAufrufe == 1)
    }

    /// The next open places its own marker; a remembered one would sit above rows that no longer carry it.
    @Test func dasFensterTraegtDenTrennerNichtMit() {
        let rows: [TimelineRow] = [.day(Date(timeIntervalSince1970: 0)), nachricht("a", at: 1), .readMarker, nachricht("b", at: 2)]
        #expect(ChatFenster.rest(rows).map(\.id) == ["day-0", "a", "b"])
    }

    /// Both windows of a chat go through the same filter. The view draws `zeilen`, so the marker has to leave
    /// there as well, not only in `rows`.
    @Test func auchDasGezeichneteFensterTraegtDenTrennerNicht() throws {
        let suite = Testsuite.name("korrektur5")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-korrektur5-\(UUID().uuidString)")
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        defer { try? FileManager.default.removeItem(at: directory) }

        let zeilen: [TimelineRow] = [.day(Date(timeIntervalSince1970: 0)), nachricht("a", at: 1), .readMarker,
                                     nachricht("b", at: 2)]
        let chat = ConversationModel(room: StubRoom(), client: nil, ownUserID: "@ich:hs", summary: nil,
                                     startZeilen: zeilen, startChatZeilen: Zeilenaufbau.zeilen(fuer: zeilen))
        #expect(chat.zeilen.contains { if case .readMarker = $0.row { true } else { false } })

        inbox.merkeFenster(chat)

        let gemerkt = inbox.chatFenster["!erfunden:hs"] ?? []
        let gezeichnet = inbox.chatZeilenFenster["!erfunden:hs"] ?? []
        #expect(gemerkt.map(\.id) == ["day-0", "a", "b"])
        #expect(gezeichnet.map(\.id) == ["day-0", "a", "b"])
    }

    @Test func dasFensterBleibtAufDieNeuestenBegrenzt() {
        let rows = (0 ..< 100).map { nachricht("m\($0)", at: TimeInterval($0)) }
        let fenster = ChatFenster.rest(rows)
        #expect(fenster.count == ChatFenster.grenze)
        #expect(fenster.first?.id == "m40")
        #expect(fenster.last?.id == "m99")
    }
}
