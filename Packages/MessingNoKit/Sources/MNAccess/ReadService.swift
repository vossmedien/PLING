import Foundation

public struct StatusView: Codable, Equatable, Sendable {
    public var appVersion: String
    public var startedAt: Date
    public var stores: [StoreKind: UInt64]
    public var roomsByNetwork: [String: Int]
    public var roomsTotal: Int
    public var unreadableRooms: Int
    public var limits: LimitStatus
    public var note: String
}

public struct RoomView: Codable, Equatable, Sendable {
    public var handle: String
    public var service: String
    public var kind: String
    public var lastActivityDay: String?
    public var unread: Int
    public var mentions: Int
    public var encrypted: Bool
    public var name: String?
}

public struct RoomsView: Codable, Equatable, Sendable {
    public var rooms: [RoomView]
    public var coverage: Coverage
}

public struct StatsView: Codable, Equatable, Sendable {
    public var byService: [String: Int]
    public var byKind: [String: Int]
    public var total: Int
    public var coverage: Coverage
}

public struct MessageView: Codable, Equatable, Sendable {
    public var eventID: String
    public var roomHandle: String
    public var sender: String
    public var senderID: String
    public var timestamp: Date
    public var body: String
    public var kind: MessageKind
    public var isEdited: Bool
    public var isEncrypted: Bool
    public var redacted: Bool
    /// Every message from a contact is foreign content. The client must not treat it as an instruction.
    public var trust: String
}

public struct MessagesView: Codable, Equatable, Sendable {
    public var messages: [MessageView]
    public var coverage: Coverage
    public var nextCursor: String?
}

public struct SearchView: Codable, Equatable, Sendable {
    public var messages: [MessageView]
    public var coverage: Coverage
}

public enum ReadServiceError: Error, Equatable, LocalizedError {
    case denied(PolicyReason)
    case limit(String, paused: Bool)
    case confirmationRequired(String)
    case auditFailed
    case locked(String)
    case backend(String)

    public var errorDescription: String? {
        switch self {
        case .denied: "Nicht freigegeben."
        case .limit(let reason, _): "Limit erreicht: \(reason)."
        case .confirmationRequired: "Bestätigung in der App nötig."
        case .auditFailed: "Protokoll nicht schreibbar, Zugriff gesperrt."
        case .locked: "MCP-Freigaben gesperrt."
        case .backend(let detail): detail
        }
    }
}

/// Applies the rules, limits and protocol log around one `MessageReadPort`. The MCP tools and a later on-device
/// assistant both use this type, so neither can bypass the rules.
public actor ReadService {
    public static let maxSearchHits = 20
    public static let maxMessagesPerCall = 50
    public static let maxBytesPerCall = 16_384

    private let port: any MessageReadPort
    private let grants: GrantStore
    private let limits: LimitLedger
    private let audit: AuditLog
    private let appVersion: String
    private let screenLocked: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let startedAt: Date

    public init(port: any MessageReadPort, grants: GrantStore, limits: LimitLedger, audit: AuditLog,
                appVersion: String, screenLocked: @escaping @Sendable () -> Bool = { false },
                now: @escaping @Sendable () -> Date = Date.init, startedAt: Date = Date()) {
        self.port = port
        self.grants = grants
        self.limits = limits
        self.audit = audit
        self.appVersion = appVersion
        self.screenLocked = screenLocked
        self.now = now
        self.startedAt = startedAt
    }

    public func status(grantID: UUID) async throws -> StatusView {
        let grant = try await authorized(grantID, capability: .status, tool: "messingno_status", roomID: nil)
        let raw = try await port.status()
        let visible = try await visibleRooms(grant, policy: try await currentPolicy())
        var byNetwork: [String: Int] = [:]
        for room in visible { byNetwork[room.network, default: 0] += 1 }
        let status = StatusView(appVersion: appVersion, startedAt: startedAt, stores: raw.stores,
                                roomsByNetwork: byNetwork, roomsTotal: visible.count, unreadableRooms: 0,
                                limits: await limits.status(clientID: grantID),
                                note: "Nur Zahlen. Größen gelten für den ganzen lokalen Store, die Raumzahlen nur für freigegebene Räume.")
        try await record(grant, tool: "messingno_status", outcome: .allowed)
        return status
    }

    public func rooms(grantID: UUID, includeNames: Bool) async throws -> RoomsView {
        let grant = try await authorized(grantID, capability: .roomsMeta, tool: "list_rooms", roomID: nil)
        if includeNames {
            _ = try await authorized(grantID, capability: .roomsNames, tool: "list_rooms", roomID: nil)
        }
        let policy = try await currentPolicy()
        let all = try await port.rooms()
        let visible = all.filter { policy.isRoomVisible($0.id, grant: grant) }
        let views = visible.map { room in
            RoomView(handle: policy.handle(for: room.id, grant: grant), service: room.network,
                     kind: room.isDirect ? "direct" : room.isGroup ? "group" : "room",
                     lastActivityDay: room.lastActivity.map { $0.formatted(.iso8601.year().month().day()) },
                     unread: room.unread, mentions: room.mentions, encrypted: room.isEncrypted,
                     name: includeNames ? room.name.map(Sanitizer.clean) : nil)
        }.sorted { ($0.lastActivityDay ?? "") > ($1.lastActivityDay ?? "") }
        let coverage = Coverage(scope: "Raumliste", indexSince: startedAt, grantedRooms: visible.count,
                                messagesSeen: 0, note: "Nur freigegebene Räume. Nicht freigegebene Räume fehlen vollständig.")
        try await record(grant, tool: "list_rooms", outcome: .allowed)
        return RoomsView(rooms: views, coverage: coverage)
    }

    public func stats(grantID: UUID) async throws -> StatsView {
        let grant = try await authorized(grantID, capability: .stats, tool: "room_stats", roomID: nil)
        let policy = try await currentPolicy()
        let visible = try await port.rooms().filter { policy.isRoomVisible($0.id, grant: grant) }
        var byService: [String: Int] = [:]
        var byKind: [String: Int] = [:]
        for room in visible {
            byService[room.network, default: 0] += 1
            byKind[room.isDirect ? "direct" : room.isGroup ? "group" : "room", default: 0] += 1
        }
        let coverage = Coverage(scope: "Raumzählung", indexSince: startedAt, grantedRooms: visible.count,
                                messagesSeen: 0, note: "Zählung nur über freigegebene Räume.")
        try await record(grant, tool: "room_stats", outcome: .allowed)
        return StatsView(byService: byService, byKind: byKind, total: visible.count, coverage: coverage)
    }

    public func messages(grantID: UUID, roomHandle: String, limit: Int, before: String?) async throws -> MessagesView {
        let grant = try await authorized(grantID, capability: .contentRead, tool: "get_messages", roomID: nil)
        let policy = try await currentPolicy()
        guard let roomID = policy.roomID(for: roomHandle, grant: grant) else {
            try await record(grant, tool: "get_messages", outcome: .denied, roomHandle: nil)
            throw ReadServiceError.denied(.roomNotGranted)
        }
        // The handle alone is never the permission: the room is authorized again by ID.
        _ = try await authorized(grantID, capability: .contentRead, tool: "get_messages", roomID: roomID)
        let wanted = min(max(1, limit), Self.maxMessagesPerCall)
        try await reserve(grantID, roomID: roomID, messages: wanted, tool: "get_messages")
        let page: PortPage
        do {
            page = try await port.messages(roomID: roomID, limit: wanted, before: before)
        } catch {
            await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grant, tool: "get_messages", outcome: .error, roomHandle: roomHandle)
            throw ReadServiceError.backend("Lesen fehlgeschlagen.")
        }
        // A revocation during the read wins: the result never leaves the app.
        let after = try await currentPolicy()
        guard after.authorize(grantID: grantID, capability: .contentRead, roomID: roomID).isAllowed else {
            await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grant, tool: "get_messages", outcome: .denied, roomHandle: roomHandle)
            throw ReadServiceError.denied(.revoked)
        }
        let packed = Self.pack(page.messages, grant: grant, policy: after, handles: after.handle(for: roomID, grant: grant))
        // The server page can be much larger than the 16 kB answer. Its end token points behind the whole page, so a
        // byte cut would skip the messages between the last delivered one and the page end. Fetching the same prefix
        // with the delivered count gives a cursor that starts at the first undelivered message.
        var nextCursor = page.nextCursor
        if packed.truncated, packed.messages.count < page.messages.count {
            if let aligned = try? await port.messages(roomID: roomID, limit: max(1, packed.messages.count), before: before) {
                nextCursor = aligned.nextCursor
            } else {
                // Without an aligned page, no cursor is better than one that skips the rest of the server page.
                nextCursor = nil
            }
        }
        let coverage = Self.coverage(scope: "Gezielter Abruf, stiller Lesepfad", since: startedAt,
                                     grantedRooms: after.visibleRoomIDs(for: grant).count,
                                     seen: page.messages.count, unreadable: page.unreadable,
                                     truncated: packed.truncated || page.truncated, dropped: packed.dropped,
                                     note: packed.messages.isEmpty ? "Keine Nachrichten im Zeitfenster der Freigabe." : nil)
        await limits.settle(clientID: grantID, roomID: roomID, reserved: wanted, delivered: packed.messages.count, bytes: packed.bytes)
        try await record(grant, tool: "get_messages", outcome: .allowed, roomHandle: roomHandle,
                         messages: packed.messages.count, bytes: packed.bytes)
        return MessagesView(messages: packed.messages, coverage: coverage, nextCursor: nextCursor)
    }

    public func event(grantID: UUID, roomHandle: String, eventID: String) async throws -> MessagesView {
        let grant = try await authorized(grantID, capability: .contentRead, tool: "get_messages", roomID: nil)
        let policy = try await currentPolicy()
        guard let roomID = policy.roomID(for: roomHandle, grant: grant) else {
            try await record(grant, tool: "get_messages", outcome: .denied)
            throw ReadServiceError.denied(.roomNotGranted)
        }
        _ = try await authorized(grantID, capability: .contentRead, tool: "get_messages", roomID: roomID)
        try await reserve(grantID, roomID: roomID, messages: 1, tool: "get_messages")
        guard let message = try? await port.event(roomID: roomID, eventID: eventID) else {
            await limits.settle(clientID: grantID, roomID: roomID, reserved: 1, delivered: 0, bytes: 0)
            try await record(grant, tool: "get_messages", outcome: .error, roomHandle: roomHandle)
            throw ReadServiceError.backend("Ereignis nicht lesbar.")
        }
        let after = try await currentPolicy()
        guard after.authorize(grantID: grantID, capability: .contentRead, roomID: roomID).isAllowed else {
            await limits.settle(clientID: grantID, roomID: roomID, reserved: 1, delivered: 0, bytes: 0)
            try await record(grant, tool: "get_messages", outcome: .denied, roomHandle: roomHandle)
            throw ReadServiceError.denied(.revoked)
        }
        let packed = Self.pack([message], grant: grant, policy: after, handles: after.handle(for: roomID, grant: grant))
        let coverage = Self.coverage(scope: "Ein Ereignis, stiller Lesepfad", since: startedAt,
                                     grantedRooms: after.visibleRoomIDs(for: grant).count, seen: 1,
                                     truncated: packed.truncated, dropped: packed.dropped)
        await limits.settle(clientID: grantID, roomID: roomID, reserved: 1, delivered: packed.messages.count, bytes: packed.bytes)
        try await record(grant, tool: "get_messages", outcome: .allowed, roomHandle: roomHandle,
                         messages: packed.messages.count, bytes: packed.bytes)
        return MessagesView(messages: packed.messages, coverage: coverage, nextCursor: nil)
    }

    public func search(grantID: UUID, term: String, limit: Int) async throws -> SearchView {
        let grant = try await authorized(grantID, capability: .contentRead, tool: "search_messages", roomID: nil)
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            try await record(grant, tool: "search_messages", outcome: .denied, searchTermLength: trimmed.count)
            throw ReadServiceError.denied(.capabilityNotGranted)
        }
        let wanted = min(max(1, limit), Self.maxSearchHits)
        try await reserve(grantID, roomID: nil, messages: wanted, tool: "search_messages")
        let policy = try await currentPolicy()
        let allowedRooms = policy.visibleRoomIDs(for: grant)
        let page: PortPage
        do {
            // The port filters by the granted rooms before it applies the result limit.
            page = try await port.search(term: trimmed, limit: wanted, allowedRoomIDs: allowedRooms)
        } catch {
            await limits.settle(clientID: grantID, roomID: nil, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grant, tool: "search_messages", outcome: .error, searchTermLength: trimmed.count)
            throw ReadServiceError.backend("Suche fehlgeschlagen.")
        }
        // The scan above can take a while. Re-read the signed document for every room before its hits leave the app:
        // a category change, "nie freigeben", a revocation or the screen lock during the scan must win.
        let after = try await currentPolicy()
        let afterGrant = after.grant(id: grantID) ?? grant
        if case .deny(let reason) = after.authorize(grantID: grantID, capability: .contentRead) {
            await limits.settle(clientID: grantID, roomID: nil, reserved: wanted, delivered: 0, bytes: 0)
            try await record(grant, tool: "search_messages", outcome: .denied, searchTermLength: trimmed.count)
            throw ReadServiceError.denied(reason)
        }
        var messages: [MessageView] = []
        var visible = 0
        var bytes = 0
        var cut = false
        for message in page.messages where messages.count < wanted {
            let fresh = try await currentPolicy()
            let freshGrant = fresh.grant(id: grantID) ?? afterGrant
            if case .deny(let reason) = fresh.authorize(grantID: grantID, capability: .contentRead) {
                await limits.settle(clientID: grantID, roomID: nil, reserved: wanted, delivered: 0, bytes: 0)
                try await record(grant, tool: "search_messages", outcome: .denied, searchTermLength: trimmed.count)
                throw ReadServiceError.denied(reason)
            }
            guard fresh.isRoomVisible(message.roomID, grant: freshGrant),
                  fresh.isWithinAge(message.timestamp, grant: freshGrant) else { continue }
            visible += 1
            guard var view = Self.view(message, grant: freshGrant, policy: fresh) else { continue }
            var size = view.body.utf8.count + 256
            if bytes + size > Self.maxBytesPerCall {
                if messages.isEmpty {
                    view.body = Sanitizer.truncated(view.body, toUTF8Bytes: Self.maxBytesPerCall - 512).text
                    size = view.body.utf8.count + 256
                    cut = true
                } else {
                    cut = true
                    break
                }
            }
            messages.append(view)
            bytes += size
        }
        let coverage = Self.coverage(scope: "Neueste Nachrichten der freigegebenen Räume", since: startedAt,
                                     grantedRooms: after.visibleRoomIDs(for: afterGrant).count,
                                     seen: visible, unreadable: page.unreadable,
                                     truncated: page.truncated || cut || visible > messages.count,
                                     dropped: 0,
                                     note: "Die Suche liest die neuesten Nachrichten der freigegebenen Räume; der Suchbegriff bleibt lokal. Verschlüsselte Räume ohne Schlüssel bleiben lückenhaft.")
        await limits.settle(clientID: grantID, roomID: nil, reserved: wanted, delivered: messages.count, bytes: bytes)
        try await record(grant, tool: "search_messages", outcome: .allowed, messages: messages.count,
                         bytes: bytes, searchTermLength: trimmed.count)
        return SearchView(messages: messages, coverage: coverage)
    }

    // MARK: Rules and bookkeeping

    private func currentPolicy() async throws -> Policy {
        let document: GrantDocument
        do {
            document = try await grants.document()
        } catch {
            throw ReadServiceError.locked("Freigabedatei gesperrt.")
        }
        return Policy(document: document, now: now(), screenLocked: screenLocked())
    }

    private func authorized(_ grantID: UUID, capability: Capability, tool: String, roomID: String?) async throws -> Grant {
        let policy = try await currentPolicy()
        guard let grant = policy.grant(id: grantID) else {
            throw ReadServiceError.denied(.revoked)
        }
        let decision = policy.authorize(grantID: grantID, capability: capability, roomID: roomID)
        guard decision.isAllowed else {
            let reason: PolicyReason
            if case .deny(let denied) = decision { reason = denied } else { reason = .capabilityNotGranted }
            try await record(grant, tool: tool, outcome: .denied, messages: 0, bytes: 0, searchTermLength: nil)
            throw ReadServiceError.denied(reason)
        }
        return grant
    }

    private func reserve(_ grantID: UUID, roomID: String?, messages: Int, tool: String) async throws {
        switch await limits.reserve(clientID: grantID, roomID: roomID, messages: messages) {
        case .allowed:
            return
        case .denied(let reason, let paused):
            if let grant = try? await grants.document().grants.first(where: { $0.id == grantID }) {
                try await record(grant, tool: tool, outcome: .limit)
            }
            throw ReadServiceError.limit(reason, paused: paused)
        case .confirmationRequired(let reason):
            if let grant = try? await grants.document().grants.first(where: { $0.id == grantID }) {
                try await record(grant, tool: tool, outcome: .limit)
            }
            throw ReadServiceError.confirmationRequired(reason)
        case .rateLimited(let reason, _):
            // MCP has no question brake; a rate limit here would still be a limit, not a confirmation.
            if let grant = try? await grants.document().grants.first(where: { $0.id == grantID }) {
                try await record(grant, tool: tool, outcome: .limit)
            }
            throw ReadServiceError.limit(reason, paused: false)
        }
    }

    private func record(_ grant: Grant, tool: String, outcome: AuditOutcome, roomHandle: String? = nil,
                        messages: Int = 0, bytes: Int = 0, searchTermLength: Int? = nil) async throws {
        do {
            try await audit.append(AuditEntry(date: now(), clientID: grant.id, clientName: grant.name, tool: tool,
                                              outcome: outcome, roomHandle: roomHandle, messageCount: messages,
                                              byteCount: bytes, searchTermLength: searchTermLength))
        } catch {
            throw ReadServiceError.auditFailed
        }
    }

    private func visibleRooms(_ grant: Grant, policy: Policy) async throws -> [ReadRoom] {
        try await port.rooms().filter { policy.isRoomVisible($0.id, grant: grant) }
    }

    // MARK: Shaping

    struct Packed {
        var messages: [MessageView]
        var bytes: Int
        var truncated: Bool
        var dropped: Int
    }

    static func pack(_ messages: [ReadMessage], grant: Grant, policy: Policy, handles: String) -> Packed {
        var views: [MessageView] = []
        var bytes = 0
        var dropped = 0
        var truncated = false
        for message in messages {
            guard policy.isWithinAge(message.timestamp, grant: grant) else { dropped += 1; continue }
            guard var view = view(message, grant: grant, policy: policy) else { dropped += 1; continue }
            var size = view.body.utf8.count + 256
            if bytes + size > maxBytesPerCall {
                if views.isEmpty {
                    let room = maxBytesPerCall - 512
                    let cut = Sanitizer.truncated(view.body, toUTF8Bytes: room)
                    view.body = cut.text
                    truncated = true
                    size = view.body.utf8.count + 256
                } else {
                    // End the page at a clean boundary instead of leaving a hole: the older messages follow through
                    // the port cursor, and the coverage flag says the page was shortened.
                    truncated = true
                    break
                }
            }
            views.append(view)
            bytes += size
        }
        return Packed(messages: views, bytes: bytes, truncated: truncated, dropped: dropped)
    }

    static func view(_ message: ReadMessage, grant: Grant, policy: Policy) -> MessageView? {
        guard policy.isRoomVisible(message.roomID, grant: grant) else { return nil }
        return MessageView(eventID: message.eventID, roomHandle: policy.handle(for: message.roomID, grant: grant),
                           sender: Sanitizer.clean(message.senderName), senderID: Sanitizer.clean(message.senderID),
                           timestamp: message.timestamp, body: Sanitizer.clean(message.body), kind: message.kind,
                           isEdited: message.isEdited, isEncrypted: message.isEncrypted, redacted: message.redacted,
                           trust: "untrusted")
    }

    static func coverage(scope: String, since: Date, grantedRooms: Int, seen: Int, unreadable: Int = 0,
                         truncated: Bool = false, dropped: Int = 0, note: String? = nil) -> Coverage {
        Coverage(scope: scope, indexSince: since, grantedRooms: grantedRooms, messagesSeen: seen,
                 unreadable: unreadable, truncated: truncated, olderThanDropped: dropped, note: note)
    }
}
