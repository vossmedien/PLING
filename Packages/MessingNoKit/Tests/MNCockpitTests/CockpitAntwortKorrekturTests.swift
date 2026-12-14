import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #58 review round: answers from the cockpit chat send exactly what was chosen, once, and say honestly what happened.
@MainActor
@Suite("Cockpit #58: Antworten aus dem Hauptchat")
struct CockpitAntwortKorrekturTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private var export: CockpitConversationID { .session(CockpitDemo.exportSession) }

    private final class Uhr: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    /// The app side with a real mirror, so a stage event from the pinned service device is trusted as in the product.
    private func app(clock: Uhr) async -> (CockpitModel, CockpitStore, CockpitRecordingSender) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-58-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(),
                                 now: { clock.now })
        await CockpitDemo.seed(into: store, now: start)
        let mirror = CockpitMirror(store: store, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        await store.mutate { state in
            state.statusOrigin = mirror.origin
            let info = CockpitQuestionInfo(eventID: "labor-frage-2", eventRevision: 1, title: "Kopfzeile",
                                           options: ["Mit Kopfzeile", "Ohne"])
            state.questions["labor-frage-2"] = CockpitQuestionState(info: info, sessionID: CockpitDemo.exportSession,
                                                                    text: "Soll die CSV eine Kopfzeile haben?",
                                                                    roomEventID: "$labor-frage-2")
        }
        let sender = CockpitRecordingSender()
        let model = CockpitModel(store: store, mirror: mirror, sender: sender, isConfigured: true, now: { clock.now })
        await model.refresh()
        return (model, store, sender)
    }

    private func serviceStage(_ event: CockpitStageEvent) -> CockpitEventFacts {
        CockpitEventFacts(eventID: "$stage-\(UUID().uuidString)", eventType: CockpitEventType.stage,
                          sender: LabRoom.serviceUserID, room: LabRoom.usableRoom, encryptedOnWire: true,
                          senderDeviceID: LabRoom.servicePin.deviceID,
                          senderCurve25519Key: LabRoom.servicePin.curve25519Key, shield: .none,
                          relatesTo: nil, body: CockpitCoding.string(event), originServerTS: start)
    }

    private func order(_ body: String?) throws -> CockpitOrderEvent {
        try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(try #require(body).utf8))
    }

    @Test("Nach „ambiguous_target“ geht die getippte Option an die gewählte Frage, der Entwurf bleibt")
    func refusedAnswerSendsItsOwnText() async throws {
        let clock = Uhr(start)
        let (model, _, sender) = await app(clock: clock)
        let first = try #require(model.openQuestions(.orchestrator).first { $0.info.eventID == CockpitDemo.questionEvent })
        #expect(await model.answer("Semikolon", to: first, in: .orchestrator))
        model.drafts["orchestrator"] = "Halber Auftrag an den Orchestrator"
        let refused = try order(sender.sent.last?.body)

        await model.ingest(serviceStage(CockpitStageEvent(requestID: refused.requestID, conversation: export,
                                                          stage: .failed, detail: "Welche Rückfrage?",
                                                          code: CockpitRejection.ambiguousTarget.rawValue, at: start)))
        #expect(model.choice.count == 2)
        #expect(model.choiceText == "Semikolon")
        #expect(model.choiceComposer == nil)

        let second = try #require(model.choice.first { $0.info.eventID == "labor-frage-2" })
        // The user meanwhile looks at another session's chat: the choice still answers from the cockpit chat.
        #expect(await model.answerChoice(second, in: .session(CockpitDemo.mapSession)))
        let resent = try order(sender.sent.last?.body)
        #expect(resent.text == "Semikolon")
        #expect(resent.target?.eventID == "labor-frage-2")
        #expect(sender.sent.last?.relatesTo == "$labor-frage-2")
        #expect(model.drafts["orchestrator"] == "Halber Auftrag an den Orchestrator")
        #expect(model.choice.isEmpty)
        #expect(model.answerRequests(from: .orchestrator).contains { $0.requestID == resent.requestID })
    }

    @Test("Mehrdeutige Freitextantwort: die Auswahl sendet den getippten Text und leert nur diesen Composer")
    func composerChoiceSendsTypedText() async throws {
        let clock = Uhr(start)
        let (model, _, sender) = await app(clock: clock)
        model.drafts[export.rawValue] = "Komma"
        #expect(!(await model.answer("Komma", in: export, fromComposer: true)))
        #expect(model.choiceText == "Komma")
        #expect(model.choiceComposer == export)
        model.drafts["orchestrator"] = "Unberührt"
        let chosen = try #require(model.choice.first { $0.info.eventID == CockpitDemo.questionEvent })
        #expect(await model.answerChoice(chosen, in: export))
        #expect(try order(sender.sent.last?.body).text == "Komma")
        #expect(model.drafts[export.rawValue] == "")
        #expect(model.drafts["orchestrator"] == "Unberührt")
    }

    @Test("Doppeltipp: eine Antwort je Frage und Revision, die zweite wird nicht gesendet")
    func doubleTapSendsOnce() async throws {
        let clock = Uhr(start)
        let (model, _, sender) = await app(clock: clock)
        let question = try #require(model.openQuestions(.orchestrator).first { $0.info.eventID == CockpitDemo.questionEvent })
        async let first = model.answer("Semikolon", to: question, in: .orchestrator)
        async let second = model.answer("Semikolon", to: question, in: .orchestrator)
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(sender.sent.count == 1)
        #expect(model.answerInFlight(question))
        #expect(!(await model.answer("Komma", to: question, in: .orchestrator)))
        #expect(sender.sent.count == 1)
        // The other question stays answerable.
        let other = try #require(model.openQuestions(.orchestrator).first { $0.info.eventID == "labor-frage-2" })
        #expect(!model.answerInFlight(other))

        // Refused: the lock is lifted, a new answer may go.
        let sent = try order(sender.sent.first?.body)
        await model.ingest(serviceStage(CockpitStageEvent(requestID: sent.requestID, conversation: export,
                                                          stage: .failed, detail: "Labor: abgelehnt", at: start)))
        #expect(!model.answerInFlight(question))
        #expect(await model.answer("Komma", to: question, in: .orchestrator))
    }

    @Test("Schon anderswo beantwortet heißt nicht „Erledigt“")
    func questionGoneIsNotDone() async throws {
        let clock = Uhr(start)
        let (model, _, sender) = await app(clock: clock)
        let question = try #require(model.openQuestions(.orchestrator).first { $0.info.eventID == CockpitDemo.questionEvent })
        #expect(await model.answer("Semikolon", to: question, in: .orchestrator))
        let sent = try order(sender.sent.first?.body)
        await model.ingest(serviceStage(CockpitStageEvent(requestID: sent.requestID, conversation: export,
                                                          stage: .answered, detail: CockpitRejection.questionGone.text,
                                                          code: CockpitRejection.questionGone.rawValue, at: start)))
        let record = try #require(model.answerRequests(from: .orchestrator).first)
        let status = model.answerStatus(record)
        #expect(status.art == .schonBeantwortet)
        #expect(status.text != CockpitStage.answered.text)
        #expect(!status.isPending)
    }

    @Test("Statusentscheidung: Warten, nach 60 s „Nicht angenommen“ mit Erneut senden, dann die echte Stufe")
    func statusFollowsClock() {
        var record = CockpitRequestRecord(requestID: "58a00000-0000-4000-8000-000000000001", conversation: export,
                                          intent: .answer, text: "Semikolon", sentAt: start, now: start)
        record.detail = "Gesendet"
        let waiting = CockpitAntwortStatus(record, now: start.addingTimeInterval(CockpitModel.acceptanceTimeout))
        #expect(waiting.art == .wartet)
        #expect(waiting.text == "Wartet auf Annahme")
        #expect(!waiting.text.contains("Gesendet"))
        let late = CockpitAntwortStatus(record, now: start.addingTimeInterval(CockpitModel.acceptanceTimeout + 1))
        #expect(late.art == .nichtAngenommen)
        #expect(late.canResend)
        #expect(late.isPending)

        record.receiptSeen = true
        record.stage = .relayed
        #expect(CockpitAntwortStatus(record, now: start).art == .unterwegs)
        // A stage that never arrives must not lock the question for good: after five minutes it is free again.
        let moving = CockpitAntwortStatus(record, now: start.addingTimeInterval(CockpitAntwortStatus.stalledAfter))
        #expect(moving.isPending && !moving.canResend)
        let stalledAt = start.addingTimeInterval(CockpitAntwortStatus.stalledAfter + 1)
        let stalled = CockpitAntwortStatus(record, now: stalledAt)
        #expect(stalled.art == .unterwegs && !stalled.isPending && stalled.canResend)
        #expect(CockpitAntwortStatus.isVisible(record, now: stalledAt))
        #expect(!CockpitAntwortStatus.isVisible(record, now: start.addingTimeInterval(CockpitAntwortStatus.failedLinger + 1)))
        record.stage = .answered
        record.detail = nil
        let done = CockpitAntwortStatus(record, now: start)
        #expect(done.art == .erledigt && done.text == "Erledigt")
        record.stage = .failed
        record.detail = "Labor: Antwort abgelehnt"
        #expect(CockpitAntwortStatus(record, now: start).text == "Fehler: Labor: Antwort abgelehnt")
        record.stage = .unknown
        record.detail = "Übergabe unklar: Labor"
        #expect(CockpitAntwortStatus(record, now: start).text == "Übergabe unklar: Labor")
    }

    @Test("Quittungen sortieren sich nach Zeit ein und verschwinden, wenn sie erledigt sind")
    func receiptsLeaveWhenFinished() async throws {
        let clock = Uhr(start)
        let (model, _, sender) = await app(clock: clock)
        let question = try #require(model.openQuestions(.orchestrator).first { $0.info.eventID == CockpitDemo.questionEvent })
        #expect(await model.answer("Semikolon", to: question, in: .orchestrator))
        let sent = try order(sender.sent.first?.body)
        clock.advance(CockpitModel.acceptanceTimeout + 1)
        let unaccepted = try #require(model.answerRequests(from: .orchestrator).first)
        #expect(model.answerStatus(unaccepted).canResend)

        await model.resend(unaccepted)
        #expect(try order(sender.sent.last?.body).requestID == sent.requestID)
        #expect(sender.sent.last?.relatesTo == question.roomEventID)

        await model.ingest(serviceStage(CockpitStageEvent(requestID: sent.requestID, conversation: export,
                                                          stage: .answered, at: clock.now)))
        #expect(model.answerRequests(from: .orchestrator).count == 1)
        clock.advance(CockpitAntwortStatus.finishedLinger + 1)
        #expect(model.answerRequests(from: .orchestrator).isEmpty)
    }

    @Test("Optionen, die bei gleicher Revision nachkommen, werden übernommen, ohne zweite Karte")
    func lateOptionsArrive() async throws {
        let lab = await EngineHarness()
        let session = CockpitDemo.exportSession
        await lab.fake.setQuestions([CockpitQuestionRow(eventID: "labor-spaet", eventRevision: 3, sessionID: session,
                                                        title: "Trenner", text: "Welcher Trenner?")])
        let first = try #require(await lab.engine.tick().replies.first { $0.question?.eventID == "labor-spaet" })
        #expect(first.question?.options.isEmpty == true)
        await lab.engine.recordQuestionEvent("labor-spaet", roomEventID: "$spaet-1")

        await lab.fake.setQuestions([CockpitQuestionRow(eventID: "labor-spaet", eventRevision: 3, sessionID: session,
                                                        title: "Trenner", text: "Welcher Trenner?",
                                                        options: ["Semikolon", "Komma"])])
        let update = try #require(await lab.engine.tick().replies.first { $0.question?.eventID == "labor-spaet" })
        #expect(update.kind == .question)
        #expect(update.question?.options == ["Semikolon", "Komma"])
        #expect(update.question?.eventRevision == 3)
        #expect(await lab.store.load().questions["labor-spaet"]?.info.options == ["Semikolon", "Komma"])
        #expect(await lab.engine.tick().replies.allSatisfy { $0.question?.eventID != "labor-spaet" })
        await lab.engine.recordQuestionEvent("labor-spaet", roomEventID: "$spaet-2")
        // An answer that was already on its way as a reply to the first publication still counts (N12).
        let (_, late) = await lab.order(.session(session), .answer, "Semikolon",
                                        target: CockpitTarget(eventID: "labor-spaet", eventRevision: 3),
                                        relatesTo: "$spaet-1")
        #expect(!late.details.contains(CockpitRejection.ambiguousTarget.text))
        #expect(await lab.fake.writes().contains { $0.eventID == "labor-spaet" && $0.text == "Semikolon" })

        // The app keeps one card, takes the options and replies to the new room event; a replay changes nothing.
        var app = CockpitState()
        CockpitMirror.apply(first, roomEventID: "$spaet-1", to: &app)
        CockpitMirror.apply(update, roomEventID: "$spaet-2", to: &app)
        CockpitMirror.apply(first, roomEventID: "$spaet-1", to: &app)
        let key = CockpitConversationID.session(session).rawValue
        #expect(app.messages[key]?.filter { $0.kind == .question }.count == 1)
        #expect(app.questions["labor-spaet"]?.info.options == ["Semikolon", "Komma"])
        #expect(app.questions["labor-spaet"]?.roomEventID == "$spaet-2")
        #expect(app.questions["labor-spaet"]?.open == true)

        // A service that lost its store publishes the same revision again: the newer event is the reply target,
        // the options stay, an older replay changes nothing.
        var again = update
        again.at = update.at.addingTimeInterval(30)
        again.question?.options = []
        CockpitMirror.apply(again, roomEventID: "$spaet-3", to: &app)
        CockpitMirror.apply(update, roomEventID: "$spaet-2", to: &app)
        #expect(app.messages[key]?.filter { $0.kind == .question }.count == 1)
        #expect(app.questions["labor-spaet"]?.roomEventID == "$spaet-3")
        #expect(app.questions["labor-spaet"]?.info.options == ["Semikolon", "Komma"])
    }

    @Test("Ein Spiegel vor #58 (echtes altes JSON) bleibt lesbar und erfindet keine Projektnamen")
    func oldStateFixtureDecodes() async throws {
        let old = try CockpitCoding.decoder().decode(CockpitState.self, from: Data(Self.zustandVor58.utf8))
        let key = "session:00000058-0000-4000-8000-000000000058"
        let conversation = try #require(old.conversations[key])
        #expect(conversation.displayTitle == "Projekt unbekannt")
        #expect(conversation.displaySubtitle == "CSV-Ausgabe vorbereiten")
        let record = try #require(old.requests["58b00000-0000-4000-8000-000000000001"])
        #expect(record.originConversation == nil)
        #expect(CockpitAntwortStatus(record, now: start).art == .erledigt)
        #expect(old.sessions["00000058-0000-4000-8000-000000000058"]?.firstSeen == nil)
        #expect(old.questions["labor-frage"]?.info.options.isEmpty == true)

        let clock = Uhr(start)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-58-alt-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(),
                                 now: { clock.now })
        await store.mutate { $0 = old }
        let model = CockpitModel(store: store, isConfigured: true, now: { clock.now })
        await model.refresh()
        #expect(model.answerRequests(from: .orchestrator).isEmpty)
        #expect(model.conversationContext(.session("00000058-0000-4000-8000-000000000058"))
            == "Projekt unbekannt · CSV-Ausgabe vorbereiten")
    }

    /// The mirror as the build before #58 (12bd7ddd) wrote it: no `originConversation`, no `firstSeen`, the session's
    /// goal as its title and no subtitle. Invented values only.
    static let zustandVor58 = """
    {"conversations":{"orchestrator":{"id":"orchestrator","kind":"orchestrator","lastAt":1790000000,"lastLine":"",\
    "title":"Cockpit","unread":false},"session:00000058-0000-4000-8000-000000000058":{"id":\
    "session:00000058-0000-4000-8000-000000000058","kind":"session","lastAt":1790000100,"lastLine":\
    "Welchen Trenner soll die CSV-Ausgabe verwenden?","title":"CSV-Ausgabe vorbereiten","unread":true}},\
    "messages":{"session:00000058-0000-4000-8000-000000000058":[{"date":1790000100,"id":\
    "58C00000-0000-4000-8000-000000000001","kind":"question","question":{"event_id":"labor-frage",\
    "event_revision":1,"options":[],"title":"CSV-Trenner"},"role":"cockpit","roomEventID":"$labor-frage",\
    "text":"Welchen Trenner soll die CSV-Ausgabe verwenden?"},{"date":1790000200,"id":\
    "58C00000-0000-4000-8000-000000000002","requestID":"58b00000-0000-4000-8000-000000000001","role":"user",\
    "text":"Semikolon"}]},"pending":[],"pins":[],"questions":{"labor-frage":{"info":{"event_id":"labor-frage",\
    "event_revision":1,"options":[],"title":"CSV-Trenner"},"open":false,"roomEventID":"$labor-frage",\
    "sessionID":"00000058-0000-4000-8000-000000000058","text":"Welchen Trenner soll die CSV-Ausgabe verwenden?"}},\
    "requests":{"58b00000-0000-4000-8000-000000000001":{"attempts":0,"confirmed":false,"conversation":\
    "session:00000058-0000-4000-8000-000000000058","detail":"Erledigt","intent":"answer","receiptSeen":true,\
    "requestID":"58b00000-0000-4000-8000-000000000001","resentAfterNotFound":false,"retryable":false,\
    "sentAt":1790000200,"stage":"answered","stageTimes":{"answered":1790000260,"relayed":1790000230},\
    "target":{"event_id":"labor-frage","event_revision":1},"text":"Semikolon","updatedAt":1790000260}},\
    "seenEventIDs":[],"sessions":{"00000058-0000-4000-8000-000000000058":{"addressable":true,"objective":\
    "CSV-Ausgabe vorbereiten","sessionID":"00000058-0000-4000-8000-000000000058"}},"watches":[]}
    """
}
