import Foundation
import MNAccess

/// The keychain refused the repair token.
public enum RepairTokenFehler: Error, Equatable {
    case speichern
}

/// What a running repair has already done, so a crash between renaming the store and adopting the new session can
/// be finished or rolled back on the next start. The file names no token: only the two devices and the phase.
public struct RepairJournal: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var homeserverURL: String
        public var userID: String
        public var deviceID: String

        public init(homeserverURL: String, userID: String, deviceID: String) {
            self.homeserverURL = homeserverURL
            self.userID = userID
            self.deviceID = deviceID
        }

        public init(_ session: StoredSession) {
            self.init(homeserverURL: session.homeserverURL, userID: session.userID, deviceID: session.deviceID)
        }
    }

    public enum Phase: String, Codable, Sendable {
        /// The old store was moved aside; the new session is not adopted in the keychain yet.
        case switching
        /// The new session is stored; the old device and the kept store still have to be cleaned up.
        case adopting
    }

    public var old: Device
    public var new: Device?
    public var phase: Phase

    public init(old: Device, new: Device?, phase: Phase) {
        self.old = old
        self.new = new
        self.phase = phase
    }

    static let fileName = "repair-journal.json"

    public static func file(in directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    public static func read(in directory: URL) -> RepairJournal? {
        guard let data = try? Data(contentsOf: file(in: directory)) else { return nil }
        return try? JSONDecoder().decode(RepairJournal.self, from: data)
    }

    /// Creates the file with owner-only rights from the first byte on, excluded from backups, and readable after the
    /// first unlock (a start happens after an unlock; `.completeFileProtection` would make it unreadable there).
    @discardableResult
    public func write(in directory: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = Self.file(in: directory)
        let attributes: [FileAttributeKey: Any] = [
            .posixPermissions: 0o600,
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ]
        let created = FileManager.default.createFile(atPath: url.path, contents: data, attributes: attributes)
        guard created else { return false }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return true
    }

    public static func clear(in directory: URL) {
        try? FileManager.default.removeItem(at: file(in: directory))
    }
}

/// The tokens of a running repair live in the keychain, never in the journal or in Application Support.
public struct RepairTokens: Codable, Equatable, Sendable {
    public var access: String
    public var refresh: String?

    public init(access: String, refresh: String?) {
        self.access = access
        self.refresh = refresh
    }
}

public protocol RepairTokenStore: Sendable {
    func save(_ tokens: RepairTokens, deviceID: String) throws
    func tokens(deviceID: String) -> RepairTokens?
    func remove(deviceID: String)
}

/// Repair tokens over the central secret storage: the keychain in the real app (with the data-protection keychain on
/// macOS, so `ThisDeviceOnly` applies), memory in every lab and test. The tokens never touch the journal file.
public struct SecretRepairTokenStore: RepairTokenStore {
    private let secrets: any SecretStorage

    public init(secrets: any SecretStorage) {
        self.secrets = secrets
    }

    private func account(_ deviceID: String) -> String { "repair-token-\(deviceID)" }

    public func save(_ tokens: RepairTokens, deviceID: String) throws {
        let data = try JSONEncoder().encode(tokens)
        try secrets.write(data, account: account(deviceID))
    }

    public func tokens(deviceID: String) -> RepairTokens? {
        guard let data = secrets.read(account(deviceID)) else { return nil }
        return try? JSONDecoder().decode(RepairTokens.self, from: data)
    }

    public func remove(deviceID: String) {
        secrets.delete(account(deviceID))
    }
}

extension SchluesselSpeicher {
    /// The one place that decides where a repair token lives. The real app gets the keychain; every lab, test and
    /// helper process gets memory, so a default `InboxModel()` never reaches the user's keychain there.
    public static func reparaturToken() -> any RepairTokenStore {
        SecretRepairTokenStore(secrets: SchluesselSpeicher.geheimerSpeicher(
            service: "org.example.pling.source.repair",
            dataProtectionKeychain: SchluesselSpeicher.reparaturTokenDataProtection))
    }
}

/// Shared memory store for tests and the lab; never touches the keychain.
public final class MemoryRepairTokenStore: RepairTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: RepairTokens] = [:]

    public init() {}

    public func save(_ tokens: RepairTokens, deviceID: String) throws {
        lock.withLock { stored[deviceID] = tokens }
    }

    public func tokens(deviceID: String) -> RepairTokens? {
        lock.withLock { stored[deviceID] }
    }

    public func remove(deviceID: String) {
        lock.withLock { stored[deviceID] = nil }
    }
}

/// What a logout answer means. A soft logout (`401` with `soft_logout`) leaves the device alive: the access token
/// expired, and only a refresh can end it. A hard 401 without that flag means the device is already gone.
public enum LogoutAnswer: Equatable, Sendable {
    case loggedOut
    case softLoggedOut
    case failed
}

public enum LogoutRule {
    /// Only a 2xx or a JSON `M_UNKNOWN_TOKEN` counts as done; any other 401 (proxy, gateway) is a failure. A
    /// `soft_logout: true` means the device still exists and the access token has to be renewed first.
    public static func answer(status: Int, body: String) -> LogoutAnswer {
        if (200..<300).contains(status) { return .loggedOut }
        guard status == 401 || status == 403 else { return .failed }
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["errcode"] as? String == "M_UNKNOWN_TOKEN" else { return .failed }
        return (root["soft_logout"] as? Bool) == true ? .softLoggedOut : .loggedOut
    }
}

/// Which step the next start takes for a journal it found. Only the stored session decides: the keychain is the
/// authority for which device the app is logged in as.
public enum RepairRecovery {
    public enum Step: Equatable, Sendable {
        /// The keychain still holds the old device: put the old store back, sign the new device out, done.
        case rollback
        /// The keychain already holds the new device: sign the old device out and drop the kept store.
        case complete
        /// Neither session matches: do not adopt anything and ask for a sign-in.
        case refuse
    }

    public static func step(journal: RepairJournal, stored: StoredSession) -> Step {
        if stored.deviceID == journal.old.deviceID { return .rollback }
        if let neu = journal.new, stored.deviceID == neu.deviceID { return .complete }
        return .refuse
    }
}
