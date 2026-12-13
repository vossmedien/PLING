import Foundation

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
            stand[id] = Eintrag(wert: wert, eingaben: eingaben, nummer: auftrag.nummer)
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
