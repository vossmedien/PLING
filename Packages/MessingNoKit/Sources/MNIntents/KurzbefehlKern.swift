import Foundation
import MNAccess
import MNMatrix
import MNNotify

/// A-40 (P7a): the core behind Pling's App Intents, shared by the Mac and the iPhone. The intents in this module only
/// translate between the system and these rules; recipients resolve through `SiriVerzeichnis` (P1), so Shortcuts and
/// the later SiriKit handler (A-35) obey one rule set. No message text is ever read here: a chat is room ID, name,
/// service and kind, and the unread summary is a count per chat.

/// What the app hands the intents. The host (Mac `AppModel`, iPhone app) registers one at start; the intents never
/// touch the SDK, the store or a view themselves.
@MainActor
public protocol KurzbefehlAnbindung: AnyObject {
    /// Starts the session if the process was launched by an intent and nothing restored it yet. Idempotent.
    func bereitmachen() async
    var zustand: KurzbefehlZustand { get }
    /// The addressable chats, built from the current inbox rows.
    var verzeichnis: SiriVerzeichnis { get }
    /// Chats with a badge (same rule as the app badge), as names only.
    var ungelesen: [UngelesenerChat] { get }
    /// Sends through the app's own send path within `frist`; `unterwegs` when the server has not answered in time.
    func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand
    /// Brings the chat to the front (Mac: selects it, iPhone: pushes it like a notification tap).
    func oeffne(_ roomID: String)
    /// Marks read only in Pling, never a public receipt to the service (user decision 3.11.2026); the own devices learn
    /// it through a private receipt on exactly `ereignis`, the newest message read (nil: the server's newest message).
    /// Returns within `frist`; a receipt that did not go out by then stays noted for later (Review W4 M3).
    func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool
    /// The signed-in account, so Siri reads out only what others wrote.
    var eigeneKennung: String? { get }
    /// A-38: one read through the receipt-free port (`SilentReadAdapter`), never through a chat timeline.
    func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T
}

public enum KurzbefehlZustand: Equatable, Sendable {
    case bereit, laedt, abgemeldet
}

/// One unread chat for the shortcut's answer: name, service, kind, count. Deliberately no preview or body field.
public struct UngelesenerChat: Equatable, Sendable {
    public let roomID: String
    public let anzeigename: String
    public let netzwerk: Network
    public let istGruppe: Bool
    public let anzahl: Int

    public init(roomID: String, anzeigename: String, netzwerk: Network, istGruppe: Bool, anzahl: Int) {
        self.roomID = roomID
        self.anzeigename = anzeigename
        self.netzwerk = netzwerk
        self.istGruppe = istGruppe
        self.anzahl = anzahl
    }
}

/// The sentence the system shows or speaks when a shortcut cannot run. Each case names the real reason.
public enum KurzbefehlFehler: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case nichtAngemeldet
    case nichtBereit
    case chatUnbekannt
    case leererText
    case abgelehnt(String)
    case sendenFehlgeschlagen
    /// Queued, but the server has not answered yet (W2-G4b M2); never reported as sent.
    case nochUnterwegs

    public var text: String {
        switch self {
        case .nichtAngemeldet: "Pling ist nicht angemeldet."
        case .nichtBereit: "Pling lädt die Chats noch. Versuche es gleich noch einmal."
        case .chatUnbekannt: "Diesen Chat gibt es in Pling nicht mehr."
        case .leererText: "Die Nachricht ist leer."
        case .abgelehnt(let grund): grund
        case .sendenFehlgeschlagen: "Die Nachricht konnte nicht gesendet werden."
        case .nochUnterwegs: "Die Nachricht wird noch gesendet. Öffne Pling, um es zu sehen."
        }
    }

    public var localizedStringResource: LocalizedStringResource { "\(text)" }
}

/// Where the intents find the host's binding. Registered once at app start (also when the system launches the app
/// only for an intent), read on the main actor.
@MainActor
public enum KurzbefehlZentrale {
    public private(set) static var anbindung: (any KurzbefehlAnbindung)?

    public static func registriere(_ anbindung: any KurzbefehlAnbindung) {
        self.anbindung = anbindung
    }

    #if DEBUG
    public static func entferne() { anbindung = nil }
    #endif

    /// The binding once its chats are loaded. Ceiling: polls every 200 ms up to `frist`, because the inbox has no
    /// "ready" signal to await; an observation-based wait would replace it if intents ever need a longer start.
    public static func bereit(frist: Duration = .seconds(15),
                              takt: Duration = .milliseconds(200)) async throws -> any KurzbefehlAnbindung {
        let ende = ContinuousClock.now.advanced(by: frist)
        var angestossen = false
        while true {
            if let anbindung {
                if !angestossen {
                    angestossen = true
                    // Review M3: started, not awaited, so a hanging start (sync, keychain, network) cannot outlast
                    // `frist`; the poll below returns as soon as the chats are there or the deadline ends.
                    Task { await anbindung.bereitmachen() }
                }
                switch anbindung.zustand {
                case .bereit: return anbindung
                case .abgemeldet: throw KurzbefehlFehler.nichtAngemeldet
                case .laedt: break
                }
            }
            guard ContinuousClock.now < ende else { throw KurzbefehlFehler.nichtBereit }
            try await Task.sleep(for: takt)
        }
    }
}

/// The rules the intents run, free of the AppIntents framework so they are unit-tested directly.
@MainActor
public enum KurzbefehlAblauf {
    /// Entity query: the spoken or typed name resolves exactly like a Siri recipient. "Anna" with chats on two
    /// services yields both; a refusal (unknown, indistinguishable) yields none instead of a guess.
    public static func treffer(_ suche: String, in verzeichnis: SiriVerzeichnis) -> [SiriKandidat] {
        switch verzeichnis.aufloesen(suche) {
        case .erfolg(let kandidat): [kandidat]
        case .auswahl(let kandidaten): kandidaten
        case .abgelehnt: []
        }
    }

    /// The chats the system may offer without a search, most relevant first. Ceiling: App Shortcuts allow 1000
    /// phrases including every parameter value, so this stays well below that across all parameterised phrases.
    public static let vorschlagsgrenze = 40

    public static func vorschlaege(_ verzeichnis: SiriVerzeichnis) -> [SiriKandidat] {
        Array(verzeichnis.kandidaten.prefix(vorschlagsgrenze))
    }

    public static func kandidat(_ roomID: String, in verzeichnis: SiriVerzeichnis) throws -> SiriKandidat {
        guard let kandidat = verzeichnis.kandidaten.first(where: { $0.roomID == roomID }) else {
            throw KurzbefehlFehler.chatUnbekannt
        }
        return kandidat
    }

    /// Sends one text after the confirmation. `bestaetige` gets the line with recipient, service and short text;
    /// if it throws (the user said no, or nobody could ask), nothing is sent. Returns the answer sentence.
    public static func senden(_ text: String, an roomID: String, ueber anbindung: any KurzbefehlAnbindung,
                              bestaetige: (String) async throws -> Void) async throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw KurzbefehlFehler.leererText }
        let verzeichnis = anbindung.verzeichnis
        let ziel = try kandidat(roomID, in: verzeichnis)
        try await bestaetige(verzeichnis.bestaetigung(ziel, text: text))
        switch await anbindung.sende(text, an: ziel.roomID, frist: InboxModel.sendequittungsFrist) {
        case .gesendet: break
        case .fehlgeschlagen: throw KurzbefehlFehler.sendenFehlgeschlagen
        case .unterwegs: throw KurzbefehlFehler.nochUnterwegs
        case .schonGesendet: throw KurzbefehlFehler.abgelehnt("Diese Nachricht ging eben schon raus.")
        }
        return "Gesendet an \(ziel.auswahllabel)."
    }

    /// A reply typed into a notification (A-37). Typing and „Senden“ are the user's confirmation, so nothing more is
    /// asked. It runs through the same binding as Siri: launched in the background by the reply, `bereit` starts the
    /// session in background mode first (Review S2) and the send borrows the paused client. It waits as long as every
    /// other background send (`InboxModel.sendequittungsFrist`); the caller holds the system's completion until then and
    /// shows `antwortHinweis` for anything but `gesendet`. An empty text or a binding that never got ready is
    /// `fehlgeschlagen`: nothing was queued.
    public static func antworten(_ text: String, an roomID: String,
                                 bereit: @MainActor () async throws -> any KurzbefehlAnbindung = {
                                     try await KurzbefehlZentrale.bereit()
                                 }) async -> Sendestand {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let anbindung = try? await bereit() else { return .fehlgeschlagen }
        return await anbindung.sende(text, an: roomID, frist: InboxModel.sendequittungsFrist)
    }

    /// The notice after a notification reply, nil when it went out. The reply field is gone, so this is the only place
    /// the outcome shows: still under way is not „nicht gesendet“ (it stays queued and may still go out), and a repeat
    /// of a reply that went out late says so instead of a failure. Never the message text.
    public static func antwortHinweis(_ stand: Sendestand) -> (titel: String, text: String)? {
        switch stand {
        case .gesendet: nil
        case .fehlgeschlagen: (MitteilungsAktionen.fehlschlagTitel, MitteilungsAktionen.fehlschlagText)
        case .unterwegs: (MitteilungsAktionen.unterwegsTitel, MitteilungsAktionen.unterwegsText)
        case .schonGesendet: (MitteilungsAktionen.schonGesendetTitel, MitteilungsAktionen.schonGesendetText)
        }
    }

    /// The unread answer: total count and up to `grenze` chat names with their service. Never a message line.
    public static func ungelesenAntwort(_ chats: [UngelesenerChat], grenze: Int = 5) -> String {
        guard !chats.isEmpty else { return "Keine ungelesenen Chats in Pling." }
        let namen = chats.prefix(grenze).map { chat in
            chat.istGruppe ? "\(chat.anzeigename) (\(chat.netzwerk.displayName), Gruppe)"
                           : "\(chat.anzeigename) (\(chat.netzwerk.displayName))"
        }
        let rest = chats.count > grenze ? " und \(chats.count - grenze) weitere" : ""
        let kopf = chats.count == 1 ? "1 ungelesener Chat" : "\(chats.count) ungelesene Chats"
        return "\(kopf): \(namen.joined(separator: ", "))\(rest)."
    }

    public static func gelesenAntwort(_ kandidat: SiriKandidat) -> String {
        "\(kandidat.auswahllabel) ist in Pling als gelesen markiert. \(kandidat.netzwerk.displayName) erhält keine Lesebestätigung."
    }
}
