import Foundation
import OSLog

/// Carries orders in and progress out. Production uses the service's Matrix account, the lab its fake
/// homeserver, tests their own double. The product service has no lab mode.
public protocol CockpitTransport: Sendable {
    /// Publishes one event and returns its room event ID (a reply to a question refers to it, N12).
    func publish(_ outbound: CockpitOutbound) async throws -> String?
    func events() -> AsyncStream<CockpitEventFacts>
    func roomFacts() async -> CockpitRoomFacts?
    /// The service was coupled and no longer holds its owner's identity as verified (§1.3 Nr. 3, #39). While this
    /// is true the tick starts nothing: no call to the Cockpit and no new event besides the status.
    func identityChanged() async -> Bool
    func stop() async
}

public extension CockpitTransport {
    /// The lab and test transports carry invented events without a Matrix identity.
    func identityChanged() async -> Bool { false }
}

/// When the service announces its whole conversation list (#59 Punkt 5). A device added later cannot decrypt the
/// room's older events and learns the list only from a new announcement, one event per known conversation. Every
/// start announced it (0f36158c): about 110 events at once on 11.11.2026, and every delivery of the app restarts
/// the service. So the list goes out after a new coupling, after the setup sent its pins, and otherwise at a start
/// only when the last complete announcement is a day old.
public enum CockpitAnnouncementRule {
    public static let interval: TimeInterval = 24 * 3_600

    /// No stamp, or one from the future (clock set back), counts as never announced.
    public static func dueAtStart(last: Date?, now: Date) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= interval
    }
}

/// Runs the engine: consumes events, publishes only while the room is usable, ticks the Cockpit queries.
public actor CockpitService {
    private let engine: CockpitEngine
    private let transport: any CockpitTransport
    private let tickInterval: Duration
    private var tasks: [Task<Void, Never>] = []
    private var running = false

    public init(engine: CockpitEngine, transport: any CockpitTransport, tickInterval: Duration = .seconds(20)) {
        self.engine = engine
        self.transport = transport
        self.tickInterval = tickInterval
    }

    public func start() async {
        guard !running else { return }
        running = true
        // What the room had not taken before the restart goes out first; a status is stale and the next tick sends
        // a fresh one.
        let gespeichert = await engine.ausstehend().filter { if case .status = $0 { false } else { true } }
        if !gespeichert.isEmpty { backlog = gespeichert + backlog }
        let stream = transport.events()
        tasks.append(Task { [weak self] in
            for await facts in stream {
                guard let self else { return }
                await self.ingest(facts)
            }
        })
        tasks.append(Task { [weak self] in
            while let self, await self.isRunning {
                await self.tick()
                try? await Task.sleep(for: self.tickInterval)
            }
        })
    }

    public func stop() async {
        running = false
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        await transport.stop()
    }

    private var isRunning: Bool { running }

    public func ingest(_ facts: CockpitEventFacts) async {
        await publish(await engine.ingest(facts))
    }

    /// Announces the known conversations; when is `CockpitAnnouncementRule`'s decision. True when every event went
    /// out: with a locked room or a failed send the rest waits in the backlog, which a restart loses, so the caller
    /// must not record this announcement as done.
    @discardableResult
    public func announceConversations() async -> Bool {
        let list = await engine.conversationAnnouncements()
        // In portions: each one is out before the next is held, so a long list never pushes its own start out of
        // the backlog (`backlogLimit`).
        for start in stride(from: 0, to: list.count, by: 50) {
            await publish(Array(list[start..<min(start + 50, list.count)]))
        }
        return backlog.isEmpty
    }

    public func tick() async {
        await publish(await engine.tick(identityChanged: await transport.identityChanged()))
    }

    public func snapshot() async -> CockpitState { await engine.snapshot() }

    /// Events held back while the room is locked or a send failed, oldest first (F8).
    public private(set) var backlog: [CockpitOutbound] = []
    /// Ceiling: the backlog holds at most this many events, the oldest go first; only the newest status is kept. It
    /// is stored with the state (`CockpitState.ausstehend`), so a restart sends what was still waiting.
    public static let backlogLimit = 200

    /// Nothing goes into a locked room; the state stays local and the status says why (§1.4). What could not be
    /// published waits in the backlog and goes out first once the room is usable again, so no stage is lost.
    /// One flush at a time: an event and a tick arrive concurrently (actor reentrancy at every `await`), and two
    /// loops over the same backlog would publish an item twice or drop one. A later call only adds to the backlog;
    /// the running flush takes it along, in order.
    private var flushing = false

    private func publish(_ outbound: [CockpitOutbound]) async {
        hold(outbound)
        guard !backlog.isEmpty, !flushing else { return }
        flushing = true
        await engine.speichereAusstehend(backlog)
        defer { flushing = false }
        while !backlog.isEmpty {
            // Before every single publish (§1.4): a third member may join while the backlog drains. The item then
            // stays first in the backlog.
            guard await transport.roomFacts()?.isUsable == true else {
                await engine.noteRoomLocked()
                await engine.speichereAusstehend(backlog)
                return
            }
            await engine.noteRoomUsable()
            // Taken out before the send, so `hold` trimming the backlog meanwhile cannot hit the item in flight.
            let item = backlog.removeFirst()
            let eventID: String?
            do {
                eventID = try await transport.publish(item)
            } catch {
                backlog.insert(item, at: 0)
                await engine.speichereAusstehend(backlog)
                return
            }
            await engine.speichereAusstehend(backlog)
            Self.log.notice("takt: \(Self.kind(item), privacy: .public)")
            if case .reply(let reply) = item, let question = reply.question, let eventID {
                await engine.recordQuestionEvent(question.eventID, roomEventID: eventID)
            }
        }
    }

    /// One line per event written into the room, type and state names only (#59 Punkt 5): the room's events are
    /// all `m.room.encrypted` at the server, so the service's own log is the only place that tells them apart.
    /// `log show --predicate 'subsystem == "org.example.pling" AND category == "cockpit"'` counts them.
    private static let log = Logger(subsystem: "org.example.pling", category: "cockpit")

    static func kind(_ outbound: CockpitOutbound) -> String {
        switch outbound {
        case .status(let status): "status \(status.service.rawValue) \(status.cockpit.rawValue)"
        case .stage(let stage): "stage \(stage.stage.rawValue)"
        case .reply(let reply): "reply \(reply.kind.rawValue)"
        case .meta: "meta"
        case .confirmRequest: "confirm_request"
        }
    }

    private func hold(_ outbound: [CockpitOutbound]) {
        for item in outbound {
            if case .status = item { backlog.removeAll { if case .status = $0 { true } else { false } } }
            backlog.append(item)
        }
        if backlog.count > Self.backlogLimit { backlog.removeFirst(backlog.count - Self.backlogLimit) }
    }
}
