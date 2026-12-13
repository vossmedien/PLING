import Foundation
import CryptoKit

public enum PolicyReason: String, Codable, Equatable, Sendable {
    case serverOff
    case unknownClient
    case clientClassNotAllowed
    case expired
    case capabilityNotGranted
    case roomNotGranted
    case roomCategoryLocked
    case neverRoom
    case screenLocked
    case revoked
}

public enum PolicyDecision: Equatable, Sendable {
    case allow
    case deny(PolicyReason)

    public var isAllowed: Bool { self == .allow }
}

/// Pure rules over one document snapshot. Every call creates a fresh snapshot, so a revocation applies immediately,
/// even while another request is being served.
public struct Policy: Sendable {
    public let document: GrantDocument
    public let now: Date
    public let screenLocked: Bool

    public init(document: GrantDocument, now: Date = Date(), screenLocked: Bool = false) {
        self.document = document
        self.now = now
        self.screenLocked = screenLocked
    }

    public func grant(id: UUID) -> Grant? { document.grants.first { $0.id == id } }

    public func authorize(grantID: UUID, capability: Capability) -> PolicyDecision {
        authorize(grantID: grantID, capability: capability, roomID: nil)
    }

    /// `roomID` nil for tools that do not address one room. A room outside the grant is reported with the same
    /// generic reason as an unknown room: the answer must not reveal that a room exists.
    ///
    /// `masterSwitchRequired` is false for the in-app assistant: the signed document's `enabled` flag is the MCP
    /// socket switch, and the assistant has its own switch. The room rules, the category and the never list are the
    /// same in both cases.
    public func authorize(grantID: UUID, capability: Capability, roomID: String?,
                          masterSwitchRequired: Bool = true) -> PolicyDecision {
        if masterSwitchRequired, !document.enabled { return .deny(.serverOff) }
        guard let grant = grant(id: grantID) else { return .deny(.revoked) }
        guard grant.isUsableInStage1 else { return .deny(.clientClassNotAllowed) }
        guard !grant.isExpired(at: now) else { return .deny(.expired) }
        guard grant.allows(capability) else { return .deny(.capabilityNotGranted) }
        if screenLocked, !grant.readWhileLocked { return .deny(.screenLocked) }
        if let roomID {
            guard isRoomVisible(roomID, grant: grant) else {
                // The same answer for a room outside the grant, a business room and a room that does not exist:
                // an error must not tell a client what it cannot see.
                return .deny(.roomNotGranted)
            }
        }
        return .allow
    }

    public func isRoomVisible(_ roomID: String, grant: Grant) -> Bool {
        guard !document.neverRoomIDs.contains(roomID) else { return false }
        guard grant.roomIDs.contains(roomID) else { return false }
        return document.category(of: roomID).isGrantable
    }

    /// Rooms a client may see at all. Everything else is invisible, not merely denied.
    public func visibleRoomIDs(for grant: Grant) -> Set<String> {
        grant.roomIDs.filter { isRoomVisible($0, grant: grant) }
    }

    /// Opaque per-client handle. It is derived, stable and never an authorization of its own.
    public func handle(for roomID: String, grant: Grant) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(roomID.utf8), using: SymmetricKey(data: grant.handleKey))
        return Data(mac.prefix(12)).base64URLEncodedString()
    }

    /// Resolves a handle only inside one grant's visible rooms.
    public func roomID(for handle: String, grant: Grant) -> String? {
        for roomID in grant.roomIDs where isRoomVisible(roomID, grant: grant) {
            if self.handle(for: roomID, grant: grant) == handle { return roomID }
        }
        return nil
    }

    /// Messages older than the grant's limit are not delivered. The answer says so via coverage.
    public func isWithinAge(_ date: Date, grant: Grant) -> Bool {
        guard let days = grant.maxAgeDays else { return true }
        guard let cutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: -days, to: now) else { return true }
        return date >= cutoff
    }
}
