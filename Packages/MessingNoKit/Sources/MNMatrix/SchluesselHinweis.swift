import Foundation
import MatrixRustSDK

/// Why an event could not be decrypted, in MessingNo's own words. The SDK's `UtdCause` is mapped once here, so the
/// models and views never carry the SDK type.
public enum KeyFailure: String, CaseIterable, Codable, Sendable, Hashable {
    case unknown
    case sentBeforeJoin
    case verificationViolation
    case unsignedDevice
    case unknownDevice
    case historyWithoutBackup
    case withheldForUnverifiedDevice
    case withheldBySender
    case historyDeviceUnverified

    public init(_ cause: UtdCause) {
        switch cause {
        case .sentBeforeWeJoined: self = .sentBeforeJoin
        case .verificationViolation: self = .verificationViolation
        case .unsignedDevice: self = .unsignedDevice
        case .unknownDevice: self = .unknownDevice
        case .historicalMessageAndBackupIsDisabled: self = .historyWithoutBackup
        case .withheldForUnverifiedOrInsecureDevice: self = .withheldForUnverifiedDevice
        case .withheldBySender: self = .withheldBySender
        case .historicalMessageAndDeviceIsUnverified: self = .historyDeviceUnverified
        default: self = .unknown
        }
    }

    /// A short headline without content, room name or person. The same text in chat, inbox and menu bar.
    public var headline: String {
        switch self {
        case .unknown: "Schlüssel fehlt auf diesem Gerät"
        case .sentBeforeJoin: "Vor deinem Beitritt gesendet"
        case .verificationViolation: "Absender ist nicht mehr verifiziert"
        case .unsignedDevice: "Gerät des Absenders ist nicht signiert"
        case .unknownDevice: "Gerät des Absenders ist unbekannt"
        case .historyWithoutBackup: "Ältere Nachricht ohne Schlüsselsicherung"
        case .withheldForUnverifiedDevice: "Schlüssel für dieses Gerät zurückgehalten"
        case .withheldBySender: "Absender hat den Schlüssel zurückgehalten"
        case .historyDeviceUnverified: "Ältere Nachricht, dieses Gerät ist nicht bestätigt"
        }
    }

    /// One sentence about what the cause means. Only the reason, never the message or the room.
    public var detail: String {
        switch self {
        case .unknown:
            "Die Schlüssel für diese Nachricht liegen diesem Gerät nicht vor."
        case .sentBeforeJoin:
            "Die Nachricht wurde geschrieben, bevor du dem Chat beigetreten bist."
        case .verificationViolation:
            "Die Identität des Absenders hat sich geändert, seit sie zuletzt bestätigt wurde."
        case .unsignedDevice:
            "Das sendende Gerät ist nicht vom Konto des Absenders signiert."
        case .unknownDevice:
            "Das sendende Gerät ist diesem Gerät nicht bekannt."
        case .historyWithoutBackup:
            "Die Nachricht entstand vor diesem Gerät, und es gibt keine Schlüsselsicherung."
        case .withheldForUnverifiedDevice:
            "Der Absender teilt den Schlüssel nur mit bestätigten Geräten."
        case .withheldBySender:
            "Der Absender hat den Schlüssel nicht an dieses Gerät geteilt."
        case .historyDeviceUnverified:
            "Die Nachricht entstand vor diesem Gerät, und dieses Gerät ist nicht bestätigt."
        }
    }

    /// A cause that a retry can still resolve. History, withheld keys and verification breakage cannot.
    public var canStillArrive: Bool {
        self == .unknown || self == .unknownDevice
    }

    /// Short wording for a one-line inbox row or menu bar; the chat keeps the full `headline` and `detail`.
    public var shortHeadline: String {
        switch self {
        case .unknown: "Schlüssel fehlt"
        case .sentBeforeJoin: "Vor deinem Beitritt"
        case .verificationViolation: "Absender nicht verifiziert"
        case .unsignedDevice: "Gerät nicht signiert"
        case .unknownDevice: "Gerät unbekannt"
        case .historyWithoutBackup: "Keine Schlüsselsicherung"
        case .withheldForUnverifiedDevice: "Schlüssel zurückgehalten"
        case .withheldBySender: "Schlüssel zurückgehalten"
        case .historyDeviceUnverified: "Ältere Nachricht, unbestätigt"
        }
    }
}

/// What the app says about one undecryptable message. `waiting` is the short state right after receipt, `missing`
/// is the honest permanent one. Built in exactly one place, `SchluesselAnzeige.notice`.
public struct KeyNotice: Equatable, Sendable {
    public enum State: Equatable, Sendable { case waiting, missing }

    public let state: State
    public let failure: KeyFailure

    public var headline: String { state == .waiting ? "Wartet auf Schlüssel" : failure.headline }
    public var detail: String? {
        state == .waiting ? "Der Schlüssel kann kurz nach dem Empfang noch eintreffen." : failure.detail
    }
    /// A retry is offered while a key can still arrive: during the short wait and for the two causes that a backup or
    /// a later share can still resolve. A withheld, historical or broken-verification key gets no button that cannot
    /// help. The run behind the button prepares the backup and reports its outcome (see `SchluesselRettung`).
    public var canRetry: Bool { failure.canStillArrive }
    /// One line for inbox row, menu bar and notification body. Shorter than the chat headline: a row has one line.
    public var preview: String { "🔒 " + (state == .waiting ? "Wartet auf Schlüssel" : failure.shortHeadline) }
    public var symbol: String { state == .waiting ? "lock" : "lock.slash" }
}

public enum SchluesselAnzeige {
    /// How long after receipt a key may still arrive on its own. Short: waiting is the exception, not the norm.
    public static let waitWindow: TimeInterval = 120

    /// The one rule for chat, inbox preview and menu bar. `receivedAt` is when this app first showed the event, so a
    /// late bridge import never looks like a fresh one.
    public nonisolated static func notice(_ failure: KeyFailure?, receivedAt: Date?, now: Date = Date()) -> KeyNotice {
        let failure = failure ?? .unknown
        let fresh = receivedAt.map { now.timeIntervalSince($0) < waitWindow && now >= $0 } ?? false
        let state: KeyNotice.State = fresh && failure.canStillArrive ? .waiting : .missing
        return KeyNotice(state: state, failure: failure)
    }

    /// The wait window starts at the earlier of first sight and the sender's time. Reopening a chat must not make an
    /// old message look fresh for another two minutes, and a bridge import of history never waits at all.
    public nonisolated static func waitStart(firstSeen: Date?, sentAt: Date) -> Date {
        guard let firstSeen else { return sentAt }
        return min(firstSeen, sentAt)
    }
}

/// Counts undecryptable messages per cause for the local diagnosis. Event ids stay in memory and only keep the count
/// from growing twice; only the newest few are remembered, so a long session cannot grow this without end.
@MainActor @Observable
public final class KeyDiagnostics {
    public private(set) var counts: [KeyFailure: Int] = [:]
    private var seen = Set<String>()
    private var order: [String] = []
    /// Old ids fall out here; a message older than this may be counted again if it reappears, which is honest enough.
    static let rememberedEvents = 500

    public init() {}

    public var total: Int { counts.values.reduce(0, +) }
    /// How many event ids the dedup currently holds, see `rememberedEvents`.
    public var trackedEvents: Int { seen.count }

    public func record(_ failure: KeyFailure, eventID: String) {
        guard seen.insert(eventID).inserted else { return }
        order.append(eventID)
        if order.count > Self.rememberedEvents { seen.remove(order.removeFirst()) }
        counts[failure, default: 0] += 1
    }

    public func clear() {
        counts = [:]
        seen = []
        order = []
    }
}

/// What the app can read locally about its own crypto state. No network, no content, no room.
public struct KeyStatus: Equatable, Sendable {
    /// Whether the account's identity has signed **this device** with its self-signing key.
    ///
    /// A trusted identity alone is not enough: `verified` means `Encryption.verificationState()` reports the own
    /// device as signed. Identity trust has its own state, so the page never presents one as the other.
    public enum CrossSigning: String, Sendable, CaseIterable {
        case unknown
        case notSetUp
        case verified
        case deviceUnsigned

        /// The one wording for Mac and iPhone. Kept here so the three settings views cannot drift apart.
        public var label: String {
            switch self {
            case .verified: "Eingerichtet und bestätigt"
            case .deviceUnsigned: "Gerät nicht signiert"
            case .notSetUp: "Nicht eingerichtet"
            case .unknown: "Unbekannt"
            }
        }

        /// What "confirmed" actually covers here, in one sentence for the section's footnote.
        public var detail: String {
            switch self {
            case .verified:
                "Dein Konto hat dieses Gerät mit dem Self-Signing-Schlüssel signiert. Andere Geräte erkennen es als zu dir gehörend."
            case .deviceUnsigned:
                "Dein Konto ist vorhanden, dieses Gerät hat aber noch keine Signatur mit dem Self-Signing-Schlüssel."
            case .notSetUp:
                "Für dieses Konto gibt es noch keine Cross-Signing-Identität."
            case .unknown:
                "Der Zustand ließ sich noch nicht lesen."
            }
        }

        /// True when only the device signature is missing and the recovery key can supply it.
        public var deviceNeedsSignature: Bool { self == .deviceUnsigned }
    }

    /// How far this device trusts the account's cross-signing identity. Separate from the device signature.
    public enum Identity: String, Sendable, CaseIterable {
        case unknown
        case notSetUp
        case verified
        case unverified
        case violation

        public var label: String {
            switch self {
            case .verified: "Bestätigt"
            case .unverified: "Vorhanden, auf diesem Gerät nicht bestätigt"
            case .violation: "Hat sich geändert"
            case .notSetUp: "Nicht eingerichtet"
            case .unknown: "Unbekannt"
            }
        }
    }

    /// What the local identity read actually established. A failed read is not "no identity".
    public enum IdentityLookup: Sendable, Equatable {
        case found
        case none
        case failed
    }

    public enum Backup: String, Sendable { case unknown, enabled, creating, downloading, disabled }

    public var deviceID: String?
    public var identity: Identity
    public var crossSigning: CrossSigning
    public var backup: Backup

    public init(deviceID: String?, identity: Identity = .unknown, crossSigning: CrossSigning, backup: Backup) {
        self.deviceID = deviceID
        self.identity = identity
        self.crossSigning = crossSigning
        self.backup = backup
    }

    /// Only a prefix: enough to compare two screens, never enough to identify the device elsewhere.
    public var shortDeviceID: String? {
        deviceID.map { $0.count <= 6 ? $0 : String($0.prefix(6)) + "…" }
    }
}

/// Which account and device the local crypto store was last used with. Only two ids, no key material.
/// `restore` reads it before it touches the store: a keychain session that does not belong to it would otherwise
/// switch the identity silently.
public struct StoreIdentity: Codable, Equatable, Sendable {
    public var userID: String
    public var deviceID: String

    public init(userID: String, deviceID: String) {
        self.userID = userID
        self.deviceID = deviceID
    }

    public enum Check: Equatable, Sendable {
        /// No marker yet (first start after an update): the store may be adopted and gets the marker.
        case fresh
        case matches
        /// Another account or device wrote the store: clear message, no restore, nothing deleted.
        case differs
        /// The marker exists but cannot be read (damaged or from a broken write). The store itself is intact:
        /// adopt it and rewrite the marker instead of blocking the app behind a new sign-in.
        case unreadable
    }

    /// What the start check does with a `Check`. Separated from the file read, so the policy is testable.
    public enum RestoreDecision: Equatable, Sendable { case adopt, refuse }

    static let fileName = "store-identity.json"

    public static func file(in directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    public static func read(in directory: URL) -> StoreIdentity? {
        guard let data = try? Data(contentsOf: file(in: directory)) else { return nil }
        return try? JSONDecoder().decode(StoreIdentity.self, from: data)
    }

    public func write(in directory: URL) {
        let url = Self.file(in: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Pure decision, so the start check needs no SDK and no file for its test.
    public static func check(stored: StoreIdentity?, expected: StoreIdentity, unreadable: Bool = false) -> Check {
        if unreadable { return .unreadable }
        guard let stored else { return .fresh }
        return stored == expected ? .matches : .differs
    }

    public static func check(in directory: URL, expected: StoreIdentity) -> Check {
        let url = file(in: directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return .fresh }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let stored = try? JSONDecoder().decode(StoreIdentity.self, from: data) else { return .unreadable }
        return check(stored: stored, expected: expected)
    }

    /// A damaged marker is no reason to lock the user out of an intact store: only a readable marker of another
    /// identity refuses the restore. The marker is written again after the restore either way.
    public static func restoreDecision(for check: Check) -> RestoreDecision {
        switch check {
        case .fresh, .matches, .unreadable: .adopt
        case .differs: .refuse
        }
    }
}
