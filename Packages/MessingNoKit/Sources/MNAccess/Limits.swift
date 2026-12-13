import Foundation
import CryptoKit

public struct LimitConfiguration: Equatable, Sendable {
    public var perCallMessages: Int
    public var perCallBytes: Int
    public var clientPerHour: Int
    public var clientPerDay: Int
    public var roomPerHour: Int
    public var weekRequiresConfirmationAbove: Int
    /// 0: a pause stays until the user resumes it (MCP). The assistant sets 15 minutes.
    public var pauseLifetime: TimeInterval
    /// N17: a separate cost brake in questions per hour. 0 means no question brake (MCP).
    public var questionsPerHour: Int

    public init(perCallMessages: Int = 50, perCallBytes: Int = 16_384, clientPerHour: Int = 300,
                clientPerDay: Int = 2_000, roomPerHour: Int = 100, weekRequiresConfirmationAbove: Int = 5_000,
                pauseLifetime: TimeInterval = 0, questionsPerHour: Int = 0) {
        self.perCallMessages = perCallMessages
        self.perCallBytes = perCallBytes
        self.clientPerHour = clientPerHour
        self.clientPerDay = clientPerDay
        self.roomPerHour = roomPerHour
        self.weekRequiresConfirmationAbove = weekRequiresConfirmationAbove
        self.pauseLifetime = pauseLifetime
        self.questionsPerHour = questionsPerHour
    }

    /// The in-app assistant reads on the user's own device. N17 raises the message budget so normal questions never
    /// hit the hour limit, and adds a question brake (120 per hour) for the external provider's cost.
    public static var assistant: LimitConfiguration {
        LimitConfiguration(perCallMessages: 50, perCallBytes: 64_000, clientPerHour: 10_000,
                           clientPerDay: 40_000, roomPerHour: 1_000, weekRequiresConfirmationAbove: 200_000,
                           pauseLifetime: 15 * 60, questionsPerHour: 120)
    }
}

public enum LimitDecision: Equatable, Sendable {
    case allowed
    case denied(reason: String, paused: Bool)
    case confirmationRequired(reason: String)
    /// N17 cost brake: not a pause, but the next question is possible at `retryAfter`.
    case rateLimited(reason: String, retryAfter: Date)
}

public struct LimitStatus: Codable, Equatable, Sendable {
    public var pausedReason: String?
    public var usedThisHour: Int
    public var usedToday: Int
    public var usedThisWeek: Int
    public var remainingThisHour: Int
    public var remainingToday: Int
    public var remainingThisWeek: Int
    /// N17: when a pause or the question brake ends. The message names this time instead of a bare „pausiert“.
    public var retryAfter: Date?

    public init(pausedReason: String?, usedThisHour: Int, usedToday: Int, usedThisWeek: Int,
                remainingThisHour: Int, remainingToday: Int, remainingThisWeek: Int,
                retryAfter: Date? = nil) {
        self.pausedReason = pausedReason
        self.usedThisHour = usedThisHour
        self.usedToday = usedToday
        self.usedThisWeek = usedThisWeek
        self.remainingThisHour = remainingThisHour
        self.remainingToday = remainingToday
        self.remainingThisWeek = remainingThisWeek
        self.retryAfter = retryAfter
    }
}

/// Counts what left the app. Numbers only; no room IDs, no client tokens, no text.
public actor LimitLedger {
    private struct Usage {
        var date: Date
        var clientID: UUID
        var roomID: String?
        var messages: Int
        var bytes: Int
    }

    public let configuration: LimitConfiguration
    private let now: @Sendable () -> Date
    private let persistence: LimitPersistence?
    private var persistenceBroken = false
    private var usages: [Usage] = []
    private var paused: [UUID: String] = [:]
    /// When the pause started. Not persisted: after a restart the first attempt starts the clock again.
    private var pausedAt: [UUID: Date] = [:]
    /// N17: the real end of the window that caused the pause (full hour/day), not just the 15-minute pause.
    private var pausedUntil: [UUID: Date] = [:]
    private var weeklyConfirmation: Set<UUID> = []
    /// N17 question brake: one date per question, independent of the message count.
    private var questions: [Date] = []

    public init(configuration: LimitConfiguration = LimitConfiguration(),
                persistence: LimitPersistence? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.persistence = persistence
        self.now = now
        if let persistence {
            do {
                if let stored = try persistence.load() {
                    // Files from before the hash change still hold plain room IDs. Hash them once on load, so an
                    // existing file neither keeps plaintext on disk nor loses its counts.
                    usages = stored.usages.map { Usage(date: $0.date, clientID: $0.clientID,
                                                       roomID: Self.migratedRoomKey($0.roomID),
                                                       messages: $0.messages, bytes: $0.bytes) }
                    var restoredPaused: [UUID: String] = [:]
                    for (key, value) in stored.paused {
                        if let id = UUID(uuidString: key) { restoredPaused[id] = value }
                    }
                    paused = restoredPaused
                    weeklyConfirmation = Set(stored.weekly.compactMap(UUID.init(uuidString:)))
                    questions = stored.questions ?? []
                }
            } catch {
                persistenceBroken = true
            }
        }
    }

    /// Checks the next call. `bytes` is an estimate before reading; the actual result is recorded afterwards.
    public func reserve(clientID: UUID, roomID: String?, messages: Int, bytes: Int = 0) -> LimitDecision {
        let date = now()
        let roomKey = Self.roomKey(roomID)
        prune(before: date)
        if persistenceBroken {
            return .denied(reason: "Limitdatei gesperrt", paused: true)
        }
        if let reason = paused[clientID] {
            // A pause ends at the real window end when one is known; otherwise after the configured lifetime.
            let until = pausedUntil[clientID] ?? pausedAt[clientID].map {
                $0.addingTimeInterval(configuration.pauseLifetime)
            }
            if let until, date >= until {
                paused[clientID] = nil
                pausedAt[clientID] = nil
                pausedUntil[clientID] = nil
                persist()
            } else {
                if configuration.pauseLifetime > 0, pausedAt[clientID] == nil { pausedAt[clientID] = date }
                return .denied(reason: reason, paused: true)
            }
        }
        if messages > configuration.perCallMessages || bytes > configuration.perCallBytes {
            // MCP has no lifetime: the pause stays until the user resumes. The assistant gets its normal window.
            let until = configuration.pauseLifetime > 0
                ? date.addingTimeInterval(configuration.pauseLifetime) : Date.distantFuture
            return pause(clientID, reason: "Aufrufgrenze", until: until)
        }
        let hour = date.addingTimeInterval(-3_600)
        let day = date.addingTimeInterval(-86_400)
        let week = date.addingTimeInterval(-7 * 86_400)
        let clientHour = usages.filter { $0.clientID == clientID && $0.date >= hour }.reduce(0) { $0 + $1.messages }
        let clientDay = usages.filter { $0.clientID == clientID && $0.date >= day }.reduce(0) { $0 + $1.messages }
        let clientWeek = usages.filter { $0.clientID == clientID && $0.date >= week }.reduce(0) { $0 + $1.messages }
        let roomHour = roomKey.map { room in
            usages.filter { $0.clientID == clientID && $0.roomID == room && $0.date >= hour }.reduce(0) { $0 + $1.messages }
        } ?? 0
        if clientHour + messages > configuration.clientPerHour {
            let oldest = usages.filter { $0.clientID == clientID && $0.date >= hour }.map(\.date).min() ?? date
            return pause(clientID, reason: "Stundengrenze", until: oldest.addingTimeInterval(3_600))
        }
        if clientDay + messages > configuration.clientPerDay {
            let oldest = usages.filter { $0.clientID == clientID && $0.date >= day }.map(\.date).min() ?? date
            return pause(clientID, reason: "Tagesgrenze", until: oldest.addingTimeInterval(86_400))
        }
        if roomHour + messages > configuration.roomPerHour {
            let oldest = usages.filter {
                $0.clientID == clientID && $0.roomID == roomKey && $0.date >= hour
            }.map(\.date).min() ?? date
            return pause(clientID, reason: "Raumgrenze", until: oldest.addingTimeInterval(3_600))
        }
        if clientWeek + messages > configuration.weekRequiresConfirmationAbove {
            if weeklyConfirmation.contains(clientID) {
                weeklyConfirmation.remove(clientID)
            } else {
                return .confirmationRequired(reason: "Wochenbudget")
            }
        }
        // Book the reservation immediately. Parallel connections therefore see it before the first answer is packed.
        usages.append(Usage(date: date, clientID: clientID, roomID: roomKey, messages: messages, bytes: 0))
        persist()
        return .allowed
    }

    /// N17: counts one question, not the messages it reads. This is the cost brake for the external provider.
    public func reserveQuestion(clientID: UUID) -> LimitDecision {
        guard configuration.questionsPerHour > 0 else { return .allowed }
        let date = now()
        prune(before: date)
        let hour = date.addingTimeInterval(-3_600)
        let recent = questions.filter { $0 >= hour }.sorted()
        if recent.count >= configuration.questionsPerHour, let oldest = recent.first {
            return .rateLimited(reason: "Fragenbegrenzung",
                                retryAfter: oldest.addingTimeInterval(3_600))
        }
        questions.append(date)
        persist()
        return .allowed
    }

    /// Corrects the reservation to the number actually delivered and records the bytes.
    public func settle(clientID: UUID, roomID: String?, reserved: Int, delivered: Int, bytes: Int) {
        let roomKey = Self.roomKey(roomID)
        if let index = usages.lastIndex(where: {
            $0.clientID == clientID && $0.roomID == roomKey && $0.messages == reserved
        }) {
            usages[index].messages = delivered
            usages[index].bytes = bytes
        } else if delivered > 0 || bytes > 0 {
            usages.append(Usage(date: now(), clientID: clientID, roomID: roomKey, messages: delivered, bytes: bytes))
        }
        persist()
    }

    public func resume(_ clientID: UUID) {
        paused[clientID] = nil
        pausedAt[clientID] = nil
        pausedUntil[clientID] = nil
        weeklyConfirmation.remove(clientID)
        persist()
    }

    /// The settings page shows the lock and offers an explicit reset; a broken file still denies every call.
    public var isPersistenceBroken: Bool { persistenceBroken }

    /// Explicit reset after sign-out or a corrupted store: no usage, no pause, no broken flag.
    public func reset() {
        usages = []
        paused = [:]
        pausedAt = [:]
        pausedUntil = [:]
        weeklyConfirmation = []
        questions = []
        persistenceBroken = false
        try? persistence?.remove()
    }

    /// Books what was delivered instead of what was reserved. `reserve` counts the request so parallel calls cannot
    /// slip through; a short page must not shorten the next window.
    public func settle(clientID: UUID, roomID: String, delivered: Int, bytes: Int) {
        if let index = usages.lastIndex(where: { $0.clientID == clientID && $0.roomID == roomID && $0.messages > 0 }) {
            usages[index].messages = min(usages[index].messages, max(0, delivered))
            usages[index].bytes += bytes
        } else {
            usages.append(Usage(date: now(), clientID: clientID, roomID: roomID, messages: max(0, delivered), bytes: bytes))
        }
    }

    /// The user confirmed the next call above the weekly threshold in the app.
    public func confirmNextCall(_ clientID: UUID) {
        weeklyConfirmation.insert(clientID)
        persist()
    }

    public func status(clientID: UUID) -> LimitStatus {
        let date = now()
        prune(before: date)
        let hour = date.addingTimeInterval(-3_600)
        let day = date.addingTimeInterval(-86_400)
        let week = date.addingTimeInterval(-7 * 86_400)
        let clientHour = usages.filter { $0.clientID == clientID && $0.date >= hour }.reduce(0) { $0 + $1.messages }
        let clientDay = usages.filter { $0.clientID == clientID && $0.date >= day }.reduce(0) { $0 + $1.messages }
        let clientWeek = usages.filter { $0.clientID == clientID && $0.date >= week }.reduce(0) { $0 + $1.messages }
        let pauseReason: String? = {
            guard let reason = paused[clientID] else { return nil }
            if let until = pausedUntil[clientID] { return until > date ? reason : nil }
            if configuration.pauseLifetime > 0,
               let since = pausedAt[clientID],
               date.timeIntervalSince(since) >= configuration.pauseLifetime { return nil }
            return reason
        }()
        let retryAfter: Date? = {
            if paused[clientID] != nil {
                if let until = pausedUntil[clientID], until > date { return until }
                if configuration.pauseLifetime > 0, let since = pausedAt[clientID] {
                    let until = since.addingTimeInterval(configuration.pauseLifetime)
                    if until > date { return until }
                }
            }
            // N17 cost brake: the next free slot is one hour after the oldest counted question.
            if configuration.questionsPerHour > 0 {
                let recent = questions.filter { $0 >= hour }.sorted()
                if recent.count >= configuration.questionsPerHour, let oldest = recent.first {
                    return oldest.addingTimeInterval(3_600)
                }
            }
            return nil
        }()
        return LimitStatus(pausedReason: pauseReason, usedThisHour: clientHour, usedToday: clientDay,
                           usedThisWeek: clientWeek,
                           remainingThisHour: max(0, configuration.clientPerHour - clientHour),
                           remainingToday: max(0, configuration.clientPerDay - clientDay),
                           remainingThisWeek: max(0, configuration.weekRequiresConfirmationAbove - clientWeek),
                           retryAfter: retryAfter)
    }

    private func pause(_ clientID: UUID, reason: String, until: Date) -> LimitDecision {
        paused[clientID] = reason
        if configuration.pauseLifetime > 0 { pausedAt[clientID] = now() }
        pausedUntil[clientID] = until
        persist()
        return .denied(reason: reason, paused: true)
    }

    private static func roomKey(_ roomID: String?) -> String? {
        guard let roomID else { return nil }
        return Data(SHA256.hash(data: Data(roomID.utf8))).map { String(format: "%02x", $0) }.joined()
    }

    private static func migratedRoomKey(_ stored: String?) -> String? {
        guard let stored else { return nil }
        // 64 lowercase hex digits is already a key; anything else is an old plaintext room ID.
        let isKey = stored.count == 64 && stored.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        return isKey ? stored : roomKey(stored)
    }

    private func prune(before date: Date) {
        let cutoff = date.addingTimeInterval(-7 * 86_400)
        usages.removeAll { $0.date < cutoff }
        questions.removeAll { $0 < cutoff }
    }

    private func persist() {
        guard let persistence else { return }
        let stored = LimitPersistence.Stored(
            usages: usages.map { .init(date: $0.date, clientID: $0.clientID, roomID: $0.roomID,
                                        messages: $0.messages, bytes: $0.bytes) },
            paused: Dictionary(uniqueKeysWithValues: paused.map { ($0.key.uuidString, $0.value) }),
            weekly: weeklyConfirmation.map(\.uuidString),
            questions: questions)
        try? persistence.save(stored)
    }
}


public struct LimitPersistence: Sendable {
    public static let fileName = "limits.json"
    private static let keyAccount = "limits.hmac"
    private let directory: URL
    private let secrets: any SecretStorage

    public init(directory: URL, secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher()) {
        self.directory = directory
        self.secrets = secrets
    }

    struct StoredUsage: Codable, Sendable {
        var date: Date
        var clientID: UUID
        var roomID: String?
        var messages: Int
        var bytes: Int
    }

    struct Stored: Codable, Sendable {
        var usages: [StoredUsage]
        var paused: [String: String]
        var weekly: [String]
        /// N17. Optional so a file from before the question brake still loads.
        var questions: [Date]?
    }

    private var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    func load() throws -> Stored? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let key = secrets.read(Self.keyAccount) else { throw LimitError.locked }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: fileURL))
        let mac = HMAC<SHA256>.authenticationCode(for: envelope.payload, using: SymmetricKey(data: key))
        guard timingSafeEqual(Data(mac), envelope.hmac) else { throw LimitError.locked }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Stored.self, from: envelope.payload)
    }

    func save(_ stored: Stored) throws {
        var key = secrets.read(Self.keyAccount)
        if key == nil {
            key = Grant.randomKey()
            try secrets.write(key!, account: Self.keyAccount)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let payload = try encoder.encode(stored)
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: key!))
        let envelope = Envelope(payload: payload, hmac: Data(mac))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(envelope)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    func remove() throws {
        try? FileManager.default.removeItem(at: fileURL)
        secrets.delete(Self.keyAccount)
    }

    private struct Envelope: Codable {
        var payload: Data
        var hmac: Data
    }
}

public enum LimitError: Error { case locked }
