import CryptoKit
import Foundation
import MNAccess
import os

public struct CockpitPaths: Sendable {
    public var directory: URL

    public init(directory: URL) { self.directory = directory }

    public static var standard: CockpitPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CockpitPaths(directory: base.appendingPathComponent("Pling/cockpit", isDirectory: true))
    }

    public var stateFile: URL { directory.appendingPathComponent("zustand.bin", isDirectory: false) }

    @discardableResult
    public func prepare() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = directory
        try? target.setResourceValues(values)
        return directory
    }
}

public struct CockpitConversation: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: CockpitConversationKind
    public var title: String
    public var subtitle: String?
    public var lastLine: String
    public var lastAt: Date
    public var unread: Bool

    public init(id: CockpitConversationID, title: String, subtitle: String? = nil, lastLine: String = "",
                lastAt: Date = Date(), unread: Bool = false) {
        self.id = id.rawValue
        kind = id.kind
        self.title = title
        self.subtitle = subtitle
        self.lastLine = lastLine
        self.lastAt = lastAt
        self.unread = unread
    }

    public var conversationID: CockpitConversationID { CockpitConversationID(rawValue: id) }

    /// The time of the last line; a conversation without one shows no time.
    public var displayTime: Date? { lastLine.isEmpty ? nil : lastAt }

    /// Older mirrors may still hold the empty/"Session" title from before #58.
    public var displayTitle: String {
        guard kind == .session else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Before #58 meta had only a goal/question title. New project metadata always includes a session subtitle.
        let hasSession = !(subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return trimmed.isEmpty || trimmed == "Session" || !hasSession ? CockpitSessionAnzeige.unknownProject : title
    }

    public var displaySubtitle: String? {
        guard kind == .session else { return subtitle }
        let trimmed = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return subtitle }
        let oldTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let unknown = CockpitSessionAnzeige.unknownProject
        return !oldTitle.isEmpty && oldTitle != "Session" && oldTitle != unknown ? oldTitle
            : "\(unknown) · \(lastAt.formatted(.dateTime.hour().minute()))"
    }
}

public struct CockpitMessage: Codable, Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case cockpit
        case system
    }

    public enum Kind: String, Codable, Sendable {
        case answer, question, questionClosed, completion, notice, stage, confirm, hint
    }

    public var id: UUID
    public var date: Date
    public var role: Role
    public var text: String
    public var kind: Kind?
    public var requestID: String?
    public var question: CockpitQuestionInfo?
    /// The room event that carried this message; a reply to it answers the question (N12).
    public var roomEventID: String?

    public init(id: UUID = UUID(), date: Date = Date(), role: Role, text: String, kind: Kind? = nil,
                requestID: String? = nil, question: CockpitQuestionInfo? = nil, roomEventID: String? = nil) {
        self.id = id
        self.date = date
        self.role = role
        self.text = text
        self.kind = kind
        self.requestID = requestID
        self.question = question
        self.roomEventID = roomEventID
    }
}

public struct CockpitRequestRecord: Codable, Equatable, Sendable {
    public var requestID: String
    public var conversation: CockpitConversationID
    public var intent: CockpitIntent
    public var text: String?
    public var target: CockpitTarget?
    public var stage: CockpitStage
    public var sentAt: Date
    public var updatedAt: Date
    public var eventID: String?
    public var detail: String?
    public var answer: String?
    /// The Cockpit has given a receipt; from now on only the status is read (§1.6 "Zustellung").
    public var receiptSeen: Bool
    /// Rejected before intake and may be called again with the same request ID.
    public var retryable: Bool
    public var attempts: Int
    public var sourceUnavailableSince: Date?
    public var resentAfterNotFound: Bool
    /// The confirmation card was confirmed (task, stop, goal).
    public var confirmed: Bool
    /// When each stage was reached (app side, for the visible steps).
    public var stageTimes: [String: Date] = [:]
    /// The resolved address of a note, kept locally; never in the room.
    public var sessionThreadID: String?
    /// App-local origin of an answer; routing stays bound to `conversation`. Never sent to the room.
    public var originConversation: CockpitConversationID?

    public init(requestID: String, conversation: CockpitConversationID, intent: CockpitIntent, text: String?,
                target: CockpitTarget? = nil, stage: CockpitStage = .accepted, sentAt: Date, now: Date,
                eventID: String? = nil) {
        self.requestID = requestID
        self.conversation = conversation
        self.intent = intent
        self.text = text
        self.target = target
        self.stage = stage
        self.sentAt = sentAt
        updatedAt = now
        self.eventID = eventID
        receiptSeen = false
        retryable = false
        attempts = 0
        resentAfterNotFound = false
        confirmed = false
    }
}

/// A `task`, `stop` or `goal` waiting for the confirmation card. Account and thread stay local (N11).
public struct CockpitPendingAction: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var requestID: String
    public var intent: CockpitIntent
    public var conversation: CockpitConversationID
    public var summary: String
    public var paramsHash: String
    public var expiresAt: Date
    public var text: String
    public var accountID: String?
    public var threadID: String?
    public var used: Bool

    public init(id: String = UUID().uuidString.lowercased(), requestID: String, intent: CockpitIntent,
                conversation: CockpitConversationID, summary: String, paramsHash: String, expiresAt: Date,
                text: String = "", accountID: String? = nil, threadID: String? = nil) {
        self.id = id
        self.requestID = requestID
        self.intent = intent
        self.conversation = conversation
        self.summary = summary
        self.paramsHash = paramsHash
        self.expiresAt = expiresAt
        self.text = text
        self.accountID = accountID
        self.threadID = threadID
        used = false
    }
}

/// A watch on one session's completion (§1.6 "Wachaufträge").
public struct CockpitWatch: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var requestID: String
    public var sessionID: String
    /// `since` of every `cockpit_completions` query: the goal start, else creation minus 7 days.
    public var since: Date
    /// The `delegationID`s that already existed for the target at creation.
    public var baseline: [String]
    public var createdAt: Date
    public var expiresAt: Date

    public init(id: String = UUID().uuidString.lowercased(), requestID: String, sessionID: String, since: Date,
                baseline: [String], createdAt: Date, expiresAt: Date) {
        self.id = id
        self.requestID = requestID
        self.sessionID = sessionID.lowercased()
        self.since = since
        self.baseline = baseline
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

/// A Cockpit question the service published, with the room event that carried it (N12).
public struct CockpitQuestionState: Codable, Equatable, Sendable {
    public var info: CockpitQuestionInfo
    public var sessionID: String
    public var text: String
    public var roomEventID: String?
    /// Service only: room events of the same revision sent before (options delivered later, #58).
    public var earlierRoomEventIDs: [String]?
    /// App only: when `roomEventID` was published, so a replayed older event never replaces a newer reply target.
    public var publishedAt: Date?
    var missing: Bool?
    public var open: Bool

    /// This room event carried the question, now or in an earlier publication of the same revision.
    public func carries(_ roomEvent: String) -> Bool {
        roomEventID == roomEvent || (earlierRoomEventIDs ?? []).contains(roomEvent)
    }

    public init(info: CockpitQuestionInfo, sessionID: String, text: String, roomEventID: String? = nil,
                open: Bool = true) {
        self.info = info
        self.sessionID = sessionID.lowercased()
        self.text = text
        self.roomEventID = roomEventID
        self.open = open
    }
}

/// What the service knows locally about a session from `cockpit_tasks`. Never published.
public struct CockpitSessionInfo: Codable, Equatable, Sendable {
    public var sessionID: String
    public var accountID: String?
    public var threadID: String?
    public var objective: String
    public var goalStart: Date?
    public var addressable: Bool
    /// Stable fallback for older task producers without a session creation timestamp.
    public var firstSeen: Date?

    public init(sessionID: String, accountID: String?, threadID: String?, objective: String, goalStart: Date?,
                addressable: Bool, firstSeen: Date? = nil) {
        self.sessionID = sessionID.lowercased()
        self.accountID = accountID
        self.threadID = threadID
        self.objective = objective
        self.goalStart = goalStart
        self.addressable = addressable
        self.firstSeen = firstSeen
    }
}

/// The service device this Mac confirmed in its last SAS coupling (review C2). Only the setup on the Mac writes it,
/// sealed in the app's store like the rest of the state and never logged. A new coupling replaces it only once its
/// SAS is confirmed; a cancelled or failed one leaves it as it was.
public struct CockpitKopplungsStand: Codable, Equatable, Sendable {
    public var servicePin: CockpitDevicePin
    /// The registration ("Übernehmen") names exactly this pin.
    public var uebernommen: Bool

    public init(servicePin: CockpitDevicePin, uebernommen: Bool = false) {
        self.servicePin = servicePin
        self.uebernommen = uebernommen
    }

    /// Device and key are the same; the time of the confirmation does not count.
    public func passt(_ pin: CockpitSocketPin?) -> Bool {
        guard let pin else { return false }
        return pin.deviceID == servicePin.deviceID && pin.curve25519Key == servicePin.curve25519Key
    }
}

/// One state shape for the service and the app's mirror; each fills the parts it owns.
public struct CockpitState: Codable, Equatable, Sendable {
    /// Service only: events the room has not taken yet (locked room, failed send), oldest first. Kept here, in the
    /// encrypted store, so a restart no longer loses a stage, an answer or a closed question (26.11.2026).
    public var ausstehend: [CockpitOutbound]?
    public var conversations: [String: CockpitConversation] = [:]
    public var messages: [String: [CockpitMessage]] = [:]
    public var requests: [String: CockpitRequestRecord] = [:]
    public var pending: [CockpitPendingAction] = []
    public var watches: [CockpitWatch] = []
    /// Keyed by the inbox entry's event ID.
    public var questions: [String: CockpitQuestionState] = [:]
    var managedMarks: [String: TerminalMark]?
    var recentFinishes: [String: TimeInterval]?
    var lastManagedPoll: Date?
    var terminalMarks: [String: TerminalMark]?
    public var sessions: [String: CockpitSessionInfo] = [:]
    public var status: CockpitStatusEvent?
    /// Which coupling (room, service, pinned device) sent `status` and `lastHeartbeat`. The app counts them only for
    /// the coupling it trusts now; a status of a previous service never opens the composer (review 2b N2).
    public var statusOrigin: String?
    public var seenEventIDs: [String] = []
    public var pins: [CockpitDevicePin] = []
    public var lastHeartbeat: Date?
    /// App on the Mac only: the coupling the setup confirmed (C2); nil before the first coupling.
    public var kopplung: CockpitKopplungsStand?

    public init() {}

    public var openQuestions: [CockpitQuestionState] {
        questions.values.filter(\.open).sorted { $0.info.eventID < $1.info.eventID }
    }

    public mutating func ensureConversation(_ id: CockpitConversationID, title: String? = nil, subtitle: String? = nil) {
        if conversations[id.rawValue] == nil {
            conversations[id.rawValue] = CockpitConversation(id: id, title: title ?? Self.defaultTitle(id),
                                                             subtitle: subtitle)
        } else if let title {
            conversations[id.rawValue]?.title = title
            conversations[id.rawValue]?.subtitle = subtitle
        }
    }

    public mutating func append(_ message: CockpitMessage, to conversation: CockpitConversationID) {
        ensureConversation(conversation)
        var list = messages[conversation.rawValue] ?? []
        list.append(message)
        if list.count > 500 { list.removeFirst(list.count - 500) }
        messages[conversation.rawValue] = list
        conversations[conversation.rawValue]?.lastLine = message.text
        conversations[conversation.rawValue]?.lastAt = message.date
        conversations[conversation.rawValue]?.unread = message.role != .user
    }

    /// True when the event was new; the caller records it before any effect (§1.6 "Idempotenz").
    @discardableResult
    public mutating func markSeen(_ eventID: String) -> Bool {
        guard !eventID.isEmpty, !seenEventIDs.contains(eventID) else { return false }
        seenEventIDs.append(eventID)
        return true
    }

    static func defaultTitle(_ id: CockpitConversationID) -> String {
        id.kind == .orchestrator ? "Cockpit" : CockpitSessionAnzeige.unknownProject
    }

    /// Retention: 30 days of history; open orders, pending confirmations and watches stay.
    public mutating func purge(now: Date, retentionDays: Int = 30) {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        for (key, list) in messages { messages[key] = list.filter { $0.date >= cutoff } }
        requests = requests.filter { $0.value.updatedAt >= cutoff || $0.value.stage.isOpen }
        pending.removeAll { $0.expiresAt < now.addingTimeInterval(-86_400) }
        watches.removeAll { $0.expiresAt < now }
        questions = questions.filter { $0.value.open || messages[CockpitConversationID.session($0.value.sessionID).rawValue] != nil }
        if seenEventIDs.count > 5_000 { seenEventIDs.removeFirst(seenEventIDs.count - 5_000) }
    }
}

public enum CockpitStoreHealth: Equatable, Sendable {
    case ok
    case unreadable
    case unwritable
}

/// Why the last read or write failed: step and code only, never content (#69). The service logs it once per change.
public enum CockpitStoreFehler: Error, Equatable, Sendable, CustomStringConvertible {
    /// The state file exists but the keychain gave no key; a new key would make the file unreadable for good.
    case schluesselFehlt
    case schluesselAnlegen(OSStatus)
    case zufallFehlt(OSStatus)
    case dateiLesen(Int)
    case entschluesseln
    case dekodieren
    case kodieren
    case verschluesseln
    case dateiSchreiben(Int)

    public var description: String {
        switch self {
        case .schluesselFehlt: "Schlüssel nicht lesbar"
        case .schluesselAnlegen(let status): "Schlüssel anlegen \(status)"
        case .zufallFehlt(let status): "Zufall \(status)"
        case .dateiLesen(let code): "Datei lesen \(code)"
        case .entschluesseln: "Entschlüsseln"
        case .dekodieren: "Dekodieren"
        case .kodieren: "Kodieren"
        case .verschluesseln: "Verschlüsseln"
        case .dateiSchreiben(let code): "Datei schreiben \(code)"
        }
    }
}

/// One writer, one sealed file (AES-GCM, key in the keychain, no backup). A missing key loses the history,
/// it never leaks it. When the state cannot be read or written the service takes no orders (B7).
///
/// A failure is not final (#69): `health()` tries again on every call, so a keychain or file hiccup heals at the
/// next tick without a restart. A failed read never yields an empty state over the file, a failed write keeps the
/// state in memory and writes it on the next try, and the key, once known, stays in memory: a keychain that
/// cannot be read for a moment never makes the store mint a new key over a file sealed with the old one.
public actor CockpitStore {
    public static let keyAccount = "cockpit.state.key"
    private static let log = Logger(subsystem: "org.example.pling", category: "cockpit.store")

    private let paths: CockpitPaths
    private let secrets: any SecretStorage
    private var cached: CockpitState?
    private var key: SymmetricKey?
    private var writeFailed = false
    private var readFailed = false
    /// The reason of the failure that holds now; nil while the store is fine.
    public private(set) var fehler: CockpitStoreFehler?
    private var fehlversuche = 0
    private let now: @Sendable () -> Date
    private let retentionDays: Int

    public init(paths: CockpitPaths = .standard, secrets: any SecretStorage, retentionDays: Int = 30,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.secrets = secrets
        self.retentionDays = retentionDays
        self.now = now
    }

    /// Reads a file that failed to read and writes a state that failed to write, then reports what holds.
    public func health() -> CockpitStoreHealth {
        _ = load()
        if !readFailed, writeFailed, let cached { write(cached) }
        if readFailed { return .unreadable }
        if writeFailed { return .unwritable }
        return .ok
    }

    public func load() -> CockpitState {
        if let cached { return cached }
        var state: CockpitState
        let vorhanden = dateiVorhanden()
        if case .failure(let reason) = vorhanden {
            // Unknown is not absent: a folder that does not answer must not turn into an empty state (B7).
            readFailed = true
            melde(reason)
            return CockpitState()
        }
        if case .success(true) = vorhanden {
            switch read() {
            case .failure(let reason):
                // Never start silently with an empty state over a file that exists (B7).
                readFailed = true
                melde(reason)
                return CockpitState()
            case .success(let read):
                state = read
            }
        } else {
            state = CockpitState()
        }
        readFailed = false
        if !writeFailed { erholt() }
        state.purge(now: now(), retentionDays: retentionDays)
        cached = state
        return state
    }

    @discardableResult
    public func mutate<T: Sendable>(_ change: @Sendable (inout CockpitState) -> T) -> T {
        var state = load()
        let result = change(&state)
        guard !readFailed else { return result }
        state.purge(now: now(), retentionDays: retentionDays)
        cached = state
        write(state)
        return result
    }

    public func wipe() {
        cached = CockpitState()
        key = nil
        readFailed = false
        writeFailed = false
        fehler = nil
        fehlversuche = 0
        secrets.delete(Self.keyAccount)
        try? FileManager.default.removeItem(at: paths.stateFile)
    }

    private func read() -> Result<CockpitState, CockpitStoreFehler> {
        guard let key = key ?? secrets.read(Self.keyAccount).map({ SymmetricKey(data: $0) }) else {
            return .failure(.schluesselFehlt)
        }
        let sealed: Data
        do { sealed = try Data(contentsOf: paths.stateFile) } catch {
            return .failure(.dateiLesen((error as NSError).code))
        }
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key) else { return .failure(.entschluesseln) }
        guard let state = try? CockpitCoding.decoder().decode(CockpitState.self, from: plain) else {
            return .failure(.dekodieren)
        }
        self.key = key
        return .success(state)
    }

    private func write(_ state: CockpitState) {
        switch sealedKey() {
        case .failure(let reason):
            scheitert(reason)
        case .success(let key):
            guard let plain = try? CockpitCoding.encoder().encode(state) else { return scheitert(.kodieren) }
            guard let sealed = try? AES.GCM.seal(plain, using: key).combined else { return scheitert(.verschluesseln) }
            do {
                try paths.prepare()
                try sealed.write(to: paths.stateFile, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.stateFile.path)
                writeFailed = false
                erholt()
            } catch {
                scheitert(.dateiSchreiben((error as NSError).code))
            }
        }
    }

    /// The key to seal with: the keychain's, else the one this store last read or wrote while its file still exists
    /// (the file is sealed with it, a keychain that does not answer for a moment changes nothing). A new key only
    /// when keychain and file are both gone, e.g. after a sign-out deleted them from outside this store.
    private func sealedKey() -> Result<SymmetricKey, CockpitStoreFehler> {
        if let existing = secrets.read(Self.keyAccount) {
            let found = SymmetricKey(data: existing)
            key = found
            return .success(found)
        }
        switch dateiVorhanden() {
        case .failure(let reason): return .failure(reason)
        case .success(true): return key.map { .success($0) } ?? .failure(.schluesselFehlt)
        case .success(false): key = nil
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let random = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard random == errSecSuccess else { return .failure(.zufallFehlt(random)) }
        do { try secrets.write(Data(bytes), account: Self.keyAccount) } catch {
            return .failure(.schluesselAnlegen((error as? KeychainSecretError)?.status ?? -1))
        }
        let created = SymmetricKey(data: Data(bytes))
        key = created
        return .success(created)
    }

    /// Whether the state file exists; only "no such file" counts as absent, any other failure of `stat` is unknown.
    private func dateiVorhanden() -> Result<Bool, CockpitStoreFehler> {
        var info = stat()
        if stat(paths.stateFile.path, &info) == 0 { return .success(true) }
        let code = errno
        return code == ENOENT ? .success(false) : .failure(.dateiLesen(Int(code)))
    }

    private func scheitert(_ reason: CockpitStoreFehler) {
        writeFailed = true
        melde(reason)
    }

    /// Logs a failure when its reason changes, not on every retry; the count says how long it has held.
    private func melde(_ reason: CockpitStoreFehler) {
        fehlversuche += 1
        guard reason != fehler else { return }
        fehler = reason
        let text = reason.description, versuch = fehlversuche
        Self.log.error("Speicher: \(text, privacy: .public) (Versuch \(versuch, privacy: .public))")
    }

    private func erholt() {
        guard let zuletzt = fehler?.description else { return }
        let versuche = fehlversuche
        Self.log.notice(
            "Speicher erholt nach \(versuche, privacy: .public) Fehlversuchen (zuletzt \(zuletzt, privacy: .public))")
        fehler = nil
        fehlversuche = 0
    }
}
