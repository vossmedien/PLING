#if os(macOS)
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #65: every card of the cockpit chat shows when its event happened. The time comes from the room event the service
/// published (its reception from the Cockpit), never from when the app received or drew it.
@MainActor
@Suite("Cockpit #65: Uhrzeit je Karte")
struct CockpitZeitTests {
    private let map = CockpitConversationID.session(CockpitDemo.mapSession)

    /// The service's events as the app's mirror takes them from the room, `delay` seconds after they were sent.
    private func app(_ lab: EngineHarness, _ out: [CockpitOutbound], delay: TimeInterval,
                     device: String = "app") async -> (CockpitModel, CockpitMirror) {
        let clock = lab.clock
        let appStore = CockpitStore(paths: CockpitPaths(directory: lab.directory.appendingPathComponent(device)),
                                    secrets: MemorySecretStorage(), now: { clock.now })
        let mirror = CockpitMirror(store: appStore, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        lab.clock.advance(delay)
        for event in out {
            await mirror.ingest(lab.facts(event.eventType, event.body, device: LabRoom.servicePin,
                                         sender: LabRoom.serviceUserID))
        }
        let model = CockpitModel(store: appStore, mirror: mirror, isConfigured: true, now: { clock.now })
        await model.refresh()
        return (model, mirror)
    }

    @Test("Antwort, Fertig, Rückfrage und Fehlerzeile tragen die Zeit ihres Ereignisses, nicht die des Empfangs")
    func cardsCarryEventTime() async throws {
        let lab = await EngineHarness()
        let sent = lab.clock.now
        let out = await lab.engine.tick()
        let question = try #require(out.replies.first { $0.kind == .question })
        #expect(question.at == sent)
        var events = out
        events.append(.reply(CockpitReplyEvent(conversation: map, kind: .answer, text: "Radar steht.",
                                               at: sent.addingTimeInterval(60))))
        events.append(.reply(CockpitReplyEvent(requestID: "65d00000-0000-4000-8000-000000000001", conversation: map,
                                               kind: .completion, text: "Fertig (erfolg). Fazit: Radar steht.",
                                               at: sent.addingTimeInterval(120))))
        events.append(.stage(CockpitStageEvent(requestID: "65d00000-0000-4000-8000-000000000002", conversation: map,
                                               stage: .failed, detail: "Session nicht erreichbar.",
                                               at: sent.addingTimeInterval(180))))
        // The app comes online two hours later; its own clock must not show on any card.
        let (model, _) = await app(lab, events, delay: 7_200)
        let dates = Dictionary(model.chatMessages.map { ($0.message.text, $0.message.date) }, uniquingKeysWith: { $1 })
        #expect(dates["Radar steht."] == sent.addingTimeInterval(60))
        #expect(dates["Fertig (erfolg). Fazit: Radar steht."] == sent.addingTimeInterval(120))
        #expect(dates["Session nicht erreichbar."] == sent.addingTimeInterval(180))
        let open = try #require(model.openQuestions(.orchestrator).first)
        #expect(model.questionDate(open) == sent)
        #expect(!model.chatMessages.contains { $0.message.date == lab.clock.now })
    }

    @Test("Eine später nachgelieferte Option veröffentlicht die Rückfrage neu, ihre Zeit bleibt die der ersten")
    func republishedQuestionKeepsTime() async throws {
        let lab = await EngineHarness()
        let out = await lab.engine.tick()
        let again = try #require(out.replies.first { $0.kind == .question })
        // The first publication came without its options, 90 seconds before.
        var first = again
        first.at = again.at.addingTimeInterval(-90)
        first.question?.options = []
        let (model, _) = await app(lab, [.reply(first), .reply(again)], delay: 30)
        let open = try #require(model.openQuestions(.orchestrator).first)
        #expect(open.info.options == ["Semikolon", "Komma"])
        #expect(open.publishedAt == again.at)
        #expect(model.questionDate(open) == first.at)
    }

    /// The user's stop order as the room carries it, taken by the service and by the app's mirror.
    private func stop(_ lab: EngineHarness, into mirror: CockpitMirror? = nil,
                      requestID: String = "65e00000-0000-4000-8000-000000000001") async -> [CockpitOutbound] {
        let order = CockpitOrderEvent(requestID: requestID, conversation: map, intent: .stop, text: nil, target: nil,
                                      sentAt: lab.clock.now)
        let facts = lab.facts(CockpitEventType.order, CockpitCoding.string(order))
        await mirror?.ingest(facts)
        return await lab.engine.ingest(facts)
    }

    private func ingest(_ out: [CockpitOutbound], _ lab: EngineHarness, _ model: CockpitModel) async {
        for event in out {
            await model.ingest(lab.facts(event.eventType, event.body, device: LabRoom.servicePin,
                                         sender: LabRoom.serviceUserID))
        }
    }

    @Test("Bestätigungskarte: Zeit der Stufe awaitingConfirmation; eine wiederholte Stufe verschiebt sie nicht")
    func confirmationTime() async throws {
        // Ten minutes of validity tell the two sources apart: the card's end minus five minutes is not the time.
        let lab = await EngineHarness(configure: { $0.confirmationSeconds = 600 })
        _ = await lab.engine.tick()
        let (model, mirror) = await app(lab, [], delay: 40)
        let asked = lab.clock.now
        let out = await stop(lab, into: mirror)
        #expect(out.confirmRequest?.expiresAt == asked.addingTimeInterval(600))
        lab.clock.advance(20)
        await ingest(out, lab, model)
        let action = try #require(model.state.pending.first)
        #expect(model.request(action.requestID)?.stageTimes[CockpitStage.awaitingConfirmation.rawValue] == asked)
        #expect(model.pendingDate(action) == asked)

        // The same order again: the service repeats the stage with a new time, the card keeps its own.
        let contract = await EngineHarness()
        _ = await contract.engine.tick()
        let (second, secondMirror) = await app(contract, [], delay: 40)
        let first = contract.clock.now
        await ingest(await stop(contract, into: secondMirror), contract, second)
        contract.clock.advance(90)
        let repeated = await stop(contract)
        #expect(repeated.stages == [.awaitingConfirmation])
        await ingest(repeated, contract, second)
        let card = try #require(second.state.pending.first)
        #expect(second.request(card.requestID)?.stageTimes[CockpitStage.awaitingConfirmation.rawValue]
            == first.addingTimeInterval(90))
        #expect(second.pendingDate(card) == first)
    }

    @Test("Bestätigungskarte auf einem Gerät, das den Auftrag nie sah: Ablauf minus fünf Minuten")
    func confirmationTimeWithoutOrder() async throws {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        lab.clock.advance(40)
        let asked = lab.clock.now
        let out = await stop(lab)
        let (model, _) = await app(lab, out, delay: 120)
        let action = try #require(model.state.pending.first)
        #expect(model.request(action.requestID) == nil)
        #expect(model.pendingDate(action) == asked)
    }

    @Test("Tagestrenner über dem ersten Eintrag und bei jedem Tageswechsel, nicht zwischen Einträgen eines Tages")
    func dayBreaks() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let morning = Date(timeIntervalSince1970: 1_794_466_800) // 12.11.2026, 08:00 in Berlin
        let evening = morning.addingTimeInterval(13 * 3_600)
        let next = morning.addingTimeInterval(24 * 3_600)
        let breaks = CockpitModel.dayBreaks([morning, evening, nil, next, next.addingTimeInterval(60)],
                                            calendar: calendar)
        #expect(breaks == [calendar.startOfDay(for: morning), nil, nil, calendar.startOfDay(for: next), nil])
        #expect(CockpitModel.dayBreaks([nil, morning], calendar: calendar) == [nil, calendar.startOfDay(for: morning)])
        #expect(CockpitModel.dayBreaks([], calendar: calendar).isEmpty)
    }

    @Test("Laborbild: zwei Projekte, eine Session ohne Aufgabe mit Projektnamen und ein Tageswechsel")
    func labPicture() async throws {
        let model = await CockpitDemo.model(now: Date(timeIntervalSince1970: 1_794_480_000))
        let contexts = Set(model.chatMessages.compactMap(\.context))
            .union(model.openQuestions(.orchestrator).map(model.questionContext))
        #expect(contexts.contains { $0.hasPrefix("Wolkenatelier · ") })
        #expect(contexts.contains { $0.hasPrefix("Sternenkarte · ") })
        #expect(!contexts.contains { $0.contains(CockpitSessionAnzeige.unknownProject) })
        let question = try #require(model.openQuestions(.orchestrator).first)
        #expect(question.sessionID == CockpitDemo.abnahmeSession)
        #expect(model.questionContext(question) == "Sternenkarte · Rechnungen: Abnahme der Vorschau")
        let dates: [Date?] = model.chatMessages.map(\.message.date) + [model.questionDate(question)]
        // 12.11.2026, 11:40 in Berlin; a fixed calendar, so the day's border does not depend on the machine.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        #expect(CockpitModel.dayBreaks(dates, calendar: calendar).compactMap { $0 }.count == 2)
    }
}
#endif
