import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

private actor TerminalProbe: CockpitTerminalPort {
    var rows: [TerminalSnapshot] = []
    private(set) var deliveries: [TerminalSend] = []
    func show(_ rows: [TerminalSnapshot]) { self.rows = rows }
    func snapshot() -> [TerminalSnapshot] { rows }
    func receipt(_ request: String) -> String { "accepted" }
    func send(_ message: TerminalSend) -> String {
        deliveries.append(message)
        return "accepted"
    }
}

@Suite("Pling · Terminal-Sessions")
struct CockpitTerminalTests {
    private let id = "49928f3b-21a6-4385-b532-4d3e60be440b"
    private func session(_ now: Date, status: String = "busy", ended: Date? = nil,
                         questions: [TerminalSnapshot.Question] = [], report: TerminalSnapshot.Report? = nil,
                         provider: String = "Codex", started: TimeInterval? = nil) -> TerminalSnapshot {
        .init(id: id, project: "Wolkenatelier", provider: provider, status: status, run: "lauf",
              started: started ?? now.timeIntervalSince1970 - 20, ended: ended?.timeIntervalSince1970, questions: questions,
              report: report)
    }

    @Test("Halbstundengrenzen und kurzer Abschluss, kein Doppelversand")
    func bounds() async {
        let adapter = TerminalProbe()
        let h = await EngineHarness { $0.terminals = adapter }
        defer { try? FileManager.default.removeItem(at: h.directory) }
        h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) - 1)
        let start = h.clock.now
        await adapter.show([session(start)])
        func sent() async -> [CockpitReplyEvent] {
            await h.engine.tick().replies.filter { $0.conversation.sessionID == id }
        }
        #expect(await sent().isEmpty)
        h.clock.advance(1)
        #expect(await sent().count == 1)
        #expect(await sent().isEmpty)
        h.clock.advance(1800)
        #expect(await sent().count == 1)
        await adapter.show([session(start, status: "idle", ended: h.clock.now)])
        #expect(await sent().first?.kind == .completion)
        #expect(await sent().isEmpty)
        h.clock.advance(100)
        let short = TerminalSnapshot(id: id, project: "Wolkenatelier", provider: "Codex", status: "idle",
                                     run: "kurz", started: h.clock.now.timeIntervalSince1970 - 2,
                                     ended: h.clock.now.timeIntervalSince1970, questions: [])
        await adapter.show([short])
        #expect(await sent().first?.kind == .completion)
    }

    private func terminalHarness(_ adapter: TerminalProbe) async -> EngineHarness {
        let harness = await EngineHarness { $0.terminals = adapter }
        // The default demo also publishes an unrelated export question on the first tick.
        await harness.fake.setQuestions([])
        return harness
    }

    @Test("Frische Codex-Berichte ersetzen die Halbzeitmeldung nur einmal")
    func reports() async {
        let adapter = TerminalProbe()
        let h = await terminalHarness(adapter)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))
        let now = h.clock.now
        let report = TerminalSnapshot.Report(at: now.timeIntervalSince1970, text: "PLING-Bericht · Arbeite am Test.")
        await adapter.show([session(now, report: report)])
        let first = await h.engine.tick().replies
        #expect(first.map(\.text) == [report.text])
        #expect(first.allSatisfy { $0.kind == .answer && $0.conversation.sessionID == id })
        #expect((await h.engine.tick()).replies.isEmpty)

        h.clock.advance(1800)
        let repeated = await h.engine.tick().replies
        #expect(repeated.count == 1)
        #expect(repeated.first?.text.contains("Arbeitet seit") == true)
    }

    @Test("Alte oder unzulässige Berichte fallen auf die Aktivitätsmeldung zurück")
    func rejectsInvalidReports() async {
        let cases: [(String, (TimeInterval, TimeInterval) -> TerminalSnapshot.Report, String)] = [
            ("alt", { now, _ in TerminalSnapshot.Report(at: now - 181, text: "PLING-Bericht · Alt.") }, "Codex"),
            ("zu frueh", { _, started in TerminalSnapshot.Report(at: started - 1, text: "PLING-Bericht · Zu früh.") }, "Codex"),
            ("zukunft", { now, _ in TerminalSnapshot.Report(at: now + 6, text: "PLING-Bericht · Zukunft.") }, "Codex"),
            ("lang", { now, _ in TerminalSnapshot.Report(at: now, text: "PLING-Bericht · " + String(repeating: "x", count: 601)) }, "Codex"),
            ("adresse", { now, _ in TerminalSnapshot.Report(at: now, text: "PLING-Bericht · ~/.config/privat") }, "Codex"),
            ("credential", { now, _ in TerminalSnapshot.Report(at: now, text: "PLING-Bericht · password: beispiel") }, "Codex"),
            ("praefix", { now, _ in TerminalSnapshot.Report(at: now, text: "Bericht · Falsch.") }, "Codex"),
            ("provider", { now, _ in TerminalSnapshot.Report(at: now, text: "PLING-Bericht · Nicht Codex.") }, "OpenCode"),
        ]
        for (_, makeReport, provider) in cases {
            let adapter = TerminalProbe()
            let h = await terminalHarness(adapter)
            defer { try? FileManager.default.removeItem(at: h.directory) }
            h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))
            let now = h.clock.now
            let started = now.timeIntervalSince1970 - 20
            await adapter.show([session(now, report: makeReport(now.timeIntervalSince1970, started), provider: provider)])
            let replies = await h.engine.tick().replies
            #expect(replies.count == 1)
            #expect(replies.first?.text.contains("Arbeitet seit") == true)
        }
    }

    @Test("Berichtsgrenzen sind inklusive")
    func reportBounds() async {
        let prefix = "PLING-Bericht · "
        let cases: [(TimeInterval, TimeInterval, String)] = [
            (-180, -200, prefix + String(repeating: "x", count: 600 - prefix.count)),
            (5, -20, prefix + "Noch rechtzeitig."),
        ]
        for (offset, startOffset, text) in cases {
            let adapter = TerminalProbe()
            let h = await terminalHarness(adapter)
            defer { try? FileManager.default.removeItem(at: h.directory) }
            h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))
            let now = h.clock.now
            let report = TerminalSnapshot.Report(at: now.timeIntervalSince1970 + offset, text: text)
            await adapter.show([session(now, report: report, started: now.timeIntervalSince1970 + startOffset)])
            #expect((await h.engine.tick()).replies.map(\.text) == [text])
        }
    }

    @Test("Ein frischer Bericht darf auch eine wartende Codex-Session markieren")
    func waitingReport() async {
        let adapter = TerminalProbe()
        let h = await terminalHarness(adapter)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))
        h.clock.advance(180) // Reports can arrive after the automatic heartbeat window.
        let now = h.clock.now
        let report = TerminalSnapshot.Report(at: now.timeIntervalSince1970, text: "PLING-Bericht · Warte auf Rückfrage.")
        await adapter.show([session(now, status: "waiting", report: report)])
        #expect((await h.engine.tick()).replies.map(\.text) == [report.text])
    }

    @Test("Nachricht und Antwort sind an Session, Lauf und Frage gebunden")
    func routing() async {
        let adapter = TerminalProbe()
        let h = await EngineHarness { $0.terminals = adapter }
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let dest = CockpitConversationID.session(id)
        let q = TerminalSnapshot.Question(id: "terminal:1", text: "Format?", options: ["CSV", "JSON"])
        await adapter.show([session(h.clock.now, questions: [q])])
        let first = await h.engine.tick()
        #expect(first.replies.contains { $0.question?.options == q.options })
        await adapter.show([])
        _ = await h.engine.tick()
        #expect(await h.engine.currentStatus().open?.contains(q.id) == true)
        await adapter.show([session(h.clock.now, questions: [q])])
        _ = await h.engine.tick()
        var target = CockpitTarget()
        target.binding = "alt"
        #expect(await h.order(dest, .note, "Hallo", target: target).1.stages.last == .failed)
        target.binding = "lauf"
        let direct = await h.order(dest, .note, "Hallo", target: target)
        #expect(direct.1.stages.last == .answered)
        _ = await h.order(dest, .note, "Hallo", target: target, requestID: direct.0)
        await h.engine.recordQuestionEvent(q.id, roomEventID: "$frage")
        let answer = CockpitTarget(eventID: q.id, eventRevision: 1)
        _ = await h.order(.session(CockpitDemo.exportSession), .answer, "JSON", target: answer, relatesTo: "$frage")
        _ = await h.order(dest, .answer, "CSV", target: answer, relatesTo: "$frage")
        _ = await h.order(dest, .answer, "JSON", target: answer, relatesTo: "$frage")
        let sent = await adapter.deliveries
        #expect(sent.map(\.text) == ["Hallo", "CSV"])
        #expect(sent.last?.event == q.id)
        #expect(sent.allSatisfy { $0.id == id })
        _ = await h.engine.tick(identityChanged: true)
        #expect(await h.order(dest, .note, "Nicht senden", target: target).1.stages.last == .failed)
        #expect(await adapter.deliveries.count == 2)
    }
}

@MainActor
@Test("Die Session erhält nur ihren Entwurf und der Orchestrator behält seinen")
func terminalDrafts() async throws {
    let model = await CockpitDemo.model()
    let sender = CockpitRecordingSender()
    model.attachSender(sender)
    let target = try #require(model.recipients.first)
    let other = try #require(model.recipients.last)
    let key = CockpitConversationID.session(target.id).rawValue
    let second = CockpitConversationID.session(other.id).rawValue
    model.drafts = [key: "Nur Codex", second: "Nur Claude", "orchestrator": "Auftrag"]
    await model.direct("Nur Codex", to: target)
    let sent = try #require(sender.sent.first)
    let order = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(sent.body.utf8))
    #expect(order.conversation.sessionID == target.id)
    #expect(order.target?.binding == target.run)
    #expect(model.drafts[key] == "")
    #expect(model.drafts[second] == "Nur Claude")
    #expect(model.drafts["orchestrator"] == "Auftrag")
    #expect(model.chatMessages.contains { $0.message.requestID == order.requestID })
}

@MainActor
@Test("Die direkte Zielwahl bleibt gerätelokal und laufgebunden")
func selectedRecipientStaysLocalAndRunBound() async throws {
    let model = await CockpitDemo.model()
    let target = try #require(model.recipients.first)
    model.selectRecipient(target)
    #expect(model.selectedRecipient == target)
    #expect(model.selectedRecipientIsCurrent)

    let restarted = CockpitRecipient(id: target.id, project: target.project, provider: target.provider,
                                     status: target.status, run: target.run + "-neu")
    model.selectRecipient(restarted)
    #expect(model.selectedRecipient == restarted)
    #expect(!model.selectedRecipientIsCurrent)
}

@MainActor
@Test("Kopplungs- oder Kontowechsel übernimmt kein ausgewähltes Ziel")
func selectedRecipientClearsOnCouplingChange() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-recipient-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage())
    let model = CockpitModel(store: store)
    let registration = CockpitRegistration(roomID: LabRoom.roomID, serviceUserID: LabRoom.serviceUserID,
                                           servicePin: LabRoom.servicePin)
    let recipient = CockpitRecipient(id: "49928f3b-21a6-4385-b532-4d3e60be440b", project: "Projekt",
                                     provider: "Codex", status: "busy", run: "lauf")
    model.attachMirror(userID: LabRoom.userID, registration: registration)
    model.selectRecipient(recipient)
    model.attachMirror(userID: LabRoom.userID, registration: registration)
    #expect(model.selectedRecipient == recipient)

    let otherDevice = CockpitModel(store: store)
    otherDevice.attachMirror(userID: LabRoom.userID, registration: registration)
    #expect(otherDevice.selectedRecipient == nil)

    model.attachMirror(userID: "@other:lab.invalid", registration: registration)
    #expect(model.selectedRecipient == nil)

    // A brief failed room check keeps the choice (#104); another account after it still does not inherit it.
    model.attachMirror(userID: LabRoom.userID, registration: registration)
    model.selectRecipient(recipient)
    model.attachMirror(userID: LabRoom.userID, registration: nil)
    #expect(!model.selectedRecipientIsCurrent)
    model.attachMirror(userID: LabRoom.userID, registration: registration)
    #expect(model.selectedRecipient == recipient)
    model.attachMirror(userID: LabRoom.userID, registration: nil)
    model.attachMirror(userID: "@other:lab.invalid", registration: registration)
    #expect(model.selectedRecipient == nil)
}

@Test("Nur das bestätigte Gerät kann den Status samt offenen Karten erneut abrufen")
func trustedRefresh() async {
    let h = await EngineHarness()
    defer { try? FileManager.default.removeItem(at: h.directory) }
    let initial = await h.engine.tick()
    let old = CockpitCoding.string(CockpitRefresh(at: h.clock.now.addingTimeInterval(-120)))
    _ = await h.engine.ingest(h.facts(CockpitEventType.refresh, old))
    let body = CockpitCoding.string(CockpitRefresh(at: h.clock.now))
    _ = await h.engine.ingest(h.facts(CockpitEventType.refresh, body, device: LabRoom.servicePin))
    #expect(await !h.engine.refreshRequested)
    _ = await h.engine.ingest(h.facts(CockpitEventType.refresh, body))
    #expect(await h.engine.refreshRequested)
    let next = await h.engine.tick()
    #expect(next.contains { if case .status = $0 { true } else { false } })
    let ids = next.replies.compactMap { $0.question?.eventID }
    #expect(!ids.isEmpty && ids == initial.replies.compactMap { $0.question?.eventID })
    #expect(await h.fake.writes().isEmpty)
    _ = await h.engine.ingest(h.facts(CockpitEventType.refresh, body))
    #expect(await !h.engine.refreshRequested)
}

@MainActor
@Test("Beim Warten bleiben alte Karten im Speicher, aber keine Frage oder Freigabe ist auswählbar")
func waitingForStatus() async throws {
    let model = await CockpitDemo.model(waiting: true)
    let saved = try #require(model.state.openQuestions.first)
    #expect(!model.state.pending.isEmpty)
    #expect(model.currentQuestions(.orchestrator).isEmpty)
    #expect(model.pending(.orchestrator).isEmpty)
    #expect(model.offenAnzahl == 0)
    #expect(!model.hasCurrentStatus)
    #expect(await !model.answer("Ja", to: saved, in: .orchestrator))
}

@MainActor
@Test("Die iPhone-Aktualisierung fragt nur den Status ab und erteilt keinen Auftrag")
func refreshDoesNotSendOrders() async throws {
    let lab = await EngineHarness()
    defer { try? FileManager.default.removeItem(at: lab.directory) }
    let sender = CockpitRecordingSender()
    let clock = lab.clock
    let store = CockpitStore(paths: CockpitPaths(directory: lab.directory.appendingPathComponent("app")),
                             secrets: MemorySecretStorage(), now: { clock.now })
    let mirror = CockpitMirror(store: store, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                               roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
    let model = CockpitModel(store: store, mirror: mirror, sender: sender, isConfigured: true, now: { clock.now })
    await model.requestStatus()
    await model.requestStatus(force: true)
    #expect(sender.sent.map(\.type) == [CockpitEventType.refresh])
    #expect(!model.canCompose && model.waitingForStatus)
    let query = try #require(sender.sent.first)
    _ = await lab.engine.ingest(lab.facts(query.type, query.body))
    for event in await lab.engine.tick() {
        await model.ingest(lab.facts(event.eventType, event.body, device: LabRoom.servicePin,
                                     sender: LabRoom.serviceUserID))
    }
    #expect(model.hasCurrentStatus && !model.waitingForStatus)
    #expect(model.currentQuestions(.orchestrator).count == 1)
    clock.advance(CockpitModel.heartbeatStale + 1)
    #expect(model.currentQuestions(.orchestrator).isEmpty)
    #expect(model.openQuestions(.orchestrator).count == 1)
    #expect(await lab.fake.writes().isEmpty)
}
