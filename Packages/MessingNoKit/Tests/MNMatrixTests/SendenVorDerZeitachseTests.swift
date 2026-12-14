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

private final class StubSendHandle: SendHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
}

/// A timeline that only counts what it was asked to send.
private final class StubTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var zahl = 0
    var gesendet: Int { lock.withLock { zahl } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { StubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    override func markAsRead(receiptType: ReceiptType) async throws {}
    override func send(msg: RoomMessageEventContentWithoutRelation) async throws -> SendHandle {
        lock.withLock { zahl += 1 }
        return StubSendHandle()
    }
}

private struct KeineZeitachse: Error {}

/// A room whose chat timeline arrives only when the test lets it through, like the store read of a long chat, or
/// never. Its own timeline (`timeline()`), the one a reply to a closed chat goes through, is a second instance.
private final class StubRoom: Room, @unchecked Sendable {
    let eigene = StubTimeline()
    let raumweite = StubTimeline()
    private let scheitert: Bool
    private let lock = NSLock()
    private var gefragt = false
    private let tor = AsyncStream<Void>.makeStream()
    /// `open()` has asked for the chat's timeline and is waiting for it.
    var angefragt: Bool { lock.withLock { gefragt } }

    init(scheitert: Bool = false) {
        self.scheitert = scheitert
        super.init(noHandle: .init())
    }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    func freigeben() { tor.continuation.finish() }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline {
        if scheitert { throw KeineZeitachse() }
        lock.withLock { gefragt = true }
        for await _ in tor.stream {}
        return eigene
    }
    override func timeline() async throws -> Timeline {
        if scheitert { throw KeineZeitachse() }
        return raumweite
    }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { StubHandle() }
    override func typingNotice(isTyping: Bool) async throws {}
}

/// 13.11.2026, lab „senden-nach-wechsel“: the composer takes text the moment a chat shows, the chat's timeline
/// arrives a moment later. A message sent in between was dropped after the field had been emptied.
@MainActor
@Suite struct SendenVorDerZeitachseTests {
    private func chat(_ room: StubRoom) -> ConversationModel {
        ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil)
    }

    @Test func aMessageSentBeforeTheChatTimelineArrivedGoesOutThroughTheRoom() async {
        let room = StubRoom()
        let chat = chat(room)
        let oeffnen = Task { await chat.open() }
        // The open is on its way and still without a timeline.
        #expect(await Warten.bis { room.angefragt })
        #expect(await chat.send("gleich nach dem Wechsel"))
        #expect(room.raumweite.gesendet == 1)
        #expect(chat.errorMessage == nil)
        room.freigeben()
        await oeffnen.value
        #expect(room.eigene.gesendet == 0)
    }

    @Test func anOpenChatSendsThroughItsOwnTimeline() async {
        let room = StubRoom()
        let chat = chat(room)
        room.freigeben()
        await chat.open()
        #expect(await chat.send("im offenen Chat"))
        #expect(room.eigene.gesendet == 1)
        #expect(room.raumweite.gesendet == 0)
    }

    /// Return, then a switch at once: the chat is left before its timeline came. The message still goes out.
    @Test func aMessageSentAsTheChatWasLeftStillGoesOut() async {
        let room = StubRoom()
        let chat = chat(room)
        let oeffnen = Task { await chat.open() }
        #expect(await Warten.bis { room.angefragt })
        chat.abbrechen()
        #expect(await chat.send("kurz vor dem Wechsel"))
        #expect(room.raumweite.gesendet == 1)
        room.freigeben()
        await oeffnen.value
    }

    @Test func aSendWithoutAnyTimelineSaysThatTheMessageWasNotSent() async {
        let room = StubRoom(scheitert: true)
        let chat = chat(room)
        chat.aufbauFrist = .milliseconds(50)
        await chat.open()
        #expect(await chat.send("ins Leere") == false)
        #expect(chat.errorMessage == "Nachricht konnte nicht gesendet werden.")
        #expect(room.eigene.gesendet == 0)
        #expect(room.raumweite.gesendet == 0)
    }
}
