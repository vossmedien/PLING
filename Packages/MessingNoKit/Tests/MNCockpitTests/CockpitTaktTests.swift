import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// The real engine and service against the invented Cockpit, with a clock the test moves: what the service
/// writes into the room per hour (#59 Punkt 5). Every event there costs sync, storage and maybe a push, and the
/// server sees only `m.room.encrypted`, so the cadence is held here.
struct TaktLabor {
    let clock = TestClock()
    let store: CockpitStore
    let fake: FakeCockpit
    let transport: InMemoryTransport
    let service: CockpitService

    init(store: CockpitStore? = nil, clock: TestClock = TestClock(), room: CockpitRoomFacts = LabRoom.usableRoom) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-takt-\(UUID().uuidString)")
        let now: @Sendable () -> Date = { clock.now }
        self.store = store ?? CockpitStore(paths: CockpitPaths(directory: directory), secrets: MemorySecretStorage(),
                                           now: now)
        fake = CockpitDemo.cockpit(now: clock.now)
        transport = InMemoryTransport(room: room)
        service = CockpitService(engine: CockpitEngine(store: self.store, port: fake, now: now), transport: transport)
    }

    /// The service's own loop ticks every 20 s; here the clock moves instead of the test waiting.
    func run(seconds: Int, clock: TestClock) async {
        for _ in 0..<(seconds / 20) {
            clock.advance(20)
            await service.tick()
        }
    }

    /// The kinds published since `mark`, as the service's log line names them.
    func kinds(since mark: Int = 0) async -> [String] {
        await transport.publishedValues().dropFirst(mark).map(CockpitService.kind)
    }
}

struct CockpitTaktTests {
    @Test("Ruhezustand: je Stunde nur der Herzschlag, zwölf Statusereignisse")
    func idleWritesOnlyTheHeartbeat() async {
        let clock = TestClock()
        let labor = await TaktLabor(clock: clock)
        await labor.fake.setQuestions([])
        await labor.service.tick()
        // The first tick tells the state once and names each session once; after it nothing changes.
        #expect(await labor.kinds() == ["meta", "meta", "status running connected"])
        for _ in 0..<3 {
            let mark = await labor.transport.publishedValues().count
            await labor.run(seconds: 3_600, clock: clock)
            #expect(await labor.kinds(since: mark) == Array(repeating: "status running connected", count: 12))
        }
    }

    @Test("Offene Rückfrage: der Dienst fragt alle 20 s ab und schreibt trotzdem nur den Herzschlag")
    func busyWritesOnlyTheHeartbeat() async {
        let clock = TestClock()
        let labor = await TaktLabor(clock: clock)
        await labor.service.tick()
        #expect(await labor.kinds().sorted() == ["meta", "meta", "reply question", "status running connected"])
        let mark = await labor.transport.publishedValues().count
        let queries = await labor.fake.callsSnapshot().filter { $0.tool == .tasks }.count
        await labor.run(seconds: 3_600, clock: clock)
        #expect(await labor.fake.callsSnapshot().filter { $0.tool == .tasks }.count - queries == 180)
        #expect(await labor.kinds(since: mark) == Array(repeating: "status running connected", count: 12))
    }

    @Test("Cockpit zu: der Zustand steht einmal im Raum, danach nur der Herzschlag")
    func closedCockpitWritesOnlyTheHeartbeat() async {
        let clock = TestClock()
        let labor = await TaktLabor(clock: clock)
        await labor.fake.setFailure(.notRunning, for: .tasks)
        await labor.service.tick()
        #expect(await labor.kinds() == ["status running not_running"])
        let mark = await labor.transport.publishedValues().count
        await labor.run(seconds: 3_600, clock: clock)
        #expect(await labor.kinds(since: mark) == Array(repeating: "status running not_running", count: 12))
    }

    @Test("Neustart: ein Statusereignis, keine erneuten Gesprächstitel")
    func restartWritesOneStatus() async {
        let clock = TestClock()
        let first = await TaktLabor(clock: clock)
        await first.fake.setQuestions([])
        await first.service.tick()
        await first.run(seconds: 600, clock: clock)
        // The next process: a new engine and service over the same sealed state, as after a delivery of the app.
        let second = await TaktLabor(store: first.store, clock: clock)
        await second.fake.setQuestions([])
        await second.service.tick()
        await second.run(seconds: 280, clock: clock)
        #expect(await second.kinds() == ["status running connected"])
    }

    @Test("Wartender Auftrag: die Wiederholungen schreiben nichts, `relaying` steht einmal im Raum")
    func waitingOrderWritesOnlyTheHeartbeat() async {
        let lab = await EngineHarness()
        _ = await lab.engine.tick()
        await lab.fake.setFailure(.threadNotLoaded, for: .note)
        let (id, first) = await lab.order(.session(CockpitDemo.mapSession), .note, "Kurzer Hinweis")
        #expect(first.stages.filter { $0 == .relaying }.count == 1)
        var hour: [CockpitOutbound] = []
        for _ in 0..<180 {
            lab.clock.advance(20)
            hour += await lab.engine.tick()
        }
        // The engine tried every 20 s and the order still waits; the room saw none of it.
        #expect(await lab.fake.writes().filter { $0.tool == .note }.count == 181)
        #expect(await lab.record(id)?.stage == .accepted)
        #expect(hour.map(CockpitService.kind) == Array(repeating: "status running connected", count: 12))
    }

    @Test("Ankündigung: ein Meta je bekanntem Gespräch, und fertig nur, wenn alles im Raum ist")
    func announcementIsCompleteOnlyWhenPublished() async {
        let clock = TestClock()
        let labor = await TaktLabor(clock: clock)
        await labor.fake.setQuestions([])
        await labor.service.tick()
        let known = await labor.store.load().conversations.count
        let mark = await labor.transport.publishedValues().count
        #expect(await labor.service.announceConversations())
        #expect(await labor.kinds(since: mark) == Array(repeating: "meta", count: known))

        var locked = LabRoom.usableRoom
        locked.joinedMembers = 3
        await labor.transport.setRoom(locked)
        let before = await labor.transport.publishedValues().count
        #expect(await labor.service.announceConversations() == false)
        #expect(await labor.transport.publishedValues().count == before)
    }

    @Test("Ankündigung: auch eine Liste über der Rückstau-Grenze kommt vollständig an")
    func longAnnouncementIsNotTrimmed() async {
        let labor = await TaktLabor()
        let count = CockpitService.backlogLimit + 50
        await labor.store.mutate { state in
            for index in 0..<count { state.ensureConversation(.session("sitzung-\(index)"), title: "Titel \(index)") }
        }
        #expect(await labor.service.announceConversations())
        #expect(await labor.kinds() == Array(repeating: "meta", count: count))
    }

    @Test("Ankündigung beim Start nur, wenn die letzte einen Tag alt ist")
    func announcementAtStartOncePerDay() {
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        #expect(CockpitAnnouncementRule.dueAtStart(last: nil, now: now))
        #expect(!CockpitAnnouncementRule.dueAtStart(last: now.addingTimeInterval(-60), now: now))
        #expect(!CockpitAnnouncementRule.dueAtStart(last: now.addingTimeInterval(-86_399), now: now))
        #expect(CockpitAnnouncementRule.dueAtStart(last: now.addingTimeInterval(-86_400), now: now))
        // A stamp from the future (clock set back) must not silence the announcement for good.
        #expect(CockpitAnnouncementRule.dueAtStart(last: now.addingTimeInterval(60), now: now))
    }

    @Test("Die Protokollzeile nennt nur Typ und Zustand, nie einen Inhalt")
    func logLineCarriesNoContent() {
        let conversation = CockpitConversationID.session(CockpitDemo.mapSession)
        let at = Date(timeIntervalSince1970: 1_793_000_000)
        let kinds = [
            CockpitService.kind(.meta(CockpitMetaEvent(conversation: conversation, title: "Geheimer Titel"))),
            CockpitService.kind(.stage(CockpitStageEvent(requestID: "anfrage-1", conversation: conversation,
                                                         stage: .failed, detail: "Geheimer Grund", code: nil, at: at))),
            CockpitService.kind(.reply(CockpitReplyEvent(conversation: conversation, kind: .answer,
                                                         text: "Geheime Antwort", at: at))),
            CockpitService.kind(.status(CockpitStatusEvent(service: .roomLocked, cockpit: .controlOff, since: at, at: at))),
        ]
        #expect(kinds == ["meta", "stage failed", "reply answer", "status room_locked control_off"])
    }
}
