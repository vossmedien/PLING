import Foundation

/// One attempt to bring a missing room key onto this device. The pinned SDK build has exactly one automatic transport
/// for a key: the server-side backup (`BackupDownloadStrategy.afterDecryptionFailure`). It cannot hand a room key from one
/// device to another — the FFI exposes neither `m.room_key_request` answering nor a key export/import (see
/// `docs/SCHLUESSEL-BACKUP.md`). What the own devices can do is put their keys into that backup; the message below only
/// asks them to make sure it is running. This type names what an attempt can do and what it produced.
public enum SchluesselRettung {
    /// What this device can do with the account's backup right now, read from the SDK states only.
    public enum BackupLage: Equatable, Sendable {
        /// Recovery is open here and the backup runs: the SDK may download one key after a failed decryption.
        case entsperrt
        /// Recovery was open, the backup was off, and it was turned on for this attempt.
        case eingeschaltet
        /// A backup exists on the server, but this device cannot open it: only the recovery key helps.
        case nichtEntsperrt
        /// The account has no backup on the server: nothing to download.
        case keine
        /// The state could not be read; nothing is claimed.
        case unbekannt
    }

    public enum Ergebnis: Equatable, Sendable {
        case nichtsZuTun
        case geladen
        case backupNichtEntsperrt
        case weiterOffen

        /// One line under the row. Nil where the outcome needs no words (a loaded key replaces the row anyway).
        public var text: String? {
            switch self {
            case .nichtsZuTun, .geladen: nil
            case .backupNichtEntsperrt:
                "Die Schlüsselsicherung liegt auf dem Server, dieses Gerät kann sie nicht öffnen. Gib den Wiederherstellungsschlüssel ein."
            case .weiterOffen:
                "Der Schlüssel ist noch nicht auf diesem Gerät. Die Sicherung enthält ihn noch nicht."
            }
        }
    }

    /// What the row shows while and after a run.
    public struct Zustand: Equatable, Sendable {
        public var laeuft: Bool
        public var text: String?

        public init(laeuft: Bool, text: String?) {
            self.laeuft = laeuft
            self.text = text
        }
    }

    /// The line while the attempt runs. It names only what really happens: the backup is prepared in every run; the
    /// question to the own devices appears only after it actually went out, and it asks them to refresh that backup —
    /// this build cannot let them send the key itself.
    public static let laufText = "Schlüssel wird aus der Sicherung geladen …"
    public static let laufTextGeraete = "Sicherung läuft; deine Geräte werden gebeten, ihre Schlüssel dort abzulegen …"
    /// The longest line a row can show. The view keeps room for it, so a changing line moves no text below (#107).
    public static let laengsterText = Ergebnis.backupNichtEntsperrt.text ?? laufText

    /// The two to-device messages Pling sends to its own devices. They ask the other device to make sure its keys reach
    /// the account's backup and report whether it could. Only session ids travel, encrypted to the own devices; no
    /// message, no room name and no key. The name says "backup refresh", not "key request": this build cannot send a key.
    public enum Draht {
        public static let anfrage = "de.vossmedien.pling.backup_refresh_request"
        public static let bereit = "de.vossmedien.pling.backup_refresh_ready"
    }

    /// "This device misses these sessions." Only opaque session ids; no room, no sender, no content. The answering
    /// device does not send them a key — it cannot — the ids only say what the question is about.
    public struct Anfrage: Codable, Equatable, Sendable {
        public var sessions: [String]

        public init(sessions: [String]) { self.sessions = sessions }

        public func json() -> String? { SchluesselRettung.text(of: self) }
        public static func parse(_ text: String) -> Anfrage? { SchluesselRettung.decode(text) }
    }

    /// "My keys are in the account's backup (or not)." One boolean; nothing about the key.
    public struct Antwort: Codable, Equatable, Sendable {
        public var bereit: Bool

        public init(bereit: Bool) { self.bereit = bereit }

        public func json() -> String? { SchluesselRettung.text(of: self) }
        public static func parse(_ text: String) -> Antwort? { SchluesselRettung.decode(text) }
    }

    private static func text<T: Encodable>(of value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decode<T: Decodable>(_ text: String) -> T? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// How long one attempt waits for the SDK to download and re-decrypt before it reports. A download and the
    /// following diff usually land in well under a second; the ceiling keeps the row from hanging on a slow network.
    public static let frist: Duration = .seconds(3)

    /// The rule for how an attempt starts, read from the three SDK states. `backup == .creating` and `.downloading`
    /// count as running: the SDK is already working on the backup, so no second `enableBackups()` is started.
    public static func backupLage(recovery: KeyRecoveryState, backup: KeyStatus.Backup,
                                  onServer: Bool) -> BackupLage {
        switch backup {
        case .enabled, .creating, .downloading:
            return .entsperrt
        case .disabled, .unknown:
            if recovery == .enabled { return .eingeschaltet }
            return onServer ? .nichtEntsperrt : .keine
        }
    }

    /// The outcome after one attempt: rows decrypted, or an honest reason why not. `geladen` needs at least one of the
    /// affected sessions to have left the set; the SDK reports a success as a timeline diff, never as a return value.
    public static func ergebnis(offen vorher: Set<String>, nachher: Set<String>, lage: BackupLage,
                               versucht: Bool) -> Ergebnis {
        guard versucht else { return .nichtsZuTun }
        if !vorher.subtracting(nachher).isEmpty || nachher.count < vorher.count { return .geladen }
        if lage == .nichtEntsperrt { return .backupNichtEntsperrt }
        return .weiterOffen
    }

    /// The state a row shows for one outcome. `angefragt` decides whether the line may speak about the own devices:
    /// the question only goes out when the inbox could send it.
    public static func zustand(_ ergebnis: Ergebnis, angefragt: Bool = false) -> Zustand? {
        switch ergebnis {
        case .nichtsZuTun, .geladen:
            return nil
        case .backupNichtEntsperrt:
            return Zustand(laeuft: false, text: ergebnis.text)
        case .weiterOffen:
            // "Noch nicht": an answer of another device, or the next automatic attempt, can still arrive. A final
            // "not delivered" would claim an outcome the running path has not reached.
            let text = angefragt
                ? "Der Schlüssel ist noch nicht auf diesem Gerät. Sicherung und deine anderen Geräte haben ihn noch nicht geliefert."
                : ergebnis.text
            return Zustand(laeuft: false, text: text)
        }
    }
}
