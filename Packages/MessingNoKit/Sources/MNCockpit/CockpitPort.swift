import Foundation

/// A receipt phase as the Cockpit's status tools report it (§1.5 table, "Quittung").
public enum CockpitPhase: String, Codable, Equatable, Sendable {
    case queued
    case sending
    case delivered
    case answered
    case done
    case failed
    case unknown

    /// The order is finished on the Cockpit side.
    public var isFinal: Bool { self == .answered || self == .done || self == .failed || self == .unknown }
}

public struct CockpitReceipt: Codable, Equatable, Sendable {
    public var phase: CockpitPhase
    public var answer: String?
    public var reason: String?

    public init(phase: CockpitPhase, answer: String? = nil, reason: String? = nil) {
        self.phase = phase
        self.answer = answer
        self.reason = reason
    }
}

/// One row of `cockpit_tasks` (`action: list`, `scope: all`). Account, thread and project stay in the
/// service's local state; only display names, a short session label and the session ID reach the room (N11).
public struct CockpitTaskRow: Codable, Equatable, Sendable {
    public var taskID: String
    public var sessionID: String?
    public var accountID: String?
    public var threadID: String?
    public var objective: String
    public var phase: String
    public var presence: String?
    public var archived: Bool
    /// Unix seconds (`Int64` in the Cockpit), see §1.6 "Wachaufträge".
    public var nativeGoalCreatedAt: Int64?
    /// Additive display contract for #58; older Cockpit producers omit these fields.
    public var projectNames: [String]?
    public var firstPrompt: String?
    public var sessionCreatedAt: Date?

    public init(taskID: String, sessionID: String?, accountID: String?, threadID: String?, objective: String,
                phase: String, presence: String? = nil, archived: Bool = false, nativeGoalCreatedAt: Int64? = nil,
                projectNames: [String]? = nil, firstPrompt: String? = nil, sessionCreatedAt: Date? = nil) {
        self.taskID = taskID
        self.sessionID = sessionID?.lowercased()
        self.accountID = accountID
        self.threadID = threadID
        self.objective = objective
        self.phase = phase
        self.presence = presence
        self.archived = archived
        self.nativeGoalCreatedAt = nativeGoalCreatedAt
        self.projectNames = projectNames
        self.firstPrompt = firstPrompt
        self.sessionCreatedAt = sessionCreatedAt
    }

    /// Visible while the task is not archived or orphaned (§1.1).
    public var isVisible: Bool { !archived && presence != "orphaned" && presence != "archived" }
    /// A row without session or account (no owner) is shown but cannot be addressed.
    public var isAddressable: Bool { sessionID != nil && accountID != nil }

    public var goalStart: Date? {
        nativeGoalCreatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}

/// An answerable entry of `cockpit_inbox_decisions` with a session.
public struct CockpitQuestionRow: Codable, Equatable, Sendable {
    public var eventID: String
    public var eventRevision: Int
    public var sessionID: String
    public var title: String
    public var text: String
    public var options: [String]

    public init(eventID: String, eventRevision: Int, sessionID: String, title: String, text: String,
                options: [String] = []) {
        self.eventID = eventID
        self.eventRevision = eventRevision
        self.sessionID = sessionID.lowercased()
        self.title = title
        self.text = text
        self.options = options
    }
}

/// One row of the structured `cockpit_sessions` (§4.1): every open session, also the ones `cockpit_tasks` does not
/// list (workers of external orders, leads, interactive sessions). Only `project` (the display name) and the first
/// line of `goal` may reach the room; name, account, thread, project ID and bindings stay in the service (N11).
public struct CockpitSessionRow: Codable, Equatable, Sendable {
    public var sessionID: String
    public var name: String
    public var status: String?
    public var role: String
    public var accountID: String?
    public var threadID: String?
    public var projectID: String?
    /// The project's display name, as `projectNames` of a task.
    public var project: String?
    public var goal: String?
    public var leadBindingID: String?
    public var workerDelegationID: String?

    public init(sessionID: String, name: String, role: String, status: String? = nil, accountID: String? = nil, threadID: String? = nil,
                projectID: String? = nil, project: String? = nil, goal: String? = nil, leadBindingID: String? = nil,
                workerDelegationID: String? = nil) {
        self.sessionID = sessionID.lowercased()
        self.name = name
        self.status = status
        self.role = role
        self.accountID = accountID
        self.threadID = threadID
        self.projectID = projectID
        self.project = project
        self.goal = goal
        self.leadBindingID = leadBindingID
        self.workerDelegationID = workerDelegationID
    }
}

/// One row of `cockpit_completions`.
public struct CockpitCompletionRow: Codable, Equatable, Sendable {
    public var delegationID: String
    public var sessionID: String?
    public var result: String
    public var summary: String
    public var title: String
    public var endedAt: Date
    public var startedAt: Date?

    public init(delegationID: String, sessionID: String?, result: String, summary: String, title: String,
                endedAt: Date, startedAt: Date? = nil) {
        self.delegationID = delegationID
        self.sessionID = sessionID?.lowercased()
        self.result = result
        self.summary = summary
        self.title = title
        self.endedAt = endedAt
        self.startedAt = startedAt
    }
}

public struct CockpitCompletionPage: Equatable, Sendable {
    public var rows: [CockpitCompletionRow]
    public var nextCursor: String?

    public init(rows: [CockpitCompletionRow], nextCursor: String? = nil) {
        self.rows = rows
        self.nextCursor = nextCursor
    }
}

/// The Cockpit's answers, classified once (§1.5 "Antworten lesen").
public enum CockpitPortError: Error, Equatable, Sendable, LocalizedError {
    /// `COCKPIT_NOT_RUNNING` or the fixed text without a code; the order stays `accepted`.
    case notRunning
    /// The helper could not be started or ended; nothing reached the Cockpit.
    case helperDown(String)
    /// `SOURCE_UNAVAILABLE`: no consumer yet; today also the lasting N1 failure.
    case sourceUnavailable
    /// `HELPER_ACCOUNT_MISSING`: the external caller found no orchestrator account. Without a snapshot this is
    /// "Cockpit closed" (build 1812); with a running Cockpit the orchestrator is not reachable (review F4).
    case helperAccountMissing
    /// `ORCHESTRATOR_THREAD_NOT_LOADED`: the orchestrator is loading.
    case threadNotLoaded
    /// `REQUEST_NOT_FOUND` while reading a status.
    case requestNotFound
    /// `NOTE_TARGET_THREAD_MISMATCH` or another thread refusal: re-read the tasks.
    case threadMismatch
    /// The Cockpit has no open question with this entry any more (answered at the Mac).
    case questionGone
    /// Control is off or the token is missing/wrong; the code stays visible.
    case controlOff(String)
    /// Every other code: lasting, never repeated.
    case rejected(code: String, text: String)
    /// The write may have reached the Cockpit (timeout after stdin): only read the status from now on.
    case unknown(String)

    /// Rejected before intake; the same tool with the same request ID may be called again.
    public var isRetryable: Bool {
        switch self {
        case .notRunning, .helperDown, .sourceUnavailable, .helperAccountMissing, .threadNotLoaded: true
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notRunning: "Cockpit nicht erreichbar."
        case .helperDown(let detail): "Cockpit-Helfer nicht gestartet: \(detail)"
        case .sourceUnavailable: "SOURCE_UNAVAILABLE"
        case .helperAccountMissing: "Orchestrator nicht erreichbar (HELPER_ACCOUNT_MISSING)."
        case .threadNotLoaded: "Orchestrator lädt noch."
        case .requestNotFound: "REQUEST_NOT_FOUND"
        case .threadMismatch: "Session hat einen neuen Thread."
        case .questionGone: "Diese Rückfrage ist schon beantwortet."
        case .controlOff(let code): "Steuerung im Cockpit nicht freigegeben (\(code))."
        case .rejected(let code, let text): code.isEmpty ? text : "\(code): \(text)"
        case .unknown(let detail): "Übergabe unklar: \(detail)"
        }
    }
}

/// The only seam to the Cockpit (§1.5): exactly the allowlisted tools. The service uses the stdio helper,
/// tests and the lab their fakes.
public protocol CockpitPort: Sendable {
    /// `cockpit_tasks` `list`/`all`; throws `notRunning` when the snapshot is stale (reachability, N2).
    func tasks() async throws -> [CockpitTaskRow]
    /// `cockpit_inbox_decisions`; `controlOff` when steering is not allowed.
    func questions() async throws -> [CockpitQuestionRow]
    /// `cockpit_sessions` `scope: all`, structured; throws when the helper answers without structure (an older
    /// build) or the snapshot is not fresh. Only names depend on it, never reachability (#65).
    func sessions() async throws -> [CockpitSessionRow]
    /// `cockpit_completions` `scope: all`, newest first; `cursor` pages to older rows (N3).
    func completions(since: Date, cursor: String?) async throws -> CockpitCompletionPage
    func message(requestID: String, text: String) async throws -> CockpitReceipt
    func task(requestID: String, text: String) async throws -> CockpitReceipt
    func note(requestID: String, sessionID: String, threadID: String, text: String) async throws -> CockpitReceipt
    func answer(requestID: String, eventID: String, eventRevision: Int, text: String) async throws -> CockpitReceipt
    func stop(requestID: String, sessionID: String, accountID: String, threadID: String) async throws -> CockpitReceipt
    func goal(requestID: String, sessionID: String, text: String) async throws -> CockpitReceipt
    /// The matching `*_status` tool of the intent (§1.6 "Status je Absicht").
    func status(requestID: String, intent: CockpitIntent) async throws -> CockpitReceipt
}
