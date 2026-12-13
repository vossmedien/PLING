import Foundation
import MNAccess

/// A room as the assistant sees it: metadata only, never a message. N16: every chat is in unless the user took it out.
public struct AssistantRoom: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var network: String
    public var lastActivity: Date?
    public var isEncrypted: Bool
    public var memberCount: Int
    public var isDirect: Bool
    public var isGroup: Bool
    /// „Vom Assistenten ausnehmen“: the one switch a single chat has. Default: in.
    public var isExcluded: Bool
    /// N17: muted chats and status feeds stay local; the external provider never gets them.
    public var isMuted: Bool
    public var isStatusFeed: Bool

    public init(id: String, name: String, network: String, lastActivity: Date?, isEncrypted: Bool,
                memberCount: Int, isDirect: Bool, isGroup: Bool, isExcluded: Bool,
                isMuted: Bool = false, isStatusFeed: Bool = false) {
        self.id = id
        self.name = name
        self.network = network
        self.lastActivity = lastActivity
        self.isEncrypted = isEncrypted
        self.memberCount = memberCount
        self.isDirect = isDirect
        self.isGroup = isGroup
        self.isExcluded = isExcluded
        self.isMuted = isMuted
        self.isStatusFeed = isStatusFeed
    }

    public var isAvailable: Bool { !isExcluded }
    /// Whether this chat may travel to the external provider at all.
    public var mayLeaveDevice: Bool { !isExcluded && !isMuted && !isStatusFeed }
}

public struct AssistantAudioRef: Equatable, Sendable {
    public var eventID: String
    public var roomID: String
    public var roomName: String
    public var senderName: String
    public var timestamp: Date
    public var seconds: Double?

    public init(eventID: String, roomID: String, roomName: String, senderName: String, timestamp: Date,
                seconds: Double?) {
        self.eventID = eventID
        self.roomID = roomID
        self.roomName = roomName
        self.senderName = senderName
        self.timestamp = timestamp
        self.seconds = seconds
    }
}

public struct AssistantPage: Equatable, Sendable {
    public var messages: [AskMessage]
    public var unreadable: Int
    public var truncated: Bool
    public var audio: [AssistantAudioRef]
    /// Events that were deleted since an earlier question. Their transcript must not survive (N12).
    public var redactedEventIDs: [String]
    public var nextCursor: String?

    public init(messages: [AskMessage], unreadable: Int, truncated: Bool, audio: [AssistantAudioRef],
                redactedEventIDs: [String] = [], nextCursor: String? = nil) {
        self.messages = messages
        self.unreadable = unreadable
        self.truncated = truncated
        self.audio = audio
        self.redactedEventIDs = redactedEventIDs
        self.nextCursor = nextCursor
    }
}

public enum AssistantAccessError: Error, Equatable, LocalizedError {
    case notConnected
    case locked(String)
    case storeLocked(String)
    case denied
    case limit(String, paused: Bool)
    case auditFailed
    case backend

    public var errorDescription: String? {
        switch self {
        case .notConnected: "Der Posteingang ist nicht verbunden."
        case .locked(let reason): "Die Freigaben sind gesperrt: \(reason)"
        case .storeLocked(let reason): "Die Freigabe-Datei von Assistent und MCP ist gesperrt: \(reason)"
        case .denied: "Dieser Raum ist für den Assistenten nicht freigegeben."
        case .limit(let reason, _): "Grenze erreicht: \(reason). Der Assistent pausiert."
        case .auditFailed: "Das Protokoll ist nicht schreibbar. Der Assistent liest nicht."
        case .backend: "Der stille Lesepfad hat nicht geantwortet."
        }
    }
}

/// The assistant as a client of class `integriert`: its own grant in the signed document beside the MCP clients, its
/// own limits and the same protocol entries. It speaks `MessageReadPort` directly and never the MCP socket.
public actor AssistantAccess {
    public static let grantName = "Assistent"
    public static let maxRooms = 30
    public static let maxMessages = 300
    public static let pageLimit = 50

    private let port: any MessageReadPort
    private let grants: GrantStore
    private let limits: LimitLedger
    private let audit: AuditLog
    private let now: @Sendable () -> Date
    private let screenLocked: @Sendable () -> Bool
    private let ownUserID: @Sendable () async -> String?

    public init(port: any MessageReadPort, grants: GrantStore, limits: LimitLedger, audit: AuditLog,
                now: @escaping @Sendable () -> Date = Date.init,
                screenLocked: @escaping @Sendable () -> Bool = { false },
                ownUserID: @escaping @Sendable () async -> String? = { nil }) {
        self.port = port
        self.grants = grants
        self.limits = limits
        self.audit = audit
        self.now = now
        self.screenLocked = screenLocked
        self.ownUserID = ownUserID
    }

    // MARK: Grant

    /// Creates the assistant's own grant if it does not exist yet and returns its ID. The grant has read access
    /// only; no send, receipt, typing or join capability exists in the first place.
    @discardableResult
    public func ensureGrant() async throws -> UUID {
        let document: GrantDocument
        do { document = try await grants.document() } catch { throw Self.storeError(error) }
        if let existing = document.grants.first(where: { $0.clientClass == .integrated && $0.name == Self.grantName }) {
            return existing.id
        }
        return try await grants.mutate { document in
            if let existing = document.grants.first(where: {
                $0.clientClass == .integrated && $0.name == Self.grantName
            }) {
                return existing.id
            }
            let token = Grant.randomToken()
            let grant = Grant(name: Self.grantName, clientClass: .integrated,
                              capabilities: [.contentRead], roomIDs: [], maxAgeDays: nil,
                              tokenHash: Grant.hash(token: token))
            document.grants.append(grant)
            return grant.id
        }
    }

    /// N16: no setup. One-time change for an existing file: the two switches go on, PCC stays off. The version is
    /// written with them, so a later deliberate switch-off is never overwritten again.
    public static let assistantDefaultsVersion = 1

    public func prepare() async throws {
        try await ensureGrant()
        let stamp = now()
        try await grants.mutate { document in
            guard document.assistantDefaults < Self.assistantDefaultsVersion else { return }
            document.assistantSwitches.enabled = true
            document.assistantSwitches.voiceInAnswers = true
            document.assistantSwitches.cloudEnabled = false
            // A chat the user had put on the MCP never list stays out: the earlier decision keeps its meaning.
            let frueher = document.neverRoomIDs.subtracting(document.assistantExcludedRoomIDs)
            document.assistantExcludedRoomIDs.formUnion(document.neverRoomIDs)
            document.assistantDefaults = Self.assistantDefaultsVersion
            // Only a real carry-over may travel. A fresh install with no exclusions keeps its stamp empty, so it
            // cannot wipe the other device's list when it syncs.
            if !frueher.isEmpty { document.assistantExclusionsUpdatedAt = stamp }
        }
    }

    public func excludedRoomIDs() async throws -> Set<String> {
        do { return try await grants.document().assistantExcludedRoomIDs } catch { throw Self.storeError(error) }
    }

    /// The only per-chat switch. It goes through the signed document and travels with the encrypted account data (N11).
    public func setExcluded(_ excluded: Bool, roomID: String) async throws {
        let stamp = now()
        try await grants.mutate { document in
            if excluded {
                document.assistantExcludedRoomIDs.insert(roomID)
            } else {
                document.assistantExcludedRoomIDs.remove(roomID)
            }
            // Its own stamp: the exclusions travel, the switches do not, and clearing the last one still travels.
            document.assistantExclusionsUpdatedAt = stamp
        }
    }

    public func assistantGrantID() async -> UUID? {
        guard let document = try? await grants.document() else { return nil }
        return document.grants.first { $0.clientClass == .integrated && $0.name == Self.grantName }?.id
    }

    public func allRooms() async throws -> [AssistantRoom] {
        let excluded: Set<String>
        do { excluded = try await grants.document().assistantExcludedRoomIDs } catch { throw Self.storeError(error) }
        let rooms: [ReadRoom]
        do { rooms = try await port.rooms() } catch { throw AssistantAccessError.notConnected }
        return rooms.map { room in
            AssistantRoom(id: room.id, name: room.name ?? "Ohne Namen", network: room.network,
                          lastActivity: room.lastActivity, isEncrypted: room.isEncrypted,
                          memberCount: room.memberCount, isDirect: room.isDirect, isGroup: room.isGroup,
                          isExcluded: excluded.contains(room.id),
                          isMuted: room.isMuted, isStatusFeed: room.isStatusFeed)
        }.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    /// N16: every chat, minus the ones the user took out. N17: for the external provider, muted chats and status feeds
    /// are removed too — they never leave the device.
    public func visibleRooms(external: Bool = false) async throws -> [AssistantRoom] {
        try await allRooms().filter { room in
            external ? room.mayLeaveDevice : !room.isExcluded
        }
    }

    // MARK: Reading

    public func messages(roomID: String, limit: Int, before: String?, question: String) async throws -> AssistantPage {
        let grantID = try await ensureGrant()
        guard try await mayRead(roomID: roomID, grantID: grantID) else {
            try await record(grantID: grantID, tool: "assistant_read", outcome: .denied, roomID: roomID)
            throw AssistantAccessError.denied
        }
        let wanted = min(max(1, limit), AssistantAccess.pageLimit)
        switch await limits.reserve(clientID: grantID, roomID: roomID, messages: wanted) {
        case .allowed: break
        case .denied(let reason, let paused):
            try await record(grantID: grantID, tool: "assistant_read", outcome: .limit, roomID: roomID)
            throw AssistantAccessError.limit(reason, paused: paused)
        case .confirmationRequired(let reason):
            try await record(grantID: grantID, tool: "assistant_read", outcome: .limit, roomID: roomID)
            throw AssistantAccessError.limit(reason, paused: true)
        case .rateLimited(let reason, _):
            try await record(grantID: grantID, tool: "assistant_read", outcome: .limit, roomID: roomID)
            throw AssistantAccessError.limit(reason, paused: false)
        }

        let page: PortPage
        do {
            page = try await port.messages(roomID: roomID, limit: wanted, before: before)
        } catch {
            // A failed page is not a read: give the reservation back so repeated errors do not pause the assistant.
            await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grantID: grantID, tool: "assistant_read", outcome: .error, roomID: roomID)
            throw AssistantAccessError.backend
        }
        // An exclusion or revocation during the read wins; the result never reaches the model.
        guard try await mayRead(roomID: roomID, grantID: grantID) else {
            await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grantID: grantID, tool: "assistant_read", outcome: .denied, roomID: roomID)
            throw AssistantAccessError.denied
        }
        let after = Policy(document: try await currentDocument(), now: now(), screenLocked: screenLocked())
        let room = try await port.rooms().first { $0.id == roomID }
        let own = await ownUserID()
        var messages: [AskMessage] = []
        var audio: [AssistantAudioRef] = []
        var redacted: [String] = page.redactedEventIDs
        var bytes = 0
        for message in page.messages where after.isWithinAge(message.timestamp, grant: after.grant(id: grantID) ?? emptyGrant()) {
            let name = room?.name ?? "Chat"
            let isOwn = own.map { $0 == message.senderID } ?? false
            // A deleted message is gone: no text, no audio, and its transcript must disappear.
            if message.redacted { redacted.append(message.eventID); continue }
            bytes += message.body.utf8.count + 256
            if message.kind == .audio {
                audio.append(AssistantAudioRef(eventID: message.eventID, roomID: roomID, roomName: name,
                                               senderName: message.senderName, timestamp: message.timestamp,
                                               seconds: message.audioSeconds))
            }
            messages.append(AskMessage(eventID: message.eventID, roomID: roomID, roomName: name,
                                       senderName: Sanitizer.clean(message.senderName),
                                       timestamp: message.timestamp,
                                       body: Sanitizer.clean(message.body), isOwn: isOwn, isTranscript: false))
        }
        await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted,
                            delivered: messages.count, bytes: bytes)
        try await record(grantID: grantID, tool: "assistant_read", outcome: .allowed, roomID: roomID,
                         messages: messages.count, bytes: bytes)
        return AssistantPage(messages: messages, unreadable: page.unreadable, truncated: page.truncated,
                             audio: audio, redactedEventIDs: redacted, nextCursor: page.nextCursor)
    }

    /// One protocol entry for the whole question: counts and lengths only, never the question or a room name.
    public func recordQuestion(rooms: Int, messages: Int, bytes: Int, questionLength: Int, outcome: AuditOutcome) async {
        guard let grantID = try? await ensureGrant() else { return }
        try? await audit.append(AuditEntry(date: now(), clientID: grantID, clientName: Self.grantName,
                                           tool: "assistant_ask", outcome: outcome, roomHandle: nil,
                                           messageCount: messages, byteCount: bytes,
                                           searchTermLength: questionLength))
    }

    public func limitStatus() async -> LimitStatus? {
        guard let grantID = try? await ensureGrant() else { return nil }
        return await limits.status(clientID: grantID)
    }

    /// N17: one reservation per question, before reading. The message budget stays separate; this is the cost brake
    /// for the external provider and also protects the device model from runaway loops.
    public func reserveQuestion() async throws {
        guard let grantID = try? await ensureGrant() else { return }
        switch await limits.reserveQuestion(clientID: grantID) {
        case .allowed:
            return
        case .rateLimited(let reason, _):
            try await record(grantID: grantID, tool: "assistant_ask", outcome: .limit, roomID: nil)
            throw AssistantAccessError.limit(reason, paused: false)
        case .denied(let reason, _), .confirmationRequired(let reason):
            try await record(grantID: grantID, tool: "assistant_ask", outcome: .limit, roomID: nil)
            throw AssistantAccessError.limit(reason, paused: false)
        }
    }

    public func isScreenLocked() -> Bool { screenLocked() }

    /// nil when the server cannot be asked; only a definite "gone" deletes a stored text.
    public func eventAvailable(roomID: String, eventID: String) async -> Bool? {
        do {
            guard let message = try await port.event(roomID: roomID, eventID: eventID) else { return false }
            return !message.redacted
        } catch let error as ReadPortError {
            // The adapter uses `eventUnavailable` for an event that is gone or no longer a message; other errors
            // (network, backend) stay unknown, so a stored text is not deleted on a bad connection.
            if case .eventUnavailable = error { return false }
            return nil
        } catch {
            return nil
        }
    }

    public func switches() async throws -> AssistantSwitches {
        try await grants.document().assistantSwitches
    }

    // The switches are local and are not synced: they carry no account-data stamp.
    public func setEnabled(_ enabled: Bool) async throws {
        try await grants.mutate { document in
            document.assistantSwitches.enabled = enabled
        }
    }

    public func setCloud(_ enabled: Bool) async throws {
        try await grants.mutate { document in
            document.assistantSwitches.cloudEnabled = enabled
        }
    }

    /// N17: the signed switch for the external provider. The key lives in the keychain; the switch is the user's
    /// second, explicit decision.
    public func setExternalAI(_ enabled: Bool) async throws {
        try await grants.mutate { document in
            document.assistantSwitches.externalAI = enabled
        }
    }

    public func setVoiceInAnswers(_ enabled: Bool) async throws {
        try await grants.mutate { document in
            document.assistantSwitches.voiceInAnswers = enabled
        }
    }

    public func resume() async {
        guard let grantID = try? await ensureGrant() else { return }
        await limits.resume(grantID)
    }

    // MARK: Helpers

    private func currentDocument() async throws -> GrantDocument {
        do { return try await grants.document() } catch { throw Self.storeError(error) }
    }

    /// N16: every chat is readable unless the user took it out. The grant still carries the class, the capability,
    /// the expiry and the screen lock; the MCP positive list, category and never list do not apply here.
    private func mayRead(roomID: String, grantID: UUID) async throws -> Bool {
        let document = try await currentDocument()
        guard !document.assistantExcludedRoomIDs.contains(roomID) else { return false }
        return Policy(document: document, now: now(), screenLocked: screenLocked())
            .authorize(grantID: grantID, capability: .contentRead, roomID: nil,
                       masterSwitchRequired: false).isAllowed
    }

    private func record(grantID: UUID, tool: String, outcome: AuditOutcome, roomID: String?,
                        messages: Int = 0, bytes: Int = 0) async throws {
        let document = (try? await grants.document()) ?? GrantDocument()
        let grant = document.grants.first { $0.id == grantID }
        let handle = roomID.flatMap { id in grant.map { Policy(document: document).handle(for: id, grant: $0) } }
        do {
            try await audit.append(AuditEntry(date: now(), clientID: grantID, clientName: Self.grantName,
                                              tool: tool, outcome: outcome, roomHandle: handle,
                                              messageCount: messages, byteCount: bytes))
        } catch {
            throw AssistantAccessError.auditFailed
        }
    }

    /// The store's own reason stays visible: "Versionszähler fehlt" is what the user has to repair, not "gesperrt".
    private static func storeError(_ error: any Error) -> AssistantAccessError {
        if let store = error as? GrantStoreError {
            return .storeLocked(store.errorDescription ?? "Die Datei ließ sich nicht lesen.")
        }
        return .locked(error.localizedDescription)
    }

    private func emptyGrant() -> Grant {
        Grant(name: Self.grantName, clientClass: .integrated, capabilities: [.contentRead], tokenHash: Data())
    }
}
