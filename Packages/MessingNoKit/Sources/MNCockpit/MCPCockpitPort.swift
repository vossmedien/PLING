#if os(macOS)
import Foundation

/// The service's way into the Cockpit: the existing stdio helper `TerminalCockpitMemoryServer`, spoken to as
/// any external agent does. Field names, tools and answers follow the real schemas
/// (`Scripts/cockpit-lab/cockpit-tools.schema.json`, captured from the installed helper).
public actor MCPCockpitPort: CockpitPort {
    public struct Configuration: Sendable {
        public var executable: URL
        /// The service's absolute state directory; it is the `cwd` of every call.
        public var workingDirectory: URL
        /// `TERMINAL_COCKPIT_DELEGATION_INBOX`. Without it the helper runs no Cockpit tool (P1).
        public var inbox: URL
        public var externalAgentID: String
        /// A fixed UUID, created once (format check in the Cockpit's message tools).
        public var sourceThreadID: String
        /// Only ever passed as `COCKPIT_CONTROL_TOKEN` in the child's environment, never as an argument.
        public var controlToken: String?
        /// Lab only: `HOME` and the relay fence key file inside the temporary folder (§7 Nr. 3).
        public var home: URL?
        public var relayFenceKeyFile: URL?
        /// Lab only: variables with the prefix `PLING_LAB_` for the fake Cockpit; everything else is dropped.
        public var labEnvironment: [String: String]
        public var timeout: Duration

        public init(executable: URL, workingDirectory: URL, inbox: URL = MCPCockpitPort.standardInbox,
                    externalAgentID: String = "pling-cockpit", sourceThreadID: String,
                    controlToken: String? = nil, home: URL? = nil, relayFenceKeyFile: URL? = nil,
                    labEnvironment: [String: String] = [:], timeout: Duration = .seconds(45)) {
            self.executable = executable
            self.workingDirectory = workingDirectory
            self.inbox = inbox
            self.externalAgentID = externalAgentID
            self.sourceThreadID = sourceThreadID
            self.controlToken = controlToken
            self.home = home
            self.relayFenceKeyFile = relayFenceKeyFile
            self.labEnvironment = labEnvironment
            self.timeout = timeout
        }
    }

    /// `DelegationInbox.standard` of the Cockpit: Application Support + `Pling/Delegations`.
    /// The service runs without App Sandbox, so this is the user's real folder (P1).
    public static var standardInbox: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pling/Delegations", isDirectory: true)
    }

    /// The helper's whole environment: an allowlist, nothing inherited. Never an account, session or
    /// coordinator variable: they would make the service a managed caller (§1.2 "Cockpit-Helfer").
    public static func environment(_ configuration: Configuration,
                                   inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment: [String: String] = [
            "TERMINAL_COCKPIT_DELEGATION_INBOX": configuration.inbox.path,
            "HOME": configuration.home?.path ?? inherited["HOME"] ?? NSHomeDirectory(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        if let token = configuration.controlToken, !token.isEmpty { environment["COCKPIT_CONTROL_TOKEN"] = token }
        if let fence = configuration.relayFenceKeyFile { environment["TERMINAL_COCKPIT_RELAY_FENCE_KEY_FILE"] = fence.path }
        for (key, value) in configuration.labEnvironment where key.hasPrefix("PLING_LAB_") { environment[key] = value }
        return environment
    }

    private let configuration: Configuration
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONBox, Error>] = [:]
    private var ready = false

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public func shutdown() {
        process?.terminate()
        process = nil
        input = nil
        ready = false
    }

    // MARK: - Reading

    public func tasks() async throws -> [CockpitTaskRow] {
        let result = try await call("cockpit_tasks", Self.tasksArguments(configuration))
        guard let structured = result.structured else { throw Self.refusal(result.text) }
        let rows = structured["tasks"] as? [[String: Any]] ?? []
        return rows.compactMap(Self.taskRow)
    }

    public func questions() async throws -> [CockpitQuestionRow] {
        let result = try await call("cockpit_inbox_decisions", Self.questionsArguments(configuration))
        guard let structured = result.structured else { throw Self.refusal(result.text) }
        let entries = structured["entries"] as? [[String: Any]] ?? []
        return entries.compactMap(Self.questionRow)
    }

    public func completions(since: Date, cursor: String?) async throws -> CockpitCompletionPage {
        let result = try await call("cockpit_completions",
                                    Self.completionsArguments(since: since, cursor: cursor, configuration))
        guard let structured = result.structured else { throw Self.refusal(result.text) }
        let rows = (structured["completions"] as? [[String: Any]] ?? []).compactMap(Self.completionRow)
        return CockpitCompletionPage(rows: rows, nextCursor: structured["nextCursor"] as? String)
    }

    /// `cockpit_sessions` with `structured: true` (§4.1), page by page. A helper from before §4.1 ignores the flag
    /// and answers with text only: that is a refusal here, and the caller goes on without names. "Cockpit closed"
    /// comes from `freshness`, never from parsing the text.
    public func sessions() async throws -> [CockpitSessionRow] {
        var rows: [CockpitSessionRow] = []
        for page in 0..<Self.sessionPages {
            let result = try await call("cockpit_sessions",
                                        Self.sessionsArguments(configuration, offset: page * Self.sessionPageSize))
            guard let structured = result.structured else { throw Self.refusal(result.text) }
            rows += try Self.sessionRows(structured)
            // The raw page decides: a row without an ID is dropped, but does not end the paging.
            guard (structured["sessions"] as? [Any])?.count == Self.sessionPageSize else { break }
        }
        return rows
    }

    // MARK: - Writing

    public func message(requestID: String, text: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_orchestrator_message", Self.arguments(.message(text: text),
                                                                                     requestID: requestID, configuration)))
    }

    public func task(requestID: String, text: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_orchestrator_task", Self.arguments(.task(text: text), requestID: requestID,
                                                                           configuration)))
    }

    public func note(requestID: String, sessionID: String, threadID: String, text: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_note", Self.arguments(.note(sessionID: sessionID, threadID: threadID, text: text),
                                                              requestID: requestID, configuration)))
    }

    public func answer(requestID: String, eventID: String, eventRevision: Int, text: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_inbox_action", Self.arguments(
            .answer(eventID: eventID, eventRevision: eventRevision, text: text), requestID: requestID, configuration)))
    }

    public func stop(requestID: String, sessionID: String, accountID: String, threadID: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_session_stop", Self.arguments(
            .stop(sessionID: sessionID, accountID: accountID, threadID: threadID), requestID: requestID, configuration)))
    }

    public func goal(requestID: String, sessionID: String, text: String) async throws -> CockpitReceipt {
        try await Self.receipt(call("cockpit_session_goal", Self.arguments(.goal(sessionID: sessionID, text: text),
                                                                      requestID: requestID, configuration)))
    }

    public func status(requestID: String, intent: CockpitIntent) async throws -> CockpitReceipt {
        let (tool, arguments) = Self.statusCall(intent: intent, requestID: requestID, configuration)
        return try await Self.receipt(call(tool, arguments))
    }

    // MARK: - Arguments (pure, checked against the real schemas in the tests)

    public static func tasksArguments(_ configuration: Configuration) -> [String: Any] {
        ["action": "list", "scope": "all", "cwd": configuration.workingDirectory.path,
         "external_agent_id": configuration.externalAgentID]
    }

    /// The schema's largest page; the answer names no total, so a full page asks for the next one.
    static let sessionPageSize = 500
    static let sessionPages = 8

    /// `structured: true` is required: without it the Cockpit keeps the text-only answer for Codex tiles.
    /// `compact` spares the helper its Git probe of every session folder; the rows are the same.
    public static func sessionsArguments(_ configuration: Configuration, offset: Int = 0) -> [String: Any] {
        ["scope": "all", "structured": true, "compact": true, "limit": sessionPageSize, "offset": offset,
         "cwd": configuration.workingDirectory.path]
    }

    /// `freshness` decides reachability; only a current or aging snapshot yields rows.
    static func sessionRows(_ structured: [String: Any]) throws -> [CockpitSessionRow] {
        let freshness = structured["freshness"] as? String ?? ""
        guard freshness == "current" || freshness == "aging" else { throw CockpitPortError.notRunning }
        return (structured["sessions"] as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return CockpitSessionRow(sessionID: id, name: row["name"] as? String ?? "", role: row["role"] as? String ?? "",
                                     status: row["status"] as? String,
                                     accountID: row["account_id"] as? String, threadID: row["thread_id"] as? String,
                                     projectID: row["project_id"] as? String, project: row["project"] as? String,
                                     goal: row["goal"] as? String,
                                     leadBindingID: row["lead_binding_id"] as? String,
                                     workerDelegationID: row["worker_delegation_id"] as? String)
        }
    }

    public static func questionsArguments(_ configuration: Configuration) -> [String: Any] {
        ["cwd": configuration.workingDirectory.path, "external_agent_id": configuration.externalAgentID]
    }

    /// `cockpit_completions` has no `external_agent_id` and no `source_thread_id` (additionalProperties false).
    public static func completionsArguments(since: Date, cursor: String?, _ configuration: Configuration) -> [String: Any] {
        var arguments: [String: Any] = ["scope": "all", "since": iso(since), "limit": 50,
                                        "cwd": configuration.workingDirectory.path]
        if let cursor { arguments["cursor"] = cursor }
        return arguments
    }

    public enum Write: Sendable {
        case message(text: String)
        case task(text: String)
        case note(sessionID: String, threadID: String, text: String)
        case answer(eventID: String, eventRevision: Int, text: String)
        case stop(sessionID: String, accountID: String, threadID: String)
        case goal(sessionID: String, text: String)

        public var tool: String {
            switch self {
            case .message: "cockpit_orchestrator_message"
            case .task: "cockpit_orchestrator_task"
            case .note: "cockpit_note"
            case .answer: "cockpit_inbox_action"
            case .stop: "cockpit_session_stop"
            case .goal: "cockpit_session_goal"
            }
        }
    }

    public static func arguments(_ write: Write, requestID: String, _ configuration: Configuration) -> [String: Any] {
        let agent = configuration.externalAgentID
        let cwd = configuration.workingDirectory.path
        let source: [String: Any] = [
            "request_id": requestID, "external_agent_id": agent, "source_thread_id": configuration.sourceThreadID,
            "cwd": cwd,
        ]
        switch write {
        case .message(let text):
            return source.merging(["message": text]) { $1 }
        case .task(let text):
            return source.merging(["message": text, "user_authorized": true]) { $1 }
        case .note(let session, let thread, let text):
            return source.merging(["text": text, "to": session, "target_thread_id": thread]) { $1 }
        case .answer(let eventID, let revision, let text):
            return ["request_id": requestID, "event_id": eventID, "event_revision": revision, "action": "answer",
                    "text": text, "cwd": cwd, "external_agent_id": agent]
        case .stop(let session, let account, let thread):
            return ["request_id": requestID, "session_id": session, "account_id": account,
                    "thread_id": thread.isEmpty ? "none" : thread, "cwd": cwd, "external_agent_id": agent]
        case .goal(let session, let text):
            return ["request_id": requestID, "session": session, "goal": text, "cwd": cwd, "external_agent_id": agent]
        }
    }

    public static func statusCall(intent: CockpitIntent, requestID: String,
                                  _ configuration: Configuration) -> (String, [String: Any]) {
        let agent = configuration.externalAgentID
        let cwd = configuration.workingDirectory.path
        let withSource: [String: Any] = ["request_id": requestID, "external_agent_id": agent,
                                         "source_thread_id": configuration.sourceThreadID, "cwd": cwd]
        let plain: [String: Any] = ["request_id": requestID, "external_agent_id": agent, "cwd": cwd]
        return switch intent {
        case .info, .task, .watch: ("cockpit_orchestrator_status", withSource)
        case .note: ("cockpit_note_status", withSource)
        case .answer: ("cockpit_inbox_action_status", plain)
        case .stop: ("cockpit_session_stop_status", plain)
        case .goal: ("cockpit_session_goal_status", plain)
        }
    }

    // MARK: - Answers (§1.5 "Antworten lesen")

    struct ToolResult {
        var structured: [String: Any]?
        var isError: Bool
        var text: String
    }

    /// `structuredContent` with a `phase` wins, whatever `isError` says. `isError` without structure is a
    /// refusal before intake; its code at the start of the text decides.
    static func receipt(_ result: ToolResult) throws -> CockpitReceipt {
        guard let structured = result.structured, let raw = structured["phase"] as? String else {
            throw Self.refusal(result.text)
        }
        let reason = (structured["error"] as? String) ?? (structured["reason"] as? String) ?? (structured["detail"] as? String)
        if raw == "failed", let reason, reason.contains(Self.questionGoneText) { throw CockpitPortError.questionGone }
        return CockpitReceipt(phase: Self.phase(raw), answer: structured["answer"] as? String, reason: reason)
    }

    static let questionGoneText = "Die Rückfrage ist nicht mehr offen."
    static let notRunningText = "Terminal Cockpit läuft nicht oder hat noch keine Sessions veröffentlicht"
    static let notPublishedText = "Terminal Cockpit hat noch keine Sessions veröffentlicht"

    static func phase(_ raw: String) -> CockpitPhase {
        switch raw {
        case "queued": .queued
        case "sending", "running", "stopping": .sending
        case "delivered": .delivered
        case "answered": .answered
        case "done", "stopped", "closed": .done
        case "failed": .failed
        default: .unknown
        }
    }

    /// The code table of §1.5. Until §4.N2 ships, "Cockpit closed" is also recognized by its fixed text.
    static func refusal(_ text: String) -> CockpitPortError {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("COCKPIT_NOT_RUNNING") || trimmed.hasPrefix(notRunningText)
            || trimmed.hasPrefix(notPublishedText) { return .notRunning }
        let code = Self.code(trimmed)
        switch code {
        // An external helper without account falls back to the orchestrator account of the app's snapshot
        // (TC `OrchestratorMessageTools.swift:151-157`; in 1819 still when the snapshot has no orchestrator
        // account, `:159-170`). Whether that means "Cockpit closed" or "orchestrator not reachable" depends
        // on `cockpit_tasks`; the engine decides with its reachability (review F4).
        case "HELPER_ACCOUNT_MISSING": return .helperAccountMissing
        case "SOURCE_UNAVAILABLE": return .sourceUnavailable
        case "ORCHESTRATOR_THREAD_NOT_LOADED": return .threadNotLoaded
        case "REQUEST_NOT_FOUND": return .requestNotFound
        case "NOTE_TARGET_THREAD_MISMATCH", "THREAD_MISMATCH": return .threadMismatch
        case "CONTROL_TOKEN_REQUIRED", "EXTERNAL_CONTROL_OFF", "CONTROL_TOKEN_INVALID": return .controlOff(code)
        default:
            if trimmed.contains(questionGoneText) { return .questionGone }
            return .rejected(code: code, text: trimmed.isEmpty ? "Werkzeug meldete einen Fehler" : trimmed)
        }
    }

    private static func code(_ text: String) -> String {
        guard let colon = text.firstIndex(of: ":") else { return "" }
        let head = text[..<colon]
        guard !head.isEmpty, head.allSatisfy({ $0.isUppercase || $0 == "_" || $0.isNumber }) else { return "" }
        return String(head)
    }

    // MARK: - Rows

    static func taskRow(_ row: [String: Any]) -> CockpitTaskRow? {
        guard let id = row["id"] as? String else { return nil }
        return CockpitTaskRow(
            taskID: id, sessionID: row["sessionID"] as? String, accountID: row["accountID"] as? String,
            threadID: row["threadID"] as? String, objective: row["objective"] as? String ?? "",
            phase: row["phase"] as? String ?? "", presence: row["presence"] as? String,
            archived: row["archivedAt"] != nil && !(row["archivedAt"] is NSNull),
            nativeGoalCreatedAt: (row["nativeGoalCreatedAt"] as? NSNumber)?.int64Value,
            projectNames: row["projectNames"] as? [String], firstPrompt: row["firstPrompt"] as? String,
            sessionCreatedAt: (row["sessionCreatedAt"] as? String).flatMap(date))
    }

    static func questionRow(_ row: [String: Any]) -> CockpitQuestionRow? {
        // `owed`: the session went on without an answer; the Cockpit keeps it on its own desk, Pling shows only what
        // a session still waits for (user 26.11.2026).
        guard row["answerable"] as? Bool == true, row["owed"] as? Bool != true,
              let session = row["sessionID"] as? String, !session.isEmpty,
              let id = row["eventID"] as? String, let revision = (row["eventRevision"] as? NSNumber)?.intValue else {
            return nil
        }
        return CockpitQuestionRow(eventID: id, eventRevision: revision, sessionID: session,
                                  title: row["title"] as? String ?? "Rückfrage", text: row["body"] as? String ?? "",
                                  options: (row["options"] as? [String] ?? []).filter {
                                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
    }

    static func completionRow(_ row: [String: Any]) -> CockpitCompletionRow? {
        guard let id = row["delegationID"] as? String, let ended = (row["endedAt"] as? String).flatMap(date) else {
            return nil
        }
        return CockpitCompletionRow(
            delegationID: id, sessionID: row["sessionID"] as? String, result: row["result"] as? String ?? "",
            summary: row["summary"] as? String ?? "", title: row["title"] as? String ?? "",
            endedAt: ended, startedAt: (row["startedAt"] as? String).flatMap(date))
    }

    static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    // MARK: - Process and JSON-RPC

    private var cwd: String { configuration.workingDirectory.path }

    private func call(_ tool: String, _ arguments: [String: Any]) async throws -> ToolResult {
        let result = try await request(method: "tools/call", params: ["name": tool, "arguments": arguments])
        let text = (result["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
        return ToolResult(structured: result["structuredContent"] as? [String: Any],
                          isError: result["isError"] as? Bool ?? false, text: text)
    }

    private func request(method: String, params: [String: Any]) async throws -> [String: Any] {
        try start()
        if !ready {
            _ = try await send(method: "initialize", params: [
                "protocolVersion": "2025-06-18", "capabilities": [:],
                "clientInfo": ["name": "PlingCockpitDienst", "version": "1"],
            ], afterWrite: .helperDown("Handshake ohne Antwort"))
            try write(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8) + Data([0x0A]))
            ready = true
        }
        return try await send(method: method, params: params,
                              afterWrite: .unknown("Zeitüberschreitung nach dem Schreiben")).value
    }

    private func start() throws {
        guard process == nil else { return }
        let process = Process()
        process.executableURL = configuration.executable
        process.currentDirectoryURL = configuration.workingDirectory
        process.environment = Self.environment(configuration)
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in Task { await self?.ended() } }
        do { try process.run() } catch { throw CockpitPortError.helperDown(error.localizedDescription) }
        self.process = process
        input = stdin.fileHandleForWriting
        let output = stdout.fileHandleForReading
        // One sequential reader: a JSON line is never split across tasks.
        Task.detached { [weak self] in
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                await self?.receive(data)
            }
        }
    }

    private func ended() {
        process = nil
        input = nil
        ready = false
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: CockpitPortError.helperDown("Helfer beendet")) }
    }

    private func send(method: String, params: [String: Any], afterWrite: CockpitPortError) async throws -> JSONBox {
        let id = nextID
        nextID += 1
        guard let data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method,
                                                                      "params": params]) else {
            throw CockpitPortError.helperDown("Aufruf nicht serialisierbar")
        }
        try write(data + Data([0x0A]))
        let timeout = configuration.timeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.expire(id, afterWrite)
        }
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }

    private func write(_ line: Data) throws {
        guard let input else { throw CockpitPortError.helperDown("Helfer läuft nicht") }
        do { try input.write(contentsOf: line) } catch { throw CockpitPortError.helperDown("Helfer nimmt nichts an") }
    }

    private func expire(_ id: Int, _ error: CockpitPortError) {
        // The line was written: the Cockpit may have taken it. Never resend blindly.
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func receive(_ chunk: Data) {
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<newline]
            buffer.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? Int, let continuation = pending.removeValue(forKey: id) else { continue }
            if let error = object["error"] as? [String: Any] {
                continuation.resume(throwing: Self.refusal(error["message"] as? String ?? ""))
            } else {
                continuation.resume(returning: JSONBox(value: object["result"] as? [String: Any] ?? [:]))
            }
        }
    }
}

/// JSON-RPC results cross actor isolation as a box; the dictionary is read once, locally.
struct JSONBox: @unchecked Sendable {
    let value: [String: Any]
}
#endif
