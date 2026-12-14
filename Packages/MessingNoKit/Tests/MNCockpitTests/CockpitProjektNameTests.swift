#if os(macOS)
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// #65: which fallback names a session "Projekt unbekannt" for which Cockpit answer, and what replaces it. Every row
/// goes through the port's own parsers, in the shape the real tools answer (`cockpit_tasks`, `cockpit_sessions`
/// structured, `cockpit_inbox_decisions`). All values are invented.
@Suite("Cockpit #65: Projektname")
struct CockpitProjektNameTests {
    private let listed = "00000065-0000-4000-8000-0000000000a1"
    private let unlisted = "00000065-0000-4000-8000-0000000000b2"
    private let projectID = "0e5d1c2b-0000-4000-8000-000000000065"
    private let unknown = "Projekt unbekannt"

    private func task(names: [String]?) throws -> CockpitTaskRow {
        var row: [String: Any] = [
            "id": "labor-aufgabe-65", "sessionID": listed.uppercased(), "accountID": "labor-konto-65",
            "threadID": "labor-thread-65", "objective": "Vorschau bauen", "phase": "working", "presence": "present",
            "projectIDs": [projectID],
        ]
        if let names { row["projectNames"] = names }
        return try #require(MCPCockpitPort.taskRow(row))
    }

    private func question(session: String, event: String = "labor-frage-65",
                          title: String = "Trenner wählen") throws -> CockpitQuestionRow {
        try #require(MCPCockpitPort.questionRow([
            "eventID": event, "eventRevision": 1, "kind": "question", "status": "open",
            "title": title, "body": "Semikolon oder Komma?", "sessionID": session.uppercased(),
            "projectID": projectID, "updatedAt": "2026-11-12T12:05:00Z", "answerable": true,
        ]))
    }

    /// One row of `cockpit_sessions` with `structured: true`, as build 1893 writes it.
    private func sessions(_ id: String, project: String = "Sternenkarte", goal: String? = "Rechnungen prüfen",
                          name: String = "Labor Abnahme") throws -> [CockpitSessionRow] {
        var row: [String: Any] = [
            "id": id.uppercased(), "name": name, "role": "worker", "project_id": projectID, "project": project,
            "status": "working", "account_id": "labor-konto-65", "thread_id": "labor-thread-65",
            "worker_delegation_id": "65abcdef",
        ]
        if let goal { row["goal"] = goal }
        return try MCPCockpitPort.sessionRows(["written_at": "2026-11-12T12:05:00Z", "freshness": "current",
                                               "sessions": [row]])
    }

    private func harness(tasks: [CockpitTaskRow] = [], sessions: [CockpitSessionRow] = [],
                         questions: [CockpitQuestionRow] = []) async -> EngineHarness {
        let lab = await EngineHarness()
        await lab.fake.setTasks(tasks)
        await lab.fake.setSessions(sessions)
        await lab.fake.setQuestions(questions)
        return lab
    }

    /// The next due tick, whatever the idle interval is.
    private func tick(_ lab: EngineHarness) async -> [CockpitOutbound] {
        lab.clock.advance(600)
        return await lab.engine.tick()
    }

    private func metas(_ out: [CockpitOutbound], _ session: String) -> [CockpitMetaEvent] {
        out.compactMap { if case .meta(let meta) = $0, meta.conversation.sessionID == session { meta } else { nil } }
    }

    private func stored(_ lab: EngineHarness, _ session: String) async -> CockpitConversation? {
        await lab.store.load().conversations[CockpitConversationID.session(session).rawValue]
    }

    // MARK: Which fallback for which answer

    @Test("Aufgabe mit projectNames: der Name geht hinaus")
    func taskWithNames() async throws {
        let lab = await harness(tasks: [try task(names: ["Sternenkarte"])])
        #expect(metas(await tick(lab), listed).map(\.title) == ["Sternenkarte"])
    }

    @Test("Ursache: Rückfrage ohne Aufgabe und ohne Sessionliste (Helfer vor §4.1) bleibt Projekt unbekannt")
    func questionWithoutTaskAndList() async throws {
        let lab = await harness(questions: [try question(session: unlisted)])
        await lab.fake.setFailure(.rejected(code: "INVALID_ARGUMENTS", text: "nicht erlaubt: structured"), for: .sessions)
        let out = await tick(lab)
        // The state before #65 for every session: `cockpit_tasks` was the only source of names.
        #expect(metas(out, unlisted).map(\.title) == [unknown])
        #expect(metas(out, unlisted).first?.subtitle == "Trenner wählen")
        // The refused list costs neither the reachability nor the question.
        #expect(!out.contains { if case .status(let status) = $0 { status.cockpit != .connected } else { false } })
        #expect(out.replies.map(\.kind) == [.question])
    }

    @Test("Rückfrage einer Session ohne Aufgabe: cockpit_sessions nennt ihr Projekt von der ersten Karte an")
    func questionWithoutTask() async throws {
        let lab = await harness(sessions: try sessions(unlisted), questions: [try question(session: unlisted)])
        let out = await tick(lab)
        #expect(metas(out, unlisted).map(\.title) == ["Sternenkarte"])
        #expect(metas(out, unlisted).first?.subtitle == "Rechnungen prüfen")
        #expect(await stored(lab, unlisted)?.displayTitle == "Sternenkarte")
        #expect(await lab.fake.callsSnapshot().contains { $0.tool == .sessions })
    }

    @Test("Aufgabe ohne projectNames (älterer Producer): der Name kommt aus cockpit_sessions, sonst der Rückfall")
    func taskWithoutNames() async throws {
        let named = await harness(tasks: [try task(names: nil)], sessions: try sessions(listed, project: "Wolkenatelier"))
        let meta = try #require(metas(await tick(named), listed).first)
        #expect(meta.title == "Wolkenatelier")
        #expect(meta.subtitle == "Vorschau bauen")
        let bare = await harness(tasks: [try task(names: nil)])
        #expect(metas(await tick(bare), listed).map(\.title) == [unknown])
    }

    // MARK: A late assignment replaces the fallback

    @Test("Die Aufgabe trifft nach der Rückfrage ein: der Rückfall wird ersetzt, Titel und Bezeichnung")
    func taskArrivesLater() async throws {
        let lab = await harness(questions: [try question(session: listed)])
        #expect(metas(await tick(lab), listed).map(\.title) == [unknown])
        await lab.fake.setTasks([try task(names: ["Sternenkarte"])])
        let meta = try #require(metas(await tick(lab), listed).first)
        #expect(meta.title == "Sternenkarte")
        #expect(meta.subtitle == "Vorschau bauen")
        #expect(await stored(lab, listed)?.displayTitle == "Sternenkarte")
    }

    @Test("cockpit_sessions listet die Session erst später: der Rückfall wird ersetzt und behält seine Uhrzeit")
    func sessionListedLater() async throws {
        let lab = await harness(questions: [try question(session: unlisted, title: "")])
        let first = try #require(metas(await tick(lab), unlisted).first)
        #expect(first.title == unknown)
        let time = try #require(first.subtitle?.replacingOccurrences(of: "\(unknown) · ", with: ""))
        await lab.fake.setSessions(try sessions(unlisted, goal: nil))
        let later = try #require(metas(await tick(lab), unlisted).first)
        #expect(later.title == "Sternenkarte")
        #expect(later.subtitle == "Sternenkarte · \(time)")
        // Unchanged names send nothing again.
        #expect(metas(await tick(lab), unlisted).isEmpty)
    }

    @Test("Ein genannter Projektname wird nicht zurückgestuft, auch nicht durch eine weitere Rückfrage")
    func neverDowngraded() async throws {
        let lab = await harness(sessions: try sessions(unlisted), questions: [try question(session: unlisted)])
        _ = await tick(lab)
        // The list answers without the session (it closed), and the session's question changes once more.
        await lab.fake.setSessions([])
        await lab.fake.setQuestions([try question(session: unlisted), try question(session: unlisted, event: "labor-frage-66")])
        let closed = await tick(lab)
        #expect(closed.replies.count == 1)
        #expect(metas(closed, unlisted).isEmpty)
        #expect(await stored(lab, unlisted)?.displayTitle == "Sternenkarte")
        // The helper refuses the list altogether.
        await lab.fake.setFailure(.rejected(code: "INVALID_ARGUMENTS", text: "nicht erlaubt: structured"), for: .sessions)
        await lab.fake.setQuestions([try question(session: unlisted), try question(session: unlisted, event: "labor-frage-66"),
                                     try question(session: unlisted, event: "labor-frage-67")])
        let refused = await tick(lab)
        #expect(refused.replies.count == 1)
        #expect(metas(refused, unlisted).isEmpty)
        #expect(await stored(lab, unlisted)?.displayTitle == "Sternenkarte")
        // The same for a task that loses its names.
        let tasked = await harness(tasks: [try task(names: ["Sternenkarte"])])
        _ = await tick(tasked)
        await tasked.fake.setTasks([try task(names: nil)])
        #expect(metas(await tick(tasked), listed).isEmpty)
        #expect(await stored(tasked, listed)?.displayTitle == "Sternenkarte")
    }

    // MARK: Stored conversations (migration)

    /// A service store and an app mirror as the builds before #65 left them: the goal as title without a subtitle
    /// (before #58), the empty "Session" title, and the stored fallback "Projekt unbekannt · Uhrzeit" with an answer
    /// and an open question. Invented values only; the times lie shortly before the test clock, inside the retention.
    static let zustandVor65 = """
    {"conversations":{"orchestrator":{"id":"orchestrator","kind":"orchestrator","lastAt":1792999000,"lastLine":"",\
    "title":"Cockpit","unread":false},"session:00000065-0000-4000-8000-0000000000c3":{"id":\
    "session:00000065-0000-4000-8000-0000000000c3","kind":"session","lastAt":1792999050,"lastLine":"",\
    "title":"CSV-Ausgabe vorbereiten","unread":false},"session:00000065-0000-4000-8000-0000000000d4":{"id":\
    "session:00000065-0000-4000-8000-0000000000d4","kind":"session","lastAt":1792999060,"lastLine":"",\
    "title":"Session","unread":false},"session:00000065-0000-4000-8000-0000000000b2":{"id":\
    "session:00000065-0000-4000-8000-0000000000b2","kind":"session","lastAt":1792999200,"lastLine":\
    "Welchen Trenner soll die Ausgabe verwenden?","subtitle":"Projekt unbekannt · 14:05","title":\
    "Projekt unbekannt","unread":true}},"messages":{"session:00000065-0000-4000-8000-0000000000b2":[{"date":\
    1792999100,"id":"65C00000-0000-4000-8000-000000000001","kind":"answer","role":"cockpit","roomEventID":\
    "$labor-antwort","text":"Die Vorschau steht."},{"date":1792999200,"id":"65C00000-0000-4000-8000-000000000002",\
    "kind":"question","question":{"event_id":"labor-frage-alt","event_revision":1,"options":[],"title":""},\
    "role":"cockpit","roomEventID":"$labor-frage-alt","text":"Welchen Trenner soll die Ausgabe verwenden?"}]},\
    "pending":[],"pins":[],"questions":{"labor-frage-alt":{"info":{"event_id":"labor-frage-alt","event_revision":1,\
    "options":[],"title":""},"open":true,"roomEventID":"$labor-frage-alt","sessionID":\
    "00000065-0000-4000-8000-0000000000b2","text":"Welchen Trenner soll die Ausgabe verwenden?"}},"requests":{},\
    "seenEventIDs":[],"sessions":{},"watches":[]}
    """
    private let goalTitled = "00000065-0000-4000-8000-0000000000c3"
    private let sessionTitled = "00000065-0000-4000-8000-0000000000d4"

    @MainActor
    @Test("Migration: gespeicherte Rückfälle im Dienst und in der App weichen dem Projektnamen, in Titel und Karten")
    func storedFallbacksMigrate() async throws {
        let old = try CockpitCoding.decoder().decode(CockpitState.self, from: Data(Self.zustandVor65.utf8))
        for id in [unlisted, goalTitled, sessionTitled] {
            #expect(old.conversations[CockpitConversationID.session(id).rawValue]?.displayTitle == unknown)
        }
        let lab = await harness(sessions: try sessions(unlisted, goal: nil)
            + sessions(goalTitled, project: "Wolkenatelier", goal: nil)
            + sessions(sessionTitled, project: "Wolkenatelier", goal: "Regenradar zeichnen"))
        await lab.store.mutate { state in
            let pins = state.pins
            state = old
            state.pins = pins
        }
        let out = await tick(lab)
        #expect(metas(out, unlisted).map(\.subtitle) == ["Sternenkarte · 14:05"])
        #expect(metas(out, goalTitled).map(\.subtitle) == ["CSV-Ausgabe vorbereiten"])
        #expect(metas(out, sessionTitled).map(\.subtitle) == ["Regenradar zeichnen"])
        #expect(await stored(lab, unlisted)?.displayTitle == "Sternenkarte")
        #expect(await stored(lab, goalTitled)?.displayTitle == "Wolkenatelier")
        #expect(await stored(lab, sessionTitled)?.displayTitle == "Wolkenatelier")

        // The app: the same old mirror, then the service's meta events as they arrive from the room.
        let clock = lab.clock
        let appStore = CockpitStore(paths: CockpitPaths(directory: lab.directory.appendingPathComponent("app")),
                                    secrets: MemorySecretStorage(), now: { clock.now })
        await appStore.mutate { $0 = old }
        let mirror = CockpitMirror(store: appStore, userID: LabRoom.userID, serviceUserID: LabRoom.serviceUserID,
                                   roomID: LabRoom.roomID, servicePin: LabRoom.servicePin)
        let model = CockpitModel(store: appStore, mirror: mirror, isConfigured: true)
        await model.refresh()
        let before = try #require(model.chatMessages.first { $0.message.kind == .answer })
        #expect(before.context == "\(unknown) · 14:05")
        for event in out where event.eventType == CockpitEventType.meta {
            await mirror.ingest(lab.facts(event.eventType, event.body, device: LabRoom.servicePin,
                                         sender: LabRoom.serviceUserID))
        }
        await model.refresh()
        let after = try #require(model.chatMessages.first { $0.message.kind == .answer })
        #expect(after.context == "Sternenkarte · 14:05")
        let open = try #require(model.openQuestions(.orchestrator).first)
        #expect(model.questionContext(open) == "Sternenkarte · 14:05")
        #expect(model.conversationContext(.session(goalTitled)) == "Wolkenatelier · CSV-Ausgabe vorbereiten")
        #expect(!model.state.conversations.values.contains { $0.kind == .session && $0.displayTitle == unknown })
    }

    // MARK: N11

    @Test("N11: Pfade, IDs und Delegations-IDs der Sessionliste stehen nie in Titel, Untertitel oder Raum")
    func addressesStayLocal() async throws {
        let secrets = ["/Volumes/Labor", "labor-konto-65", "labor-thread-65", "65abcdef", projectID, unlisted, listed,
                       "Labor-claude-65abcdef"]
        for goal in ["Arbeite in /Volumes/Labor/sternenkarte weiter", "Delegation 65abcdef: Rückgabe prüfen",
                     "Auftrag \(projectID) fortsetzen"] {
            let lab = await harness(tasks: [try task(names: nil)],
                                    sessions: try sessions(unlisted, goal: goal, name: "Labor-claude-65abcdef")
                                        + sessions(listed, goal: goal, name: "Labor-claude-65abcdef"),
                                    questions: [try question(session: unlisted)])
            let out = await tick(lab)
            let meta = try #require(metas(out, unlisted).first)
            #expect(meta.title == "Sternenkarte")
            // The goal names a folder or an ID: the question's title is the label instead.
            #expect(meta.subtitle == "Trenner wählen")
            #expect(metas(out, listed).first?.title == "Sternenkarte")
            for event in out where event.eventType == CockpitEventType.meta {
                // The conversation's own ID addresses the event; nothing else of it may carry an address.
                var body = event.body
                for id in [unlisted, listed] { body = body.replacingOccurrences(of: "session:\(id)", with: "") }
                for secret in secrets { #expect(!body.contains(secret), "\(secret) in \(body)") }
            }
            for event in out where event.eventType != CockpitEventType.meta {
                for secret in secrets.filter({ $0 != unlisted && $0 != listed }) { #expect(!event.body.contains(secret)) }
            }
        }
        // A "project name" that is a folder or an ID is no name: the fallback stands instead.
        for project in ["/Volumes/Labor/sternenkarte", projectID] {
            let lab = await harness(sessions: try sessions(unlisted, project: project),
                                    questions: [try question(session: unlisted)])
            #expect(metas(await tick(lab), unlisted).map(\.title) == [unknown])
        }
    }

    @Test("N11: Eine gespeicherte Bezeichnung mit Pfad reist nicht als Uhrzeit des Rückfalls mit")
    func storedAddressIsNoTime() throws {
        let row = try #require(try sessions(unlisted, goal: nil).first)
        let old = CockpitConversation(id: .session(unlisted), title: unknown,
                                      subtitle: "\(unknown) · /Volumes/Labor/sternenkarte")
        let display = CockpitSessionAnzeige(unlisted: row, known: old, at: Date(timeIntervalSince1970: 1_793_000_000))
        #expect(display.project == "Sternenkarte")
        #expect(display.session.hasPrefix("Sternenkarte · "))
        #expect(!display.session.contains("/Volumes"))
    }
}
#endif
