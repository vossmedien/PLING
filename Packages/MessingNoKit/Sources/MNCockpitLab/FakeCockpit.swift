import Foundation
import MNCockpit

/// One call the fake received, with exactly the values the port would hand to the tool.
public struct CockpitRecordedCall: Equatable, Sendable {
    public enum Tool: String, Sendable {
        case tasks, sessions, questions, completions, message, task, note, answer, stop, goal, status
    }

    public var tool: Tool
    public var requestID: String?
    public var sessionID: String?
    public var threadID: String?
    public var accountID: String?
    public var eventID: String?
    public var eventRevision: Int?
    public var text: String?
    public var intent: CockpitIntent?

    public init(tool: Tool, requestID: String? = nil, sessionID: String? = nil, threadID: String? = nil,
                accountID: String? = nil, eventID: String? = nil, eventRevision: Int? = nil, text: String? = nil,
                intent: CockpitIntent? = nil) {
        self.tool = tool
        self.requestID = requestID
        self.sessionID = sessionID
        self.threadID = threadID
        self.accountID = accountID
        self.eventID = eventID
        self.eventRevision = eventRevision
        self.text = text
        self.intent = intent
    }

    /// True when the call changes something in the Cockpit.
    public var isWrite: Bool { ![.tasks, .sessions, .questions, .completions, .status].contains(tool) }
}

/// Deterministic stand-in for the engine tests and the lab. It behaves like today's Cockpit (build 1812):
/// `orchestrator_message` has no consumer (`SOURCE_UNAVAILABLE`), writes are queued, the status tools move
/// them on. The strict schema check lives in `Scripts/cockpit-lab/fake_cockpit.py`.
public actor FakeCockpit: CockpitPort {
    public private(set) var calls: [CockpitRecordedCall] = []
    public var taskRows: [CockpitTaskRow]
    /// `cockpit_sessions`: every open session, also the ones without a task.
    public var sessionRows: [CockpitSessionRow]
    public var questionRows: [CockpitQuestionRow]
    public var completionRows: [CockpitCompletionRow]
    /// Rows per completions page; the cursor is the index of the next row.
    public var pageSize = 50
    /// The phase a status read reports per request ID; missing means `REQUEST_NOT_FOUND`.
    public var phases: [String: CockpitReceipt] = [:]
    /// The answer a finished task or message reports.
    public var answerText: String?
    /// A failure for every call of this tool until cleared.
    public var failures: [CockpitRecordedCall.Tool: CockpitPortError] = [:]
    /// Phase a write lands in; `done`/`answered` finish at once.
    public var writePhase: CockpitPhase = .queued
    /// Today no consumer exists for `orchestrator_message` (§4.N1).
    public var messageConsumer = false

    public init(tasks: [CockpitTaskRow] = [], sessions: [CockpitSessionRow] = [],
                questions: [CockpitQuestionRow] = [], completions: [CockpitCompletionRow] = [],
                answerText: String? = nil) {
        taskRows = tasks
        sessionRows = sessions
        questionRows = questions
        completionRows = completions
        self.answerText = answerText
    }

    public func setTasks(_ value: [CockpitTaskRow]) { taskRows = value }
    public func setSessions(_ value: [CockpitSessionRow]) { sessionRows = value }
    public func setQuestions(_ value: [CockpitQuestionRow]) { questionRows = value }
    public func setCompletions(_ value: [CockpitCompletionRow]) { completionRows = value }
    public func setFailure(_ error: CockpitPortError?, for tool: CockpitRecordedCall.Tool) { failures[tool] = error }
    public func setPhase(_ receipt: CockpitReceipt, for requestID: String) { phases[requestID] = receipt }
    public func forget(_ requestID: String) { phases[requestID] = nil }
    public func setWritePhase(_ value: CockpitPhase) { writePhase = value }
    public func setAnswerText(_ value: String?) { answerText = value }
    public func setMessageConsumer(_ value: Bool) { messageConsumer = value }
    public func setPageSize(_ value: Int) { pageSize = value }
    public func callsSnapshot() -> [CockpitRecordedCall] { calls }
    public func writes() -> [CockpitRecordedCall] { calls.filter(\.isWrite) }

    private func record(_ call: CockpitRecordedCall) throws {
        calls.append(call)
        if let failure = failures[call.tool] { throw failure }
    }

    private func land(_ requestID: String) -> CockpitReceipt {
        if let known = phases[requestID] { return known }
        let receipt = CockpitReceipt(phase: writePhase,
                                     answer: writePhase == .answered ? answerText : nil)
        phases[requestID] = receipt
        return receipt
    }

    public func tasks() async throws -> [CockpitTaskRow] {
        try record(.init(tool: .tasks))
        return taskRows
    }

    public func sessions() async throws -> [CockpitSessionRow] {
        try record(.init(tool: .sessions))
        return sessionRows
    }

    public func questions() async throws -> [CockpitQuestionRow] {
        try record(.init(tool: .questions))
        return questionRows
    }

    public func completions(since: Date, cursor: String?) async throws -> CockpitCompletionPage {
        try record(.init(tool: .completions))
        let rows = completionRows.filter { $0.endedAt >= since }.sorted { $0.endedAt > $1.endedAt }
        let start = cursor.flatMap(Int.init) ?? 0
        let end = min(rows.count, start + pageSize)
        guard start < end else { return CockpitCompletionPage(rows: []) }
        return CockpitCompletionPage(rows: Array(rows[start..<end]), nextCursor: end < rows.count ? String(end) : nil)
    }

    public func message(requestID: String, text: String) async throws -> CockpitReceipt {
        try record(.init(tool: .message, requestID: requestID, text: text))
        guard messageConsumer else { throw CockpitPortError.sourceUnavailable }
        return land(requestID)
    }

    public func task(requestID: String, text: String) async throws -> CockpitReceipt {
        try record(.init(tool: .task, requestID: requestID, text: text))
        return land(requestID)
    }

    public func note(requestID: String, sessionID: String, threadID: String, text: String) async throws -> CockpitReceipt {
        try record(.init(tool: .note, requestID: requestID, sessionID: sessionID, threadID: threadID, text: text))
        guard let row = taskRows.first(where: { $0.sessionID == sessionID }) else {
            throw CockpitPortError.rejected(code: "NOTE_TARGET_NOT_FOUND", text: "Keine solche Session.")
        }
        guard row.threadID == threadID else { throw CockpitPortError.threadMismatch }
        return land(requestID)
    }

    public func answer(requestID: String, eventID: String, eventRevision: Int, text: String) async throws -> CockpitReceipt {
        try record(.init(tool: .answer, requestID: requestID, eventID: eventID, eventRevision: eventRevision, text: text))
        guard questionRows.contains(where: { $0.eventID == eventID && $0.eventRevision == eventRevision }) else {
            throw CockpitPortError.questionGone
        }
        questionRows.removeAll { $0.eventID == eventID }
        return land(requestID)
    }

    public func stop(requestID: String, sessionID: String, accountID: String, threadID: String) async throws -> CockpitReceipt {
        try record(.init(tool: .stop, requestID: requestID, sessionID: sessionID, threadID: threadID, accountID: accountID))
        return land(requestID)
    }

    public func goal(requestID: String, sessionID: String, text: String) async throws -> CockpitReceipt {
        try record(.init(tool: .goal, requestID: requestID, sessionID: sessionID, text: text))
        return land(requestID)
    }

    public func status(requestID: String, intent: CockpitIntent) async throws -> CockpitReceipt {
        try record(.init(tool: .status, requestID: requestID, intent: intent))
        guard let receipt = phases[requestID] else { throw CockpitPortError.requestNotFound }
        return receipt
    }
}
