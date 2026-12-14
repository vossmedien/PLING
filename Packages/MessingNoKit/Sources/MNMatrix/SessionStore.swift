import Foundation
import MNAccess
import Security

/// Stored Matrix login. The whole record lives in the Keychain (it contains the access token).
public struct StoredSession: Codable, Equatable, Sendable {
    public var homeserverURL: String
    public var userID: String
    public var deviceID: String
    public var accessToken: String
    public var refreshToken: String?

    public init(homeserverURL: String, userID: String, deviceID: String, accessToken: String, refreshToken: String?) {
        self.homeserverURL = homeserverURL
        self.userID = userID
        self.deviceID = deviceID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

public protocol SessionStore: Sendable {
    func load() -> StoredSession?
    /// Like `load`, but a store that cannot answer throws instead of saying „no session“. Only a nil result means
    /// signed out; a throw means the keychain was not reachable and nothing may be signed out or deleted for it.
    func laden() throws -> StoredSession?
    func save(_ session: StoredSession) throws
    func clear()
}

extension SessionStore {
    public func laden() throws -> StoredSession? { load() }
}

/// The process runs with another HOME than the user's own (16.11.2026: Pling started from an agent session with a
/// Terminal Cockpit account folder as HOME). The keychain is not reachable that way (securityd -25307) and an empty
/// answer would look like a signed-out account.
public struct FremderBenutzerordner: Error, LocalizedError, Equatable {
    public let home: String
    public var errorDescription: String? {
        "Pling läuft mit einem fremden Benutzerordner und erreicht so deinen Schlüsselbund nicht. Es wurde nichts "
            + "gelöscht und nicht abgemeldet. Beende Pling und starte es neu aus dem Dock oder Finder."
    }

    /// The foreign HOME, or nil when `home` is the user's own folder or one of the two is unknown.
    public static func pruefen(home: String?, eigener: String?) -> FremderBenutzerordner? {
        guard let home, !home.isEmpty, let eigener, !eigener.isEmpty else { return nil }
        let a = URL(fileURLWithPath: home).standardizedFileURL.path
        let b = URL(fileURLWithPath: eigener).standardizedFileURL.path
        return a == b ? nil : FremderBenutzerordner(home: home)
    }

    /// This process: its HOME against the account database. Only the Mac app has a HOME that can differ.
    public static func imProzess() -> FremderBenutzerordner? {
        #if os(macOS)
        guard let eintrag = getpwuid(getuid()), let ordner = eintrag.pointee.pw_dir else { return nil }
        return pruefen(home: ProcessInfo.processInfo.environment["HOME"], eigener: String(cString: ordner))
        #else
        return nil
        #endif
    }
}

public struct KeychainSessionStore: SessionStore {
    public let service: String
    public let account: String

    public init(service: String = "org.example.pling.matrix", account: String = "session") {
        // A lab or test that asks for the real store gets a message, not the system keychain dialog.
        SchluesselSpeicher.verlangeSystemSchluesselbund("KeychainSessionStore")
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> StoredSession? { (try? laden()) ?? nil }

    public func laden() throws -> StoredSession? {
        if let fremd = FremderBenutzerordner.imProzess() { throw fremd }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return try? JSONDecoder().decode(StoredSession.self, from: data)
        }
        #if DEBUG
        if let url = Self.debugFallbackURL, let data = try? Data(contentsOf: url) {
            return try? JSONDecoder().decode(StoredSession.self, from: data)
        }
        #endif
        guard status == errSecItemNotFound || status == errSecSuccess else { throw KeychainError(status: status) }
        return nil
    }

    /// Unsigned simulator builds have no keychain entitlement; debug builds fall back to a protected file.
    #if DEBUG
    public static var debugFallbackURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MessingNo", isDirectory: true)
            .appendingPathComponent("session-debug.json")
    }
    #endif

    public func save(_ session: StoredSession) throws {
        let data = try JSONEncoder().encode(session)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                #if DEBUG
                if let url = Self.debugFallbackURL {
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: url, options: [.atomic, .completeFileProtection])
                    return
                }
                #endif
                throw KeychainError(status: addStatus)
            }
        } else if status != errSecSuccess {
            #if DEBUG
            if let url = Self.debugFallbackURL {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
                return
            }
            #endif
            throw KeychainError(status: status)
        }
    }

    public func clear() {
        SecItemDelete(query as CFDictionary)
        #if DEBUG
        if let url = Self.debugFallbackURL { try? FileManager.default.removeItem(at: url) }
        #endif
    }
}

public struct KeychainError: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? { "Schlüsselbund-Fehler \(status)" }
}

/// In-memory store for tests and previews.
public final class MemorySessionStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: StoredSession?
    public init(_ session: StoredSession? = nil) { self.session = session }
    public func load() -> StoredSession? { lock.withLock { session } }
    public func save(_ session: StoredSession) throws { lock.withLock { self.session = session } }
    public func clear() { lock.withLock { session = nil } }
}

/// Keychain items shared with the notification extension. A protocol, so tests never reach the user's keychain.
public protocol ExtensionKeychain: Sendable {
    func read(account: String) -> Data?
    func write(_ data: Data, account: String)
    func delete(account: String)
}

public struct SystemExtensionKeychain: ExtensionKeychain {
    public init() { SchluesselSpeicher.verlangeSystemSchluesselbund("SystemExtensionKeychain") }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
    }

    public func read(account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public func write(_ data: Data, account: String) {
        let update = [kSecValueData as String: data]
        if SecItemUpdate(query(account) as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    public func delete(account: String) { SecItemDelete(query(account) as CFDictionary) }
}

/// In-memory keychain for tests and previews.
public final class MemoryExtensionKeychain: ExtensionKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    public init() {}
    public func read(account: String) -> Data? { lock.withLock { items[account] } }
    public func write(_ data: Data, account: String) { lock.withLock { items[account] = data } }
    public func delete(account: String) { lock.withLock { items[account] = nil } }
    public var isEmpty: Bool { lock.withLock { items.isEmpty } }
}

/// Minimal token copy and notification cache for the notification extension (same Team-ID keychain, separate accounts).
public struct SharedExtensionSession: Sendable {
    static let account = "matrix.session.extension"
    static let cacheAccount = "matrix.notification.cache"
    static let sourcesAccount = "matrix.notification.sources"
    static let pauseAccount = "matrix.notification.pause"
    static let badgeAccount = MitteilungsPush.badgeAccount
    static let reactionsAccount = "matrix.notification.reactions"
    static let previewAccount = "matrix.notification.preview"
    /// The events this device already reported (`MitteilungsMerker`): hashes only, bounded, gone on sign-out.
    static let merkerAccount = "matrix.notification.merker"

    private let keychain: any ExtensionKeychain

    public init(keychain: any ExtensionKeychain = SchluesselSpeicher.erweiterung()) { self.keychain = keychain }

    /// True when backed by the real system keychain (as opposed to `MemoryExtensionKeychain` in tests and labs).
    public var istSystemSchluesselbund: Bool { keychain is SystemExtensionKeychain }

    /// Last known message per room, so the extension can render encrypted pushes without decrypting. The event id
    /// travels along: the extension shows this text only for a push of exactly this event.
    public func saveNotification(roomID: String, eventID: String, title: String, body: String) {
        var cache = readCache()
        MitteilungsCache.eintragen(&cache, roomID: roomID, eventID: eventID, title: title, body: body)
        guard let data = MitteilungsCache.kodieren(cache) else { return }
        keychain.write(data, account: Self.cacheAccount)
    }

    /// Drops a room's entry when the app cannot prove which event it belongs to: a text without that proof must never
    /// be shown under a later push.
    public func removeNotification(roomID: String) {
        var cache = readCache()
        MitteilungsCache.entfernen(&cache, roomID: roomID)
        guard let data = MitteilungsCache.kodieren(cache) else { return }
        keychain.write(data, account: Self.cacheAccount)
    }

    /// Drops the entries of several rooms at once, e.g. every room whose choice shows no text: nothing of theirs may
    /// lie in the shared keychain as plain text. Writes only when something was there.
    public func removeNotifications(roomIDs: Set<String>) {
        var cache = readCache()
        let vorher = cache.count
        for roomID in roomIDs { MitteilungsCache.entfernen(&cache, roomID: roomID) }
        guard cache.count != vorher, let data = MitteilungsCache.kodieren(cache) else { return }
        keychain.write(data, account: Self.cacheAccount)
    }

    public func notification(roomID: String, eventID: String) -> (title: String, body: String)? {
        MitteilungsCache.text(readCache(), roomID: roomID, eventID: eventID)
    }

    /// The sender name of the room's last cached message (`MitteilungsCache.titel`), for a direct chat's early title.
    public func notificationTitel(roomID: String) -> String? {
        MitteilungsCache.titel(readCache(), roomID: roomID)
    }

    /// One origin line per room ("WhatsApp · Gruppe · Familie"), replaced as a whole: pushes carry ids only.
    public func saveNotificationSources(_ sources: [String: String]) {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        keychain.write(data, account: Self.sourcesAccount)
    }

    private func readCache() -> MitteilungsCache.Eintraege {
        guard let data = keychain.read(account: Self.cacheAccount) else { return [:] }
        return MitteilungsCache.dekodieren(data)
    }

    /// `deviceID` lets the extension open the SDK's shared crypto store as this very device, to decrypt a push.
    public func save(homeserver: String, accessToken: String, userID: String? = nil, deviceID: String? = nil) {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var json = ["homeserver": base, "token": accessToken]
        if let userID, !userID.isEmpty { json["user"] = userID }
        if let deviceID, !deviceID.isEmpty { json["device"] = deviceID }
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        keychain.write(data, account: Self.account)
    }

    /// What the notification extension needs for reaction hints: the account switch and the chats that are silent on
    /// this device right now. Only room ids travel, no names and no text. Written by the app after every room refresh.
    public func saveReactionState(enabled: Bool, silentRooms: Set<String>) {
        let state: [String: Any] = ["enabled": enabled, "silent": silentRooms.sorted()]
        guard let data = try? JSONSerialization.data(withJSONObject: state) else { return }
        keychain.write(data, account: Self.reactionsAccount)
    }

    /// „Nachrichtentext in Mitteilungen“ for the extension. Only ids, ghost prefixes and choices travel, no names.
    public struct VorschauSpiegel: Equatable, Sendable {
        /// The general choice.
        public let standard: MitteilungsVorschau
        /// Every room the app knows, with its service's choice.
        public let raeume: [String: MitteilungsVorschau]
        /// Every bridge ghost prefix (`whatsapp_`, `signalbot` …) with its service's choice: a room the app has not
        /// seen yet is placed by its sender.
        public let dienste: [String: MitteilungsVorschau]

        public init(standard: MitteilungsVorschau, raeume: [String: MitteilungsVorschau], dienste: [String: MitteilungsVorschau]) {
            self.standard = standard
            self.raeume = raeume
            self.dienste = dienste
        }

        /// The choice for one push: the room's when the app knows it, else the service its sender's localpart names,
        /// else the strictest stored choice. An unknown room never falls back to more than its service allows.
        public func wahl(roomID: String, senderID: String?) -> MitteilungsVorschau {
            if let wahl = raeume[roomID] { return wahl }
            if let senderID {
                let localpart = senderID.drop { $0 == "@" }.prefix { $0 != ":" }.lowercased()
                if let treffer = dienste.filter({ localpart.hasPrefix($0.key) }).max(by: { $0.key.count < $1.key.count }) {
                    return treffer.value
                }
            }
            return MitteilungsVorschau.strengste([standard] + Array(dienste.values))
        }
    }

    /// Written by the app after every room refresh and every change of the choice.
    public func saveVorschau(_ spiegel: VorschauSpiegel) {
        let state: [String: Any] = ["standard": spiegel.standard.rawValue, "raeume": spiegel.raeume.mapValues(\.rawValue),
                                    "dienste": spiegel.dienste.mapValues(\.rawValue)]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys) else { return }
        keychain.write(data, account: Self.previewAccount)
    }

    /// The choice for one push. Before the app wrote any, the text as before, but marked unwritten: the extension
    /// then does not decrypt. An unreadable value counts as the strictest.
    public func vorschau(roomID: String, senderID: String?) -> PushVorschau {
        guard let data = keychain.read(account: Self.previewAccount) else { return .ungeschrieben }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let standard = (json["standard"] as? String).flatMap(MitteilungsVorschau.init(rawValue:)) else {
            return PushVorschau(wahl: .nichts, geschrieben: true)
        }
        func wahlen(_ key: String) -> [String: MitteilungsVorschau] {
            (json[key] as? [String: String] ?? [:]).mapValues { MitteilungsVorschau(rawValue: $0) ?? .nichts }
        }
        let spiegel = VorschauSpiegel(standard: standard, raeume: wahlen("raeume"), dienste: wahlen("dienste"))
        return PushVorschau(wahl: spiegel.wahl(roomID: roomID, senderID: senderID), geschrieben: true)
    }

    /// The device-local pause for the notification extension. It runs in its own process and cannot read the app's
    /// `UserDefaults`; the same keychain group is the bridge. Nil means not paused. Stored as the reference date,
    /// which survives the round trip exactly.
    public func savePause(until: Date?) {
        guard let until else { keychain.delete(account: Self.pauseAccount); return }
        keychain.write(Data(String(until.timeIntervalSinceReferenceDate).utf8), account: Self.pauseAccount)
    }

    public func pausedUntil() -> Date? {
        guard let data = keychain.read(account: Self.pauseAccount),
              let text = String(data: data, encoding: .utf8),
              let seconds = TimeInterval(text) else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// The app's own unread state for the notification extension, so a push cannot show the server's count on the
    /// icon. Written by the app on every change of the room list.
    public func saveBadge(_ state: MitteilungsPush.BadgeState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        keychain.write(data, account: Self.badgeAccount)
    }

    public func badge() -> MitteilungsPush.BadgeState? {
        guard let data = keychain.read(account: Self.badgeAccount) else { return nil }
        return try? JSONDecoder().decode(MitteilungsPush.BadgeState.self, from: data)
    }

    /// The stored `MitteilungsMerker`. Raw data here: the extension compiles this file without MNCore's module, the
    /// conformance to `MitteilungsMerkerAblage` sits next to each user (`SharedExtensionSession+Merker`, the extension).
    public func merkerDaten() -> Data? { keychain.read(account: Self.merkerAccount) }

    public func sichereMerkerDaten(_ daten: Data) { keychain.write(daten, account: Self.merkerAccount) }

    /// Removes the token copy, the cached message texts, the room names of the origin lines and the reported events.
    public func clear() {
        keychain.delete(account: Self.account)
        keychain.delete(account: Self.cacheAccount)
        keychain.delete(account: Self.sourcesAccount)
        keychain.delete(account: Self.pauseAccount)
        keychain.delete(account: Self.badgeAccount)
        keychain.delete(account: Self.reactionsAccount)
        keychain.delete(account: Self.previewAccount)
        keychain.delete(account: Self.merkerAccount)
    }

    /// The token copy for the notification extension. Nil when the app has not written one.
    public func session() -> (homeserver: String, accessToken: String, userID: String?, deviceID: String?)? {
        guard let data = keychain.read(account: Self.account),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let homeserver = json["homeserver"], let token = json["token"] else { return nil }
        return (homeserver, token, json["user"], json["device"])
    }

    /// The reaction hint state the app wrote for the extension: account switch and silent room ids only.
    public func reactionState() -> (enabled: Bool, silentRooms: Set<String>)? {
        guard let data = keychain.read(account: Self.reactionsAccount),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let enabled = json["enabled"] as? Bool else { return nil }
        return (enabled, Set(json["silent"] as? [String] ?? []))
    }

    /// The origin lines for the notification extension, one per room.
    public func notificationSources() -> [String: String] {
        guard let data = keychain.read(account: Self.sourcesAccount),
              let sources = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return sources
    }
}

extension SchluesselSpeicher {
    /// The one place that hands out the Matrix session storage. The real app gets the keychain; every lab, test and
    /// script process gets a memory store. Service and account stay exactly as before.
    public static func sitzung() -> any SessionStore {
        auswahl == .system ? KeychainSessionStore() : MemorySessionStore()
    }

    /// The same choice for the token and notification cache shared with the extension.
    public static func erweiterung() -> any ExtensionKeychain {
        auswahl == .system ? SystemExtensionKeychain() : MemoryExtensionKeychain()
    }
}
