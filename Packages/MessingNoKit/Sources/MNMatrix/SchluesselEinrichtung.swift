import Foundation
import MatrixRustSDK

/// The recovery state as MessingNo shows it. The SDK's `RecoveryState` is mapped once here.
public enum KeyRecoveryState: String, Equatable, Sendable {
    case unknown, enabled, disabled, incomplete
}

/// A typed recovery key, normalised only for transport. The value is never logged, written to disk or sent anywhere
/// except the SDK call that the user started. `grouped` is the shape the app shows while asking for a key.
public struct RecoveryKeyText: Equatable, Sendable {
    public enum Problem: Error, Equatable, Sendable {
        case empty
        case tooShort
        case controlCharacters
    }

    public let value: String

    private init(_ value: String) { self.value = value }

    /// Removes the spaces Element and other clients put between the groups. Everything else stays as typed.
    public static func parse(_ raw: String) -> Result<RecoveryKeyText, Problem> {
        let compact = raw.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return .failure(.empty) }
        guard compact.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return .failure(.controlCharacters)
        }
        // A Matrix recovery key has 48 characters; a passphrase-based recovery may be shorter. 24 keeps typos and
        // empty input out without rejecting a key the server would accept.
        guard compact.count >= 24 else { return .failure(.tooShort) }
        return .success(RecoveryKeyText(compact))
    }

    /// Four-character groups for display and for comparing two screens. Not used for the SDK call.
    public var grouped: String {
        stride(from: 0, to: value.count, by: 4).map { start in
            let a = value.index(value.startIndex, offsetBy: start)
            let b = value.index(a, offsetBy: min(4, value.count - start))
            return String(value[a..<b])
        }.joined(separator: " ")
    }
}

/// What the settings page needs to know about this device's recovery, cross-signing and backup.
public struct KeySetupStatus: Equatable, Sendable {
    public var deviceID: String?
    public var identity: KeyStatus.Identity
    public var crossSigning: KeyStatus.CrossSigning
    public var backup: KeyStatus.Backup
    public var recovery: KeyRecoveryState
    public var backupOnServer: Bool

    public init(deviceID: String?, identity: KeyStatus.Identity = .unknown,
                crossSigning: KeyStatus.CrossSigning, backup: KeyStatus.Backup,
                recovery: KeyRecoveryState, backupOnServer: Bool) {
        self.deviceID = deviceID
        self.identity = identity
        self.crossSigning = crossSigning
        self.backup = backup
        self.recovery = recovery
        self.backupOnServer = backupOnServer
    }

    /// A new device has to enter the key before it reads anything. A recovery that exists but cannot be opened here
    /// is `incomplete`; a backup without recovery is the older state that also needs the key.
    public var needsRecoveryKey: Bool {
        SchluesselEinrichtung.needsRecoveryKey(recovery: recovery, backupOnServer: backupOnServer)
    }

    /// This device could be signed with a recovery that actually exists: opened here or present on the server.
    public var hasRecoveryMaterial: Bool { recovery == .enabled || backupOnServer }

    /// The identity exists and is confirmed, but the server holds no signature for this device yet. The field is
    /// only offered when a recovery exists; otherwise a hint explains that there is no key to enter.
    public var needsDeviceSignature: Bool { crossSigning.deviceNeedsSignature && hasRecoveryMaterial }

    /// The device is unsigned and there is no recovery at all: a key field would ask for something that does not exist.
    public var deviceSignatureWithoutRecovery: Bool {
        crossSigning.deviceNeedsSignature && !hasRecoveryMaterial
    }

    /// One gate for the key field in the settings page: missing room keys or a missing device signature.
    public var needsRecoveryKeyOrSignature: Bool { needsRecoveryKey || needsDeviceSignature }

    /// Only an account without any recovery or backup offers the setup. Once a backup exists, the app must not
    /// create a second identity over it.
    public var canSetUpRecovery: Bool {
        recovery != .enabled && !backupOnServer
    }

    /// Reset is offered in every state, including an aborted setup where the key was never shown.
    public var canResetRecovery: Bool { true }
}

public enum SchluesselEinrichtung {
    /// The one rule for the login gate and the settings page.
    public static func needsRecoveryKey(recovery: KeyRecoveryState, backupOnServer: Bool) -> Bool {
        if recovery == .incomplete { return true }
        return backupOnServer && recovery != .enabled
    }

    public static func recoveryState(_ state: RecoveryState) -> KeyRecoveryState {
        switch state {
        case .enabled: .enabled
        case .disabled: .disabled
        case .incomplete: .incomplete
        case .unknown: .unknown
        @unknown default: .unknown
        }
    }

    public static func backupState(_ state: BackupState) -> KeyStatus.Backup {
        switch state {
        case .enabled: .enabled
        case .creating, .enabling, .resuming: .creating
        case .downloading: .downloading
        case .disabling: .disabled
        case .unknown: .unknown
        @unknown default: .unknown
        }
    }

    /// Progress in the user's words. No key material, no counts of anything but the upload.
    public static func progressText(_ progress: EnableRecoveryProgress) -> String {
        switch progress {
        case .starting: "Wird vorbereitet …"
        case .creatingBackup: "Sicherung wird angelegt …"
        case .creatingRecoveryKey: "Schlüssel wird erzeugt …"
        case .backingUp(let done, let total): "Schlüssel werden gesichert (\(done) von \(total)) …"
        case .roomKeyUploadError: "Ein Teil der Schlüssel ließ sich nicht sichern. Der Vorgang läuft weiter."
        case .done: "Fertig"
        }
    }

    /// What went wrong, in one honest sentence. The typed key is never part of the text.
    public static func errorText(_ error: Error) -> String {
        if let recovery = error as? RecoveryError {
            switch recovery {
            case .BackupExistsOnServer:
                return "Auf dem Server liegt schon eine Schlüsselsicherung. Stelle sie mit deinem Wiederherstellungsschlüssel wieder her, statt eine neue anzulegen."
            case .SecretStorage:
                return "Der geheime Speicher auf dem Server antwortet nicht. Prüfe die Verbindung und versuche es erneut."
            case .Import:
                return "Der Schlüssel passt nicht zu dieser Sicherung. Prüfe die Reihenfolge der Zeichen und versuche es erneut."
            case .Client:
                return "Der Server hat die Anfrage abgelehnt. Prüfe die Verbindung und versuche es erneut."
            }
        }
        return "Das hat nicht geklappt. Prüfe den Schlüssel und versuche es erneut."
    }

    public static func errorText(_ problem: RecoveryKeyText.Problem) -> String {
        switch problem {
        case .empty: "Gib deinen Wiederherstellungsschlüssel ein."
        case .tooShort: "Der Schlüssel ist zu kurz. Prüfe, ob du ihn vollständig eingefügt hast."
        case .controlCharacters: "Der Schlüssel enthält Zeichen, die nicht hineingehören. Füge ihn erneut ein."
        }
    }
}

/// Forwards SDK progress onto the main actor without holding the key or any message content.
final class RecoveryProgressBridge: EnableRecoveryProgressListener, @unchecked Sendable {
    private let onText: @Sendable (String) -> Void

    init(_ onText: @escaping @Sendable (String) -> Void) {
        self.onText = onText
    }

    func onUpdate(status: EnableRecoveryProgress) {
        onText(SchluesselEinrichtung.progressText(status))
    }
}


/// Persists the login gate before the server check, so quitting in the decision window still shows the gate on the
/// next launch instead of syncing without the key. Kept separate for the unit test.
public enum RecoveryGateStore {
    public static let prefix = "messingno.recoveryGate.v1."

    public static func key(userID: String, deviceID: String) -> String {
        prefix + userID + "|" + deviceID
    }

    public static func set(_ on: Bool, userID: String, deviceID: String, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key(userID: userID, deviceID: deviceID))
    }

    public static func pending(userID: String, deviceID: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(userID: userID, deviceID: deviceID))
    }
}


/// The three reset paths, each with its own truth about what is lost. Used by the settings page and the tests.
public enum RecoveryResetPath: String, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }

    case newKey
    case withOldKey
    case identity

    public var title: String {
        switch self {
        case .newKey: "Neuen Wiederherstellungsschlüssel erzeugen"
        case .withOldKey: "Mit altem Schlüssel erneuern"
        case .identity: "Identität zurücksetzen"
        }
    }

    public var warning: String {
        switch self {
        case .newKey:
            "Die Identität und die Sicherung bleiben. Der neue Schlüssel ersetzt den alten; ohne den alten Schlüssel können ältere Nachrichten auf anderen Geräten gesperrt bleiben."
        case .withOldKey:
            "Die Sicherung bleibt und wird unter dem neuen Schlüssel mitgesichert. Der alte Schlüssel wird ungültig."
        case .identity:
            "Cross-Signing, Sicherung und Secret Storage werden gelöscht. Ältere Nachrichten sind ohne den alten Schlüssel verloren; der Server kann eine Bestätigung (Passwort oder Browser) verlangen."
        }
    }
}
