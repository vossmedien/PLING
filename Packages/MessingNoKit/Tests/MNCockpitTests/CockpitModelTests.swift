import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

@MainActor
@Suite("Cockpit-Chat in der App")
struct CockpitModelTests {
    /// Waits until the loop has settled; the service works on its own tasks.
    private func settle(_ live: CockpitDemo.Live, until condition: () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            await live.service.tick()
            await live.model.refresh()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("Ganzer Weg: Auftrag aus der App, Karte, Bestätigung, Antwort im Spiegel")
    func taskLoop() async throws {
        let live = await CockpitDemo.live(tick: .seconds(60))
        defer { Task { await live.service.stop() } }
        await live.model.open()
        await settle(live) { live.model.canCompose }
        #expect(live.model.canCompose)
        await live.model.sendAsTask("Baue die Kartenansicht.")
        await settle(live) { !live.model.pending(.orchestrator).isEmpty }
        let card = try #require(live.model.pending(.orchestrator).first)
        #expect(card.summary == "Baue die Kartenansicht.")
        #expect(await live.cockpit.writes().isEmpty)

        await live.model.confirm(card)
        await settle(live) { live.model.state.requests[card.requestID]?.stage == .relayed }
        #expect(await live.cockpit.writes().map(\.text) == ["Baue die Kartenansicht."])

        await live.cockpit.setPhase(CockpitReceipt(phase: .answered, answer: "Steht."), for: card.requestID)
        await settle(live) { live.model.messages(.orchestrator).contains { $0.kind == .answer } }
        #expect(live.model.messages(.orchestrator).contains { $0.text == "Steht." })
        #expect(live.model.state.requests[card.requestID]?.stage == .answered)
        #expect(live.model.state.requests[card.requestID]?.stageTimes[CockpitStage.answered.rawValue] != nil)
    }

    @Test("Ganzer Weg: Rückfrage erscheint, Antwort per Reply schließt sie")
    func answerLoop() async throws {
        let live = await CockpitDemo.live(tick: .seconds(60))
        defer { Task { await live.service.stop() } }
        await settle(live) { !live.model.state.openQuestions.isEmpty }
        let question = try #require(live.model.state.openQuestions.first)
        #expect(question.roomEventID != nil)
        await live.model.answer("Semikolon", to: question, in: .session(question.sessionID))
        await settle(live) { live.model.state.openQuestions.isEmpty }
        let answer = await live.cockpit.writes().first
        #expect(answer?.tool == .answer)
        #expect(answer?.text == "Semikolon")
        let sent = await live.room.timeline.last { $0.sender == LabRoom.userID }
        #expect(sent?.relatesTo == question.roomEventID)
    }

    @Test("Cockpit-Hauptchat: Session-Rückfrage bleibt beim Optionsklick eindeutig gebunden")
    func answerFromCockpit() async throws {
        let live = await CockpitDemo.live(tick: .seconds(60))
        defer { Task { await live.service.stop() } }
        await settle(live) { !live.model.openQuestions(.orchestrator).isEmpty }
        let question = try #require(live.model.openQuestions(.orchestrator).first)
        let option = try #require(question.info.options.first)
        await live.model.open()
        await settle(live) { live.model.canCompose }
        #expect(live.model.canCompose)
        await live.model.answer(option, to: question, in: .orchestrator)
        await settle(live) { live.model.openQuestions(.orchestrator).isEmpty }
        let answer = try #require(await live.cockpit.writes().first)
        #expect(answer.tool == .answer)
        #expect(answer.text == option)
        #expect(answer.eventID == question.info.eventID)
        #expect(answer.eventRevision == question.info.eventRevision)
        let sent = try #require(await live.room.timeline.last { $0.sender == LabRoom.userID })
        #expect(sent.relatesTo == question.roomEventID)
        let order = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(sent.body.utf8))
        #expect(order.conversation == .session(question.sessionID))
        #expect(live.model.pending(.orchestrator).isEmpty)
    }

    @Test("Ersetzte und erledigte Fragen werden auch aus dem Cockpit-Hauptchat nicht beantwortet")
    func answerFromCockpitRejectsStaleCard() async throws {
        let (model, store, sender) = await seeded(at: Date())
        let question = try #require(model.openQuestions(.orchestrator).first)
        await store.mutate { $0.questions[question.info.eventID]?.info.eventRevision += 1 }
        await model.refresh()
        model.drafts["orchestrator"] = "Komma"
        let staleSent = await model.answer("Komma", to: question, in: .orchestrator, fromComposer: true)
        #expect(!staleSent)
        #expect(sender.sent.isEmpty)
        #expect(model.error?.contains("geändert") == true)
        #expect(model.drafts["orchestrator"] == "Komma")
        let revised = try #require(model.openQuestions(.orchestrator).first)
        await store.mutate { $0.questions[question.info.eventID]?.open = false }
        await model.refresh()
        await model.answer("Komma", to: revised, in: .orchestrator)
        #expect(sender.sent.isEmpty)
    }

    @Test("Hauptchat: Optionsklick erhält beide Entwürfe, Freitext leert nur seinen Ursprung")
    func answerDraftsFollowComposer() async throws {
        let (model, store, sender) = await seeded(at: Date())
        let question = try #require(model.openQuestions(.orchestrator).first)
        let session = CockpitConversationID.session(question.sessionID)
        model.drafts["orchestrator"] = "Komma"
        model.drafts[session.rawValue] = "Unabhängiger Session-Entwurf"
        #expect(await model.answer("Semikolon", to: question, in: .orchestrator))
        #expect(model.drafts["orchestrator"] == "Komma")
        #expect(model.drafts[session.rawValue] == "Unabhängiger Session-Entwurf")
        // While the option's answer is on its way, a second one is not sent and the draft stays.
        #expect(!(await model.answer("Komma", to: question, in: .orchestrator, fromComposer: true)))
        #expect(sender.sent.count == 1)
        #expect(model.drafts["orchestrator"] == "Komma")
        let event = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(sender.sent.last!.body.utf8))
        await store.mutate { state in
            CockpitMirror.apply(CockpitStageEvent(requestID: event.requestID, conversation: session, stage: .failed,
                                                   detail: "Labor: Antwort abgelehnt", at: Date()), to: &state)
        }
        await model.refresh()
        let receipt = try #require(model.answerRequests(from: .orchestrator).first { $0.requestID == event.requestID })
        #expect(receipt.stage == .failed)
        #expect(model.answerStatus(receipt).text == "Fehler: Labor: Antwort abgelehnt")
        #expect(receipt.conversation == session)
        // After the refusal the composer text may go; it clears only its own composer.
        #expect(await model.answer("Komma", to: question, in: .orchestrator, fromComposer: true))
        #expect(model.drafts["orchestrator"] == "")
        #expect(model.drafts[session.rawValue] == "Unabhängiger Session-Entwurf")
    }

    @Test("Information zeigt den gesperrten Weg statt still zu warten")
    func informationLocked() async {
        let live = await CockpitDemo.live(tick: .seconds(60))
        defer { Task { await live.service.stop() } }
        await live.model.open()
        await settle(live) { live.model.canCompose }
        #expect(live.model.canCompose)
        await live.model.send("Wie ist der Stand?", in: .orchestrator)
        await settle(live) { live.model.messages(.orchestrator).contains { $0.kind == .notice } }
        #expect(live.model.messages(.orchestrator).contains { $0.text == CockpitRejection.messagePathMissing.text })
        #expect(await live.cockpit.writes().isEmpty)
    }

    private func seeded(at seedTime: Date, clock: Date? = nil) async -> (CockpitModel, CockpitStore, CockpitRecordingSender) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-model-\(UUID().uuidString)")
        let store = CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(),
                                 now: { seedTime })
        await CockpitDemo.seed(into: store, now: seedTime)
        let sender = CockpitRecordingSender()
        let model = CockpitModel(store: store, sender: sender, isConfigured: true, now: { clock ?? seedTime })
        await model.refresh()
        return (model, store, sender)
    }

    @Test("Eine offene Rückfrage: Antwort ohne Karte geht als Reply an genau sie")
    func answerSingle() async {
        let (model, _, sender) = await seeded(at: Date())
        await model.answer("Komma", in: .session(CockpitDemo.exportSession))
        #expect(sender.sent.count == 1)
        #expect(sender.sent.first?.relatesTo == "$labor-frage")
        #expect(model.choice.isEmpty)
    }

    @Test("Die Rückfrage einer anderen Session zählt nicht und wird nicht beantwortet")
    func answerOtherSession() async throws {
        let (model, store, sender) = await seeded(at: Date())
        await store.mutate { state in
            let info = CockpitQuestionInfo(eventID: "labor-frage-2", eventRevision: 1, title: "Karte")
            state.questions["labor-frage-2"] = CockpitQuestionState(info: info, sessionID: CockpitDemo.mapSession,
                                                                    text: "Karte?", roomEventID: "$labor-frage-2")
        }
        await model.refresh()
        // One open question per session: no choice, the answer goes to this session's question.
        await model.answer("Komma", in: .session(CockpitDemo.exportSession))
        #expect(model.choice.isEmpty)
        #expect(sender.sent.first?.relatesTo == "$labor-frage")
        let foreign = try #require(model.state.questions["labor-frage-2"])
        await model.answer("Ja", to: foreign, in: .session(CockpitDemo.exportSession))
        #expect(sender.sent.count == 1)
    }

    @Test("Mehrdeutige Antwort fragt „Welche Rückfrage?“ statt zu raten")
    func answerNeedsChoice() async throws {
        let (model, store, sender) = await seeded(at: Date())
        await store.mutate { state in
            let info = CockpitQuestionInfo(eventID: "labor-frage-2", eventRevision: 1, title: "Zweite")
            state.questions["labor-frage-2"] = CockpitQuestionState(info: info, sessionID: CockpitDemo.exportSession,
                                                                    text: "Zweite Frage?", roomEventID: "$labor-frage-2")
        }
        await model.refresh()
        let export = CockpitConversationID.session(CockpitDemo.exportSession)
        await model.answer("Ja", in: export)
        #expect(sender.sent.isEmpty)
        #expect(model.choice.count == 2)
        let chosen = try #require(model.choice.first { $0.info.eventID == "labor-frage-2" })
        await model.answer("Ja", to: chosen, in: export)
        #expect(sender.sent.count == 1)
        #expect(sender.sent.first?.relatesTo == "$labor-frage-2")
        let order = try CockpitCoding.decoder().decode(CockpitOrderEvent.self,
                                                       from: Data((sender.sent.first?.body ?? "").utf8))
        #expect(order.target?.eventID == "labor-frage-2")
        #expect(order.conversation == export)
    }

    @Test("Erneut senden behält die Request-ID")
    func resendKeepsID() async throws {
        let model = await CockpitDemo.model()
        let sender = CockpitRecordingSender()
        model.attachSender(sender)
        let record = try #require(model.state.requests.values.first { $0.intent == .stop })
        await model.resend(record)
        let body = try #require(sender.sent.first?.body)
        let decoded = try CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(body.utf8))
        #expect(decoded.requestID == record.requestID)
    }

    @Test("Statuszeile: alter Herzschlag heißt „Dienst nicht erreichbar“")
    func staleHeartbeat() async {
        let seed = Date()
        let (stale, _, _) = await seeded(at: seed, clock: seed.addingTimeInterval(13 * 60))
        #expect(stale.statusLine == "Dienst nicht erreichbar")
        let (fresh, _, _) = await seeded(at: seed)
        #expect(fresh.statusLine == nil)
    }

    @Test("Ohne Einrichtung sendet die App nichts")
    func unconfigured() async {
        let model = CockpitModel()
        await model.send("Hallo", in: .orchestrator)
        #expect(model.error == "Der Cockpit-Dienst ist nicht eingerichtet.")
        #expect(!model.isConfigured)
    }
}
