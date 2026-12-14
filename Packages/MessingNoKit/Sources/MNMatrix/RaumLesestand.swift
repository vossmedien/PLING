import Foundation
import MatrixRustSDK

/// The last SDK read of every room in the list, so a room list diff re-reads only the rooms it names. Reading all
/// rooms on every diff cost about 490 million instructions per incoming message with 120 chats.
///
/// A room is read again when a diff named it, when its inputs (bridge type, bridge reference, looked-up message)
/// differ from the stored read, or when anything else asked for a full refresh. A pending mark is only dropped once
/// a read that started after it was stored, so a refresh superseded mid-read never leaves a stale row behind.
/// A superseded refresh still stores its reads (report 16.11.2026): under a steady stream of diffs a full read that
/// had to start over each time never finished, and the list kept Friday's rows. A read never replaces one that
/// started later, and the marks a newer diff set stay, so those rooms are read again.
/// A failed read (nil) holds its place with its number, so no older read fills it, and is read again; the first refresh 5 min after the last full read reads everything again, so a
/// room change the SDK reported without a diff naming the room is picked up by the next refresh after that interval.
nonisolated struct RaumLesestand<Wert> {
    struct Eingaben: Equatable, Sendable {
        var art: BridgeRoomType?
        var ref: BridgeRoomRef?
        var gefunden: LastMessage?
    }

    private struct Eintrag {
        /// nil: the read failed, the room is read again.
        var wert: Wert?
        /// Only used behind a local echo. A failed read is never a cache hit.
        var letzterErfolg: Wert?
        var eingaben: Eingaben
        /// The `Auftrag` it was read for: an older one never replaces it.
        var nummer: Int
    }

    /// What one refresh has to read, taken before its reads start.
    struct Auftrag {
        fileprivate var alle: Int
        fileprivate var marken: [String: Int]
        fileprivate var am: ContinuousClock.Instant
        fileprivate var nummer: Int
    }

    static var vollIntervall: Duration { .seconds(300) }

    private var stand: [String: Eintrag] = [:]
    private var offen: [String: Int] = [:]
    private var marke = 1
    private var alleAngefordert = 1
    private var alleGelesen = 0
    private var vollGelesenAm: ContinuousClock.Instant?
    private var auftraege = 0

    /// Everything is read again on the next refresh: the trigger was not a diff that names its rooms.
    mutating func alleNeu() {
        marke += 1
        alleAngefordert = marke
    }

    mutating func neu(_ ids: some Sequence<String>) {
        marke += 1
        for id in ids { offen[id] = marke }
    }

    mutating func auftrag(jetzt: ContinuousClock.Instant = .now) -> Auftrag {
        if let am = vollGelesenAm, jetzt - am >= Self.vollIntervall, alleAngefordert <= alleGelesen { alleNeu() }
        auftraege += 1
        return Auftrag(alle: alleAngefordert > alleGelesen ? alleAngefordert : 0, marken: offen, am: jetzt, nummer: auftraege)
    }

    /// Only for the fallback behind a pending local echo. A dirty room must still be read again.
    func vorher(_ id: String) -> Wert? { stand[id]?.letzterErfolg }

    /// Forget the prior row and reject any read that began before a redaction.
    mutating func verwerfe(_ id: String) {
        auftraege += 1
        stand[id] = Eintrag(wert: nil, letzterErfolg: nil, eingaben: Eingaben(), nummer: auftraege)
        neu([id])
    }

    /// The stored read, or nil when this room has to be read now.
    func gespeichert(_ id: String, eingaben: Eingaben, auftrag: Auftrag) -> Wert?? {
        guard auftrag.alle == 0, auftrag.marken[id] == nil, let eintrag = stand[id], let wert = eintrag.wert,
              eintrag.eingaben == eingaben
        else { return nil }
        return .some(wert)
    }

    /// Stores the reads of a refresh that was not superseded and forgets rooms that left the list.
    mutating func speichere(_ gelesen: [String: (Wert?, Eingaben)], behalte ids: Set<String>, auftrag: Auftrag) {
        for (id, (wert, eingaben)) in gelesen {
            if let neuer = stand[id], neuer.nummer > auftrag.nummer { continue }
            let letzterErfolg = wert ?? stand[id]?.letzterErfolg
            stand[id] = Eintrag(wert: wert, letzterErfolg: letzterErfolg, eingaben: eingaben, nummer: auftrag.nummer)
            if let gestellt = auftrag.marken[id], offen[id] == gestellt { offen[id] = nil }
        }
        if auftrag.alle > 0, auftrag.alle > alleGelesen {
            alleGelesen = auftrag.alle
            vollGelesenAm = auftrag.am
        }
        stand = stand.filter { ids.contains($0.key) }
        offen = offen.filter { ids.contains($0.key) }
    }

    mutating func leeren() { self = RaumLesestand() }
}

/// Tells whether a room got a new event since its last look. The room list hides what it cannot show, a message without
/// key for example, or one that late status events pushed out of its window. The unread count has to tell then.
nonisolated struct LastMessageMarker: Hashable, Sendable {
    var latest: Date?
    /// The message the room list names. When it moves, the room list has seen what the count says.
    var message: Date?
    var unread: Int
    /// A first look is worth it: the room list names no message, or the server knows more than the SDK saw.
    var wanted: Bool
    /// The readable message the room list names: a look that finds nothing newer at the server stops after one page.
    var gelistet: LastMessagePage.Vorgaenger?
    /// Only the start check wants this look: it waits behind every look the row needs.
    var nurAbgleich = false
    /// The last confirmed SDK row, never a pending local echo. Only kept for this room and session.
    var bestaetigt: LastMessage?
    var abgelehnt = false
    // A pending echo counts for deduplication but cannot establish order on the server.
    var abgleich: LastMessagePage.Vorgaenger? {
        guard let bestaetigt, bestaetigt.keyFailure == nil, bestaetigt.senderID != nil else { return nil }
        return .init(bestaetigt)
    }

    /// `startabgleich` makes the first look of a session due for every room: the room list's stored last message may be
    /// older than the server's (report 16.11.2026), and one page per room tells (`LastMessageLookUp.run`).
    init(_ latest: LatestFact, unread: Int, behind: Bool = false, startabgleich: Bool = false) {
        switch latest {
        case .nonMessage(let date): self.latest = date
        case .message(let message): self.message = message.date; bestaetigt = message
        case .none, .invite: break
        }
        self.unread = unread
        wanted = latest.needsLookUp || behind || startabgleich
        nurAbgleich = startabgleich && !latest.needsLookUp && !behind
        if !latest.needsLookUp, case .message(let message) = latest { gelistet = .init(message) }
    }
}

/// Keep the SDK row separate from the server result. The latter can prove that a slower clock came later.
nonisolated struct ListenVorschau {
    let gelistet: LatestFact
    let marker: LastMessageMarker

    init(_ event: LatestEventValue, vorher: LastMessage?, unread: Int, behind: Bool = false) {
        let abgelehnt: Bool
        if case .local(_, _, _, _, .cannotBeSent) = event {
            abgelehnt = true
            gelistet = vorher.map(LatestFact.message) ?? .none
        } else {
            abgelehnt = false
            gelistet = LatestFact(event)
        }
        var stand = LastMessageMarker(gelistet, unread: unread, behind: behind || abgelehnt, startabgleich: true)
        stand.abgelehnt = abgelehnt
        if case .local(_, _, _, _, .isSending) = event {
            // Show the pending echo, but only a confirmed row can prove the server has nothing newer.
            stand.bestaetigt = vorher
        }
        marker = stand
    }
}
