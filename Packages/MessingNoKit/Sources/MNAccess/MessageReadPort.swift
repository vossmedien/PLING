import Foundation

/// A room as the read port knows it. No name: a name is a separate capability and never part of the metadata answer
/// unless the grant allows it.
public struct ReadRoom: Codable, Equatable, Sendable {
    public var id: String
    public var network: String
    public var isDirect: Bool
    public var isGroup: Bool
    public var isEncrypted: Bool
    public var unread: Int
    public var mentions: Int
    public var lastActivity: Date?
    public var memberCount: Int
    public var name: String?
    /// N17: muted by the user. The local assistant still reads it (N16); the external provider never does.
    public var isMuted: Bool
    /// N17: a WhatsApp status broadcast feed is not a chat. The external provider never sees it.
    public var isStatusFeed: Bool

    public init(id: String, network: String, isDirect: Bool, isGroup: Bool, isEncrypted: Bool, unread: Int,
                mentions: Int, lastActivity: Date?, memberCount: Int, name: String? = nil,
                isMuted: Bool = false, isStatusFeed: Bool = false) {
        self.id = id
        self.network = network
        self.isDirect = isDirect
        self.isGroup = isGroup
        self.isEncrypted = isEncrypted
        self.unread = unread
        self.mentions = mentions
        self.lastActivity = lastActivity
        self.memberCount = memberCount
        self.name = name
        self.isMuted = isMuted
        self.isStatusFeed = isStatusFeed
    }

    private enum CodingKeys: String, CodingKey {
        case id, network, isDirect, isGroup, isEncrypted, unread, mentions, lastActivity, memberCount, name,
             isMuted, isStatusFeed
    }

    /// An older port answer has neither field; both default to false, so nothing changed for it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        network = try container.decode(String.self, forKey: .network)
        isDirect = try container.decodeIfPresent(Bool.self, forKey: .isDirect) ?? false
        isGroup = try container.decodeIfPresent(Bool.self, forKey: .isGroup) ?? false
        isEncrypted = try container.decodeIfPresent(Bool.self, forKey: .isEncrypted) ?? false
        unread = try container.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        mentions = try container.decodeIfPresent(Int.self, forKey: .mentions) ?? 0
        lastActivity = try container.decodeIfPresent(Date.self, forKey: .lastActivity)
        memberCount = try container.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
        name = try container.decodeIfPresent(String.self, forKey: .name)
        isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isStatusFeed = try container.decodeIfPresent(Bool.self, forKey: .isStatusFeed) ?? false
    }
}

public enum MessageKind: String, Codable, Sendable {
    case text, notice, emote, image, video, audio, file, location, sticker, poll, redacted, undecryptable, other
}

/// One message from the silent read path. `body` is already sanitized and still untrusted.
public struct ReadMessage: Codable, Equatable, Sendable {
    public var eventID: String
    public var roomID: String
    public var senderID: String
    public var senderName: String
    /// The time shown and spoken (`Anzeigezeit` in the Matrix adapter), never after now.
    public var timestamp: Date
    public var body: String
    public var kind: MessageKind
    public var isEdited: Bool
    public var isEncrypted: Bool
    public var redacted: Bool
    /// Length of a voice message, when the adapter could read it. Never used by MCP.
    public var audioSeconds: Double?
    /// The event's own network time when `timestamp` was capped for display; comparisons with the chat list use it.
    public var netzwerkzeit: Date?

    public init(eventID: String, roomID: String, senderID: String, senderName: String, timestamp: Date,
                body: String, kind: MessageKind, isEdited: Bool, isEncrypted: Bool, redacted: Bool = false,
                audioSeconds: Double? = nil, netzwerkzeit: Date? = nil) {
        self.eventID = eventID
        self.roomID = roomID
        self.senderID = senderID
        self.senderName = senderName
        self.timestamp = timestamp
        self.body = body
        self.kind = kind
        self.isEdited = isEdited
        self.isEncrypted = isEncrypted
        self.redacted = redacted
        self.audioSeconds = audioSeconds
        self.netzwerkzeit = netzwerkzeit
    }
}

/// A page before filtering. `unreadable` counts events the device could not decrypt, never their content.
public struct PortPage: Equatable, Sendable {
    public var messages: [ReadMessage]
    public var unreadable: Int
    public var truncated: Bool
    public var nextCursor: String?
    /// Events that were deleted at the server since an earlier read. Their text and transcript must disappear.
    public var redactedEventIDs: [String]

    public init(messages: [ReadMessage], unreadable: Int = 0, truncated: Bool = false, nextCursor: String? = nil,
                redactedEventIDs: [String] = []) {
        self.messages = messages
        self.unreadable = unreadable
        self.truncated = truncated
        self.nextCursor = nextCursor
        self.redactedEventIDs = redactedEventIDs
    }
}

/// The only way the rules reach the SDK. Read methods only: there is no send, receipt, typing, presence or join.
public protocol MessageReadPort: Sendable {
    func status() async throws -> PortStatus
    func rooms() async throws -> [ReadRoom]
    /// Newest first. `before` is the port's own cursor; it is never an authorization.
    func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage
    /// Exactly one event through the focused timeline.
    func event(roomID: String, eventID: String) async throws -> ReadMessage?
    /// The local SDK search. The term must never be sent to a server by this call.
    func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage
}

public enum ReadPortError: Error, Equatable, Sendable, LocalizedError {
    case notConfigured
    case roomUnavailable
    case eventUnavailable
    case backend(String)
    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Der Posteingang ist nicht verbunden."
        case .roomUnavailable: "Raum nicht verfügbar."
        case .eventUnavailable: "Ereignis nicht verfügbar."
        case .backend(let detail): "Lesen fehlgeschlagen: \(detail)"
        }
    }
}
