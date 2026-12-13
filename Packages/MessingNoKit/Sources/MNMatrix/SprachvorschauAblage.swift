import CryptoKit
import Foundation
import Security
import MNAccess

/// One cached voice preview: the event it was read from, the chat it belongs to and the row line.
public struct SprachvorschauEintrag: Codable, Sendable, Equatable {
    public var eventID: String
    public var roomID: String
    public var text: String
    /// The message's time, so a newer voice message never inherits an older line.
    public var messageDate: Date?
    public var date: Date

    public init(eventID: String, roomID: String, text: String, messageDate: Date? = nil, date: Date = Date()) {
        self.eventID = eventID
        self.roomID = roomID
        self.text = text
        self.messageDate = messageDate
        self.date = date
    }
}

/// The encrypted cache for voice previews. It lives in the assistant's account folder next to the transcript
/// cache, with its own key, `0600` and `completeFileProtection`; `SignOutCleanup` removes folder and key.
///
/// One entry per event ID: a second run for the same message reads the stored line and does not transcribe again.
public actor SprachvorschauAblage {
    public static let keyAccount = "sprachvorschau.key"
    public static let dateiname = "sprachvorschau.bin"
    /// Rows are short and cheap; the cap keeps the file from growing with every old voice message forever.
    public static let hoechstens = 200

    private let directory: URL
    private let fileURL: URL
    private let secrets: any SecretStorage
    /// Test seam: blocks a removal so the order against a following save can be checked. Production nil.
    private let entferneHaken: (@Sendable () async -> Void)?
    private var inhalt: [String: SprachvorschauEintrag]?
    /// Incremented by `reset`. A write carries the epoch it was prepared under, so a late write after sign-out is
    /// rejected atomically inside the actor instead of recreating file and key.
    private var epoche = 0

    public init(directory: URL = SprachvorschauAblage.standardDirectory,
                secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant"),
                entferneHaken: (@Sendable () async -> Void)? = nil) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(Self.dateiname, isDirectory: false)
        self.secrets = secrets
        self.entferneHaken = entferneHaken
    }

    /// The same protected folder the assistant's history and transcript cache use.
    public static var standardDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlingSource/assistant", isDirectory: true)
    }

    /// The stored line for exactly this event, nil while none was read.
    public func text(for eventID: String) -> String? {
        geladen()[eventID]?.text
    }

    /// Stores a line once per event. An existing entry keeps its first text: a retry cannot overwrite what was read.
    /// `epoche` binds the write to the account it was prepared under; a reset in between rejects it.
    @discardableResult
    public func speichere(_ text: String, eventID: String, roomID: String, messageDate: Date? = nil,
                          epoche erwartet: Int? = nil) -> Bool {
        if let erwartet, erwartet != epoche { return false }
        var werte = geladen()
        guard werte[eventID] == nil else { return false }
        werte[eventID] = SprachvorschauEintrag(eventID: eventID, roomID: roomID, text: text, messageDate: messageDate)
        if werte.count > Self.hoechstens {
            let aelteste = werte.values.sorted { $0.date < $1.date }.prefix(werte.count - Self.hoechstens)
            for eintrag in aelteste { werte[eintrag.eventID] = nil }
        }
        do {
            try schreibe(werte)
            inhalt = werte
            return true
        } catch {
            return false
        }
    }

    public func alle() -> [SprachvorschauEintrag] {
        geladen().values.sorted { $0.date > $1.date }
    }

    /// Removes every stored line of one chat (an exclusion arrived). Memory and file go together; a failed write
    /// leaves the old file in place, but never a line this device would show again.
    public func entferne(roomID: String) async {
        if let entferneHaken { await entferneHaken() }
        var werte = geladen()
        let vorher = werte.count
        werte = werte.filter { $0.value.roomID != roomID }
        guard werte.count != vorher else { return }
        do {
            try schreibe(werte)
            inhalt = werte
        } catch {
            // The in-memory copy is cleared by the caller; the file is retried on the next change or reset.
        }
    }

    /// The epoch a write must carry. Read before the model work; `reset` makes it stale.
    public func aktuelleEpoche() -> Int { epoche }

    /// Sign-out: the file, the key and the in-memory copy go. The epoch rises, so a write already on its way is
    /// rejected when it reaches the store.
    public func reset() {
        epoche += 1
        inhalt = [:]
        datei.loesche()
    }

    private func geladen() -> [String: SprachvorschauEintrag] {
        if let inhalt { return inhalt }
        let werte = (try? lese()) ?? [:]
        inhalt = werte
        return werte
    }

    /// The sealed file: one implementation of the protection, shared with the chat transcripts.
    private var datei: GeschuetzteDatei {
        GeschuetzteDatei(directory: directory, dateiname: Self.dateiname,
                         keyAccount: Self.keyAccount, secrets: secrets)
    }

    private func lese() throws -> [String: SprachvorschauEintrag] {
        let liste = try datei.lese([SprachvorschauEintrag].self) ?? []
        return Dictionary(uniqueKeysWithValues: liste.map { ($0.eventID, $0) })
    }

    private func schreibe(_ werte: [String: SprachvorschauEintrag]) throws {
        try datei.schreibe(Array(werte.values))
    }
}
