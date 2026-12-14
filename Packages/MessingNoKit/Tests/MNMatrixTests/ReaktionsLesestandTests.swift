import Foundation
import MatrixRustSDK
import MNCore
import MNTestSupport
import Testing
@testable import MNMatrix

private final class ReaktionsStubHandle: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

private final class ReaktionsStubTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [ReceiptType] = []
    var receipts: [ReceiptType] { lock.withLock { sent } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { ReaktionsStubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    override func markAsRead(receiptType: ReceiptType) async throws { lock.withLock { sent.append(receiptType) } }
}

private final class ReaktionsStubRoom: Room, @unchecked Sendable {
    let timeline = ReaktionsStubTimeline()
    private let lock = NSLock()
    private var unreadFlags: [Bool] = []
    var gesetzteFlags: [Bool] { lock.withLock { unreadFlags } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!gruppe:hs.invalid" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { ReaktionsStubHandle() }
    override func typingNotice(isTyping: Bool) async throws {}
    override func setUnreadFlag(newValue: Bool) async throws { lock.withLock { unreadFlags.append(newValue) } }
}

private func reaktionNachricht(_ id: String, at seconds: TimeInterval = 1_000, eigen: Bool = true) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: id, senderID: eigen ? "@ich:hs.invalid" : "@anna:hs.invalid",
                         senderName: eigen ? "Du" : "Anna", body: "Erfundener Text", kind: .text,
                         timestamp: Date(timeIntervalSince1970: seconds), isOwn: eigen))
}

@MainActor
@Suite("Reaktions-Lesestand")
struct ReaktionsLesestandTests {
    private let scratch = ReaktionsLesestandScratch()

    private func gruppeMitReaktion(messageAt: TimeInterval = 1_000, reactionAt: TimeInterval = 2_000,
                                   reactionID: String? = "$r1", unreadMessages: Int = 0,
                                   server: Int = 1, ownLast: Bool = true) -> RoomSummary {
        var room = RoomSummary(id: "!gruppe:hs.invalid", name: "Erfundene Gruppe", network: .whatsapp,
                               preview: "Bis morgen", lastSender: ownLast ? "Du" : "Anna",
                               timestamp: Date(timeIntervalSince1970: messageAt), unread: max(unreadMessages, server),
                               isDirect: false)
        room.isGroup = true
        room.isOwnLast = ownLast
        room.unreadMessages = unreadMessages
        room.unreadOnServer = server
        if let reactionID {
            room.reaktion = LetzteReaktion(emoji: "👍", person: "Anna", senderID: "@anna:hs.invalid",
                                           isOwn: false, zitat: "Bis morgen",
                                           date: Date(timeIntervalSince1970: reactionAt), eventID: reactionID)
        }
        return room
    }

    // MARK: Warm chat and open chat receipts

    @Test func einWarmerChatMitReaktionQuittiertNachAufwachenErneut() async {
        let room = ReaktionsStubRoom()
        var summary = gruppeMitReaktion(reactionID: nil, server: 0)
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs.invalid", summary: summary,
                                     startZeilen: [reaktionNachricht("$m1")])
        chat.isVisibleToUser = { true }
        chat.amEndeSichtbar = false
        await chat.open()

        var bestaetigt = 0
        var serverNachgezogen: [Set<String>] = []
        chat.onReadConfirmed = { bestaetigt += 1 }
        chat.onServerLesestandNachziehen = { bekannte in serverNachgezogen.append(bekannte) }

        chat.amEndeSichtbar = true
        await chat.markRead()
        #expect(bestaetigt == 1)
        #expect(room.timeline.receipts.count == 1)
        #expect(serverNachgezogen.isEmpty)

        // Chat goes warm in background; someone reacts to the user's message.
        chat.ruhen()
        summary = gruppeMitReaktion(reactionID: "$r1", server: 1)
        chat.uebernimm(summary: summary)

        // User clicks the chat in "Neu": warm chat wakes up without a new message row.
        await chat.aufwachen(ungelesen: 0, hatUngelesen: true).value
        await chat.markRead()

        #expect(bestaetigt == 2)
        #expect(room.timeline.receipts.count == 2)
        #expect(serverNachgezogen == [["$m1"]])

        // Idempotent: repeated measurements for the same reaction send nothing more.
        await chat.markRead()
        #expect(bestaetigt == 2)
        #expect(room.timeline.receipts.count == 2)
    }

    @Test func eineReaktionImOffenenChatAendertDenQuittungsschluesselOhneSchleife() async {
        let room = ReaktionsStubRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs.invalid",
                                     summary: gruppeMitReaktion(reactionID: nil, server: 0),
                                     startZeilen: [reaktionNachricht("$m1")])
        chat.isVisibleToUser = { true }
        chat.amEndeSichtbar = false
        await chat.open()

        var bestaetigt = 0
        var serverNachgezogen = 0
        chat.onReadConfirmed = { bestaetigt += 1 }
        chat.onServerLesestandNachziehen = { _ in serverNachgezogen += 1 }

        chat.amEndeSichtbar = true
        await chat.markRead()
        #expect(bestaetigt == 1)
        #expect(serverNachgezogen == 0)

        // Reaction arrives while the chat is already open and visible.
        #expect(chat.aktualisiereServerStand(unreadOnServer: 1, unreadMessages: 0, isMarkedUnread: false,
                                             reaktionEventID: "$r1", hatUngelesen: true, stummOderFeed: false))
        await chat.markRead()
        #expect(bestaetigt == 2)
        #expect(serverNachgezogen == 1)

        // Repeated room-list refresh with the same stale server state must NOT re-trigger `markRead`.
        #expect(!chat.aktualisiereServerStand(unreadOnServer: 1, unreadMessages: 0, isMarkedUnread: false,
                                              reaktionEventID: "$r1", hatUngelesen: true, stummOderFeed: false))
        // Status feeds and muted rooms never trigger via this path.
        #expect(!chat.aktualisiereServerStand(unreadOnServer: 2, unreadMessages: 0, isMarkedUnread: false,
                                              reaktionEventID: "$r2", hatUngelesen: true, stummOderFeed: true))

        // A genuinely newer reaction triggers one more confirmation.
        #expect(chat.aktualisiereServerStand(unreadOnServer: 1, unreadMessages: 0, isMarkedUnread: false,
                                             reaktionEventID: "$r2", hatUngelesen: true, stummOderFeed: false))
        await chat.markRead()
        #expect(bestaetigt == 3)
        #expect(serverNachgezogen == 2)
    }

    @Test func einManuellAlsUngelesenMarkierterChatHebtDasServerFlagBeimLesenAuf() async {
        let room = ReaktionsStubRoom()
        let summary = gruppeMitReaktion(reactionID: nil, server: 0)
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs.invalid", summary: summary,
                                     startZeilen: [reaktionNachricht("$m1")])
        chat.isVisibleToUser = { true }
        chat.amEndeSichtbar = false
        await chat.open()
        // Flag arrives while chat is open (without mutating @Observable summary).
        #expect(chat.aktualisiereServerStand(unreadOnServer: 0, unreadMessages: 0, isMarkedUnread: true,
                                             reaktionEventID: nil, hatUngelesen: true, stummOderFeed: false))

        chat.amEndeSichtbar = true
        await chat.markRead()
        #expect(room.gesetzteFlags == [false])
    }

    // MARK: Start position without bogus marker jump

    @Test func eineReaktionAufEigeneNachrichtSpringtNichtZuAlterFremderNachricht() {
        let nurReaktion = gruppeMitReaktion(unreadMessages: 0, server: 1, ownLast: true)
        #expect(ReadMarker.unreadAtOpen(nurReaktion) == 1)
        #expect(ReadMarker.unreadForStart(nurReaktion, unreadAtOpen: 1) == 0)

        let ohneLookupAberEigeneLetzte = gruppeMitReaktion(reactionID: nil, unreadMessages: 0, server: 1, ownLast: true)
        #expect(ReadMarker.unreadForStart(ohneLookupAberEigeneLetzte, unreadAtOpen: 1) == 0)

        // Real unread messages still open at their read marker, even if a reaction also arrived.
        let mitNeuerNachricht = gruppeMitReaktion(unreadMessages: 2, server: 3, ownLast: false)
        #expect(ReadMarker.unreadForStart(mitNeuerNachricht, unreadAtOpen: 3) == 3)
    }

    // MARK: Watermark vs. reaction timestamp

    @Test func einAltesWasserzeichenVerstecktKeineNeuereReaktionUndWandertNieRueckwaerts() {
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)

        // Message at T1 read -> watermark = T1; later reaction at T2 must NOT be hidden by T1.
        var mitReaktion = gruppeMitReaktion(messageAt: 1_000, reactionAt: 2_000, reactionID: "$r1", server: 1)
        #expect(!RoomUnread.countsAsRead(mitReaktion, watermark: t1))
        #expect(!RoomUnread.applyWatermark(to: &mitReaktion, watermark: t1))
        #expect(mitReaktion.isNew)

        // Even before LastMessageLookUp filled `summary.reaktion`, live reaction date keeps it visible.
        var vorLookup = gruppeMitReaktion(messageAt: 1_000, reactionID: nil, server: 1)
        #expect(!RoomUnread.countsAsRead(vorLookup, watermark: t1, neuesteAktivitaet: t2))
        #expect(!RoomUnread.applyWatermark(to: &vorLookup, watermark: t1, neuesteAktivitaet: t2))
        #expect(vorLookup.isNew)

        // Marking read locally advances the watermark to T2 and immediately clears "Neu".
        let inbox = scratch.inbox()
        inbox.show([mitReaktion])
        #expect(inbox.rooms.first?.isNew == true)
        inbox.markRoomReadLocally(mitReaktion.id, keepInList: true)
        #expect(inbox.rooms.first?.isNew == false)
        #expect(inbox.readWatermarks[mitReaktion.id] == t2)

        // After restart before `LastMessageLookUp` restores `reaktion`, reading again must NOT shrink watermark to T1.
        inbox.show([vorLookup])
        inbox.markRoomReadLocally(vorLookup.id, keepInList: true)
        #expect(inbox.readWatermarks[vorLookup.id] == t2)

        // Watermark T2 hides stale server count for T2, but lets a newer reaction at T3 through.
        #expect(RoomUnread.countsAsRead(mitReaktion, watermark: t2))
        var zweiteReaktion = gruppeMitReaktion(messageAt: 1_000, reactionAt: 3_000, reactionID: "$r2", server: 1)
        #expect(!RoomUnread.countsAsRead(zweiteReaktion, watermark: t2))
        #expect(!RoomUnread.applyWatermark(to: &zweiteReaktion, watermark: t2))
        #expect(zweiteReaktion.isNew)
    }

    @Test func aktuelleReaktionBevorzugtDieNeuereUndVerwirftUeberholteReaktionen() {
        let inbox = scratch.inbox()
        // Live reaction $r2 (2500) beats older lookup reaction $r1 (2000).
        let mitAlt = gruppeMitReaktion(messageAt: 1_000, reactionAt: 2_000, reactionID: "$r1", server: 1)
        inbox.letzteReaktionen[mitAlt.id] = (eventID: "$r2", date: Date(timeIntervalSince1970: 2_500))
        #expect(inbox.aktuelleReaktion(fuer: mitAlt)?.eventID == "$r2")

        // A newer message at 3000 supersedes both older reactions.
        let mitNeuerNachricht = gruppeMitReaktion(messageAt: 3_000, reactionAt: 2_000, reactionID: "$r1", server: 0)
        #expect(inbox.aktuelleReaktion(fuer: mitNeuerNachricht) == nil)
    }

    // MARK: Server-side reaction receipt decision and HTTP path

    @Test func serverEreignisEntscheidungBestaetigtReaktionenAberNieUngeseheneNachrichtenDahinter() throws {
        func daten(_ chunk: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["chunk": chunk])
        }

        let reaktion: [String: Any] = ["event_id": "$r1", "type": "m.reaction",
                                       "content": ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$m1", "key": "👍"]]]
        let bekannteNachricht: [String: Any] = ["event_id": "$m1", "type": "m.room.message", "content": ["body": "Hallo"]]
        let ungeseheneNachricht: [String: Any] = ["event_id": "$m2", "type": "m.room.message", "content": ["body": "Neu"]]

        // Reaction directly after a visible message: safe to confirm `$r1`.
        #expect(ReaktionsLesestand.quittierbaresEreignis(aus: try daten([reaktion, bekannteNachricht]),
                                                         bekannteNachrichten: ["$m1"]) == .quittieren("$r1"))

        // Reaction AFTER an unseen foreign message `$m2`: MUST refuse so `$m2` is never marked read!
        #expect(ReaktionsLesestand.quittierbaresEreignis(aus: try daten([reaktion, ungeseheneNachricht, bekannteNachricht]),
                                                         bekannteNachrichten: ["$m1"]) == .ungeseheneNachricht)

        // Encrypted reaction after a known message: safe.
        let verschluesselteReaktion: [String: Any] = ["event_id": "$r2", "type": "m.room.encrypted",
                                                      "content": ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$m1"]]]
        #expect(ReaktionsLesestand.quittierbaresEreignis(aus: try daten([verschluesselteReaktion, bekannteNachricht]),
                                                         bekannteNachrichten: ["$m1"]) == .quittieren("$r2"))

        // Explicit list "Als gelesen markieren" confirms the head even without a loaded timeline.
        #expect(ReaktionsLesestand.quittierbaresEreignis(aus: try daten([reaktion, ungeseheneNachricht]),
                                                         bekannteNachrichten: [],
                                                         alleErlaubt: true) == .quittieren("$r1"))
    }

    @Test func gewoehnlicheOderBereitsGeleseneChatsFordernKeinZusatzAbrufAn() {
        var normal = RoomSummary(id: "!n", name: "Normal", network: .whatsapp, preview: "Hallo",
                                 timestamp: Date(timeIntervalSince1970: 1_000), unread: 2)
        normal.unreadMessages = 2
        normal.unreadOnServer = 2
        #expect(!ReaktionsLesestand.brauchtServerQuittung(summary: normal, reaktionEventID: nil))

        // Already-read room with a trailing reaction (e.g. own reaction or already read): zero extra calls!
        let gelesenMitReaktion = gruppeMitReaktion(reactionID: "$r1", unreadMessages: 0, server: 0)
        #expect(!ReaktionsLesestand.brauchtServerQuittung(summary: gelesenMitReaktion, reaktionEventID: "$r1"))

        let ungeleseneReaktion = gruppeMitReaktion(unreadMessages: 0, server: 1)
        #expect(ReaktionsLesestand.brauchtServerQuittung(summary: ungeleseneReaktion, reaktionEventID: "$r1"))
        let serverOhneNachricht = gruppeMitReaktion(reactionID: nil, unreadMessages: 0, server: 1, ownLast: false)
        #expect(ReaktionsLesestand.brauchtServerQuittung(summary: serverOhneNachricht, reaktionEventID: nil))
    }

    @Test func quittiereServerStandNachSendetPrivateQuittungNurWennKeineUngeseheneNachrichtDahinterLiegt() async throws {
        let inbox = scratch.inbox()
        let aufrufe = AufrufSpeicher()
        let sicherAntwort = try JSONSerialization.data(withJSONObject: [
            "chunk": [
                [
                    "event_id": "$reaktion99",
                    "type": "m.reaction",
                    "content": ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$m1", "key": "👍"]],
                ],
                [
                    "event_id": "$m1",
                    "type": "m.room.message",
                    "content": ["body": "Hallo"],
                ],
            ],
        ])
        inbox.quittungsServerTransport = { request in
            aufrufe.merke(request)
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.httpMethod == "POST" { return (Data("{}".utf8), response) }
            return (sicherAntwort, response)
        }

        await inbox.quittiereServerStandNach(roomID: "!gruppe:hs.invalid", bekannteNachrichten: ["$m1"])

        let liste = aufrufe.alle
        #expect(liste.count == 2)
        #expect(liste[0].httpMethod == "GET")
        #expect(liste[0].url?.absoluteString.contains("/messages?dir=b&limit=10") == true)
        #expect(liste[1].httpMethod == "POST")
        #expect(liste[1].url?.absoluteString.contains("/receipt/m.read.private/%24reaktion99") == true
                || liste[1].url?.absoluteString.contains("/receipt/m.read.private/$reaktion99") == true)

        // When an unseen message sits behind the reaction, NO receipt POST leaves.
        let blockiert = AufrufSpeicher()
        let unsicherAntwort = try JSONSerialization.data(withJSONObject: [
            "chunk": [
                ["event_id": "$reaktion99", "type": "m.reaction",
                 "content": ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$m1", "key": "👍"]]],
                ["event_id": "$m2-ungesehen", "type": "m.room.message", "content": ["body": "Ungesehen"]],
            ],
        ])
        inbox.quittungsServerTransport = { request in
            blockiert.merke(request)
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (unsicherAntwort, response)
        }
        await inbox.quittiereServerStandNach(roomID: "!gruppe:hs.invalid", bekannteNachrichten: ["$m1"])
        #expect(blockiert.alle.count == 1)
        #expect(blockiert.alle[0].httpMethod == "GET")
    }
}

private final class AufrufSpeicher: @unchecked Sendable {
    private let lock = NSLock()
    private var liste: [URLRequest] = []
    var alle: [URLRequest] { lock.withLock { liste } }
    func merke(_ request: URLRequest) { lock.withLock { liste.append(request) } }
}

private final class ReaktionsLesestandScratch {
    let name = Testsuite.name("messingno.reaktionslesestand")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-reaktion-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
