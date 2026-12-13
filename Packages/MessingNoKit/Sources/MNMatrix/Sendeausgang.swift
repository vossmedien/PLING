import Foundation
import MNCore
import Observation
import UniformTypeIdentifiers

/// What an upload carries. Video and audio need their own event type: sent as a plain file the receiver shows a
/// document and our own chat cannot play it.
public enum AnhangArt: String, Hashable, Sendable, Codable {
    case bild, video, datei, sprache

    /// Decided from the file, never from a caption. An audio file picked from the Finder stays a document; a voice
    /// note is created deliberately through `sendVoice`.
    public static func art(fuer typ: UTType) -> AnhangArt {
        if typ.conforms(to: .movie) || typ.conforms(to: .video) { return .video }
        if typ.conforms(to: .image) { return .bild }
        return .datei
    }

    /// Whether a timeline message of this kind is the echo of an entry of this art.
    func passt(zu kind: MessageKind) -> Bool {
        switch self {
        case .bild: if case .image = kind { return true }; if case .sticker = kind { return true }; return false
        case .video: if case .video = kind { return true }; return false
        case .sprache: if case .audio = kind { return true }; return false
        case .datei:
            if case .file = kind { return true }
            if case .other = kind { return true }
            return false
        }
    }
}

/// Attachments on their way, one outbox for every chat: it survives a chat switch and an app restart, because a failed
/// send belongs to the message and not to the view that happened to be open. The row exists before the upload starts
/// and stays when it failed, so a send is never invisible.
///
/// The bytes live in a folder of our own: a picked file's permission ends with the picker session, and a retry needs
/// them again. The folder also survives a restart, so the entry keeps its copy.
@MainActor @Observable
public final class Sendeausgang {
    public struct Eintrag: Identifiable, Hashable, Sendable, Codable {
        public enum Zustand: String, Codable, Hashable, Sendable {
            /// Registered, the copy is being made.
            case bereit
            /// The upload runs.
            case laeuft
            /// Handed to the send queue; the timeline echo carries what happens next.
            case eingereiht
            /// Failed or not confirmed; the row stays with „Erneut senden“ and „Verwerfen“.
            case fehler
        }

        public let id: UUID
        public let roomID: String
        /// The art the file goes out as. A video over the service's video limit is sent as a document instead, so the
        /// receiver still gets the file rather than a refusal.
        public internal(set) var art: AnhangArt
        public let dateiName: String
        /// MSC2530 caption for this upload. Nil for voice notes and attachments sent without text.
        public let caption: String?
        public let gestartet: Date
        public internal(set) var zustand: Zustand
        public internal(set) var meldung: String?
        /// Why it failed; nil while it runs or after a success. An old stored entry has none.
        public internal(set) var fehlerart: Sendefehlerart?
        /// The SDK's transaction id of the echo, once it is known: the only unambiguous link between entry and row.
        public internal(set) var transactionID: String?
        /// Voice notes carry their length in the event; picked files leave it empty.
        public let dauer: TimeInterval?
        /// Amplitudes (0…1) of a voice note, sent with the event so other clients draw the wave. Survives a retry.
        public internal(set) var welle: [Float]? = nil
        public internal(set) var gesendetAm: Date?
        /// A direct send whose answer was unclear (timeout, 5xx): the server may already hold the event. While this is
        /// set, "Erneut senden" repeats exactly this PUT and never uploads.
        public internal(set) var rohOffen: RohOffen?

        public var istFehler: Bool { zustand == .fehler }
        public var laeuft: Bool { zustand == .bereit || zustand == .laeuft || zustand == .eingereiht }
    }

    /// The open direct send: the stable transaction id and the exact event content.
    public struct RohOffen: Hashable, Sendable, Codable {
        public let transaktion: String
        public let inhalt: String
        public init(transaktion: String, inhalt: String) { self.transaktion = transaktion; self.inhalt = inhalt }
    }

    /// Records (or clears) the open direct send before it is made, so even a crash cannot turn the retry into an upload.
    public func rohOffenSetzen(_ id: UUID, _ offen: RohOffen?) {
        guard let index = eintraege.firstIndex(where: { $0.id == id }) else { return }
        eintraege[index].rohOffen = offen
        sichern()
    }

    /// What the copy step produced. The size is read inside the picker's security scope; a size that is only known
    /// after the copy is checked then (review 2, point 5).
    public enum Kopie: Hashable, Sendable {
        /// The copy, with its streamed SHA-256 when it was hashed (nil in an encrypted room: no reuse there).
        case ok(URL, hash: String?)
        /// A video over the service's video limit, but inside its document limit: copy and send as a document.
        case alsDatei(URL, grenze: MedienGrenze, hash: String?)
        /// Refused before anything was copied or uploaded: the file's real size and the limit that refused it.
        case zuGross(groesse: Int64, grenze: MedienGrenze)
        /// The destination volume has no room for the copy: the file's size and the bytes still free.
        case keinPlatz(groesse: Int64, frei: Int64)
        case nichtLesbar
    }

    /// Pling has no ceiling of its own: the homeserver's `m.upload.size` and the service's network limit decide.
    /// Without a readable server value the upload is tried and a 413 is reported as "too large for the server".

    /// An entry that never got a confirmation turns into a visible failure after this time; nothing disappears quietly.
    public static let bestaetigungsfrist: TimeInterval = 15

    /// Room the copy leaves free beyond the file itself, so a nearly full disk does not end in a half copy.
    nonisolated static let platzReserve: Int64 = 32 * 1024 * 1024

    public private(set) var eintraege: [Eintrag] = []

    /// Asked at the confirmation deadline whether the room's open timeline shows an echo. True removes the entry; nil
    /// (chat not open) keeps it waiting instead of claiming a failure next to a delivered message.
    @ObservationIgnored public var echoPruefung: ((Eintrag) -> Bool?)?

    @ObservationIgnored private let ordner: URL
    @ObservationIgnored private let ablage: URL
    /// The transaction ids that already belong to an entry. They stay after their entry left, so a delivered echo can
    /// never later be claimed by a neighbouring failure row. Survives a restart: a stored failure would otherwise be
    /// matched against an older delivered echo of the same art.
    @ObservationIgnored private let vergebenAblage: URL
    @ObservationIgnored private var vergeben: Set<String> = []
    @ObservationIgnored private let frist: TimeInterval
    @ObservationIgnored private var fristen: [UUID: Task<Void, Never>] = [:]

    public init(ordner: URL, frist: TimeInterval = Sendeausgang.bestaetigungsfrist) {
        self.ordner = ordner
        self.frist = frist
        ablage = ordner.appendingPathComponent("sendeabgang.json")
        vergebenAblage = ordner.appendingPathComponent("vergeben.json")
        lade()
        Self.raeumeVerwaiste(in: ordner, behalten: Set(eintraege.map(\.id.uuidString)))
    }

    // MARK: - Queue

    /// Registers an attachment before anything is copied: the row is in the chat from this moment. The size is not
    /// read here — outside the picker's scope it is not reliable (review 2, point 5).
    @discardableResult
    public func anlegen(url: URL, roomID: String, art: AnhangArt, dauer: TimeInterval? = nil,
                        welle: [Float]? = nil, caption: String? = nil, jetzt: Date = Date()) -> Eintrag {
        var eintrag = Eintrag(id: UUID(), roomID: roomID, art: art, dateiName: url.lastPathComponent,
                              caption: caption, gestartet: jetzt, zustand: .bereit, meldung: nil,
                              transactionID: nil, dauer: dauer, gesendetAm: nil)
        eintrag.welle = welle
        eintraege.append(eintrag)
        sichern()
        return eintrag
    }

    public func offene(_ roomID: String) -> [Eintrag] { eintraege.filter { $0.roomID == roomID } }

    /// What the chat draws besides the timeline: one attachment is one bubble from its first moment on. Before its
    /// echo exists the outbox row shows the upload; as soon as the SDK echo stands in the timeline it carries the
    /// progress and the retry itself, so the row stays hidden instead of standing a second time beside it. A running
    /// upload (`.bereit`/`.laeuft`) keeps its row: it has no echo yet, and the echo of a neighbouring send must never
    /// make it invisible. A failure hides only behind the echo of its own send (see `echo(fuer:in:)`).
    public func sichtbare(_ roomID: String, rows: [TimelineRow]) -> [Eintrag] {
        offene(roomID).filter { eintrag in
            guard eintrag.zustand == .eingereiht || eintrag.zustand == .fehler else { return true }
            // The echo carries progress, failure and „Erneut senden“ itself; a second row beside it would be a second
            // bubble. Only an echo that provably belongs to another send is kept out by `echo(fuer:in:)`.
            return echo(fuer: eintrag, in: rows) == nil
        }
    }

    public func eintrag(_ id: UUID) -> Eintrag? { eintraege.first { $0.id == id } }

    public func datei(_ id: UUID) -> URL? {
        guard let eintrag = eintrag(id) else { return nil }
        return Self.datei(fuer: eintrag, in: ordner)
    }

    /// The copy in our own folder. Reading the size and copying both happen inside the picker's security scope and off
    /// the main actor; a large video must neither stall the UI nor slip past a limit.
    public func kopiere(_ id: UUID, von url: URL, server: Int64?, dienst: DienstMediengrenze?,
                        hashen: Bool = false) async -> Kopie {
        await kopiere(id, von: url, klasse: nil, server: server, dienst: dienst, hashen: hashen)
    }

    /// The copy with the limits decided first: the homeserver's own ceiling and the bridge's network. The size is read
    /// inside the picker's scope; only a file every known limit accepts is copied, so nothing is uploaded that the
    /// server or the service would refuse after minutes of transfer.
    public func kopiere(_ id: UUID, von url: URL, klasse: Anhangklasse?, server: Int64?,
                        dienst: DienstMediengrenze?, hashen: Bool = false) async -> Kopie {
        guard let eintrag = eintrag(id) else { return .nichtLesbar }
        let ziel = Self.datei(fuer: eintrag, in: ordner)
        do {
            try FileManager.default.createDirectory(at: ziel.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .nichtLesbar
        }
        let art = klasse ?? Self.klasse(fuer: eintrag.art)
        return await Self.kopie(von: url, nach: ziel, server: server, dienst: dienst, klasse: art, hashen: hashen)
    }

    /// The class of an outbox art, for the limit decision.
    nonisolated static func klasse(fuer art: AnhangArt) -> Anhangklasse {
        switch art {
        case .bild: .bild
        case .video: .video
        case .sprache: .sprache
        case .datei: .datei
        }
    }

    /// A video that goes as a document after the decision; the event type follows the new art.
    public func artSetzen(_ id: UUID, _ art: AnhangArt) {
        guard let index = eintraege.firstIndex(where: { $0.id == id }), eintraege[index].art != art else { return }
        eintraege[index].art = art
        sichern()
    }

    public func transaktion(_ id: UUID, _ transactionID: String?) {
        guard let index = eintraege.firstIndex(where: { $0.id == id }) else { return }
        if let alt = eintraege[index].transactionID { vergeben.insert(alt) }
        eintraege[index].transactionID = transactionID
        if let transactionID { vergeben.insert(transactionID) }
        sichern()
    }

    public func zustand(_ id: UUID, _ zustand: Eintrag.Zustand, meldung: String? = nil,
                        art: Sendefehlerart? = nil, jetzt: Date = Date()) {
        guard let index = eintraege.firstIndex(where: { $0.id == id }) else { return }
        eintraege[index].zustand = zustand
        eintraege[index].meldung = meldung
        eintraege[index].fehlerart = zustand == .fehler ? art : nil
        eintraege[index].gesendetAm = zustand == .eingereiht ? jetzt : nil
        sichern()
        if zustand == .eingereiht { planeFrist(id) } else { fristen[id]?.cancel(); fristen[id] = nil }
    }

    /// Removes the entry and its copy.
    public func entfernen(_ id: UUID) {
        fristen[id]?.cancel()
        fristen[id] = nil
        guard let index = eintraege.firstIndex(where: { $0.id == id }) else { return }
        let ordnerDesEintrags = eintraege[index].id.uuidString
        eintraege.remove(at: index)
        try? FileManager.default.removeItem(at: self.ordner.appendingPathComponent(ordnerDesEintrags, isDirectory: true))
        sichern()
    }

    /// Binds the transaction id late and drops an entry as soon as its echo stands in the timeline — also a failure
    /// entry, because a delivered message must never keep a “not sent” row beside it. Only an entry that was already
    /// handed to the send queue is matched (a running upload has no echo yet). A renamed echo still counts, because the
    /// bridge may store another name.
    public func abgleichen(_ rows: [TimelineRow], roomID: String) {
        for eintrag in offene(roomID) where eintrag.zustand == .eingereiht || eintrag.zustand == .fehler {
            // The echo often appears a moment after `join()`: adopt its id here, once, so a long upload or a failed
            // echo stays one bubble instead of showing a second row beside its own echo. The shared rule refuses an
            // echo that already belongs to another entry.
            if eintrag.transactionID == nil, let echo = echo(fuer: eintrag, in: rows),
               let id = echo.transactionID {
                transaktion(eintrag.id, id)
            }
            guard let aktuell = self.eintrag(eintrag.id), let echo = echo(fuer: aktuell, in: rows) else { continue }
            // Only a delivered echo removes the row. A running upload (`sending`) or a refusal (`failed`) keeps it —
            // the failure carries its reason and retry instead of disappearing with the echo.
            guard echo.sendState == .sent else { continue }
            entfernen(eintrag.id)
        }
    }

    /// The one rule for “echo and outbox”, shared by `sichtbare`, `abgleichen` and the deadline check: the echo of an
    /// entry is an own row of the same art, either with this entry's transaction id or newer than the entry. An echo
    /// whose transaction id another send already carries belongs to that send and never to this entry — two sends at
    /// once can otherwise take each other's row.
    func echo(fuer eintrag: Eintrag, in rows: [TimelineRow]) -> ChatMessage? {
        var fremd = vergeben
        for anderer in eintraege where anderer.id != eintrag.id {
            if let id = anderer.transactionID { fremd.insert(id) }
        }
        if let eigene = eintrag.transactionID { fremd.remove(eigene) }
        for row in rows.reversed() {
            guard case .message(let message) = row, message.isOwn,
                  eintrag.art.passt(zu: message.kind) else { continue }
            if let eigene = eintrag.transactionID, let echo = message.transactionID {
                if eigene == echo { return message }
                continue // another send with its own transaction: not this entry
            }
            // The time fallback may only choose an echo that no other send owns, or a failed row could be hidden
            // behind the delivered echo of a neighbouring send.
            if let echo = message.transactionID, fremd.contains(echo) { continue }
            if message.timestamp >= eintrag.gestartet.addingTimeInterval(-1) { return message }
        }
        return nil
    }

    public func istZugestellt(_ id: UUID, rows: [TimelineRow]) -> Bool {
        guard let eintrag = eintrag(id) else { return false }
        return echo(fuer: eintrag, in: rows) != nil
    }

    /// Everything still waiting goes away with the account.
    public func raeumen() {
        for frist in fristen.values { frist.cancel() }
        fristen = [:]
        eintraege = []
        try? FileManager.default.removeItem(at: ordner)
    }

    /// The event names the file as it was uploaded; the SDK may drop a path, so only the last component counts.
    static func gleicherName(_ kind: MessageKind, _ name: String) -> Bool {
        let eventName: String? = switch kind {
        case .image(let n), .video(let n), .audio(let n), .file(let n): n
        default: nil
        }
        guard let eventName else { return true } // a kind without a name cannot be told apart by name
        return eventName == name || eventName.isEmpty
    }

    // MARK: - Copy

    /// Reads the size and copies inside the picker's security scope, off the main actor. Server and service limits are
    /// decided on the real size before a single byte is copied; the free space is checked before a large copy so a
    /// nearly full disk does not end in a half file. The copy itself is a block clone where the filesystem allows it.
    nonisolated static func kopie(von url: URL, nach ziel: URL, grenze: Int64) async -> Kopie {
        await kopie(von: url, nach: ziel, server: grenze, dienst: nil, klasse: .datei, hashen: false)
    }

    nonisolated static func kopie(von url: URL, nach ziel: URL, server: Int64?,
                                  dienst: DienstMediengrenze?, klasse: Anhangklasse,
                                  hashen: Bool) async -> Kopie {
        await Task.detached(priority: .utility) {
            let zugriff = url.startAccessingSecurityScopedResource()
            defer { if zugriff { url.stopAccessingSecurityScopedResource() } }
            let vorher = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            if let vorher {
                switch MedienGrenzen.entscheide(groesse: vorher, klasse: klasse, server: server, dienst: dienst) {
                case .zuGross(let grenze):
                    return Kopie.zuGross(groesse: vorher, grenze: grenze)
                case .alsDatei(let grenze):
                    switch DateiKopie.kopiere(von: url, nach: ziel) {
                    case .ok: return .alsDatei(ziel, grenze: grenze, hash: hashen ? MedienHash.sha256(ziel) : nil)
                    case .keinPlatz(let groesse, let frei): return .keinPlatz(groesse: groesse, frei: frei)
                    case .fehler: return .nichtLesbar
                    }
                case .erlaubt:
                    break
                }
            }
            switch DateiKopie.kopiere(von: url, nach: ziel) {
            case .ok: break
            case .keinPlatz(let groesse, let frei): return .keinPlatz(groesse: groesse, frei: frei)
            case .fehler: return .nichtLesbar
            }
            // Without a declared size the copy is measured once; nothing above a limit reaches an upload.
            if vorher == nil,
               let nachher = (try? ziel.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) {
                switch MedienGrenzen.entscheide(groesse: nachher, klasse: klasse, server: server, dienst: dienst) {
                case .zuGross(let grenze):
                    try? FileManager.default.removeItem(at: ziel)
                    return .zuGross(groesse: nachher, grenze: grenze)
                case .alsDatei(let grenze):
                    return .alsDatei(ziel, grenze: grenze, hash: hashen ? MedienHash.sha256(ziel) : nil)
                case .erlaubt:
                    break
                }
            }
            return .ok(ziel, hash: hashen ? MedienHash.sha256(ziel) : nil)
        }.value
    }

    nonisolated static func datei(fuer eintrag: Eintrag, in ordner: URL) -> URL {
        ordner.appendingPathComponent(eintrag.id.uuidString, isDirectory: true)
            .appendingPathComponent(eintrag.dateiName.isEmpty ? "anhang" : eintrag.dateiName)
    }

    /// Folders no entry refers to are leftovers of a crash or an old version; they are removed at start.
    nonisolated static func raeumeVerwaiste(in ordner: URL, behalten: Set<String>) {
        guard let inhalt = try? FileManager.default.contentsOfDirectory(at: ordner, includingPropertiesForKeys: [.isDirectoryKey])
        else { return }
        for eintrag in inhalt where eintrag.lastPathComponent != "sendeabgang.json"
            && eintrag.lastPathComponent != "vergeben.json" {
            guard !behalten.contains(eintrag.lastPathComponent) else { continue }
            try? FileManager.default.removeItem(at: eintrag)
        }
    }

    // MARK: - Persistence

    private func lade() {
        if let daten = try? Data(contentsOf: vergebenAblage),
           let gespeichert = try? JSONDecoder().decode([String].self, from: daten) {
            vergeben = Set(gespeichert)
        }
        guard let daten = try? Data(contentsOf: ablage),
              let gespeichert = try? JSONDecoder().decode([Eintrag].self, from: daten) else { return }
        // Nothing may disappear quietly: an upload that was running when the app ended becomes a visible failure the
        // user can send again or discard.
        eintraege = gespeichert.map { eintrag in
            var eintrag = eintrag
            if eintrag.zustand != .fehler {
                eintrag.zustand = .fehler
                eintrag.meldung = "Beim Schließen der App unterbrochen – nicht gesendet."
            }
            eintrag.gesendetAm = nil
            return eintrag
        }
        // A stored entry's id was bound before the restart; it must stay unavailable to every other row.
        for eintrag in eintraege {
            if let id = eintrag.transactionID { vergeben.insert(id) }
        }
    }

    private func sichern() {
        do {
            try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
            let daten = try JSONEncoder().encode(eintraege)
            try daten.write(to: ablage, options: .atomic)
            // The bound ids outlive their entries (they may grow for a very long session; only ids of this device's
            // uploads are kept, a few dozen bytes each).
            let ids = try JSONEncoder().encode(Array(vergeben))
            try ids.write(to: vergebenAblage, options: .atomic)
        } catch {
            return
        }
    }

    /// A queued entry turns into a visible failure only when the open timeline really shows no echo. Three answers:
    /// the echo is there → drop the entry; the chat is open and has nothing → the send is unconfirmed; the chat is not
    /// open (`nil`) → nothing is known, so switching chats must never brand a running send as failed. In that case the
    /// deadline simply waits on.
    private func planeFrist(_ id: UUID) {
        fristen[id]?.cancel()
        fristen[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.frist ?? Self.bestaetigungsfrist))
            guard !Task.isCancelled else { return }
            self?.pruefeFrist(id)
        }
    }

    /// The deadline decision for one entry without waiting for the timer. The timer above calls it; tests call it
    /// directly, so they do not depend on the host's wall clock.
    func pruefeFrist(_ id: UUID) {
        fristen[id] = nil
        guard let eintrag = eintrag(id), eintrag.zustand == .eingereiht else { return }
        switch echoPruefung?(eintrag) {
        case .some(true):
            entfernen(id)
        case .some(false):
            zustand(id, .fehler,
                    meldung: "Das Senden wurde nicht bestätigt. Prüfe den Chat, bevor du es erneut sendest.")
        case .none:
            planeFrist(id)
        }
    }
}
