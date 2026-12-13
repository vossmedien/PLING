import Foundation
import MNAccess
import MNMatrix

/// A-35 (P3a) and A-38 (P5): the rules behind Pling's SiriKit message handlers on the iPhone. The handlers in the app
/// only translate between `Intents` and these types, so the rules run in `swift test` without the system. Recipients
/// resolve through `SiriVerzeichnis` exactly like the App Intents (A-40); sending goes through the app's own send
/// path (`KurzbefehlAnbindung.sende`), reading through the receipt-free port (`KurzbefehlAnbindung.lies`).

/// One recipient as SiriKit hands it in: the spoken name and, once Pling resolved it, the room ID Pling put into the
/// person's `customIdentifier`. A spoken name alone is never trusted for sending; it is resolved again.
public struct SiriEmpfaengerAngabe: Equatable, Sendable {
    public let name: String
    public let kennung: String?

    public init(name: String, kennung: String?) {
        self.name = name
        self.kennung = kennung
    }
}

public enum SiriEmpfaengerErgebnis: Equatable, Sendable {
    case erfolg(SiriKandidat)
    /// Several chats fit; Siri reads them with their service ("Anna · WhatsApp", "Anna · Telegram").
    case auswahl([SiriKandidat])
    case abgelehnt(String)
    /// Nobody was named yet.
    case fehlt
}

public enum SiriSendeErgebnis: Equatable, Sendable {
    /// `confirm`: ready to send to this chat after the user said yes.
    case bereit(SiriKandidat)
    case gesendet(SiriKandidat)
    /// Pling could not get its chats in time (cold start) or is signed out; Siri offers to open the app.
    case appStarten(String)
    case fehlgeschlagen(String)
}

/// What a "read my messages" request asked for, already taken out of `INSearchForMessagesIntent`.
public struct SiriLeseanfrage: Equatable, Sendable {
    public var nurUngelesen: Bool
    /// Room IDs (`conversationIdentifiers`).
    public var chats: [String]
    /// Spoken sender names.
    public var absender: [String]
    /// Spoken group names.
    public var gruppen: [String]
    /// Message identifiers Pling handed out earlier (`SiriNachrichtenAblauf.kennung`).
    public var kennungen: [String]
    public var seit: Date?
    public var bis: Date?

    public init(nurUngelesen: Bool = true, chats: [String] = [], absender: [String] = [], gruppen: [String] = [],
                kennungen: [String] = [], seit: Date? = nil, bis: Date? = nil) {
        self.nurUngelesen = nurUngelesen
        self.chats = chats
        self.absender = absender
        self.gruppen = gruppen
        self.kennungen = kennungen
        self.seit = seit
        self.bis = bis
    }
}

/// One message Siri may read out. `text` and `absender` passed `Fremdtext.saeubere`; an attachment is only its kind.
public struct SiriGeleseneNachricht: Equatable, Sendable {
    public let kennung: String
    public let chat: SiriKandidat
    public let absender: String
    public let zeit: Date
    public let text: String
    public let art: MNAccess.MessageKind

    /// A chat's name is someone else's text as well (a group title); it goes through the same rule.
    public var chatname: String { Fremdtext.saeubere(chat.anzeigename, grenze: Fremdtext.kontaktGrenze) }
}

public enum SiriLeseErgebnis: Equatable, Sendable {
    case nachrichten([SiriGeleseneNachricht])
    case appStarten(String)
}

public enum SiriMarkierErgebnis: Equatable, Sendable {
    /// Marked read in Pling only; no receipt went to any service.
    case gesetzt([SiriKandidat])
    /// Review M2: some chats were marked, others stay unread because Siri did not read all of their unread messages
    /// (a ceiling, the deadline, a newer message). Siri hears a failure instead of "done".
    case teilweise(gesetzt: [SiriKandidat], offen: [SiriKandidat])
    case nichtGefunden
    case appStarten(String)
}

@MainActor
public enum SiriNachrichtenAblauf {
    /// How long a SiriKit step waits for the inbox. SiriKit gives a handler about ten seconds in total; a cold start
    /// that needs longer answers `failureRequiringAppLaunch` instead of keeping Siri waiting or guessing.
    public static let frist: Duration = .seconds(4)
    /// Review M3 and W2-G4b N1: one send step as a whole (wait for the inbox, resolve, resume, send, server answer)
    /// stays within `schrittBudget`, below SiriKit's own limit of about 10 s with room for the pause afterwards. The
    /// send gets what is left; less than `mindestRest` and it does not start (`failureRequiringAppLaunch`).
    public static let schrittBudget: Duration = .milliseconds(8500)
    public static let mindestRest: Duration = .seconds(2)
    /// A send that finished this late may have outlived Siri's own limit: the user may have heard "failed".
    public static let spaetAb: Duration = .milliseconds(9500)
    public static let lesenFrist: Duration = .seconds(7)
    /// Ceilings for one read-out: Siri reads every message, so a long backlog belongs in the app.
    public static let chatGrenze = 5
    public static let nachrichtenJeChat = 10
    public static let nachrichtenGesamt = 20
    public static let textGrenze = 500

    /// Where a step gets the inbox: the app's registered binding within `frist`. Tests hand in their own.
    public typealias Bereit = @MainActor () async throws -> any KurzbefehlAnbindung

    public static var zentrale: Bereit { { try await KurzbefehlZentrale.bereit(frist: frist) } }

    public typealias Uhr = @MainActor () -> ContinuousClock.Instant
    public static var echteUhr: Uhr { { ContinuousClock.now } }

    /// The binding, or the sentence for "open Pling": not signed in, or the chats did not arrive within the deadline.
    static func bereitOderGrund(_ bereit: Bereit) async -> Result<any KurzbefehlAnbindung, KurzbefehlFehler> {
        do {
            return .success(try await bereit())
        } catch let fehler as KurzbefehlFehler {
            return .failure(fehler)
        } catch {
            return .failure(.nichtBereit)
        }
    }

    // MARK: - Senden (A-35)

    /// SiriKit's `serviceName` is "Pling" for a plain "mit Pling"; only a service Pling bridges narrows the choice.
    public static func dienst(_ serviceName: String?) -> Network? {
        serviceName.flatMap(SiriVerzeichnis.dienstName)
    }

    /// One chat or a choice per service. A room ID Pling handed out wins over the spoken name, but only while that
    /// room is still addressable (archived or left rooms are not in the directory). Contacts are never merged across
    /// services: "Anna" on WhatsApp and on Telegram stay two options.
    ///
    /// Review M1: an answer to a message Siri read out carries that message's chat as `konversation`. It decides before
    /// any name, so an answer to Bob in the group "Team" goes to the group, never to Bob's direct chat. A chat that is
    /// no longer addressable is refused instead of falling back to the name.
    public static func empfaenger(_ angaben: [SiriEmpfaengerAngabe], gruppe: String?, dienst: Network?,
                                  konversation: String? = nil,
                                  in verzeichnis: SiriVerzeichnis) -> SiriEmpfaengerErgebnis {
        if let konversation, !konversation.isEmpty {
            guard let kandidat = verzeichnis.kandidaten.first(where: { $0.roomID == konversation }) else {
                return .abgelehnt(KurzbefehlFehler.chatUnbekannt.text)
            }
            // Review W2-G4b N4: a named service always wins, also over the chat of a remembered conversation.
            if let dienst, kandidat.netzwerk != dienst {
                return ergebnis(verzeichnis.aufloesen(kandidat.anzeigename, dienst: dienst))
            }
            return .erfolg(kandidat)
        }
        guard angaben.count <= 1 else { return .abgelehnt("Pling sendet an genau einen Chat.") }
        if let angabe = angaben.first {
            if let kennung = angabe.kennung, !kennung.isEmpty {
                guard let kandidat = verzeichnis.kandidaten.first(where: { $0.roomID == kennung }) else {
                    return .abgelehnt(KurzbefehlFehler.chatUnbekannt.text)
                }
                // Review N1: a person Siri remembers (a donation) carries one chat's room ID; a different service in the
                // sentence wins, so the name is resolved again on that service instead of silently taking the old chat.
                if let dienst, kandidat.netzwerk != dienst {
                    return ergebnis(verzeichnis.aufloesen(kandidat.anzeigename, dienst: dienst))
                }
                return .erfolg(kandidat)
            }
            return ergebnis(verzeichnis.aufloesen(angabe.name, dienst: dienst))
        }
        guard let gruppe, !gruppe.trimmingCharacters(in: .whitespaces).isEmpty else { return .fehlt }
        return ergebnis(verzeichnis.aufloesen(gruppe, dienst: dienst))
    }

    private static func ergebnis(_ aufloesung: SiriAufloesung) -> SiriEmpfaengerErgebnis {
        switch aufloesung {
        case .erfolg(let kandidat): .erfolg(kandidat)
        case .auswahl(let kandidaten): .auswahl(kandidaten)
        case .abgelehnt(let ablehnung): .abgelehnt(ablehnung.grund)
        }
    }

    /// `confirm` (`pruefe: true`) and `handle` (`pruefe: false`) share one path: wait for the inbox within the
    /// deadline, resolve the recipient again from the directory, then — only in `handle` — send through the app.
    /// A choice or a refusal never sends; neither does an empty text.
    public static func senden(_ text: String?, an angaben: [SiriEmpfaengerAngabe], gruppe: String?,
                              dienst: Network?, konversation: String? = nil, pruefe: Bool,
                              bereit: Bereit = SiriNachrichtenAblauf.zentrale,
                              uhr: Uhr = SiriNachrichtenAblauf.echteUhr) async -> SiriSendeErgebnis {
        let beginn = uhr()
        let anbindung: any KurzbefehlAnbindung
        switch await bereitOderGrund(bereit) {
        case .success(let gefunden): anbindung = gefunden
        case .failure(let grund): return .appStarten(grund.text)
        }
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .fehlgeschlagen(KurzbefehlFehler.leererText.text) }
        let ziel: SiriKandidat
        switch empfaenger(angaben, gruppe: gruppe, dienst: dienst, konversation: konversation,
                          in: anbindung.verzeichnis) {
        case .erfolg(let kandidat): ziel = kandidat
        case .abgelehnt(let grund): return .fehlgeschlagen(grund)
        case .auswahl, .fehlt: return .fehlgeschlagen("Bitte wähle zuerst einen Chat.")
        }
        if pruefe { return .bereit(ziel) }
        let schluessel = ziel.roomID + "\u{1F}" + text
        // Review M3/W2-G4b M3: the same text to the same chat is not sent twice while one is under way, nor again
        // shortly after a send that finished too late for Siri; the user hears why.
        if gedaechtnis.laufend.contains(schluessel) { return .fehlgeschlagen("Diese Nachricht wird gerade gesendet.") }
        if let frueher = gedaechtnis.verspaetet[schluessel], frueher.zeit.duration(to: uhr()) < gedaechtnis.dauer {
            return .fehlgeschlagen(frueher.grund)
        }
        let rest = schrittBudget - beginn.duration(to: uhr())
        guard rest >= mindestRest else { return .appStarten(KurzbefehlFehler.nichtBereit.text) }
        gedaechtnis.laufend.insert(schluessel)
        let ausgang = await anbindung.sende(text, an: ziel.roomID, frist: rest)
        gedaechtnis.laufend.remove(schluessel)
        switch ausgang {
        case .gesendet:
            if beginn.duration(to: uhr()) >= spaetAb {
                gedaechtnis.verspaetet[schluessel] = (uhr(), "Diese Nachricht ging eben schon raus.")
            }
            return .gesendet(ziel)
        case .fehlgeschlagen:
            return .fehlgeschlagen(KurzbefehlFehler.sendenFehlgeschlagen.text)
        case .unterwegs:
            // Still queued (no answer in time): never "sent". A repeat while it is open is not queued again, one
            // after a late failure goes out; both decided where the send lives (`InboxModel.sende`, W2-G4c M2).
            return .appStarten(KurzbefehlFehler.nochUnterwegs.text)
        case .schonGesendet:
            return .fehlgeschlagen("Diese Nachricht ging eben schon raus.")
        }
    }

    /// Sends in flight and recent ones Siri may not have heard about, per chat and text. Ceiling: in memory only, so a
    /// process that iOS ended in between forgets them; a persisted outbox would be the upgrade.
    struct Sendegedaechtnis {
        var laufend: Set<String> = []
        var verspaetet: [String: (zeit: ContinuousClock.Instant, grund: String)] = [:]
        let dauer: Duration = .seconds(30)
    }

    static var gedaechtnis = Sendegedaechtnis()

    // MARK: - Lesen (A-38)

    /// The identifier Siri gets for a message and hands back to "als gelesen markieren": room, event, its time in ms
    /// and whether this read-out covered every unread message of the chat (`1`/`0`). Marking needs all four (Review
    /// M2). Matrix room and event IDs never contain `|`.
    public static func kennung(roomID: String, eventID: String, zeit: Date, vollstaendig: Bool) -> String {
        "\(roomID)|\(eventID)|\(Int64((zeit.timeIntervalSince1970 * 1000).rounded()))|\(vollstaendig ? 1 : 0)"
    }

    public struct Kennung: Equatable, Sendable {
        public let raum: String
        public let ereignis: String
        public let zeitMs: Int64
        public let vollstaendig: Bool
    }

    public static func zerlege(kennung: String) -> Kennung? {
        let teile = kennung.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard teile.count == 4, !teile[0].isEmpty, !teile[1].isEmpty, let ms = Int64(teile[2]),
              teile[3] == "0" || teile[3] == "1" else { return nil }
        return Kennung(raum: teile[0], ereignis: teile[1], zeitMs: ms, vollstaendig: teile[3] == "1")
    }

    public static func raum(ausKennung kennung: String) -> String? { zerlege(kennung: kennung)?.raum }

    public static func lesen(_ anfrage: SiriLeseanfrage,
                             bereit: Bereit = SiriNachrichtenAblauf.zentrale,
                             frist: Duration = SiriNachrichtenAblauf.lesenFrist,
                             uhr: Uhr = SiriNachrichtenAblauf.echteUhr) async -> SiriLeseErgebnis {
        let ende = uhr().advanced(by: frist)
        let anbindung: any KurzbefehlAnbindung
        switch await bereitOderGrund(bereit) {
        case .success(let gefunden): anbindung = gefunden
        case .failure(let grund): return .appStarten(grund.text)
        }
        let verzeichnis = anbindung.verzeichnis
        let ungelesen = anbindung.ungelesen
        let eigene = anbindung.eigeneKennung
        let nachrichten = await anbindung.lies { port in
            await lesen(anfrage, verzeichnis: verzeichnis, ungelesen: ungelesen, eigene: eigene, port: port,
                        rest: { max(.zero, uhr().duration(to: ende)) })
        }
        return .nachrichten(nachrichten)
    }

    /// The read itself, free of the binding so tests drive it with a fake port. Only rooms of the directory (never an
    /// archived chat or a status feed), only what others wrote, oldest first, within the ceilings.
    /// Review M3: `rest` is what is left of the step's deadline. A chat whose page does not arrive in that time is left
    /// out (and therefore not complete); what was read until then is still returned.
    public static func lesen(_ anfrage: SiriLeseanfrage, verzeichnis: SiriVerzeichnis, ungelesen: [UngelesenerChat],
                             eigene: String?, port: any MessageReadPort,
                             rest: @MainActor () -> Duration = { lesenFrist }) async -> [SiriGeleseneNachricht] {
        var chats = verzeichnis.kandidaten
        let erbeteneRaeume = Set(anfrage.chats + anfrage.kennungen.compactMap(raum(ausKennung:)))
        if !erbeteneRaeume.isEmpty { chats = chats.filter { erbeteneRaeume.contains($0.roomID) } }
        if !anfrage.gruppen.isEmpty {
            let gruppen = Set(anfrage.gruppen.flatMap { KurzbefehlAblauf.treffer($0, in: verzeichnis) }
                .filter { !$0.istDirekt }.map(\.roomID))
            chats = chats.filter { gruppen.contains($0.roomID) }
        }
        // A sender's own direct chats, plus every chat where a message's sender carries that name (groups).
        let absenderSchluessel = anfrage.absender.map(PersonIndex.key(for:)).filter { !$0.isEmpty }
        let absenderRaeume = Set(anfrage.absender.flatMap { KurzbefehlAblauf.treffer($0, in: verzeichnis) }
            .filter(\.istDirekt).map(\.roomID))
        var anzahl: [String: Int] = [:]
        if anfrage.nurUngelesen {
            for chat in ungelesen { anzahl[chat.roomID] = chat.anzahl }
            chats = chats.filter { anzahl[$0.roomID] != nil }
        }
        let erbeteneEreignisse = Set(anfrage.kennungen.compactMap { zerlege(kennung: $0) }.map { "\($0.raum)|\($0.ereignis)" })

        var gelesen: [(nachricht: ReadMessage, chat: SiriKandidat, absender: String)] = []
        for chat in chats.prefix(chatGrenze) {
            let frist = rest()
            guard frist > .zero else { break }
            let grenze = min(anzahl[chat.roomID] ?? nachrichtenJeChat, nachrichtenJeChat)
            let raum = chat.roomID
            // One failing or hanging chat must not silence the others; it simply has nothing to read out.
            guard let seite = await mitFrist(frist, { try? await port.messages(roomID: raum, limit: grenze, before: nil) })
            else { continue }
            for nachricht in seite.messages.prefix(grenze) {
                guard !nachricht.redacted, nachricht.senderID != eigene else { continue }
                if let seit = anfrage.seit, nachricht.timestamp < seit { continue }
                if let bis = anfrage.bis, nachricht.timestamp > bis { continue }
                if !erbeteneEreignisse.isEmpty, !erbeteneEreignisse.contains("\(chat.roomID)|\(nachricht.eventID)") {
                    continue
                }
                let absender = Fremdtext.saeubere(nachricht.senderName, grenze: Fremdtext.kontaktGrenze)
                if !absenderSchluessel.isEmpty, !absenderRaeume.contains(chat.roomID) {
                    let schluessel = PersonIndex.key(for: absender)
                    guard absenderSchluessel.contains(where: { schluessel == $0 || schluessel.hasPrefix($0 + " ") })
                    else { continue }
                }
                gelesen.append((nachricht, chat, absender.isEmpty ? chat.anzeigename : absender))
            }
        }
        let vorgelesen = gelesen.sorted { $0.nachricht.timestamp < $1.nachricht.timestamp }.suffix(nachrichtenGesamt)
        // A chat is complete only when Siri reads exactly as many of its messages as it has unread ones: a ceiling, a
        // filter, an own message in between or the deadline make it incomplete, and "als gelesen" leaves it alone.
        var jeChat: [String: Int] = [:]
        for eintrag in vorgelesen { jeChat[eintrag.chat.roomID, default: 0] += 1 }
        return vorgelesen.map { eintrag in
            let raum = eintrag.chat.roomID
            let vollstaendig = anfrage.nurUngelesen && anzahl[raum].map { $0 > 0 && $0 == jeChat[raum] } == true
            // The identifier carries the network time: "als gelesen" compares it with the chat list's newest event,
            // which is uncapped too. The shown time moves with the clock while a message lies in the future (N2).
            return SiriGeleseneNachricht(kennung: kennung(roomID: raum, eventID: eintrag.nachricht.eventID,
                                                          zeit: eintrag.nachricht.netzwerkzeit ?? eintrag.nachricht.timestamp,
                                                          vollstaendig: vollstaendig),
                                         chat: eintrag.chat, absender: eintrag.absender, zeit: eintrag.nachricht.timestamp,
                                         text: vorlesetext(eintrag.nachricht), art: eintrag.nachricht.kind)
        }
    }

    /// The value of `arbeit`, or `nil` once `frist` is over. The work is not awaited past the deadline (a read that
    /// hangs keeps running in the background and its answer is dropped); it is only for reads, never for a send.
    static func mitFrist<T: Sendable>(_ frist: Duration, _ arbeit: @escaping @Sendable () async -> T?) async -> T? {
        let einmal = Einmal<T?>()
        return await withCheckedContinuation { fortsetzung in
            einmal.setze(fortsetzung)
            Task { einmal.liefere(await arbeit()) }
            Task {
                try? await Task.sleep(for: frist)
                einmal.liefere(nil)
            }
        }
    }

    /// The words Siri speaks: the cleaned text, or for anything else only its kind — never a file name or caption.
    static func vorlesetext(_ nachricht: ReadMessage) -> String {
        switch nachricht.kind {
        case .text, .notice, .emote: Fremdtext.saeubere(nachricht.body, grenze: textGrenze)
        case .image: "Bild"
        case .video: "Video"
        case .audio: "Sprachnachricht"
        case .file: "Datei"
        case .location: "Standort"
        case .sticker: "Sticker"
        case .poll: "Umfrage"
        case .redacted: "Gelöschte Nachricht"
        case .undecryptable: "Nachricht nicht entschlüsselbar"
        case .other: "Nachricht"
        }
    }

    // MARK: - Als gelesen (A-38)

    /// Marks the chats of these messages read in Pling only (user decision 3.11.2026): no `/receipt`, no
    /// `/read_markers`. A message of a chat that is no longer addressable (archived, left) is not found.
    public static func markieren(_ kennungen: [String],
                                 bereit: Bereit = SiriNachrichtenAblauf.zentrale,
                                 uhr: Uhr = SiriNachrichtenAblauf.echteUhr) async -> SiriMarkierErgebnis {
        let beginn = uhr()
        switch await bereitOderGrund(bereit) {
        case .success(let anbindung): return await markieren(kennungen, ueber: anbindung, beginn: beginn, uhr: uhr)
        case .failure(let grund): return .appStarten(grund.text)
        }
    }

    /// Review M2: a chat is marked only up to the newest message Siri read, and since Pling's mark is the whole chat,
    /// that means: only when Siri read all of its unread messages (`vollstaendig`) and nothing newer arrived since
    /// (the chat's latest activity is not after the newest read message). Every other chat stays unread.
    /// The private receipt for the own devices names the newest message Siri read (Review L2), never a later one.
    /// Review W4 M3: the whole step stays within `schrittBudget`, counted from `beginn`; each chat gets what is left,
    /// and what does not reach the server in that time stays noted in the app.
    public static func markieren(_ kennungen: [String], ueber anbindung: any KurzbefehlAnbindung,
                                 beginn: ContinuousClock.Instant? = nil,
                                 uhr: Uhr = SiriNachrichtenAblauf.echteUhr) async -> SiriMarkierErgebnis {
        let beginn = beginn ?? uhr()
        let verzeichnis = anbindung.verzeichnis
        var jeRaum: [String: [Kennung]] = [:]
        var reihenfolge: [String] = []
        for kennung in kennungen.compactMap({ zerlege(kennung: $0) }) {
            if jeRaum[kennung.raum] == nil { reihenfolge.append(kennung.raum) }
            jeRaum[kennung.raum, default: []].append(kennung)
        }
        let chats = reihenfolge.compactMap { raum in verzeichnis.kandidaten.first { $0.roomID == raum } }
        guard !chats.isEmpty else { return .nichtGefunden }
        var gesetzt: [SiriKandidat] = []
        var offen: [SiriKandidat] = []
        for chat in chats {
            let eintraege = jeRaum[chat.roomID] ?? []
            let juengste = eintraege.map(\.zeitMs).max() ?? .min
            let letzte = chat.letzteAktivitaet.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? .max
            let gelesen = eintraege.max { $0.zeitMs < $1.zeitMs }?.ereignis
            if eintraege.allSatisfy(\.vollstaendig), letzte <= juengste,
               await anbindung.markiereGelesen(chat.roomID, bis: gelesen,
                                               frist: max(.zero, schrittBudget - beginn.duration(to: uhr()))) {
                gesetzt.append(chat)
            } else {
                offen.append(chat)
            }
        }
        return offen.isEmpty ? .gesetzt(gesetzt) : .teilweise(gesetzt: gesetzt, offen: offen)
    }
}

/// Hands a continuation exactly one value, whichever side comes first. Ceiling: a lock per call, fine for a handful
/// of Siri reads.
final class Einmal<T: Sendable>: @unchecked Sendable {
    private let sperre = NSLock()
    private var fortsetzung: CheckedContinuation<T, Never>?
    private var geliefert = false

    func setze(_ fortsetzung: CheckedContinuation<T, Never>) {
        sperre.lock(); defer { sperre.unlock() }
        self.fortsetzung = fortsetzung
    }

    func liefere(_ wert: T) {
        sperre.lock()
        guard !geliefert, let fortsetzung else { sperre.unlock(); return }
        geliefert = true
        self.fortsetzung = nil
        sperre.unlock()
        fortsetzung.resume(returning: wert)
    }
}
