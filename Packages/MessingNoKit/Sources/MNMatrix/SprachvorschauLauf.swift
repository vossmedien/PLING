import Foundation
import MNSummary

/// One voice message on its way through the local preview: the event it belongs to, the decrypted file and its length.
/// The caller owns the file and removes it after reading.
public struct SprachvorschauQuelle: Sendable {
    public var eventID: String
    public var datei: URL
    public var sekunden: TimeInterval?

    public init(eventID: String, datei: URL, sekunden: TimeInterval? = nil) {
        self.eventID = eventID
        self.datei = datei
        self.sekunden = sekunden
    }
}

/// The one queue for voice previews, shared by Mac and iPhone.
///
/// It works one visible room at a time on a low-priority task, so a voice message never competes with scrolling,
/// sending or the sync. An excluded chat („Vom Assistenten ausnehmen“, N16), an unreadable exclusion state, a
/// missing key or a failed transcription leaves the row at the microphone fallback; nothing is invented and no
/// text leaves the device.
@MainActor
public final class SprachvorschauLauf {
    /// Reads the newest voice message of a room: its event, a decrypted file in this app's temporary folder and its
    /// length. Returns nil when the room moved on or the message is not a voice message any more.
    public typealias Hole = @MainActor (String) async -> SprachvorschauQuelle?
    /// Strictly local speech recognition. Nil means it failed; the row keeps its fallback and the room is retried.
    public typealias Transkribiere = @Sendable (URL) async -> String?
    /// True when the user took the chat out of the assistant, nil while that is not readable.
    public typealias Ausgenommen = @Sendable (String) async -> Bool?
    /// Test seam for a slow `alle()`; production uses the encrypted store.
    public typealias LadeQuelle = @Sendable () async -> [SprachvorschauEintrag]

    /// Called after a new line or a cleared state, on the main actor. The inbox redraws only the changed rows.
    public var onChange: (@MainActor () -> Void)?
    /// Test seam: one signal when a store operation is queued (removal or save), so ordering checks need no sleep.
    @ObservationIgnored public var onAblageAuftrag: (@MainActor () -> Void)?

    /// What this device knows about N16 for one chat. `nil` in the dictionary means "not checked yet".
    private enum Ausnahmestand { case inklusive, ausgenommen, unbekannt }

    /// One N16 read. Its ID survives a switch change, so a late answer never touches a newer read for the same room.
    private struct PruefungsAuftrag {
        let id: Int
        let roomID: String
        let gen: Int
        let ausGen: Int
    }

    private let ablage: SprachvorschauAblage
    private let hole: Hole
    private let transkribiere: Transkribiere
    private let ausgenommen: Ausgenommen
    private let ladeQuelle: LadeQuelle?
    /// One entry per room: the newest voice message whose line this device knows.
    private var eintraege: [String: SprachvorschauEintrag] = [:]
    /// The message time already handled, so a refresh does not fetch or transcribe the same event again.
    private var versuche: [String: Date] = [:]
    /// A transient failure is repeated after this pause, not on every refresh.
    private var naechsterVersuch: [String: Date] = [:]
    private var wartend: [String] = []
    private var bekannt: Set<String> = []
    private var aktuelleRaeume: [String: RoomSummary] = [:]
    /// The list order the inbox last offered: newest first. `Array(aktuelleRaeume.values)` would lose it.
    private var aktuelleReihenfolge: [RoomSummary] = []
    private var ausnahmen: [String: Ausnahmestand] = [:]
    /// One serial queue for every N16 read. `laufendePruefung` maps a room to its current read ID.
    private var pruefungsWarteschlange: [PruefungsAuftrag] = []
    private var laufendePruefung: [String: Int] = [:]
    private var pruefungsWartende: [Int: [CheckedContinuation<Ausnahmestand, Never>]] = [:]
    private var naechstePruefungsID = 0
    private var letztePruefung: [String: Date] = [:]
    private var pruefungsLauf: Task<Void, Never>?
    /// All store mutations run in this order. A removal scheduled before a save cannot delete the save afterwards.
    private var ablageKette: Task<Void, Never> = Task {}
    private var lauf: Task<Void, Never>?
    private var ladeTask: Task<Void, Never>?
    private var generation = 0
    /// Separate from `generation`: a switch change invalidates in-flight N16 reads without stopping the work queue.
    private var ausnahmeGeneration = 0
    private var geladen = false
    /// How long a failed fetch or transcription waits before the room is offered again.
    private let wiederholung: TimeInterval
    /// How often the exclusion state is read again for a chat. The signed document is small, but a refresh must not
    /// start hundreds of reads.
    private let pruefungsAbstand: TimeInterval
    /// The clock for both pauses above; a test sets it instead of sleeping through them.
    private let jetzt: @Sendable () -> Date

    public init(ablage: SprachvorschauAblage = SprachvorschauAblage(),
                hole: @escaping Hole,
                transkribiere: @escaping Transkribiere,
                ausgenommen: @escaping Ausgenommen,
                wiederholung: TimeInterval = 120,
                pruefungsAbstand: TimeInterval = 1.5,
                ladeQuelle: LadeQuelle? = nil,
                jetzt: @escaping @Sendable () -> Date = { Date() }) {
        self.ablage = ablage
        self.hole = hole
        self.transkribiere = transkribiere
        self.ausgenommen = ausgenommen
        self.wiederholung = wiederholung
        self.pruefungsAbstand = pruefungsAbstand
        self.ladeQuelle = ladeQuelle
        self.jetzt = jetzt
    }

    /// Loads the stored lines once. A sign-out during the read discards the result instead of writing old entries back.
    public func lade() async {
        guard !geladen else { return }
        geladen = true
        let gen = generation
        let alle: [SprachvorschauEintrag]
        if let ladeQuelle {
            alle = await ladeQuelle()
        } else {
            alle = await ablage.alle()
        }
        guard generation == gen, !Task.isCancelled else { return }
        for eintrag in alle where eintraege[eintrag.roomID] == nil {
            eintraege[eintrag.roomID] = eintrag
        }
        onChange?()
    }

    /// Starts the one load after launch or a new sign-in. Idempotent; `zuruecksetzen` makes it load again.
    public func ladeFallsNoetig() {
        guard !geladen, ladeTask == nil else { return }
        ladeTask = Task { [weak self] in
            await self?.lade()
            self?.ladeTask = nil
        }
    }

    /// Offers the visible rooms. A room whose newest message is not a voice message, whose key is missing, whose
    /// event was already handled or whose chat is excluded is left alone. One queue, one room at a time.
    public func anbieten(_ rooms: [RoomSummary]) {
        aktuelleReihenfolge = rooms
        aktuelleRaeume = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        let now = jetzt()
        for room in rooms where room.isVoiceLast && room.keyFailure == nil && !room.isInvite
            && !room.isStatusFeed && !room.isArchived {
            guard let ts = room.timestamp else { continue }
            _ = pruefeAusnahme(room.id)
            // An unknown or excluded state never produces a line; the check above removes a stored one.
            guard ausnahmen[room.id] == .inklusive else { continue }
            if versuche[room.id] == ts { continue }
            if let spaeter = naechsterVersuch[room.id], spaeter > now { continue }
            if wartend.contains(room.id) || bekannt.contains(room.id) { continue }
            if let eintrag = eintraege[room.id], eintrag.messageDate == ts { continue }
            wartend.append(room.id)
        }
        starte()
    }

    /// Writes the stored line into the row. Only the exact message the line was read from gets it, and only while
    /// the chat is not excluded. Everything else clears the two row fields, so a stale line cannot survive.
    public func wendeAn(_ rooms: inout [RoomSummary]) {
        for index in rooms.indices {
            var room = rooms[index]
            guard room.isVoiceLast, room.keyFailure == nil, ausnahmen[room.id] == .inklusive else {
                if eintraege[room.id] != nil, ausnahmen[room.id] != nil { entferne(roomID: room.id) }
                room.sprachvorschau = nil
                room.sprachvorschauEventID = nil
                rooms[index] = room
                continue
            }
            if let ts = room.timestamp, let eintrag = eintraege[room.id],
               eintrag.messageDate == ts, !eintrag.text.isEmpty {
                room.sprachvorschau = eintrag.text
                room.sprachvorschauEventID = eintrag.eventID
            } else {
                room.sprachvorschau = nil
                room.sprachvorschauEventID = nil
            }
            rooms[index] = room
        }
    }

    /// The stored line for a chat, for tests and the lab.
    public func text(fuer roomID: String) -> String? { eintraege[roomID]?.text }

    /// Whether the N16 read has answered "not excluded" for this chat, so `wendeAn` may show its line.
    public func anzeigeBereit(roomID: String) -> Bool { ausnahmen[roomID] == .inklusive }

    /// The N16 switch changed. Every known exclusion state is dropped at once, so a line that is no longer allowed
    /// disappears with the next redraw instead of waiting for a room-list refresh. The reads run again immediately.
    public func ausnahmeGeaendert() {
        ausnahmeGeneration += 1
        invaliderePruefungen()
        ausnahmen = [:]
        letztePruefung = [:]
        onChange?()
        anbieten(aktuelleReihenfolge)
    }

    /// Stops the queue and forgets every line. The encrypted file and key are removed by `SignOutCleanup`; this
    /// method leaves nothing in memory that a later redraw could show.
    public func abbrechen() {
        generation += 1
        ausnahmeGeneration += 1
        lauf?.cancel()
        lauf = nil
        ladeTask?.cancel()
        ladeTask = nil
        // The one read task may still be inside its closure. It is cancelled and must not start a second read.
        pruefungsLauf?.cancel()
        invaliderePruefungen()
        wartend = []
        bekannt = []
        eintraege = [:]
        versuche = [:]
        naechsterVersuch = [:]
        aktuelleRaeume = [:]
        aktuelleReihenfolge = []
        ausnahmen = [:]
        letztePruefung = [:]
        geladen = false
    }

    /// Sign-out in tests and the lab: also removes file and key. The queue itself stays configured; the next
    /// sign-in calls `ladeFallsNoetig` and uses it again.
    public func zuruecksetzen() async {
        abbrechen()
        // Pending store work is ordered; let it finish before the account's file and key go.
        await ablageKette.value
        await ablage.reset()
        onChange?()
    }

    /// Reads N16 again, only through the one serial queue. The read ID is kept until its answer is applied, so a
    /// late answer can never remove or answer a newer read for the same room.
    @discardableResult
    private func pruefeAusnahme(_ roomID: String, erzwingen: Bool = false) -> Int? {
        if let id = laufendePruefung[roomID] { return id }
        if !erzwingen, let zuletzt = letztePruefung[roomID], jetzt().timeIntervalSince(zuletzt) < pruefungsAbstand {
            return nil
        }
        letztePruefung[roomID] = jetzt()
        naechstePruefungsID += 1
        let id = naechstePruefungsID
        laufendePruefung[roomID] = id
        pruefungsWarteschlange.append(PruefungsAuftrag(id: id, roomID: roomID,
                                                       gen: generation, ausGen: ausnahmeGeneration))
        startePruefungen()
        return id
    }

    /// One task for all N16 reads. A switch change does not start a second one; it lets the running read finish and
    /// then processes the new orders in the same serial loop.
    private func startePruefungen() {
        guard pruefungsLauf == nil, !pruefungsWarteschlange.isEmpty else { return }
        pruefungsLauf = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.arbeitePruefungen()
            self.pruefungsLauf = nil
            if !self.pruefungsWarteschlange.isEmpty { self.startePruefungen() }
        }
    }

    private func arbeitePruefungen() async {
        while !pruefungsWarteschlange.isEmpty {
            if Task.isCancelled { return }
            let auftrag = pruefungsWarteschlange.removeFirst()
            // An order invalidated before it started belongs to no waiter any more.
            guard laufendePruefung[auftrag.roomID] == auftrag.id else { continue }
            let wert = await ausgenommen(auftrag.roomID)
            if Task.isCancelled { return }
            // Sign-out or a switch change during the read: the order is stale. Its own waiters were answered when
            // it was invalidated; a newer read for the same room must stay untouched.
            guard generation == auftrag.gen, ausnahmeGeneration == auftrag.ausGen,
                  laufendePruefung[auftrag.roomID] == auftrag.id else { continue }
            let stand: Ausnahmestand = wert == false ? .inklusive : (wert == true ? .ausgenommen : .unbekannt)
            let vorher = ausnahmen[auftrag.roomID]
            laufendePruefung[auftrag.roomID] = nil
            ausnahmen[auftrag.roomID] = stand
            if stand != .inklusive { entferne(roomID: auftrag.roomID) }
            onChange?()
            beantworte(auftrag.id, stand)
            if stand == .inklusive, vorher != .inklusive {
                anbieten(aktuelleReihenfolge)
            }
        }
    }

    /// Waits for the current serial N16 read for this chat. Used by the work queue, so no second read starts parallel.
    private func holeAusnahmestand(_ roomID: String) async -> Ausnahmestand {
        guard let id = pruefeAusnahme(roomID, erzwingen: true) else {
            return ausnahmen[roomID] ?? .unbekannt
        }
        return await withCheckedContinuation { continuation in
            pruefungsWartende[id, default: []].append(continuation)
        }
    }

    private func beantworte(_ id: Int, _ stand: Ausnahmestand) {
        for continuation in pruefungsWartende.removeValue(forKey: id) ?? [] {
            continuation.resume(returning: stand)
        }
    }

    /// Answers only the waiters of the reads that are being invalidated. Newer reads keep their own IDs and waiters.
    private func invaliderePruefungen() {
        let offen = laufendePruefung
        laufendePruefung = [:]
        pruefungsWarteschlange = []
        for (_, id) in offen {
            for continuation in pruefungsWartende.removeValue(forKey: id) ?? [] {
                continuation.resume(returning: .unbekannt)
            }
        }
    }

    private func starte() {
        guard lauf == nil, !wartend.isEmpty else { return }
        let gen = generation
        lauf = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.arbeite(gen: gen)
            guard self.generation == gen else { return }
            self.lauf = nil
            if !self.wartend.isEmpty { self.starte() }
        }
    }

    private func arbeite(gen: Int) async {
        while !wartend.isEmpty {
            if Task.isCancelled || generation != gen { return }
            let roomID = wartend.removeFirst()
            guard !bekannt.contains(roomID) else { continue }
            bekannt.insert(roomID)
            await verarbeite(roomID, gen: gen)
            bekannt.remove(roomID)
        }
    }

    private func verarbeite(_ roomID: String, gen: Int) async {
        guard let room = aktuelleRaeume[roomID], room.isVoiceLast, room.keyFailure == nil,
              let ts = room.timestamp else { return }
        guard generation == gen, !Task.isCancelled else { return }
        // The store's epoch is read before any network or model work. A sign-out after this line increments it, and
        // the atomic `speichere(epoche:)` rejects the late write instead of recreating file and key.
        let epoche = await ablage.aktuelleEpoche()
        guard generation == gen, !Task.isCancelled else { return }
        if versuche[roomID] == ts { return }
        let stand = await holeAusnahmestand(roomID)
        guard generation == gen, !Task.isCancelled else { return }
        guard stand == .inklusive else {
            entferne(roomID: roomID)
            naechsterVersuch[roomID] = jetzt().addingTimeInterval(wiederholung)
            return
        }
        if let eintrag = eintraege[roomID], eintrag.messageDate == ts { return }
        guard let quelle = await hole(roomID) else {
            naechsterVersuch[roomID] = jetzt().addingTimeInterval(wiederholung)
            return
        }
        defer { try? FileManager.default.removeItem(at: quelle.datei) }
        guard generation == gen, !Task.isCancelled else { return }
        if let vorhanden = await ablage.text(for: quelle.eventID) {
            // N16 may have excluded the chat while the source was loading.
            guard ausnahmen[roomID] == .inklusive else { return }
            versuche[roomID] = ts
            uebernehmen(roomID: roomID, quelle: quelle, text: vorhanden, ts: ts)
            return
        }
        guard let roh = await transkribiere(quelle.datei) else {
            // Temporary failure: no permanent marker, the room is offered again after the pause.
            naechsterVersuch[roomID] = jetzt().addingTimeInterval(wiederholung)
            return
        }
        guard generation == gen, !Task.isCancelled else { return }
        guard let kurz = Sprachvorschau.kurzfassung(roh) else {
            // An empty transcript is a definitive "no words": do not retry it forever, keep the fallback.
            versuche[roomID] = ts
            return
        }
        // N16 may have excluded the chat during transcription: never write its text to disk.
        guard ausnahmen[roomID] == .inklusive else { return }
        let eventID = quelle.eventID
        let gespeichert = await reiheWarten { [ablage] in
            await ablage.speichere(kurz, eventID: eventID, roomID: roomID, messageDate: ts, epoche: epoche)
        }
        guard generation == gen, !Task.isCancelled else { return }
        guard gespeichert else {
            // The account changed while the text was on its way; the store rejected the write.
            naechsterVersuch[roomID] = jetzt().addingTimeInterval(wiederholung)
            return
        }
        guard ausnahmen[roomID] == .inklusive else {
            // Excluded while the write was queued: remove the line that just landed in the store.
            reihe { [ablage] in await ablage.entferne(roomID: roomID) }
            return
        }
        versuche[roomID] = ts
        uebernehmen(roomID: roomID, quelle: quelle, text: kurz, ts: ts)
    }

    private func uebernehmen(roomID: String, quelle: SprachvorschauQuelle, text: String, ts: Date) {
        eintraege[roomID] = SprachvorschauEintrag(eventID: quelle.eventID, roomID: roomID, text: text, messageDate: ts)
        onChange?()
    }

    /// Removes one chat's line from memory and file. Called when N16 excludes it or the answer is not readable.
    private func entferne(roomID: String) {
        guard eintraege[roomID] != nil else { return }
        eintraege[roomID] = nil
        versuche[roomID] = nil
        naechsterVersuch[roomID] = nil
        reihe { [ablage] in await ablage.entferne(roomID: roomID) }
        onChange?()
    }

    /// Store mutations in one order. A save prepared after a removal waits for it instead of being deleted by it.
    private func reihe(_ work: @escaping @Sendable () async -> Void) {
        onAblageAuftrag?()
        let vorher = ablageKette
        ablageKette = Task { await vorher.value; await work() }
    }

    private func reiheWarten<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        onAblageAuftrag?()
        let vorher = ablageKette
        let aufgabe = Task { () -> T in
            await vorher.value
            return await work()
        }
        ablageKette = Task { _ = await aufgabe.value }
        return await aufgabe.value
    }
}
