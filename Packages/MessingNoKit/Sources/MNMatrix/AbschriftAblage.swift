import Foundation
import MNAccess

/// One stored chat transcript: the event it belongs to, its room and the text that was recognized.
public struct AbschriftEintrag: Codable, Sendable, Equatable {
    public var eventID: String
    public var roomID: String
    public var text: String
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

/// The durable transcript cache: one line per message, sealed like the assistant's history (`GeschuetzteDatei`),
/// in the protected account folder. A transcript that was read once stays visible after scrolling, a chat switch and
/// a restart; `SignOutCleanup` removes file and key, and a redacted message drops its line immediately.
public actor AbschriftAblage {
    public static let keyAccount = "abschrift.key"
    public static let dateiname = "abschrift.bin"
    /// Chat transcripts are cheap text; the cap keeps old chats from growing forever.
    public static let hoechstens = 500
    /// The one instance both apps use; tests construct their own with a temporary folder.
    public static let geteilt = AbschriftAblage()

    private let directory: URL
    private let secrets: any SecretStorage
    private var inhalt: [String: AbschriftEintrag]?
    /// Incremented by `reset`. A write carries the epoch it was prepared under, so a late write after sign-out is
    /// rejected instead of recreating file and key.
    private var epoche = 0

    public init(directory: URL = GeschuetzterOrdner.standard,
                secrets: any SecretStorage = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant")) {
        self.directory = directory
        self.secrets = secrets
    }

    private var datei: GeschuetzteDatei {
        GeschuetzteDatei(directory: directory, dateiname: Self.dateiname,
                         keyAccount: Self.keyAccount, secrets: secrets)
    }

    /// The stored line for exactly this event, nil while none was read.
    public func text(fuer eventID: String) -> String? {
        geladen()[eventID]?.text
    }

    /// Stores a line once per event. The first text wins, so a retry cannot overwrite what was recognized.
    @discardableResult
    public func speichere(_ text: String, eventID: String, roomID: String,
                          messageDate: Date? = nil, epoche erwartet: Int? = nil) -> Bool {
        if let erwartet, erwartet != epoche { return false }
        let getrimmt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !getrimmt.isEmpty else { return false }
        var werte = geladen()
        guard werte[eventID] == nil else { return false }
        werte[eventID] = AbschriftEintrag(eventID: eventID, roomID: roomID, text: getrimmt, messageDate: messageDate)
        if werte.count > Self.hoechstens {
            let aelteste = werte.values.sorted { $0.date < $1.date }.prefix(werte.count - Self.hoechstens)
            for eintrag in aelteste { werte[eintrag.eventID] = nil }
        }
        do {
            try datei.schreibe(Array(werte.values))
            inhalt = werte
            return true
        } catch {
            return false
        }
    }

    /// A redacted or removed message loses its line; nothing of it may stay readable. The epoch rises, so a
    /// recognition that started before the deletion cannot write its text back (review P2). The ceiling is a global
    /// epoch: one redaction also drops other in-flight transcriptions; they simply run again on demand.
    public func entferne(eventID: String) {
        epoche += 1
        var werte = geladen()
        guard werte.removeValue(forKey: eventID) != nil else { return }
        try? datei.schreibe(Array(werte.values))
        inhalt = werte
    }

    public func entferne(roomID: String) {
        epoche += 1
        var werte = geladen()
        let vorher = werte.count
        werte = werte.filter { $0.value.roomID != roomID }
        guard werte.count != vorher else { return }
        try? datei.schreibe(Array(werte.values))
        inhalt = werte
    }

    public func aktuelleEpoche() -> Int { epoche }

    /// Sign-out: file, key and the in-memory copy go; the epoch rises so a write already on its way is rejected.
    public func reset() {
        epoche += 1
        inhalt = [:]
        datei.loesche()
    }

    private func geladen() -> [String: AbschriftEintrag] {
        if let inhalt { return inhalt }
        let liste = (try? datei.lese([AbschriftEintrag].self)) ?? []
        let werte = Dictionary(uniqueKeysWithValues: liste.map { ($0.eventID, $0) })
        inhalt = werte
        return werte
    }
}

/// What a transcription produced. Only a real text is shown and stored; an error stays a message on the row and
/// never enters the cache — the one rule both apps use.
public enum Abschriftergebnis: Equatable, Sendable {
    case text(String)
    /// The message shown instead of a transcript (no audio, recognizer refused, timeout).
    case fehler(String)

    /// The line the row draws.
    public var anzeige: String {
        switch self {
        case .text(let text): text
        case .fehler(let text): text
        }
    }
}

public enum Abschrift {
    /// Shown when the audio itself could not be fetched; never stored.
    public static let ladefehler = "Audio konnte nicht geladen werden."

    /// The sign-out epoch a recognition started under. Read it before the download and the recognition; a write after
    /// a sign-out is rejected instead of recreating file and key (B2). A write takes this value, so no caller can
    /// forget it.
    public struct Lauf: Sendable {
        let epoche: Int

        init(epoche: Int) {
            self.epoche = epoche
        }
    }

    /// Reads the current epoch before the seconds-long work starts.
    public static func lauf(in ablage: AbschriftAblage) async -> Lauf {
        Lauf(epoche: await ablage.aktuelleEpoche())
    }

    /// Stores a recognized transcript under the epoch it started with; nil text (an error) is never stored.
    @discardableResult
    public static func speichere(_ text: String, fuer message: ChatMessage, roomID: String,
                                 lauf: Lauf, in ablage: AbschriftAblage) async -> Bool {
        await ablage.speichere(text, eventID: schluessel(message), roomID: roomID, epoche: lauf.epoche)
    }

    /// The text to store, nil for an error and for a blank result.
    public static func speicherbar(_ ergebnis: Abschriftergebnis) -> String? {
        guard case .text(let roh) = ergebnis else { return nil }
        let text = roh.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The store key of a message: its event ID, or the local ID while an own message has no event yet.
    public static func schluessel(_ message: ChatMessage) -> String {
        message.eventID ?? message.id
    }
}
