import Foundation
import CryptoKit
import Security

/// What a client may do. There is deliberately no capability for sending, receipts, typing, presence or joining:
/// stage 1 is read-only, and a later stage adds its own type only after the decisions in `docs/MCP-PLAN.md`.
public enum Capability: String, Codable, CaseIterable, Hashable, Sendable {
    case status
    case roomsMeta = "rooms.meta"
    case roomsNames = "rooms.names"
    case stats
    case contentRead = "content.read"
    case summaryLocal = "summary.local"
    case watch

    /// A capability that changes something on the server. No such capability exists today; the empty list is the
    /// contract the source test in `MNAccessTests` checks.
    public static var writeCapabilities: [Capability] { [] }
}

/// A room's role for the user. Unknown is locked: the plan never guesses a legal category (N9).
public enum RoomCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case `private`
    case business
    case unknown

    public var isGrantable: Bool { self == .private }
}

/// Who runs the client. The class is the user's statement, not a technical proof; the grant mask says so.
public enum ClientClass: String, Codable, CaseIterable, Hashable, Sendable {
    /// A program on this Mac that reaches the app through the socket.
    case local
    /// A client outside this device. Stage 1 has no such client (N2, N3).
    case external
    /// The assistant that runs inside the app (`docs/MCP-PLAN.md` §10.1). It has no socket, no token and no way
    /// to reach the app from outside, so it is usable in stage 1 like a local client.
    case integrated

    /// External clients stay locked; `integrated` is the app's own read path, not a second entrance.
    public var isAllowedInStage1: Bool { self != .external }
}

/// One client's grant. `handleKey` and `tokenHash` never leave the app.
public struct Grant: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var clientClass: ClientClass
    public var capabilities: Set<Capability>
    /// Positive list. A room outside it is indistinguishable from a room that does not exist.
    public var roomIDs: Set<String>
    /// `nil` means no age limit inside the granted rooms.
    public var maxAgeDays: Int?
    public var createdAt: Date
    public var expiresAt: Date?
    /// N7 exception for monitoring. Off by default and off for every stage-1 use.
    public var readWhileLocked: Bool
    /// Set when the user confirmed the first contact in the app. Until then the client gets no tool answer.
    public var confirmedAt: Date?
    /// The user confirmed that this local client runs without further MCP servers or web tools (§4).
    public var noOtherToolsConfirmed: Bool
    /// Parent process path seen at the confirmed contact. A different path asks the user again.
    public var confirmedParentPath: String?
    /// Derives opaque room handles for this client. A handle is never itself an authorization.
    public var handleKey: Data
    /// SHA-256 of the client's 256-bit token. The token exists only in the client's environment.
    public var tokenHash: Data

    public init(id: UUID = UUID(), name: String, clientClass: ClientClass = .local,
                capabilities: Set<Capability>, roomIDs: Set<String> = [], maxAgeDays: Int? = 30,
                createdAt: Date = Date(), expiresAt: Date? = nil, readWhileLocked: Bool = false,
                confirmedAt: Date? = nil, noOtherToolsConfirmed: Bool = false, confirmedParentPath: String? = nil,
                handleKey: Data = Grant.randomKey(), tokenHash: Data) {
        self.id = id
        self.name = name
        self.clientClass = clientClass
        self.capabilities = capabilities
        self.roomIDs = roomIDs
        self.maxAgeDays = maxAgeDays
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.readWhileLocked = readWhileLocked
        self.confirmedAt = confirmedAt
        self.noOtherToolsConfirmed = noOtherToolsConfirmed
        self.confirmedParentPath = confirmedParentPath
        self.handleKey = handleKey
        self.tokenHash = tokenHash
    }

    /// Same rule as `GrantDocument`: a field that a later build added is read with its fail-closed default, so an
    /// older signed file stays usable. `noOtherToolsConfirmed` and `confirmedParentPath` came after the first MCP
    /// file was written; a missing signature or counter still locks the store in `GrantStore`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        clientClass = try container.decodeIfPresent(ClientClass.self, forKey: .clientClass) ?? .local
        capabilities = try container.decodeIfPresent(Set<Capability>.self, forKey: .capabilities) ?? []
        roomIDs = try container.decodeIfPresent(Set<String>.self, forKey: .roomIDs) ?? []
        maxAgeDays = try container.decodeIfPresent(Int.self, forKey: .maxAgeDays)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        readWhileLocked = try container.decodeIfPresent(Bool.self, forKey: .readWhileLocked) ?? false
        confirmedAt = try container.decodeIfPresent(Date.self, forKey: .confirmedAt)
        noOtherToolsConfirmed = try container.decodeIfPresent(Bool.self, forKey: .noOtherToolsConfirmed) ?? false
        confirmedParentPath = try container.decodeIfPresent(String.self, forKey: .confirmedParentPath)
        handleKey = try container.decodeIfPresent(Data.self, forKey: .handleKey) ?? Data()
        tokenHash = try container.decodeIfPresent(Data.self, forKey: .tokenHash) ?? Data()
    }

    public func allows(_ capability: Capability) -> Bool { capabilities.contains(capability) }

    public func isExpired(at now: Date) -> Bool {
        if let expiresAt, expiresAt <= now { return true }
        return false
    }

    /// Stage 1 has no external clients, not even for metadata (N2, N3).
    public var isUsableInStage1: Bool { clientClass.isAllowedInStage1 }

    public static func randomKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // A grant without a sound key would be weaker than the plan allows. Fail closed instead.
            fatalError("SecRandomCopyBytes failed: \(status)")
        }
        return Data(bytes)
    }

    /// 32 random bytes, base64url without padding. Shown once in the app; only its hash is stored.
    public static func randomToken() -> String {
        randomKey().base64URLEncodedString()
    }

    public static func hash(token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Equality that does not stop at the first different byte.
public func timingSafeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var difference: UInt8 = 0
    for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
    return difference == 0
}
