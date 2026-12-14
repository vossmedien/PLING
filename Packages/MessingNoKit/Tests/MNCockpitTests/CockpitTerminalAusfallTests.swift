import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

private actor AusfallProbe: CockpitTerminalPort {
    var rows: [TerminalSnapshot] = []
    var down = false
    private struct Down: Error {}
    func show(_ rows: [TerminalSnapshot]) { self.rows = rows }
    func setDown(_ value: Bool) { down = value }
    func snapshot() throws -> [TerminalSnapshot] {
        if down { throw Down() }
        return rows
    }
    func receipt(_ request: String) -> String { "accepted" }
    func send(_ message: TerminalSend) -> String { "accepted" }
}

/// #98 acceptance: two parallel targets, outage and restart report each window and each completion once per session.
@Suite("Pling · Terminal-Sessions bei Ausfall und Neustart")
struct CockpitTerminalAusfallTests {
    private let first = "49928f3b-21a6-4385-b532-4d3e60be440b"
    private let second = "0c1b3e2a-7d44-4c0e-9a55-2f6d8b1e7a10"

    private func row(_ id: String, _ run: String, start: TimeInterval, ended: TimeInterval? = nil) -> TerminalSnapshot {
        .init(id: id, project: id == first ? "Wolkenatelier" : "Sternenkarte", provider: "Codex",
              status: ended == nil ? "busy" : "idle", run: run, started: start, ended: ended, questions: [])
    }

    private func replies(_ engine: CockpitEngine) async -> [CockpitReplyEvent] {
        await engine.tick().replies.filter { [first, second].contains($0.conversation.sessionID) }
    }

    @Test("Zwei Ziele, Ausfall und Neustart: je Session ein Halbstundenbericht und ein Abschluss")
    func twoTargetsOutageRestart() async {
        let adapter = AusfallProbe()
        let h = await EngineHarness { $0.terminals = adapter }
        defer { try? FileManager.default.removeItem(at: h.directory) }
        await h.fake.setQuestions([])
        h.clock.advance(3600 - h.clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600))
        let start = h.clock.now.timeIntervalSince1970 - 60
        await adapter.show([row(first, "a", start: start), row(second, "b", start: start)])

        let window = await replies(h.engine)
        #expect(Set(window.map(\.conversation.sessionID)) == [first, second])
        #expect(window.count == 2)
        #expect(await replies(h.engine).isEmpty)

        // Outage: nothing is invented, nothing is repeated after the adapter returns.
        await adapter.setDown(true)
        #expect(await replies(h.engine).isEmpty)
        await adapter.setDown(false)
        #expect(await replies(h.engine).isEmpty)

        // Restart with the same store: the window already reported stays reported.
        let restarted = CockpitEngine(store: h.store, port: h.fake, configuration: {
            var configuration = CockpitEngine.Configuration()
            configuration.terminals = adapter
            return configuration
        }(), now: { h.clock.now })
        await restarted.setPins([LabRoom.userPin])
        #expect(await replies(restarted).isEmpty)

        // Only the first session ends. The second keeps running and is reported in the next window.
        h.clock.advance(60)
        await adapter.show([row(first, "a", start: start, ended: h.clock.now.timeIntervalSince1970),
                            row(second, "b", start: start)])
        let done = await replies(restarted)
        #expect(done.map(\.conversation.sessionID) == [first])
        #expect(done.first?.kind == .completion)
        #expect(await replies(restarted).isEmpty)

        h.clock.advance(1800)
        let next = await replies(restarted)
        #expect(next.map(\.conversation.sessionID) == [second])
        #expect(next.first?.kind == .answer)
    }
}
