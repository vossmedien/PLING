#if os(macOS)
import Foundation
import Testing
@testable import MNCockpit

@Suite("Cockpit-Helfer: Aufrufe und Antworten")
struct MCPCockpitPortTests {
    private let configuration = MCPCockpitPort.Configuration(
        executable: URL(fileURLWithPath: "/nicht/vorhanden"), workingDirectory: URL(fileURLWithPath: "/private/tmp/labor"),
        inbox: URL(fileURLWithPath: "/private/tmp/labor/Delegations"),
        sourceThreadID: "0198a0b1-0000-7000-8000-0000000000c1")
    private let request = "6c1d9e2a-3b4f-4a5c-8d6e-7f8091a2b3c4"
    private let session = "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31"
    private let account = "0a1b2c3d-0000-4000-8000-00000000a001"

    @Test("Die Fixture enthält die vierzehn erlaubten Werkzeuge und cockpit_sessions")
    func fixtureLoaded() {
        #expect(SchemaCheck.schemas.count == 15)
    }

    @Test("Jeder Schreibaufruf erfüllt das echte Schema", arguments: [
        MCPCockpitPort.Write.message(text: "Stand?"),
        .task(text: "Baue die Kartenansicht."),
        .note(sessionID: "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31", threadID: "labor-thread", text: "Bitte zuerst testen."),
        .answer(eventID: "labor-frage-1", eventRevision: 3, text: "Semikolon"),
        .stop(sessionID: "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31", accountID: "0a1b2c3d-0000-4000-8000-00000000a001",
              threadID: "labor-thread"),
        .goal(sessionID: "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31", text: "Export als CSV fertigstellen"),
    ])
    func writesMatchSchema(_ write: MCPCockpitPort.Write) {
        let arguments = MCPCockpitPort.arguments(write, requestID: request, configuration)
        #expect(SchemaCheck.violations(write.tool, arguments) == [])
    }

    @Test("Jeder Statusaufruf erfüllt das echte Schema", arguments: CockpitIntent.allCases.filter { $0 != .watch })
    func statusMatchesSchema(_ intent: CockpitIntent) {
        let (tool, arguments) = MCPCockpitPort.statusCall(intent: intent, requestID: request, configuration)
        #expect(SchemaCheck.violations(tool, arguments) == [])
    }

    @Test("Lesende Aufrufe erfüllen das echte Schema, Abschlüsse ohne Agent und Thread")
    func readsMatchSchema() {
        #expect(SchemaCheck.violations("cockpit_tasks", MCPCockpitPort.tasksArguments(configuration)) == [])
        #expect(SchemaCheck.violations("cockpit_inbox_decisions", MCPCockpitPort.questionsArguments(configuration)) == [])
        let completions = MCPCockpitPort.completionsArguments(since: Date(timeIntervalSince1970: 1_790_000_000),
                                                              cursor: "abc", configuration)
        #expect(SchemaCheck.violations("cockpit_completions", completions) == [])
        #expect(completions["external_agent_id"] == nil)
        #expect(completions["source_thread_id"] == nil)
    }

    @Test("Der Prüfer erkennt die früheren Fehler")
    func checkerCatchesOldMistakes() {
        // The first port sent external_agent_id and source_thread_id to cockpit_completions.
        var completions = MCPCockpitPort.completionsArguments(since: Date(), cursor: nil, configuration)
        completions["external_agent_id"] = "pling-cockpit"
        #expect(!SchemaCheck.violations("cockpit_completions", completions).isEmpty)
        var message = MCPCockpitPort.arguments(.message(text: "x"), requestID: request, configuration)
        message["source_session_id"] = session
        #expect(!SchemaCheck.violations("cockpit_orchestrator_message", message).isEmpty)
        message = MCPCockpitPort.arguments(.message(text: String(repeating: "a", count: 3_001)), requestID: request,
                                           configuration)
        #expect(!SchemaCheck.violations("cockpit_orchestrator_message", message).isEmpty)
        let stop = MCPCockpitPort.arguments(.stop(sessionID: session, accountID: "kein-uuid", threadID: "t"),
                                            requestID: request, configuration)
        #expect(!SchemaCheck.violations("cockpit_session_stop", stop).isEmpty)
    }

    @Test("Strukturierte Sessionliste (§4.1, #65): Flag und Seitenargumente senden, freshness auswerten")
    func structuredSessions() async throws {
        let arguments = MCPCockpitPort.sessionsArguments(configuration)
        #expect(arguments["structured"] as? Bool == true)
        #expect(arguments["scope"] as? String == "all")
        #expect(arguments["limit"] as? Int == 500)
        // The installed build 1893 knows `structured`, `compact`, `limit` and `offset`; nothing else goes out.
        #expect(SchemaCheck.violations("cockpit_sessions", arguments) == [])
        #expect(SchemaCheck.violations("cockpit_sessions",
                                       MCPCockpitPort.sessionsArguments(configuration, offset: 1_000)) == [])
        // The real TC values (1819 `SessionInsightListing`): `app_gone` and anything unknown mean closed.
        for closed in ["app_gone", "stale", "unbekannt"] {
            #expect(throws: CockpitPortError.notRunning) {
                try MCPCockpitPort.sessionRows(["freshness": closed, "sessions": []])
            }
        }
        #expect(try MCPCockpitPort.sessionRows(["freshness": "aging", "sessions": [["id": session, "name": "W"]]])
            .count == 1)
        let rows = try MCPCockpitPort.sessionRows(["freshness": "current", "sessions": [
            ["id": session.uppercased(), "name": "Lead", "role": "lead", "lead_binding_id": "b"],
        ]])
        #expect(rows.first?.sessionID == session)
        #expect(rows.first?.leadBindingID == "b")
        // The real row of build 1893 (`SessionInsightListing`): project name and goal are read, addresses stay rows.
        let named = try MCPCockpitPort.sessionRows(["written_at": "2026-11-12T12:00:00Z", "freshness": "current",
                                                    "sessions": [[
            "id": session, "name": "Labor-claude-1a2b3c4d", "role": "worker", "project_id": account,
            "project": "Sternenkarte", "status": "working", "goal": "Rechnungen: Abnahme", "account_id": account,
            "thread_id": "labor-thread", "worker_delegation_id": "1a2b3c4d",
        ]]])
        #expect(named.first?.project == "Sternenkarte")
        #expect(named.first?.goal == "Rechnungen: Abnahme")
        #expect(named.first?.workerDelegationID == "1a2b3c4d")
        // Without a helper the call fails like any other read; the engine then keeps the names it has.
        await #expect(throws: CockpitPortError.self) { try await MCPCockpitPort(configuration: configuration).sessions() }
    }

    @Test("Die Helferumgebung ist eine Erlaubnisliste")
    func environmentAllowlist() {
        var lab = configuration
        lab.home = URL(fileURLWithPath: "/private/tmp/labor/home")
        lab.relayFenceKeyFile = URL(fileURLWithPath: "/private/tmp/labor/fence.key")
        lab.labEnvironment = ["PLING_LAB_CALL_LOG": "/private/tmp/labor/calls.jsonl", "OTHER": "x"]
        let inherited = [
            "HOME": "/Users/nutzer", "PATH": "/opt/homebrew/bin:/usr/bin", "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CODEX_HOME": "/Users/nutzer/.codex", "TERMINAL_COCKPIT_SESSION_ID": "s", "COCKPIT_CONTROL_TOKEN": "nicht-erben",
            "TERMINAL_COCKPIT_ACCOUNT_ID": "a", "SSH_AUTH_SOCK": "/tmp/agent",
        ]
        let environment = MCPCockpitPort.environment(lab, inherited: inherited)
        #expect(Set(environment.keys) == ["TERMINAL_COCKPIT_DELEGATION_INBOX", "HOME", "PATH",
                                          "TERMINAL_COCKPIT_RELAY_FENCE_KEY_FILE", "PLING_LAB_CALL_LOG"])
        #expect(environment["TERMINAL_COCKPIT_DELEGATION_INBOX"] == "/private/tmp/labor/Delegations")
        #expect(environment["HOME"] == "/private/tmp/labor/home")
        #expect(environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        // A token comes only from the configuration, never inherited.
        #expect(environment["COCKPIT_CONTROL_TOKEN"] == nil)
    }

    @Test("Antworttexte werden nach §1.5 eingeordnet")
    func refusals() {
        #expect(MCPCockpitPort.refusal("COCKPIT_NOT_RUNNING: Cockpit zu") == .notRunning)
        #expect(MCPCockpitPort.refusal("Terminal Cockpit läuft nicht oder hat noch keine Sessions veröffentlicht.")
                == .notRunning)
        #expect(MCPCockpitPort.refusal("Terminal Cockpit hat noch keine Sessions veröffentlicht.") == .notRunning)
        #expect(MCPCockpitPort.refusal("SOURCE_UNAVAILABLE: kein Konsument") == .sourceUnavailable)
        // Real answer of build 1812 without a snapshot (read test §7 Nr. 3).
        #expect(MCPCockpitPort.refusal("HELPER_ACCOUNT_MISSING: Dieser MCP-Helper wurde ohne "
                                       + "TERMINAL_COCKPIT_ACCOUNT_ID gestartet.") == .helperAccountMissing)
        #expect(MCPCockpitPort.refusal("COCKPIT_NOT_RUNNING: Das Cockpit läuft nicht oder antwortet nicht; "
                                       + "nichts gespeichert.") == .notRunning)
        #expect(MCPCockpitPort.refusal("ORCHESTRATOR_THREAD_NOT_LOADED: lädt") == .threadNotLoaded)
        #expect(MCPCockpitPort.refusal("REQUEST_NOT_FOUND: unbekannt") == .requestNotFound)
        #expect(MCPCockpitPort.refusal("NOTE_TARGET_THREAD_MISMATCH: alt") == .threadMismatch)
        #expect(MCPCockpitPort.refusal("Die Rückfrage ist nicht mehr offen.") == .questionGone)
        #expect(MCPCockpitPort.refusal("EXTERNAL_CONTROL_OFF: aus") == .controlOff("EXTERNAL_CONTROL_OFF"))
        #expect(MCPCockpitPort.refusal("INVALID_ARGUMENT: x") == .rejected(code: "INVALID_ARGUMENT", text: "INVALID_ARGUMENT: x"))
        #expect(MCPCockpitPort.refusal("COCKPIT_NOT_RUNNING: x").isRetryable)
        #expect(!MCPCockpitPort.refusal("INVALID_ARGUMENT: x").isRetryable)
    }

    @Test("Strukturierte Quittung gewinnt, auch mit isError")
    func receipts() throws {
        let done = try MCPCockpitPort.receipt(.init(structured: ["phase": "stopped"], isError: true, text: "egal"))
        #expect(done.phase == .done)
        let answered = try MCPCockpitPort.receipt(.init(structured: ["phase": "answered", "answer": "Fertig."],
                                                       isError: false, text: ""))
        #expect(answered.answer == "Fertig.")
        #expect(throws: CockpitPortError.questionGone) {
            try MCPCockpitPort.receipt(.init(structured: ["phase": "failed",
                                                          "detail": "Die Rückfrage ist nicht mehr offen."],
                                             isError: false, text: ""))
        }
        #expect(throws: CockpitPortError.notRunning) {
            try MCPCockpitPort.receipt(.init(structured: nil, isError: true, text: "COCKPIT_NOT_RUNNING: zu"))
        }
    }

    @Test("Zeilen werden aus den echten Antwortformen gelesen")
    func rows() throws {
        let task = try #require(MCPCockpitPort.taskRow([
            "id": "t1", "sessionID": session.uppercased(), "accountID": account, "threadID": "th", "objective": "Ziel",
            "phase": "working", "presence": "present", "archivedAt": NSNull(), "nativeGoalCreatedAt": 1_790_000_000,
            "projectNames": ["Sternenkarte"], "firstPrompt": "Erster Auftrag", "sessionCreatedAt": "2026-11-11T10:30:00Z",
        ]))
        #expect(task.sessionID == session)
        #expect(task.isVisible && task.isAddressable)
        #expect(task.goalStart == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(task.projectNames == ["Sternenkarte"])
        #expect(task.firstPrompt == "Erster Auftrag")
        #expect(task.sessionCreatedAt == MCPCockpitPort.date("2026-11-11T10:30:00Z"))
        let orphan = try #require(MCPCockpitPort.taskRow(["id": "t2", "presence": "orphaned", "objective": "x"]))
        #expect(!orphan.isVisible && !orphan.isAddressable)
        #expect(MCPCockpitPort.questionRow(["eventID": "e", "eventRevision": 2, "sessionID": session,
                                            "answerable": false]) == nil)
        #expect(MCPCockpitPort.questionRow(["eventID": "e", "eventRevision": 2, "sessionID": session,
                                            "answerable": true, "owed": true]) == nil)
        let question = try #require(MCPCockpitPort.questionRow([
            "eventID": "e", "eventRevision": 2, "sessionID": session, "answerable": true, "title": "T", "body": "Frage?",
            "options": ["Semikolon", " ", "Komma", "Semikolon"],
        ]))
        #expect(question.text == "Frage?")
        #expect(question.options == ["Semikolon", "Komma"])
        let completion = try #require(MCPCockpitPort.completionRow([
            "delegationID": "d1", "sessionID": session, "result": "erfolg", "summary": "S", "title": "T",
            "endedAt": "2026-11-03T10:00:00.250Z",
        ]))
        #expect(completion.result == "erfolg")
    }
}
#endif
