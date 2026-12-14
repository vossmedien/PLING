import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// A chat opened at one message (notification, search hit) against the invented lab homeserver: the real SDK, the real
/// `ConversationModel`, invented rooms and messages only.
///
/// ```
/// python3 Scripts/perf/fake_homeserver.py --port 18463 --rooms 6 --long-room 600 &
/// MN_FAKE_HOMESERVER=http://127.0.0.1:18463 swift test --filter FokusOeffnenLabTests
/// ```
///
/// Room 0 („Lange Gruppe“) holds `$e0-0` … `$e0-599`. The tests prove which timeline `open()` builds, that it keeps
/// receiving, and that no read receipt leaves before the view landed at the message (review 3.11.2026).
@MainActor @Suite(.serialized) struct FokusOeffnenLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    private static let raum = "!raum0:fake.local"
    private static let ich = "@ich:fake.local"

    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func dieNeuesteNachrichtOeffnetLiveUndEmpfaengtWeiter() async throws {
        let (client, zimmer) = try await anmelden()
        // The newest message of the room, as a notification names it.
        let vorschau = try await oeffnen(zimmer, client, fokus: nil)
        let ziel = try #require(neuesteNachricht(vorschau))
        vorschau.abbrechen()
        let modell = try await oeffnen(zimmer, client, fokus: ziel)
        #expect(!modell.isFocused, "open() baute ein losgelöstes Fenster")
        let neueste = try #require(neuesteNachricht(modell))
        try await neu(1)
        _ = try await warte { neuesteNachricht(modell) != neueste ? true : nil }
        modell.abbrechen()
    }

    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func eineAeltereNachrichtBleibtImLiveVerlaufUndEmpfaengt() async throws {
        let (client, zimmer) = try await anmelden()
        // About 120 rows back: the first window misses it, one or two older pages of the live timeline hold it.
        let modell = try await oeffnen(zimmer, client, fokus: "$e0-480")
        #expect(!modell.isFocused, "Eine Nachricht in Reichweite öffnete das losgelöste Fenster")
        // `rows` is published bundled, a moment after `open()` found the message in the loaded rows.
        let geladen = (try? await warte { enthaelt(modell, "$e0-480") ? true : nil }) != nil
        #expect(geladen, "Die Zielnachricht fehlt im Live-Verlauf")
        let neueste = try #require(neuesteNachricht(modell))
        try await neu(1)
        _ = try await warte { neuesteNachricht(modell) != neueste ? true : nil }
        modell.abbrechen()
    }

    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func jenseitsZweierSeitenOeffnetDasFensterUndDerRueckwegIstLive() async throws {
        let (client, zimmer) = try await anmelden()
        let fenster = try await oeffnen(zimmer, client, fokus: "$e0-5")
        #expect(fenster.isFocused, "Eine sehr alte Nachricht öffnete kein Fenster um sie")
        _ = try await warte { enthaelt(fenster, "$e0-5") ? true : nil }
        #expect(!enthaelt(fenster, "$e0-590"), "Das Fenster enthielt das Ende des Raums")
        fenster.abbrechen()
        // „Zu den neuesten Nachrichten“ selects the room without a message: a new model on the live timeline.
        let live = try await oeffnen(zimmer, client, fokus: nil)
        #expect(!live.isFocused)
        let neueste = try #require(neuesteNachricht(live))
        try await neu(1)
        _ = try await warte { neuesteNachricht(live) != neueste ? true : nil }
        live.abbrechen()
    }

    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func vorDemSprungZurNachrichtGehtKeineLesebestaetigungRaus() async throws {
        let (client, zimmer) = try await anmelden()
        _ = try await quittungen()
        // The view stands at its end while older pages load (iPhone: bottom anchor) and the app is in front.
        let modell = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$e0-480", fromNotification: true)
        modell.isVisibleToUser = { true }
        modell.amEndeSichtbar = true
        await modell.open()
        await modell.markRead()
        // Both calls await the SDK request that would carry a receipt, but awaited is not yet recorded by the lab
        // server. Nothing to wait for in a negative check: a short quiet window, well before the landing deadline
        // (ten seconds) would send on its own.
        try await Task.sleep(for: .seconds(1)) // warte-ok: Ruhefenster einer Negativprüfung
        let vorher = try await quittungen().filter { $0.raum == 0 }
        #expect(vorher.isEmpty, "Lesebestätigung vor dem Sprung: \(vorher.map(\.ereignis))")
        // Landed at the message with the end still in view: now the visible end is read.
        await modell.fokusGelandet()
        let danach = try await warte { () async throws -> [Quittung]? in
            let liste = try await quittungen().filter { $0.raum == 0 }
            return liste.isEmpty ? nil : liste
        }
        let ende = try #require(neuesteNachricht(modell))
        #expect(danach.contains { $0.ereignis == ende }, "Bestätigt: \(danach.map(\.ereignis)), neueste \(ende)")
        modell.abbrechen()
    }

    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func imLosgeloestenFensterGehtAuchNachDemSprungKeineRaus() async throws {
        let (client, zimmer) = try await anmelden()
        _ = try await quittungen()
        let modell = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$e0-5", fromNotification: false)
        modell.isVisibleToUser = { true }
        modell.amEndeSichtbar = true
        await modell.open()
        #expect(modell.isFocused)
        await modell.fokusGelandet()
        await modell.markRead()
        // As above: a quiet window before the negative check.
        try await Task.sleep(for: .seconds(1)) // warte-ok: Ruhefenster einer Negativprüfung
        let liste = try await quittungen().filter { $0.raum == 0 }
        #expect(liste.isEmpty, "Lesebestätigung aus dem Fenster: \(liste.map(\.ereignis))")
        modell.abbrechen()
    }

    /// Review N1: the reader moves the chat while the detached window is still on its way (the lab server holds
    /// `/context` back). From then on the jump is given up for good: no window swaps in, the live timeline stays,
    /// the visible end is read as in any chat and new messages keep arriving.
    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func rollenVorDerLandungGibtDenSprungAufUndDerChatBleibtLive() async throws {
        let (client, zimmer) = try await anmelden()
        // An unread newest message: an earlier test of this suite may already have confirmed the last one, and the SDK
        // sends no second receipt for it.
        try await neu(1)
        _ = try await quittungen()
        _ = try await abrufen("/_perf/kontext-langsam?raum=0&sekunden=4")
        let modell = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$e0-5", fromNotification: true)
        modell.isVisibleToUser = { true }
        modell.amEndeSichtbar = true
        let oeffnen = Task { await modell.open() }
        _ = try await warte { modell.rows.isEmpty ? nil : true }
        #expect(modell.sprungAusstehend && !modell.isFocused, "Der Chat stand nicht wartend im Live-Verlauf")
        let vorher = try await quittungen().filter { $0.raum == 0 }
        #expect(vorher.isEmpty, "Lesebestätigung vor der Übernahme: \(vorher.map(\.ereignis))")
        await modell.leserUebernimmt()
        await oeffnen.value
        _ = try await abrufen("/_perf/kontext-langsam?raum=0&sekunden=0")
        #expect(modell.sprungAufgegeben)
        #expect(!modell.isFocused, "Nach der Übernahme kam doch das losgelöste Fenster")
        let ende = try #require(neuesteNachricht(modell))
        let danach = try await warte { () async throws -> [Quittung]? in
            let liste = try await quittungen().filter { $0.raum == 0 }
            return liste.isEmpty ? nil : liste
        }
        #expect(danach.contains { $0.ereignis == ende }, "Bestätigt: \(danach.map(\.ereignis)), neueste \(ende)")
        try await neu(1)
        _ = try await warte { neuesteNachricht(modell) != ende ? true : nil }
        modell.abbrechen()
    }

    /// Review 288f7426: a message the view never finds (here an unknown event, before the fix also the second picture
    /// of an album) kept the chat without any receipt until the reader scrolled. `landeFrist` after the timeline
    /// choice the jump is given up, and the visible end is read as in any chat; before that nothing leaves.
    @Test(.enabled(if: FokusOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func eineNieGefundeneNachrichtGibtDenSprungNachDerFristAuf() async throws {
        let (client, zimmer) = try await anmelden()
        try await neu(1)
        _ = try await quittungen()
        let modell = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$gibt-es-nicht", fromNotification: true)
        modell.isVisibleToUser = { true }
        modell.amEndeSichtbar = true
        modell.landeFrist = .seconds(4)
        let start = ContinuousClock.now
        await modell.open()
        let vorher = try await quittungen().filter { $0.raum == 0 }
        let frueh = ContinuousClock.now - start < .seconds(4)
        #expect(!modell.isFocused, "Ein unbekanntes Ereignis öffnete das losgelöste Fenster")
        if frueh {
            #expect(modell.sprungAusstehend, "Der Sprung war vor der Frist schon aufgegeben")
            #expect(vorher.isEmpty, "Lesebestätigung vor der Frist: \(vorher.map(\.ereignis))")
        }
        _ = try await warte { modell.rows.isEmpty ? nil : true }
        let ende = try #require(neuesteNachricht(modell))
        let danach = try await warte { () async throws -> [Quittung]? in
            let liste = vorher + (try await quittungen().filter { $0.raum == 0 })
            return liste.isEmpty ? nil : liste
        }
        #expect(modell.sprungAufgegeben && !modell.sprungAusstehend)
        #expect(danach.contains { $0.ereignis == ende }, "Bestätigt: \(danach.map(\.ereignis)), neueste \(ende)")
        modell.abbrechen()
    }

    // MARK: - Lab plumbing

    private struct Quittung: Decodable {
        let room: Int
        let event: String?
        var raum: Int { room }
        var ereignis: String { event ?? "-" }
    }

    /// One lab account for the whole suite: in this lab a second login on the same invented account received no
    /// live messages any more.
    private static var konto: (Client, SyncService)?

    private func anmelden() async throws -> (Client, Room) {
        let client: Client
        if let konto = Self.konto {
            client = konto.0
        } else {
            let base = try #require(Self.server)
            client = try await ClientBuilder().homeserverUrl(url: base.absoluteString)
                .slidingSyncVersionBuilder(versionBuilder: .native).build()
            try await client.login(username: "ich", password: "erfunden", initialDeviceName: "Labor", deviceId: nil)
            let sync = try await client.syncService().finish()
            await sync.start()
            Self.konto = (client, sync)
        }
        guard let room = await Warten.wert(takt: .milliseconds(100), { try? client.getRoom(roomId: Self.raum) }) else {
            throw LaborFehler("Raum 0 erreichte den Client nicht")
        }
        return (client, room)
    }

    private func oeffnen(_ zimmer: Room, _ client: Client, fokus: String?) async throws -> ConversationModel {
        let modell = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: fokus, fromNotification: fokus != nil)
        await modell.open()
        _ = try await warte { modell.rows.isEmpty ? nil : true }
        return modell
    }

    private func enthaelt(_ modell: ConversationModel, _ ereignis: String) -> Bool {
        modell.rows.contains { if case .message(let m) = $0 { m.eventID == ereignis } else { false } }
    }

    /// Event id of the newest message in the model's rows.
    private func neuesteNachricht(_ modell: ConversationModel) -> String? {
        for row in modell.rows.reversed() { if case .message(let m) = row, let id = m.eventID { return id } }
        return nil
    }

    private func neu(_ anzahl: Int) async throws {
        _ = try await abrufen("/_perf/neu?raum=0&anzahl=\(anzahl)")
    }

    /// Receipts the app sent since the last call (the server hands each out once).
    private func quittungen() async throws -> [Quittung] {
        struct Antwort: Decodable { let receipts: [Quittung] }
        return try JSONDecoder().decode(Antwort.self, from: try await abrufen("/_perf/receipts")).receipts
    }

    private func abrufen(_ pfad: String) async throws -> Data {
        let base = try #require(Self.server)
        let url = try #require(URL(string: base.absoluteString + pfad))
        return try await URLSession.shared.data(from: url).0
    }

    /// Waits for a lab state; each probe may ask the lab server, so it polls every 100 ms.
    private func warte<T>(_ pruefung: () async throws -> T?) async throws -> T {
        guard let wert = try await Warten.wert(takt: .milliseconds(100), pruefung) else {
            throw LaborFehler("Zustand trat bis zur Hängegrenze nicht ein")
        }
        return wert
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}
