import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    private var value: Date
    private let lock = NSLock()
    init(_ start: Date = Date(timeIntervalSince1970: 1_793_000_000)) { value = start }
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

/// The real engine against the invented Cockpit, with trusted lab events.
struct EngineHarness {
    let clock = TestClock()
    let store: CockpitStore
    let fake: FakeCockpit
    let engine: CockpitEngine
    let directory: URL
    private let counter = Counter()

    final class Counter: @unchecked Sendable {
        private var value = 0
        private let lock = NSLock()
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    init(configure: @Sendable (inout CockpitEngine.Configuration) -> Void = { _ in }, prepare: ((URL) -> Void)? = nil) async {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        prepare?(directory)
        let clock = clock
        store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(), now: { clock.now })
        fake = CockpitDemo.cockpit(now: clock.now)
        var configuration = CockpitEngine.Configuration()
        configure(&configuration)
        engine = CockpitEngine(store: store, port: fake, configuration: configuration, now: { clock.now })
        await engine.setPins([LabRoom.userPin])
    }

    func facts(_ type: String, _ body: String, relatesTo: String? = nil, eventID: String? = nil,
               device: CockpitDevicePin = LabRoom.userPin, shield: CockpitShield = .none,
               sender: String = LabRoom.userID, room: CockpitRoomFacts = LabRoom.usableRoom) -> CockpitEventFacts {
        CockpitEventFacts(eventID: eventID ?? "$test-\(counter.next())", eventType: type, sender: sender, room: room,
                          encryptedOnWire: true, senderDeviceID: device.deviceID,
                          senderCurve25519Key: device.curve25519Key, shield: shield, relatesTo: relatesTo,
                          body: body, originServerTS: clock.now)
    }

    @discardableResult
    func order(_ conversation: CockpitConversationID, _ intent: CockpitIntent, _ text: String? = nil,
               target: CockpitTarget? = nil, relatesTo: String? = nil, requestID: String = UUID().uuidString.lowercased(),
               sentAt: Date? = nil, eventID: String? = nil) async -> (String, [CockpitOutbound]) {
        let event = CockpitOrderEvent(requestID: requestID, conversation: conversation, intent: intent, text: text,
                                      target: target, sentAt: sentAt ?? clock.now)
        let out = await engine.ingest(facts(CockpitEventType.order, CockpitCoding.string(event), relatesTo: relatesTo,
                                            eventID: eventID))
        return (requestID, out)
    }

    func confirm(_ request: CockpitConfirmRequest, hash: String? = nil) async -> [CockpitOutbound] {
        let event = CockpitConfirmEvent(requestID: UUID().uuidString.lowercased(), conversation: request.conversation,
                                        actionID: request.actionID, paramsHash: hash ?? request.paramsHash,
                                        sentAt: clock.now)
        return await engine.ingest(facts(CockpitEventType.confirm, CockpitCoding.string(event)))
    }

    func record(_ requestID: String) async -> CockpitRequestRecord? { await store.load().requests[requestID] }
}

extension [CockpitOutbound] {
    var stages: [CockpitStage] { compactMap { if case .stage(let value) = $0 { value.stage } else { nil } } }
    var details: [String] { compactMap { if case .stage(let value) = $0 { value.detail } else { nil } } }
    var replies: [CockpitReplyEvent] { compactMap { if case .reply(let value) = $0 { value } else { nil } } }
    var confirmRequest: CockpitConfirmRequest? {
        compactMap { if case .confirmRequest(let value) = $0 { value } else { nil } }.first
    }
}

@Suite("Cockpit-Dienst: Abläufe")
struct CockpitEngineTests {
    private let map = CockpitConversationID.session(CockpitDemo.mapSession)
    private let export = CockpitConversationID.session(CockpitDemo.exportSession)

    // MARK: Information (N1 gate)

    @Test("Information bleibt gesperrt, solange §4.N1 fehlt; kein Werkzeugaufruf")
    func informationLocked() async {
        let lab = await EngineHarness()
        let (id, out) = await lab.order(.orchestrator, .info, "Wie ist der Stand?")
        #expect(out.stages == [.failed])
        #expect(out.details.first == CockpitRejection.messagePathMissing.text)
        #expect(await lab.fake.writes().isEmpty)
        #expect(await lab.record(id)?.stage == .failed)
    }

    @Test("Mit freigeschaltetem Weg: SOURCE_UNAVAILABLE höchstens dreimal, dann Hinweis auf §4.N1")
    func sourceUnavailableGivesUp() async {
        let lab = await EngineHarness { $0.orchestratorMessageEnabled = true }
        let (id, first) = await lab.order(.orchestrator, .info, "Stand?")
        #expect(first.stages.last == .accepted)
        for _ in 0..<4 {
            lab.clock.advance(30)
            _ = await lab.engine.tick()
        }
        let record = await lab.record(id)
        #expect(record?.stage == .failed)
        #expect(record?.detail?.contains("§4.N1") == true)
        #expect(await lab.fake.writes().filter { $0.tool == .message }.count == 3)
    }

    @Test("HELPER_ACCOUNT_MISSING bei laufendem Cockpit: eigener Text, begrenzt, Status bleibt verbunden")
    func helperAccountMissingWhileRunning() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.fake.setFailure(.helperAccountMissing, for: .note)
        let (id, _) = await lab.order(map, .note, "Kurzer Hinweis")
        for _ in 0..<4 {
            lab.clock.advance(30)
            _ = await lab.engine.tick()
        }
        let record = await lab.record(id)
        #expect(record?.stage == .failed)
        #expect(record?.detail?.contains("Orchestrator nicht erreichbar") == true)
        #expect(await lab.engine.currentStatus().cockpit == .connected)
        #expect(await lab.fake.writes().filter { $0.tool == .note }.count == 3)
    }

    @Test("HELPER_ACCOUNT_MISSING ohne Snapshot: wartet wie bei geschlossenem Cockpit")
    func helperAccountMissingWithoutSnapshot() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.fake.setFailure(.notRunning, for: .tasks)
        await lab.fake.setFailure(.helperAccountMissing, for: .note)
        _ = await lab.engine.tick()
        let (id, _) = await lab.order(map, .note, "Kurzer Hinweis")
        for _ in 0..<4 {
            lab.clock.advance(30)
            _ = await lab.engine.tick()
        }
        let record = await lab.record(id)
        #expect(record?.stage == .accepted)
        #expect(record?.retryable == true)
    }

    // MARK: Task with confirmation

    @Test("Auftrag: Karte, Bestätigung, genau ein Aufruf mit genau dem Text, Antwort")
    func taskFlow() async throws {
        let lab = await EngineHarness()
        let text = "Baue in der Wetter-App eine Kartenansicht."
        let (id, out) = await lab.order(.orchestrator, .task, text)
        let card = try #require(out.confirmRequest)
        #expect(card.summary == text)
        #expect(await lab.fake.writes().isEmpty)

        let confirmed = await lab.confirm(card)
        #expect(confirmed.stages.contains(.relayed))
        let writes = await lab.fake.writes()
        #expect(writes.count == 1)
        #expect(writes.first?.tool == .task)
        #expect(writes.first?.text == text)

        await lab.fake.setPhase(CockpitReceipt(phase: .answered, answer: "Kartenansicht steht."), for: id)
        let later = await lab.engine.tick()
        #expect(later.replies.filter { $0.kind == .answer }.map(\.text) == ["Kartenansicht steht."])
        #expect(await lab.record(id)?.stage == .answered)

        // The same confirmation again changes nothing.
        let again = await lab.confirm(card)
        #expect(again.stages.allSatisfy { $0 != .relaying })
        #expect(await lab.fake.writes().count == 1)
    }

    @Test("Falscher Hash und abgelaufene Karte lösen nichts aus")
    func confirmationGuards() async throws {
        let lab = await EngineHarness()
        let (id, out) = await lab.order(.orchestrator, .task, "Export bauen")
        let card = try #require(out.confirmRequest)
        let wrong = await lab.confirm(card, hash: String(repeating: "0", count: 64))
        #expect(wrong.details.contains(CockpitRejection.wrongConfirmation.text))
        lab.clock.advance(301)
        let late = await lab.confirm(card)
        #expect(late.stages == [.expired])
        #expect(await lab.fake.writes().isEmpty)
        _ = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .expired)
    }

    // MARK: Note

    @Test("Hinweis geht mit dem aktuellen Thread an die Session")
    func noteUsesThread() async {
        let lab = await EngineHarness()
        await lab.fake.setWritePhase(.delivered)
        let (id, out) = await lab.order(map, .note, "Bitte zuerst die Tests.")
        #expect(out.stages.last == .answered)
        let note = await lab.fake.writes().first
        #expect(note?.tool == .note)
        #expect(note?.sessionID == CockpitDemo.mapSession)
        #expect(note?.threadID == CockpitDemo.mapThread)
        #expect(await lab.record(id)?.stage == .answered)
    }

    @Test("Thread-Ablehnung ohne neuen Thread endet sichtbar, ohne stille Umleitung")
    func noteThreadMismatch() async {
        let lab = await EngineHarness()
        await lab.fake.setFailure(.threadMismatch, for: .note)
        let (id, _) = await lab.order(map, .note, "Hinweis")
        #expect(await lab.record(id)?.stage == .failed)
        #expect(await lab.fake.writes().count == 1)
    }

    @Test("Unbekannte Session wird abgelehnt")
    func unknownSession() async {
        let lab = await EngineHarness()
        let (_, out) = await lab.order(.session("00000000-0000-4000-8000-000000000999"), .note, "Hallo")
        #expect(out.details.contains(CockpitRejection.unknownSession.text))
        #expect(await lab.fake.writes().isEmpty)
    }

    // MARK: Answer (N12)

    @Test("Antwort ohne Bezug geht, wenn genau eine Rückfrage offen ist")
    func answerSingleQuestion() async {
        let lab = await EngineHarness()
        let announced = await lab.engine.tick()
        #expect(announced.replies.contains { $0.kind == .question })
        let target = CockpitTarget(eventID: CockpitDemo.questionEvent, eventRevision: 1)
        let (id, out) = await lab.order(export, .answer, "Semikolon", target: target)
        let answer = await lab.fake.writes().first
        #expect(answer?.tool == .answer)
        #expect(answer?.eventID == CockpitDemo.questionEvent)
        #expect(answer?.eventRevision == 1)
        #expect(out.replies.contains { $0.kind == .questionClosed })
        #expect(await lab.record(id)?.stage != .failed)
    }

    @Test("Zwei offene Rückfragen ohne Bezug: ambiguous_target, nichts geraten")
    func answerAmbiguous() async {
        let lab = await EngineHarness()
        await lab.fake.setQuestions([
            CockpitQuestionRow(eventID: "q1", eventRevision: 1, sessionID: CockpitDemo.exportSession, title: "A", text: "A?"),
            CockpitQuestionRow(eventID: "q2", eventRevision: 1, sessionID: CockpitDemo.exportSession, title: "B", text: "B?"),
        ])
        _ = await lab.engine.tick()
        let (id, out) = await lab.order(export, .answer, "Ja", target: CockpitTarget(eventID: "q1", eventRevision: 1))
        #expect(out.details.contains(CockpitRejection.ambiguousTarget.text))
        #expect(await lab.fake.writes().isEmpty)
        #expect(await lab.record(id)?.stage == .failed)
    }

    @Test("Antwort als Matrix-Reply auf die Frage gilt nur, wenn Ziel und Reply übereinstimmen")
    func answerByReply() async {
        let lab = await EngineHarness()
        await lab.fake.setQuestions([
            CockpitQuestionRow(eventID: "q1", eventRevision: 1, sessionID: CockpitDemo.exportSession, title: "A", text: "A?"),
            CockpitQuestionRow(eventID: "q2", eventRevision: 4, sessionID: CockpitDemo.exportSession, title: "B", text: "B?"),
        ])
        _ = await lab.engine.tick()
        await lab.engine.recordQuestionEvent("q1", roomEventID: "$frage-q1")
        await lab.engine.recordQuestionEvent("q2", roomEventID: "$frage-q2")
        let (_, mismatch) = await lab.order(export, .answer, "Nein", target: CockpitTarget(eventID: "q2", eventRevision: 4),
                                            relatesTo: "$frage-q1")
        #expect(mismatch.details.contains(CockpitRejection.ambiguousTarget.text))
        #expect(await lab.fake.writes().isEmpty)
        _ = await lab.order(export, .answer, "Ja", target: CockpitTarget(eventID: "q2", eventRevision: 4),
                            relatesTo: "$frage-q2")
        #expect(await lab.fake.writes().map(\.eventID) == ["q2"])
    }

    @Test("Am Mac schon beantwortet: Rückfrage wird geschlossen")
    func answerGone() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.fake.setQuestions([])
        let out = await lab.engine.tick()
        #expect(out.replies.contains { $0.kind == .questionClosed })
        let (_, late) = await lab.order(export, .answer, "Komma",
                                        target: CockpitTarget(eventID: CockpitDemo.questionEvent, eventRevision: 1))
        // "Schon beantwortet", not an error (P5, §1.6).
        #expect(late.stages.last == .answered)
        #expect(late.details.contains(CockpitRejection.questionGone.text))
        #expect(await lab.fake.writes().isEmpty)
    }

    @Test("Antwort aus einer fremden Unterhaltung wird nicht zugestellt")
    func answerFromOtherConversation() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.engine.recordQuestionEvent(CockpitDemo.questionEvent, roomEventID: "$frage")
        let (_, out) = await lab.order(map, .answer, "Komma",
                                       target: CockpitTarget(eventID: CockpitDemo.questionEvent, eventRevision: 1),
                                       relatesTo: "$frage")
        #expect(out.details.contains(CockpitRejection.ambiguousTarget.text))
        #expect(await lab.fake.writes().isEmpty)
    }

    @Test("N12 vor dem Speichern: ein gleichzeitiger Tick stellt keine ungeprüfte Antwort zu")
    func answerRaceWithTick() async {
        // Two open questions and no reply: the answer is ambiguous and must never reach the Cockpit, even when
        // a tick runs while the ingest waits on the store (actor reentrancy, review F1).
        for _ in 0..<40 {
            let lab = await EngineHarness()
            await lab.fake.setQuestions([
                CockpitQuestionRow(eventID: "q1", eventRevision: 1, sessionID: CockpitDemo.exportSession,
                                   title: "A", text: "A?"),
                CockpitQuestionRow(eventID: "q2", eventRevision: 1, sessionID: CockpitDemo.exportSession,
                                   title: "B", text: "B?"),
            ])
            _ = await lab.engine.tick()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { _ = await lab.order(export, .answer, "Ja", target: CockpitTarget(eventID: "q1", eventRevision: 1)) }
                for _ in 0..<8 { group.addTask { _ = await lab.engine.tick() } }
            }
            #expect(await lab.fake.writes().isEmpty)
        }
    }

    // MARK: Stop and goal

    @Test("N11: Die Bestätigungskarte nennt keine gespeicherte Bezeichnung mit Pfad")
    func stopSummaryIsFiltered() async throws {
        let lab = await EngineHarness()
        // Neither list names the session again (#65: `cockpit_sessions` renames too), so no refresh rewrites its
        // stored label before the card is built.
        await lab.fake.setSessions([])
        _ = await lab.engine.tick()
        await lab.fake.setTasks([])
        await lab.store.mutate { $0.conversations[map.rawValue]?.subtitle = "/Volumes/Labor/wetter lesen" }
        let (_, out) = await lab.order(map, .stop)
        let card = try #require(out.confirmRequest)
        #expect(card.summary.hasPrefix("Session stoppen: Wolkenatelier · Wolkenatelier · "))
        #expect(!card.summary.contains("/Volumes"))
    }

    @Test("Stopp ohne Projektnamen behält den Rückfalltext")
    func stopWithoutProjectName() async throws {
        let lab = await EngineHarness()
        await lab.fake.setTasks([CockpitTaskRow(taskID: "labor-ohne-namen", sessionID: CockpitDemo.mapSession,
                                               accountID: "labor-konto", threadID: CockpitDemo.mapThread,
                                               objective: "Vorschau bauen", phase: "working")])
        let (_, out) = await lab.order(map, .stop)
        let card = try #require(out.confirmRequest)
        #expect(card.summary == "Session stoppen: Projekt unbekannt · Vorschau bauen")
    }

    @Test("Stopp: Karte mit Sessiontitel, nach Bestätigung mit Konto und Thread aus den Aufgaben")
    func stopFlow() async throws {
        let lab = await EngineHarness()
        let (_, out) = await lab.order(map, .stop)
        let card = try #require(out.confirmRequest)
        #expect(card.summary == "Session stoppen: Wolkenatelier · Wetter-App: Kartenansicht mit Regenradar")
        #expect(await lab.fake.writes().isEmpty)
        _ = await lab.confirm(card)
        let stop = await lab.fake.writes().first
        #expect(stop?.tool == .stop)
        #expect(stop?.accountID == "0a1b2c3d-0000-4000-8000-00000000a001")
        #expect(stop?.threadID == CockpitDemo.mapThread)
    }

    @Test("Ziel: Karte zeigt den Text, Aufruf nach Bestätigung")
    func goalFlow() async throws {
        let lab = await EngineHarness()
        let (_, out) = await lab.order(map, .goal, "Radar zuerst für Deutschland")
        let card = try #require(out.confirmRequest)
        #expect(card.summary.contains("Radar zuerst für Deutschland"))
        _ = await lab.confirm(card)
        let goal = await lab.fake.writes().first
        #expect(goal?.tool == .goal)
        #expect(goal?.text == "Radar zuerst für Deutschland")
    }

    // MARK: Watches

    @Test("Wache: Altbestand ist Grundlinie, ein neuer Abschluss meldet genau einmal das Fazit")
    func watchFires() async {
        let lab = await EngineHarness()
        await lab.fake.setPageSize(1)
        let old = (0..<3).map { index in
            CockpitCompletionRow(delegationID: "alt-\(index)", sessionID: CockpitDemo.mapSession, result: "erfolg",
                                 summary: "alt", title: "alt", endedAt: lab.clock.now.addingTimeInterval(-90_000 - Double(index)))
        }
        await lab.fake.setTasks([CockpitTaskRow(taskID: "t", sessionID: CockpitDemo.mapSession,
                                                accountID: "0a1b2c3d-0000-4000-8000-00000000a001",
                                                threadID: CockpitDemo.mapThread, objective: "Wetter-App", phase: "working")])
        await lab.fake.setCompletions(old)
        let (id, out) = await lab.order(map, .watch, target: CockpitTarget(watchDays: 7))
        #expect(out.stages.last == .relayed)
        #expect(await lab.store.load().watches.first?.baseline.count == 3)
        lab.clock.advance(60)
        #expect(await lab.engine.tick().replies.filter { $0.kind == .completion }.isEmpty)

        let ende = lab.clock.now
        await lab.fake.setCompletions(old + [CockpitCompletionRow(
            delegationID: "neu", sessionID: CockpitDemo.mapSession, result: "erfolg", summary: "Radar steht.",
            title: "Radar", endedAt: ende)])
        lab.clock.advance(60)
        let fired = await lab.engine.tick()
        #expect(fired.replies.filter { $0.kind == .completion }.map(\.text) == ["Fertig (erfolg). Fazit: Radar steht."])
        // The card carries the end of the session, not the tick that read it (#65).
        #expect(fired.replies.filter { $0.kind == .completion }.map(\.at) == [ende])
        #expect(fired.stages.contains(.answered))
        #expect(await lab.record(id)?.stage == .answered)
        lab.clock.advance(60)
        #expect(await lab.engine.tick().replies.filter { $0.kind == .completion }.isEmpty)
    }

    @Test("Wache: „schon fertig“ nur nach dem aktuellen Zielstart")
    func watchAlreadyDone() async {
        let lab = await EngineHarness()
        // Demo goal start is two hours ago; a completion one hour ago counts, one day ago does not.
        await lab.fake.setCompletions([CockpitCompletionRow(
            delegationID: "vorher", sessionID: CockpitDemo.mapSession, result: "erfolg", summary: "alt",
            title: "alt", endedAt: lab.clock.now.addingTimeInterval(-86_400))])
        let (_, before) = await lab.order(map, .watch)
        #expect(before.replies.isEmpty)
        await lab.fake.setCompletions([CockpitCompletionRow(
            delegationID: "jetzt", sessionID: CockpitDemo.mapSession, result: "teilweise", summary: "halb",
            title: "x", endedAt: lab.clock.now.addingTimeInterval(-3_600))])
        let (_, done) = await lab.order(map, .watch)
        #expect(done.replies.first?.text.hasPrefix("Ist schon fertig (teilweise)") == true)
    }

    // MARK: Reachability and receipts

    @Test("Cockpit zu: Auftrag bleibt angenommen, nichts geschrieben; danach zugestellt")
    func cockpitClosed() async {
        let lab = await EngineHarness()
        await lab.fake.setFailure(.notRunning, for: .tasks)
        await lab.fake.setWritePhase(.delivered)
        let (id, out) = await lab.order(map, .note, "Hinweis")
        #expect(out.stages == [.accepted, .accepted])
        #expect(await lab.fake.writes().isEmpty)
        #expect(await lab.engine.currentStatus().cockpit == .notRunning)
        await lab.fake.setFailure(nil, for: .tasks)
        lab.clock.advance(30)
        _ = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .answered)
        #expect(await lab.fake.writes().count == 1)
    }

    @Test("REQUEST_NOT_FOUND aus relayed wird unbekannt, aus relaying genau einmal neu gesendet")
    func requestNotFound() async throws {
        let lab = await EngineHarness()
        let (id, out) = await lab.order(.orchestrator, .task, "Bauen")
        _ = await lab.confirm(try #require(out.confirmRequest))
        await lab.fake.forget(id)
        _ = await lab.engine.tick()
        #expect(await lab.record(id)?.stage == .unknown)

        // After a crash between `relaying` and the receipt: read first, resend once.
        let crashed = UUID().uuidString.lowercased()
        await lab.store.mutate { state in
            var record = CockpitRequestRecord(requestID: crashed, conversation: .orchestrator, intent: .task,
                                              text: "Nach Absturz", stage: .relaying, sentAt: lab.clock.now, now: lab.clock.now)
            record.confirmed = true
            state.requests[crashed] = record
        }
        _ = await lab.engine.tick()
        #expect(await lab.fake.writes().filter { $0.requestID == crashed }.count == 1)
        #expect(await lab.record(crashed)?.resentAfterNotFound == true)
    }

    // MARK: Intake

    @Test("Gleiche Ereignis- oder Request-ID wirkt nur einmal")
    func idempotent() async {
        let lab = await EngineHarness()
        await lab.fake.setWritePhase(.delivered)
        let id = UUID().uuidString.lowercased()
        _ = await lab.order(map, .note, "Einmal", requestID: id, eventID: "$gleich")
        _ = await lab.order(map, .note, "Einmal", requestID: id, eventID: "$gleich")
        let (_, repeated) = await lab.order(map, .note, "Einmal", requestID: id)
        #expect(repeated.stages == [.answered])
        #expect(await lab.fake.writes().count == 1)
    }

    @Test("Zwanzig je Gespräch und Stunde, danach Ablehnung")
    func rateLimit() async {
        let lab = await EngineHarness()
        for index in 0..<20 { _ = await lab.order(map, .note, "Hinweis \(index)") }
        let (_, out) = await lab.order(map, .note, "zu viel")
        #expect(out.details.contains(CockpitRejection.rateLimited.text))
    }

    @Test("Älter als 24 Stunden verfällt ohne Aufruf")
    func stale() async {
        let lab = await EngineHarness()
        let (_, out) = await lab.order(map, .note, "alt", sentAt: lab.clock.now.addingTimeInterval(-25 * 3_600))
        #expect(out.stages == [.expired])
        #expect(await lab.fake.writes().isEmpty)
    }

    @Test("Nicht vertrauenswürdige Ereignisse wirken nie", arguments: [
        CockpitShield.unverifiedIdentity, .unknownDevice, .verificationViolation, .authenticityNotGuaranteed,
    ])
    func untrusted(_ shield: CockpitShield) async {
        let lab = await EngineHarness()
        await lab.fake.setWritePhase(.delivered)
        let event = CockpitOrderEvent(conversation: map, intent: .note, text: "Hinweis", sentAt: lab.clock.now)
        let out = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(event), shield: shield))
        #expect(out.stages == [.failed])
        #expect(await lab.fake.writes().isEmpty)
    }

    @Test("#39: Eine geänderte Identität meldet recouple und ruft nichts auf, auch vom gepinnten Gerät")
    func identityChangedAsksForRecoupling() async {
        let lab = await EngineHarness()
        await lab.fake.setWritePhase(.delivered)
        let event = CockpitOrderEvent(conversation: map, intent: .note, text: "Hinweis", sentAt: lab.clock.now)
        let out = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(event),
                                                    shield: .verificationViolation))
        #expect(out.contains { if case .status(let status) = $0 { status.service == .recouple } else { false } })
        #expect(out.details == [CockpitRejection.identityChanged.text])
        #expect(await lab.fake.writes().isEmpty)
        #expect(await lab.engine.currentStatus().service == .recouple)
    }

    @Test("#39: Nach dem Identitätswechsel stellt der Tick einen schon angenommenen Auftrag nicht zu, nach neuer Kopplung schon")
    func tickRelaysNothingWhileIdentityChanged() async {
        let lab = await EngineHarness()
        // Accepted while the Cockpit was closed; it would go out with the next tick.
        await lab.fake.setFailure(.notRunning, for: .tasks)
        await lab.fake.setWritePhase(.delivered)
        let (id, _) = await lab.order(map, .note, "Hinweis")
        await lab.fake.setFailure(nil, for: .tasks)
        lab.clock.advance(30)
        let out = await lab.engine.tick(identityChanged: true)
        #expect(await lab.fake.writes().isEmpty)
        #expect(await lab.record(id)?.stage == .accepted)
        #expect(out.replies.isEmpty)
        #expect(out.contains { if case .status(let status) = $0 { status.service == .recouple } else { false } })
        #expect(await lab.engine.currentStatus().service == .recouple)
        // Coupled again (or the one reading was wrong): the order goes out and the status no longer asks for a
        // coupling.
        lab.clock.advance(30)
        _ = await lab.engine.tick()
        #expect(await lab.fake.writes().count == 1)
        #expect(await lab.record(id)?.stage == .answered)
        #expect(await lab.engine.currentStatus().service == .running)
    }

    @Test("#39: Nach dem Identitätswechsel meldet auch eine Wache nichts in den Raum")
    func watchStaysSilentWhileIdentityChanged() async {
        let lab = await EngineHarness()
        await lab.fake.setTasks([CockpitTaskRow(taskID: "t", sessionID: CockpitDemo.mapSession,
                                                accountID: "0a1b2c3d-0000-4000-8000-00000000a001",
                                                threadID: CockpitDemo.mapThread, objective: "Wetter-App", phase: "working")])
        await lab.fake.setCompletions([])
        let (id, _) = await lab.order(map, .watch, target: CockpitTarget(watchDays: 7))
        lab.clock.advance(60)
        await lab.fake.setCompletions([CockpitCompletionRow(
            delegationID: "neu", sessionID: CockpitDemo.mapSession, result: "erfolg", summary: "Radar steht.",
            title: "Radar", endedAt: lab.clock.now)])
        lab.clock.advance(60)
        #expect(await lab.engine.tick(identityChanged: true).replies.isEmpty)
        #expect(await lab.record(id)?.stage == .relayed)
        lab.clock.advance(60)
        #expect(await lab.engine.tick().replies.filter { $0.kind == .completion }.count == 1)
    }

    @Test("#39: Meldet der Transport eine geänderte Identität, stellt der Tick des Dienstes nichts zu")
    func serviceAsksTheTransportBeforeEveryTick() async {
        let lab = await EngineHarness()
        await lab.fake.setFailure(.notRunning, for: .tasks)
        await lab.fake.setWritePhase(.delivered)
        _ = await lab.order(map, .note, "Hinweis")
        await lab.fake.setFailure(nil, for: .tasks)
        let room = ResetRoom()
        let service = CockpitService(engine: lab.engine, transport: room, tickInterval: .seconds(3_600))
        lab.clock.advance(30)
        await service.tick()
        #expect(await lab.fake.writes().isEmpty)
        #expect(await room.published == [CockpitEventType.status])
        await room.couple()
        lab.clock.advance(30)
        await service.tick()
        #expect(await lab.fake.writes().count == 1)
    }

    @Test("Unlesbarer Speicher: keine Aufträge, Status store_failed")
    func storeUnreadable() async {
        let lab = await EngineHarness(prepare: { directory in
            try? Data("kaputt".utf8).write(to: directory.appendingPathComponent("zustand.bin"))
        })
        let event = CockpitOrderEvent(conversation: map, intent: .note, text: "Hinweis", sentAt: lab.clock.now)
        let out = await lab.engine.ingest(lab.facts(CockpitEventType.order, CockpitCoding.string(event)))
        #expect(out.contains { if case .status(let status) = $0 { status.service == .storeFailed } else { false } })
        #expect(out.stages == [.failed])
        #expect(await lab.fake.callsSnapshot().isEmpty)
    }

    @Test("N11: Raumereignisse enthalten keine Konto- oder Thread-IDs")
    func noInternalIDsInRoom() async throws {
        let lab = await EngineHarness()
        var all: [CockpitOutbound] = await lab.engine.tick()
        let (_, stop) = await lab.order(map, .stop)
        all += stop
        all += await lab.confirm(try #require(stop.confirmRequest))
        all += await lab.order(map, .note, "Hinweis").1
        all += await lab.order(map, .watch).1
        all += await lab.engine.tick()
        let bodies = all.map(\.body).joined(separator: "\n")
        for secret in ["0a1b2c3d-0000-4000-8000-00000000a001", "0a1b2c3d-0000-4000-8000-00000000a002",
                       CockpitDemo.mapThread, CockpitDemo.exportThread, "labor-aufgabe-1"] {
            #expect(!bodies.contains(secret), "\(secret) im Raum")
        }
    }
}

/// A usable room whose owner reset the identity after the coupling, until `couple()`.
private actor ResetRoom: CockpitTransport {
    private(set) var published: [String] = []
    private var changed = true

    func couple() { changed = false }
    func identityChanged() async -> Bool { changed }
    func publish(_ outbound: CockpitOutbound) async throws -> String? {
        published.append(outbound.eventType)
        return "$reset-\(published.count)"
    }

    nonisolated func events() -> AsyncStream<CockpitEventFacts> { AsyncStream { $0.finish() } }
    func roomFacts() async -> CockpitRoomFacts? { LabRoom.usableRoom }
    func stop() async {}
}
