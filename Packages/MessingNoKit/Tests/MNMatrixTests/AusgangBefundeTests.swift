import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

private final class StubHandle: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

/// A chat that records aborts and otherwise holds nothing.
private final class AbbrechTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var abbrueche: [EventOrTransactionId] = []
    var abgebrochen: [EventOrTransactionId] { lock.withLock { abbrueche } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { StubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool { false }
    override func markAsRead(receiptType: ReceiptType) async throws {}
    override func abortSend(itemId: EventOrTransactionId, target: SendTarget) async throws -> Bool {
        lock.withLock { abbrueche.append(itemId) }
        return true
    }
}

private final class AbbrechRoom: Room, @unchecked Sendable {
    let timeline = AbbrechTimeline()
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { StubHandle() }
}

private func ordner() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("mn-befunde-\(UUID().uuidString)", isDirectory: true)
}

private func datei(_ name: String) throws -> URL {
    let quelle = FileManager.default.temporaryDirectory.appendingPathComponent("mn-befunde-quelle-\(UUID().uuidString)",
                                                                              isDirectory: true)
    try FileManager.default.createDirectory(at: quelle, withIntermediateDirectories: true)
    let url = quelle.appendingPathComponent(name)
    try Data("erfunden".utf8).write(to: url)
    return url
}

@MainActor
@Suite(.timeLimit(.minutes(2))) struct AusgangBefundeTests {
    private func chat(_ ausgang: Sendeausgang) async -> (ConversationModel, AbbrechRoom) {
        let room = AbbrechRoom()
        let model = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, ausgang: ausgang)
        await model.open()
        return (model, room)
    }

    /// B5: the echo bubble carried retry and discard. Verwerfen must take the hidden outbox entry with it, or the same
    /// file reappears as a fresh “Wird gesendet …” row after the discard.
    @Test func verwerfenEntferntAuchDenAusgangseintrag() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let (model, room) = await chat(ausgang)

        let eintrag = ausgang.anlegen(url: try datei("weg.jpg"), roomID: model.roomID, art: .bild)
        ausgang.transaktion(eintrag.id, "txn-weg")
        ausgang.zustand(eintrag.id, .fehler, meldung: "Nicht gesendet")
        let echo = ChatMessage(id: "echo-weg", eventID: nil, transactionID: "txn-weg",
                               senderID: "@ich:hs", senderName: "Ich", body: "",
                               kind: .image("weg.jpg"), timestamp: Date(), isOwn: true, sendState: .failed)

        await model.sendeverwerfen(echo)

        #expect(room.timeline.abgebrochen.count == 1, "der Abbruch geht an die Zeitleiste")
        #expect(ausgang.eintrag(eintrag.id) == nil, "der Ausgangseintrag verschwindet mit seiner Blase")
        #expect(ausgang.sichtbare(model.roomID, rows: []).isEmpty, "keine neue Zeile nach dem Verwerfen")
    }

    /// B3: a direct PUT creates no local echo. The event id the server answered is the only proof that the row later
    /// arriving in the timeline was sent on this device.
    @Test func einDirektversandMerktSichDieEreignisKennung() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let (model, _) = await chat(ausgang)
        model.verschluesselungsPruefung = { true }
        model.medienVorhanden = { _ in true }
        model.rohesEreignis = { _, _, _ in .gesendet(ereignisID: "$neu") }

        let nachricht = ChatMessage(id: "alt", eventID: "$alt", senderID: "@ich:hs", senderName: "Ich", body: "",
                                    kind: .file("bericht.pdf"), timestamp: Date(), isOwn: true,
                                    mediaSize: 8, mediaMime: "application/pdf", mediaURL: "mxc://hs/schon-da")
        #expect(await model.erneutZustellen(nachricht))
        #expect(model.eigeneEreignisse.contains("$neu"), "die Kennung des Direktversands ist gemerkt")
    }
}
