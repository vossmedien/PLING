import CryptoKit
import Foundation

/// The cockpit chat's wire contract (`docs/design/cockpit-chat/ARCHITEKTUR.md` §1.6): one encrypted Matrix
/// room, custom event types, a `conversation` field. Service and mirror decode exactly these types.
public enum CockpitEventType {
    public static let prefix = "de.vossmedien.pling.cockpit."
    public static let order = prefix + "order"
    public static let confirm = prefix + "confirm"
    public static let confirmRequest = prefix + "confirm_request"
    public static let stage = prefix + "stage"
    public static let reply = prefix + "reply"
    public static let meta = prefix + "meta"
    public static let status = prefix + "status"
    public static let imagePart = prefix + "image_part"

    public static let refresh = prefix + "refresh"
    public static let all: Set<String> = [order, confirm, confirmRequest, stage, reply, meta, status, imagePart, refresh]
    public static let fromUser: Set<String> = [order, confirm, imagePart, refresh]
}

public enum CockpitConversationKind: String, Codable, Sendable, CaseIterable {
    case orchestrator
    case session
}

/// `orchestrator` or `session:<uuid>`. Leads wait for the structured session list (§4.1); there is no
/// lead conversation until the Cockpit publishes one. The session ID is a random UUID without meaning
/// outside the Cockpit, so it may travel through the room (§1.6, N11).
public struct CockpitConversationID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public static let orchestrator = CockpitConversationID(rawValue: "orchestrator")

    public static func session(_ sessionID: String) -> CockpitConversationID {
        CockpitConversationID(rawValue: "session:\(sessionID.lowercased())")
    }

    public init(rawValue: String) { self.rawValue = rawValue }

    public init?(validating rawValue: String) {
        if rawValue == "orchestrator" { self.init(rawValue: rawValue); return }
        guard rawValue.hasPrefix("session:") else { return nil }
        let value = rawValue.dropFirst("session:".count)
        guard UUID(uuidString: String(value)) != nil, value == value.lowercased() else { return nil }
        self.init(rawValue: rawValue)
    }

    public var kind: CockpitConversationKind { rawValue.hasPrefix("session:") ? .session : .orchestrator }

    /// The session ID, lowercased; empty for the orchestrator.
    public var sessionID: String {
        kind == .session ? String(rawValue.dropFirst("session:".count)) : ""
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let valid = CockpitConversationID(validating: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unbekannte Unterhaltung"))
        }
        self = valid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What the composer asked for. `info` is the default: the orchestrator answers, it does not act.
public enum CockpitIntent: String, Codable, Sendable, CaseIterable {
    case info
    case task
    case note
    case answer
    case stop
    case goal
    case watch

    /// `task`, `stop` and `goal` change something and need the confirmation card (§2.3).
    public var needsConfirmation: Bool { self == .task || self == .stop || self == .goal }
}

/// The order's target. For `answer` it names the question (event ID and revision of the Cockpit inbox
/// entry); for `watch` an optional lifetime. Sessions are addressed by the conversation itself.
public struct CockpitTarget: Codable, Hashable, Sendable {
    public var eventID: String?
    public var eventRevision: Int?
    public var binding: String?
    /// SHA-256 (lowercase hex) for a separately delivered cockpit image. V2 clients require it before accepting parts.
    public var imageSHA256: String?
    public var watchDays: Int?

    public init(eventID: String? = nil, eventRevision: Int? = nil, binding: String? = nil,
                imageSHA256: String? = nil, watchDays: Int? = nil) {
        self.eventID = eventID
        self.eventRevision = eventRevision
        self.binding = binding
        self.imageSHA256 = imageSHA256
        self.watchDays = watchDays
    }

    private enum CodingKeys: String, CodingKey {
        case binding, imageSHA256 = "image_sha256", eventID = "event_id", eventRevision = "event_revision",
             watchDays = "watch_days"
    }
}

/// Dates travel as seconds since 1970 (Double); one coder for service, mirror and lab.
public enum CockpitCoding {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public static func string<T: Encodable>(_ value: T) -> String {
        (try? encoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

/// `de.vossmedien.pling.cockpit.order { v:1, request_id, conversation, intent, text?, target?, sent_at }`
public struct CockpitOrderEvent: Codable, Equatable, Sendable {
    /// `cockpit_orchestrator_message`/`_task` allow 3 000 characters, `cockpit_note` 1 000.
    public static let maximumTextCharacters = 3_000
    public static let maximumNoteCharacters = 1_000

    public var v: Int
    public var requestID: String
    public var conversation: CockpitConversationID
    public var intent: CockpitIntent
    public var text: String?
    public var target: CockpitTarget?
    public var sentAt: Date

    public init(v: Int = 1, requestID: String = UUID().uuidString.lowercased(), conversation: CockpitConversationID,
                intent: CockpitIntent = .info, text: String?, target: CockpitTarget? = nil,
                sentAt: Date = Date()) {
        self.v = v
        self.requestID = requestID
        self.conversation = conversation
        self.intent = intent
        self.text = text
        self.target = target
        self.sentAt = sentAt
    }

    private enum CodingKeys: String, CodingKey {
        case v, requestID = "request_id", conversation, intent, text, target, sentAt = "sent_at"
    }

    public var trimmedText: String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The shape rules of §1.6 "Auftragsprüfung". Trust (room, device, shield) is checked before.
    public func validated(now: Date) -> CockpitRejection? {
        guard v == 1 || v == 2 else { return .malformed }
        guard UUID(uuidString: requestID) != nil, requestID == requestID.lowercased() else { return .badRequestID }
        if sentAt.timeIntervalSince(now) > 300 { return .futureTimestamp }
        let limit = intent == .note ? Self.maximumNoteCharacters : Self.maximumTextCharacters
        if trimmedText.count > limit { return .tooLong }
        switch intent {
        case .info, .task:
            guard conversation.kind == .orchestrator, !trimmedText.isEmpty else { return .malformed }
        case .note, .goal:
            guard conversation.kind == .session, !trimmedText.isEmpty else { return .malformed }
        case .answer:
            guard conversation.kind == .session, !trimmedText.isEmpty,
                  let event = target?.eventID, !event.isEmpty, (target?.eventRevision ?? -1) >= 0 else {
                return .malformed
            }
        case .stop:
            guard conversation.kind == .session else { return .malformed }
        case .watch:
            guard conversation.kind == .session else { return .watchNeedsSession }
        }
        if let imageSHA256 = target?.imageSHA256 {
            guard v == 2, intent == .note, conversation.kind == .session,
                  let binding = target?.binding, !binding.isEmpty,
                  Self.isLowercaseSHA256(imageSHA256) else { return .malformed }
        }
        return nil
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) }
    }
}

/// A bounded JPEG fragment carried in a separate encrypted cockpit event. The accompanying order supplies the
/// expected SHA-256; a part is never sufficient to authorize a command or a delivery by itself.
public struct CockpitImagePart: Codable, Equatable, Sendable {
    public static let maximumPartCount = 16
    public static let maximumPartBytes = 20_000
    public static let maximumImageBytes = 320_000
    public static let maximumAge: TimeInterval = 5 * 60

    public var requestID: String
    public var index: Int
    public var count: Int
    public var bytes: Data
    public var sentAt: Date

    public init(requestID: String, index: Int, count: Int, bytes: Data, sentAt: Date = Date()) {
        self.requestID = requestID
        self.index = index
        self.count = count
        self.bytes = bytes
        self.sentAt = sentAt
    }

    private enum CodingKeys: String, CodingKey {
        case requestID = "request_id", index, count, bytes, sentAt = "sent_at"
    }

    public func isValid(now: Date) -> Bool {
        UUID(uuidString: requestID) != nil && requestID == requestID.lowercased()
            && count > 0 && count <= Self.maximumPartCount && index >= 0 && index < count
            && !bytes.isEmpty && bytes.count <= Self.maximumPartBytes
            && abs(now.timeIntervalSince(sentAt)) <= Self.maximumAge
    }
}

/// `de.vossmedien.pling.cockpit.confirm { v:1, request_id, conversation, action_id, params_hash, sent_at }`
public struct CockpitConfirmEvent: Codable, Equatable, Sendable {
    public var v: Int
    public var requestID: String
    public var conversation: CockpitConversationID
    public var actionID: String
    public var paramsHash: String
    public var sentAt: Date

    public init(requestID: String, conversation: CockpitConversationID, actionID: String,
                paramsHash: String, sentAt: Date = Date()) {
        v = 1
        self.requestID = requestID
        self.conversation = conversation
        self.actionID = actionID
        self.paramsHash = paramsHash
        self.sentAt = sentAt
    }

    private enum CodingKeys: String, CodingKey {
        case v, requestID = "request_id", conversation, actionID = "action_id",
             paramsHash = "params_hash", sentAt = "sent_at"
    }

    public func validated(now: Date) -> CockpitRejection? {
        guard v == 1 else { return .malformed }
        guard UUID(uuidString: requestID) != nil else { return .badRequestID }
        guard UUID(uuidString: actionID) != nil else { return .malformed }
        guard paramsHash.count == 64, paramsHash.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            return .malformed
        }
        if sentAt.timeIntervalSince(now) > 300 { return .futureTimestamp }
        return nil
    }
}

/// `…confirm_request { v:1, request_id, action_id, conversation, intent, summary, params_hash, expires_at }`
public struct CockpitConfirmRequest: Codable, Equatable, Sendable {
    public var v = 1
    public var requestID: String
    public var actionID: String
    public var conversation: CockpitConversationID
    public var intent: CockpitIntent
    public var summary: String
    public var paramsHash: String
    public var expiresAt: Date

    public init(requestID: String, actionID: String, conversation: CockpitConversationID,
                intent: CockpitIntent, summary: String, paramsHash: String, expiresAt: Date) {
        self.requestID = requestID
        self.actionID = actionID
        self.conversation = conversation
        self.intent = intent
        self.summary = summary
        self.paramsHash = paramsHash
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case v, requestID = "request_id", actionID = "action_id", conversation, intent, summary,
             paramsHash = "params_hash", expiresAt = "expires_at"
    }
}

/// The visible steps of one order (§1.1 "Vorgangs-Baustein").
public enum CockpitStage: String, Codable, Sendable, CaseIterable {
    case accepted
    case awaitingConfirmation
    case relaying
    case relayed
    case answered
    case failed
    case unknown
    case expired

    public var isOpen: Bool { self == .accepted || self == .awaitingConfirmation || self == .relaying || self == .relayed }

    public var text: String {
        switch self {
        case .accepted: "Angenommen"
        case .awaitingConfirmation: "Wartet auf Bestätigung"
        case .relaying: "Ans Cockpit gegeben"
        case .relayed: "Cockpit prüft"
        case .answered: "Erledigt"
        case .failed: "Fehler"
        case .unknown: "Übergabe unklar"
        case .expired: "Verfallen"
        }
    }
}

/// `…stage { v:1, request_id, conversation, stage, detail?, at }`
public struct CockpitStageEvent: Codable, Equatable, Sendable {
    public var v = 1
    public var requestID: String
    public var conversation: CockpitConversationID
    public var stage: CockpitStage
    public var detail: String?
    /// The rejection's code (`CockpitRejection.rawValue`) when the app has to react to it, e.g. `ambiguous_target`
    /// offers the choice of questions. A string, so an unknown code never drops the whole event.
    public var code: String?
    public var at: Date

    public init(requestID: String, conversation: CockpitConversationID, stage: CockpitStage,
                detail: String? = nil, code: String? = nil, at: Date) {
        self.requestID = requestID
        self.conversation = conversation
        self.stage = stage
        self.detail = detail
        self.code = code
        self.at = at
    }

    private enum CodingKeys: String, CodingKey { case v, requestID = "request_id", conversation, stage, detail, code, at }
}

/// A Cockpit question as the room carries it: the inbox entry's ID and revision (needed for the answer),
/// its title, text and options. No account, thread or project IDs (N11).
public struct CockpitQuestionInfo: Codable, Hashable, Sendable {
    public var eventID: String
    public var eventRevision: Int
    public var title: String
    public var options: [String]

    public init(eventID: String, eventRevision: Int, title: String, options: [String] = []) {
        self.eventID = eventID
        self.eventRevision = eventRevision
        self.title = title
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case eventID = "event_id", eventRevision = "event_revision", title, options
    }
}

public enum CockpitReplyKind: String, Codable, Sendable {
    /// The orchestrator's answer to a message or task.
    case answer
    /// An open question of a session.
    case question
    /// The question is no longer open (answered at the Mac, or gone).
    case questionClosed
    /// A watch fired: result and summary of the completion.
    case completion
    /// A rejection or notice the user should read.
    case notice
}

/// `…reply { v:1, request_id?, conversation, kind, text, at }`, plus the question for `question`.
public struct CockpitReplyEvent: Codable, Equatable, Sendable {
    public var v = 1
    public var requestID: String?
    public var conversation: CockpitConversationID
    public var kind: CockpitReplyKind
    public var text: String
    public var question: CockpitQuestionInfo?
    public var at: Date

    public init(requestID: String? = nil, conversation: CockpitConversationID, kind: CockpitReplyKind,
                text: String, question: CockpitQuestionInfo? = nil, at: Date) {
        self.requestID = requestID
        self.conversation = conversation
        self.kind = kind
        self.text = text
        self.question = question
        self.at = at
    }

    private enum CodingKeys: String, CodingKey { case v, requestID = "request_id", conversation, kind, text, question, at }
}

/// `…meta { v:1, conversation, kind, title, subtitle? }`
public struct CockpitMetaEvent: Codable, Equatable, Sendable {
    public var v = 1
    public var conversation: CockpitConversationID
    public var kind: CockpitConversationKind
    public var title: String
    public var subtitle: String?

    public init(conversation: CockpitConversationID, title: String, subtitle: String? = nil) {
        self.conversation = conversation
        kind = conversation.kind
        self.title = title
        self.subtitle = subtitle
    }
}

/// `…status { v:1, service, cockpit, since, at, gap?, rejected? }`. `at` is the heartbeat (§1.3 Nr. 7).
public struct CockpitStatusEvent: Codable, Equatable, Sendable {
    public var v = 1
    public var service: CockpitServiceState
    public var cockpit: CockpitReachability
    public var since: Date
    public var at: Date
    public var gap: Bool?
    public var rejected: String?
    /// The Cockpit event ids of every question open at `at`, from the service's last successful read. The apps close
    /// what is missing, so a lost `questionClosed` no longer leaves an answered question standing. Nil: not read yet.
    public var open: [String]?
    public var recipients: [CockpitRecipient]?

    public init(service: CockpitServiceState, cockpit: CockpitReachability, since: Date, at: Date,
                gap: Bool? = nil, rejected: String? = nil, open: [String]? = nil) {
        self.service = service
        self.cockpit = cockpit
        self.since = since
        self.at = at
        self.gap = gap
        self.rejected = rejected
        self.open = open
    }
}

public enum CockpitServiceState: String, Codable, Sendable {
    case running
    case storeFailed = "store_failed"
    case roomLocked = "room_locked"
    case recouple
}

public enum CockpitReachability: String, Codable, Sendable {
    case connected
    case notRunning = "not_running"
    case controlOff = "control_off"
    case unknown

    public var text: String {
        switch self {
        case .connected: "verbunden"
        case .notRunning: "Cockpit nicht erreichbar"
        case .controlOff: "Steuerung im Cockpit nicht freigegeben"
        case .unknown: "Cockpit-Zustand unbekannt"
        }
    }
}

/// What the service writes back into the room; one case per event type.
public enum CockpitOutbound: Codable, Equatable, Sendable {
    case stage(CockpitStageEvent)
    case reply(CockpitReplyEvent)
    case meta(CockpitMetaEvent)
    case status(CockpitStatusEvent)
    case confirmRequest(CockpitConfirmRequest)

    public var eventType: String {
        switch self {
        case .stage: CockpitEventType.stage
        case .reply: CockpitEventType.reply
        case .meta: CockpitEventType.meta
        case .status: CockpitEventType.status
        case .confirmRequest: CockpitEventType.confirmRequest
        }
    }

    public var body: String {
        switch self {
        case .stage(let value): CockpitCoding.string(value)
        case .reply(let value): CockpitCoding.string(value)
        case .meta(let value): CockpitCoding.string(value)
        case .status(let value): CockpitCoding.string(value)
        case .confirmRequest(let value): CockpitCoding.string(value)
        }
    }
}

/// Why an order was not taken. The text is what the user reads.
public enum CockpitRejection: String, Codable, Equatable, Sendable, Error {
    case wrongRoom = "wrong_room"
    case notEncrypted = "not_encrypted"
    case redacted
    case wrongSender = "wrong_sender"
    case unknownDevice = "unknown_device"
    case untrustedShield = "untrusted_shield"
    case identityChanged = "identity_changed"
    case badRequestID = "bad_request_id"
    case tooLong = "too_long"
    case futureTimestamp = "future_timestamp"
    case malformed
    case unknownSession = "unknown_session"
    case notAddressable = "not_addressable"
    case watchNeedsSession = "watch_needs_session"
    case ambiguousTarget = "ambiguous_target"
    case questionGone = "question_gone"
    case wrongConfirmation = "wrong_confirmation"
    case confirmationExpired = "confirmation_expired"
    case expired
    case rateLimited = "rate_limited"
    case storeFailed = "store_failed"
    case messagePathMissing = "message_path_missing"
    case controlOff = "control_off"

    public var text: String {
        switch self {
        case .wrongRoom: "Nicht der Cockpit-Raum."
        case .notEncrypted: "Nicht verschlüsselt."
        case .redacted: "Zurückgezogene Nachricht."
        case .wrongSender: "Nicht dein Konto."
        case .unknownDevice: "Gerät nicht gekoppelt. Öffne am Mac Pling → Einstellungen → Cockpit, um bestätigte Geräte abzugleichen."
        case .untrustedShield: "Gerät oder Schlüssel nicht vertraut."
        case .identityChanged: "Identität geändert – neu koppeln."
        case .badRequestID: "Ungültige Vorgangs-ID."
        case .tooLong: "Text zu lang."
        case .futureTimestamp: "Zeitstempel in der Zukunft."
        case .malformed: "Unvollständige Angaben."
        case .unknownSession: "Diese Session kennt das Cockpit nicht."
        case .notAddressable: "Diese Session ist gerade nicht ansprechbar."
        case .watchNeedsSession: "Eine Wache braucht eine Session; Orchestrator und Leads haben keinen Abschluss."
        case .ambiguousTarget: "Welche Rückfrage? Bitte eine auswählen."
        case .questionGone: "Diese Rückfrage ist schon beantwortet."
        case .wrongConfirmation: "Bestätigung passt nicht zur Aktion."
        case .confirmationExpired: "Bestätigung abgelaufen; bitte neu senden."
        case .expired: "Auftrag verfallen; bitte neu senden."
        case .rateLimited: "Zu viele Aufträge in kurzer Zeit."
        case .storeFailed: "Dienst-Speicher fehlerhaft – keine Aufträge."
        case .messagePathMissing: "Cockpit-Korrektur fehlt (Nachricht an den Orchestrator)."
        case .controlOff: "Steuerung im Cockpit nicht freigegeben."
        }
    }
}

public enum CockpitHash {
    /// SHA-256, lowercase hex, over intent, conversation, target and text (UTF-8, separated by U+001F).
    public static func params(intent: CockpitIntent, conversation: CockpitConversationID,
                              target: String, text: String) -> String {
        let joined = [intent.rawValue, conversation.rawValue, target, text].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the coupling stores in the user's account data (ARCHITEKTUR §1.3): the room the service created, the
/// service account and its pinned device. Pling never creates, joins or guesses a cockpit room on its own; without
/// a valid registration the area stays hidden and nothing is sent.
public struct CockpitRegistration: Codable, Equatable, Sendable {
    public static let eventType = "de.vossmedien.pling.cockpit"

    public var roomID: String
    public var serviceUserID: String
    public var servicePin: CockpitDevicePin

    public init(roomID: String, serviceUserID: String, servicePin: CockpitDevicePin) {
        self.roomID = roomID
        self.serviceUserID = serviceUserID
        self.servicePin = servicePin
    }

    private enum CodingKeys: String, CodingKey {
        case roomID = "room_id", serviceUserID = "service_user_id", servicePin = "service_pin"
    }

    public var comparisonCode: String {
        Self.code(for: CockpitMirror.origin(roomID: roomID, serviceUserID: serviceUserID, pin: servicePin))
    }

    static func code(for origin: String) -> String {
        let bytes = Array(SHA256.hash(data: Data(origin.utf8)).prefix(6))
        return stride(from: 0, to: 6, by: 2).map {
            String(format: "%02X%02X", bytes[$0], bytes[$0 + 1])
        }.joined(separator: " ")
    }

    /// The same coupling: room, service account and its device with its key. The pin's `confirmedAt` does not count;
    /// it goes through JSON as fractional seconds and does not come back bit for bit, so a stored registration would
    /// otherwise never equal the one it was made from.
    public static func == (lhs: CockpitRegistration, rhs: CockpitRegistration) -> Bool {
        lhs.roomID == rhs.roomID && lhs.serviceUserID == rhs.serviceUserID
            && lhs.servicePin.deviceID == rhs.servicePin.deviceID
            && lhs.servicePin.curve25519Key == rhs.servicePin.curve25519Key // gitleaks:allow
    }

    /// Account data is written by any device of the account; only a complete entry with Matrix IDs counts.
    public static func decode(_ json: String) -> CockpitRegistration? {
        guard let value = try? CockpitCoding.decoder().decode(CockpitRegistration.self, from: Data(json.utf8)),
              value.roomID.hasPrefix("!"), value.serviceUserID.hasPrefix("@"),
              !value.servicePin.deviceID.isEmpty, !value.servicePin.curve25519Key.isEmpty else { return nil }
        return value
    }
}

struct CockpitRefresh: Codable, Sendable { let at: Date }
