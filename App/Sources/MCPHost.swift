import CoreGraphics
import Foundation
import MNAccess
import MNMatrix
import MNMCP
import Observation

/// Where MCP keeps its own files. Outside `matrix/`, because signing out empties that folder.
public struct MCPPaths: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: MCPPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return MCPPaths(directory: base.appendingPathComponent("PlingSource/mcp", isDirectory: true))
    }

    public var socket: URL { directory.appendingPathComponent("messingno.sock", isDirectory: false) }
}

/// Owns the switch, the socket and the rules. The socket exists only while the switch is on, and every request is
/// checked against a fresh snapshot of the signed grants.
@MainActor @Observable
public final class MCPHost {
    /// The retention belongs to the app, not to one process: the settings slider and the log read the same value.
    static let auditRetentionKey = "mcp.auditRetention"
    public private(set) var isRunning = false
    public private(set) var isEnabled = false
    public private(set) var connectedClients = 0
    public private(set) var lockedReason: String?
    public private(set) var grants: [Grant] = []
    public private(set) var neverRoomIDs: Set<String> = []
    public private(set) var roomCategories: [String: RoomCategory] = [:]
    /// Clients that connected without a confirmed first contact. The settings page shows the reported parent and
    /// asks the user before the client gets any tool answer.
    public private(set) var pendingContacts: [PeerContact] = []
    public private(set) var limitLockedReason: String?
    public private(set) var lastError: String?

    private let inbox: InboxModel
    public let paths: MCPPaths
    private let store: GrantStore
    private let audit: AuditLog
    private let limits: LimitLedger
    private let adapter: SilentReadAdapter
    private let service: ReadService
    private let server: MCPServer
    private let socket: UnixSocketServer

    public init(inbox: InboxModel, paths: MCPPaths = .standard) {
        self.inbox = inbox
        self.paths = paths
        self.store = GrantStore(directory: paths.directory)
        let storedRetention = UserDefaults.standard.integer(forKey: MCPHost.auditRetentionKey)
        self.audit = AuditLog(directory: paths.directory, retentionDays: storedRetention == 0 ? 30 : storedRetention)
        self.limits = LimitLedger(persistence: LimitPersistence(directory: paths.directory))
        let adapter = SilentReadAdapter(source: inbox.mcpReadSource())
        self.adapter = adapter
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        let service = ReadService(port: adapter, grants: store, limits: limits, audit: audit,
                                  appVersion: version, screenLocked: {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        })
        self.service = service
        let server = MCPServer(service: service, grants: store, appVersion: version)
        self.server = server
        self.socket = UnixSocketServer(socketURL: paths.socket, server: server, grants: store)
        self.socket.onClientsChanged = { [weak self] count in
            Task { @MainActor in self?.connectedClients = count }
        }
        self.socket.onFirstContact = { [weak self] contact in
            Task { @MainActor in self?.note(contact) }
        }
    }

    /// Reads the signed file once and starts the socket only when the switch is on.
    public func startIfEnabled() async {
        await audit.reopen()
        await refreshLimitState()
        let state = await store.state()
        switch state {
        case .missing:
            isEnabled = false
            lockedReason = nil
            grants = []
            stopSocket()
        case .locked(let reason):
            isEnabled = false
            lockedReason = reason
            grants = []
            stopSocket()
        case .ready(let document):
            lockedReason = nil
            apply(document)
            if document.enabled {
                startSocket()
            } else {
                stopSocket()
            }
        }
    }

    public func setEnabled(_ enabled: Bool) async {
        if enabled { await audit.reopen() }
        do {
            var document = try await store.document()
            document.enabled = enabled
            try await store.save(document)
            apply(document)
            if enabled { startSocket() } else { stopSocket() }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            if case .locked(let reason) = await store.state() { lockedReason = reason }
            stopSocket()
        }
    }

    /// Creates a client and returns the token exactly once. The app must show it now; it is not stored.
    public func createGrant(name: String, capabilities: Set<Capability>, rooms: Set<String>,
                            maxAgeDays: Int?, expiresAt: Date?, readWhileLocked: Bool,
                            noOtherTools: Bool) async throws -> (grant: Grant, token: String) {
        let document = try await store.document()
        // Only rooms the user explicitly marked private. Unknown and business never become private by selecting them
        // for a client; N9 allows no automatic classification.
        let allowed = rooms.filter { document.category(of: $0).isGrantable }
        let result = try await store.createGrant(name: name, capabilities: capabilities, roomIDs: allowed,
                                                 maxAgeDays: maxAgeDays, expiresAt: expiresAt,
                                                 readWhileLocked: readWhileLocked,
                                                 noOtherToolsConfirmed: noOtherTools)
        await reload()
        return result
    }

    /// The user confirmed the first contact in the app. The date is stored in the signed grant.
    public func confirmContact(_ contact: PeerContact) async {
        do {
            guard try await store.confirmContact(contact.grantID, parentPath: contact.parentPath) != nil else {
                pendingContacts.removeAll { $0.grantID == contact.grantID }
                return
            }
            pendingContacts.removeAll { $0.grantID == contact.grantID }
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// The user declined this contact. The grant stays, but the client keeps getting the confirmation error until a
    /// later confirmation; nothing is written back from this dismissal.
    public func declineContact(_ contact: PeerContact) {
        pendingContacts.removeAll { $0.grantID == contact.grantID }
    }

    private func note(_ contact: PeerContact) {
        if let index = pendingContacts.firstIndex(where: { $0.grantID == contact.grantID }) {
            pendingContacts[index] = contact
        } else {
            pendingContacts.append(contact)
        }
    }

    public func revoke(_ grant: Grant) async {
        do {
            try await store.revoke(grant.id)
            try? await audit.append(AuditEntry(date: Date(), clientID: grant.id, clientName: grant.name,
                                               tool: "revoke", outcome: .allowed))
            socket.disconnectClients()
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func update(_ grant: Grant) async {
        do {
            try await store.update(grant)
            socket.disconnectClients()
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setCategory(_ category: RoomCategory, for roomID: String) async {
        do {
            try await store.setCategory(category, for: roomID)
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setNever(_ never: Bool, for roomID: String) async {
        do {
            try await store.setNever(never, for: roomID)
            await reload()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// "Alle trennen": closes helpers, keeps the switch and the grants.
    public func disconnectAll() {
        socket.disconnectClients()
    }

    /// Sign-out: the account data is about to be removed, so the socket closes before anything is deleted.
    public func stopForSignOut() async {
        stopSocket()
        isEnabled = false
        grants = []
        neverRoomIDs = []
        roomCategories = [:]
        pendingContacts = []
        lockedReason = nil
        // Drop both caches before SignOutCleanup removes the file and the keychain items, so a later enable cannot
        // write the old grants or log back. The socket stop already closes every running helper.
        await store.invalidate()
        await audit.close()
        await limits.reset()
    }

    /// Runs after SignOutCleanup removed the files. A second cache drop and a socket stop leave nothing to revive.
    public func finishSignOut() async {
        stopSocket()
        await store.invalidate()
        await audit.close()
        await limits.reset()
        isEnabled = false
        grants = []
        neverRoomIDs = []
        roomCategories = [:]
        pendingContacts = []
        lockedReason = nil
    }

    /// Explicit recovery after a broken or rolled-back file. Deletes grants, key and counter.
    public func reset() async {
        do {
            try await store.reset()
            try? await audit.reset()
            await audit.reopen()
            await limits.reset()
            await refreshLimitState()
            stopSocket()
            isEnabled = false
            lockedReason = nil
            grants = []
            neverRoomIDs = []
            roomCategories = [:]
            pendingContacts = []
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func coverage() async -> CoverageReport? {
        try? await CoverageReport.collect(port: adapter)
    }

    public func auditEntries() async -> [AuditEntry] {
        (try? await audit.entries()) ?? []
    }

    public func clearAudit() async {
        try? await audit.clear()
    }

    /// Explicit recovery for a broken limit file; the safe default (deny) stays until the user does this.
    public func resetLimits() async {
        await limits.reset()
        await refreshLimitState()
        await reload()
    }

    private func refreshLimitState() async {
        let broken = await limits.isPersistenceBroken
        limitLockedReason = broken ? "Limitdatei gesperrt" : nil
    }

    public func setRetention(_ days: Int) async {
        let clamped = min(90, max(7, days))
        UserDefaults.standard.set(clamped, forKey: MCPHost.auditRetentionKey)
        try? await audit.setRetention(days: clamped)
    }

    public func resume(_ grant: Grant) async {
        await limits.resume(grant.id)
        await reload()
    }

    public func confirmNextCall(_ grant: Grant) async {
        await limits.confirmNextCall(grant.id)
    }

    public func limitStatus(_ grant: Grant) async -> LimitStatus {
        await limits.status(clientID: grant.id)
    }

    /// A room handle for the app's own display. Never used as authorization.
    public func handle(for roomID: String, grant: Grant) -> String {
        Policy(document: GrantDocument(enabled: true, grants: [grant]), now: Date(), screenLocked: false)
            .handle(for: roomID, grant: grant)
    }

    /// The same signed store the assistant uses, so a category set in the MCP page applies there without a second
    /// cache writing an older document back.
    public var grantStore: GrantStore { store }

    private func apply(_ document: GrantDocument) {
        isEnabled = document.enabled
        grants = document.grants
        neverRoomIDs = document.neverRoomIDs
        roomCategories = document.roomCategories
        pendingContacts.removeAll { contact in
            !document.grants.contains { $0.id == contact.grantID && $0.confirmedAt == nil }
        }
    }

    private func reload() async {
        do {
            apply(try await store.document())
            lockedReason = nil
        } catch {
            if case .locked(let reason) = await store.state() {
                lockedReason = reason
                stopSocket()
            }
        }
    }

    private func startSocket() {
        guard !isRunning else { return }
        do {
            try socket.start()
            isRunning = true
            lastError = nil
        } catch {
            isRunning = false
            lastError = error.localizedDescription
        }
    }

    private func stopSocket() {
        socket.stop()
        isRunning = false
        connectedClients = 0
    }
}
