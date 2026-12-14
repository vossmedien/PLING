import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Lab: the real `InboxModel` signs in to the invented homeserver (`Scripts/perf/fake_homeserver.py`) and opens a chat
/// through `selectRoom`, the way the app does. Numbers and invented ids only.
///
/// `Scripts/quittung-sofortweg-labor.sh` starts the server and runs this suite in its own process (one login each).
///
/// Review 7b72fb72: opening a chat whose count said 0 sent its receipt at once from the inbox, without the
/// visibility rule of `ConversationModel` and without asking whether anybody looks at it. With a count that lags
/// behind a message that just arrived, that confirmed what nobody saw.
@MainActor @Suite(.serialized) struct QuittungSofortwegLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    /// Room 3 of the lab server: a direct chat without unread messages (`unread` is 3 only for every seventh room).
    private static let index = 3
    private static let raum = "!raum3:fake.local"

    @Test(.enabled(if: QuittungSofortwegLabTests.server != nil), .timeLimit(.minutes(3)))
    func oeffnenOhneHinsehenBestaetigtNichtsUndDasSichtbareEndeSchon() async throws {
        let inbox = try await angemeldet()
        // A message from the other side arrives just before the chat opens.
        let zuvor = inbox.rooms.first { $0.id == Self.raum }?.timestamp
        try await neu(1)
        _ = try await warte { inbox.rooms.first { $0.id == Self.raum }?.timestamp != zuvor ? true : nil }
        let zaehler = inbox.rooms.first { $0.id == Self.raum }.map(ReadMarker.unreadAtOpen) ?? -1
        print("labor.sofortweg ungelesen_beim_oeffnen=\(zaehler)")
        // The defect needs a count that lags behind the message that just arrived. Caught up already, the instant
        // path would not have fired on the old code either, and an empty list proved nothing.
        try #require(zaehler == 0, "Vorbedingung nicht erreicht: Ungelesen-Zahl beim Öffnen \(zaehler) statt 0")
        _ = try await quittungen()
        // Nobody looks: the app is in the background, or another chat is on screen. The open path reports when it
        // has taken its receipt decision (a lab hook at the end of that decision, not the visibility question, which
        // other inbox paths ask too).
        inbox.isRoomVisible = { _ in false }
        let (entschieden, melden) = AsyncStream.makeStream(of: String.self)
        inbox.labOeffnungEntschieden = { melden.yield($0) }
        let raum = Self.raum
        inbox.selectRoom(id: raum)
        try #require(await Warten.ereignis(in: entschieden, wo: { $0 == raum }) != nil,
                     "Der Öffnungsweg kam nicht bis zur Entscheidung über die Lesebestätigung")
        let modell = try #require(inbox.conversation)
        // Decided is not yet arrived: a receipt the inbox sent on its own (the old defect) may still be on its way to
        // the lab server. Nothing to wait for in a negative check, so a short quiet window.
        try await Task.sleep(for: .seconds(1)) // warte-ok: Ruhefenster einer Negativprüfung
        let ungesehen = try await quittungen()
        #expect(ungesehen.isEmpty, "Lesebestätigung ohne Hinsehen: \(ungesehen.map(\.ereignis))")
        // Positive control: the reader looks and the end is in view, the visibility rule confirms the newest message.
        inbox.isRoomVisible = { _ in true }
        modell.amEndeSichtbar = true
        await modell.markRead()
        let ende = try #require(modell.rows.reversed().lazy.compactMap { row -> String? in
            if case .message(let message) = row { message.eventID } else { nil }
        }.first)
        let gesehen = try await warte { () async throws -> [Quittung]? in
            let liste = try await quittungen()
            return liste.isEmpty ? nil : liste
        }
        #expect(gesehen.contains { $0.ereignis == ende }, "Bestätigt: \(gesehen.map(\.ereignis)), neueste \(ende)")
        inbox.selectRoom(id: nil)
    }

    // MARK: - Lab plumbing

    private struct Quittung: Decodable {
        let room: Int
        let event: String?
        var ereignis: String { event ?? "-" }
    }

    private func angemeldet() async throws -> InboxModel {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sofortweg-\(UUID().uuidString)")
        let defaults = Testsuite.defaults("sofortweg")
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: ordner, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}),
                               repairTokens: MemoryRepairTokenStore())
        await inbox.login(homeserver: base.absoluteString, username: "ich", password: "erfunden")
        _ = try await warte { inbox.rooms.contains { $0.id == Self.raum } ? true : nil }
        return inbox
    }

    private func neu(_ anzahl: Int) async throws {
        _ = try await abrufen("/_perf/neu?raum=\(Self.index)&anzahl=\(anzahl)&jetzt")
    }

    /// Receipts the app sent for the lab room since the last call (the server hands each out once).
    private func quittungen() async throws -> [Quittung] {
        struct Antwort: Decodable { let receipts: [Quittung] }
        let daten = try await abrufen("/_perf/receipts")
        return try JSONDecoder().decode(Antwort.self, from: daten).receipts.filter { $0.room == Self.index }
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
