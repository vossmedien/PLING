import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Lab: the real `InboxModel` signs in to the invented homeserver (`Scripts/perf/fake_homeserver.py`). A second
/// client of the same account (another device, the original app) reads a chat: it sends the read receipt straight to
/// the server, this app does nothing. Numbers and invented ids only.
///
/// Issue #38 (reviews of #21 and #26): since #21 a room list refresh reads only the rooms a diff names; a room whose
/// count fell without such a diff would keep its old count until the full read 5 min later. The lab settled it: the
/// SDK names the room in a list diff once the account's own receipt arrives, and the row is read within the bound.
/// This suite checks both, so a change of the SDK or of `RaumLesestand` that loses the diff fails here.
///
/// The second test sends the receipt alone, without the room and its count (`/_perf/fremdgeraet`): the SDK names the
/// room in a list diff as well, so the message count a muted or mentions-only row shows follows within the bound.
/// Ceiling: a bridged chat without double puppeting sends no receipt of the account at all when it is read in the
/// original app; nothing reaches the SDK then, and no client rule can follow it.
///
/// Each run needs a fresh lab server (room 0 stays read after a run). Run with `MN_FAKE_HOMESERVER` set, e.g.
/// `python3 Scripts/perf/fake_homeserver.py --port 18465 --rooms 8 --long-rooms 0 --latency-ms 0 &`
/// `MN_FAKE_HOMESERVER=http://127.0.0.1:18465 swift test --filter FremdgelesenLabTests`
@MainActor @Suite(.serialized) struct FremdgelesenLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    /// Room 0 of the lab server starts with three unread messages (`unread` is 3 for every seventh room).
    private static let raum = "!raum0:fake.local"
    /// The newest message of room 0 with `--long-rooms 0` (40 invented messages, ids `$e0-0` … `$e0-39`).
    private static let neueste = "$e0-39"
    /// The acceptance bound of #38: the row shows the read within 5 s.
    private static let frist: Duration = .seconds(5)

    @Test(.enabled(if: FremdgelesenLabTests.server != nil), .timeLimit(.minutes(3)))
    func lesenAufAnderemGeraetSenktDenZaehlerSofort() async throws {
        let inbox = try await angemeldet()
        _ = try await warte { (inbox.rooms.first { $0.id == Self.raum }?.unread ?? 0) > 0 ? true : nil }
        // The whole list has arrived: the diffs of its pages would otherwise name the room as well and hide whether
        // the receipt itself brought one.
        _ = try await warte { inbox.ersteRaumlisteDa ? true : nil }
        let (diffs, melden) = AsyncStream.makeStream(of: [String].self)
        inbox.labDiffRaeume = { melden.yield($0) }
        let vorher = inbox.rooms.first { $0.id == Self.raum }?.unread ?? -1
        print("labor.fremdgelesen vorher=\(vorher)")
        let start = ContinuousClock.now
        try await fremdQuittung(raum: Self.raum, ereignis: Self.neueste)
        let gelesen = await Warten.bis(takt: .milliseconds(50)) {
            inbox.rooms.first { $0.id == Self.raum }?.unread == 0
        }
        let dauer = ContinuousClock.now - start
        print("labor.fremdgelesen gelesen=\(gelesen) dauer_ms=\(dauer.components.seconds * 1000 + dauer.components.attoseconds / 1_000_000_000_000_000)")
        // Evidence for the issue's open question: did the SDK name the room in a list diff after the receipt?
        melden.finish()
        var genannt: [[String]] = []
        for await diff in diffs { genannt.append(diff) }
        print("labor.fremdgelesen diffs=\(genannt.count) raum_genannt=\(genannt.filter { $0.contains(Self.raum) }.count)")
        #expect(genannt.contains { $0.contains(Self.raum) }, "Kein Raumlisten-Diff nannte den Raum nach der Quittung")
        #expect(gelesen, "Zähler blieb nach dem Lesen auf einem anderen Gerät bei \(vorher)")
        #expect(dauer <= Self.frist, "Zähler sank erst nach \(dauer)")
    }

    /// Room 5 of the lab server: no bridge, server count 0; what arrives later is the other side's and unread.
    private static let stillerRaum = "!raum5:fake.local"
    private static let stillerIndex = 5

    /// The other device's receipt arrives alone, without the room and without a new count (`/_perf/fremdgeraet`), as
    /// a server may send it for a room whose count did not change. The SDK's message count falls; a muted or
    /// mentions-only row shows that count (`RoomUnread.effectiveUnread`), so the row's copy must follow within the
    /// bound, not only at the full read 5 min later.
    @Test(.enabled(if: FremdgelesenLabTests.server != nil), .timeLimit(.minutes(3)))
    func nurQuittungOhneZaehlerSenktDieNachrichtenzahlSofort() async throws {
        let inbox = try await angemeldet()
        _ = try await warte { inbox.ersteRaumlisteDa ? true : nil }
        // An anchor first: the account read the room up to its newest message (the ordinary receipt path, with the
        // room and its count), so the SDK counts what arrives after it.
        try await fremdQuittung(raum: Self.stillerRaum, ereignis: "$e\(Self.stillerIndex)-39")
        _ = try await warte { () async -> Bool? in
            await inbox.labRoomCounters(Self.stillerRaum).hasPrefix("messages=0 ") ? true : nil
        }
        _ = try await abrufen("/_perf/neu?raum=\(Self.stillerIndex)&anzahl=2&jetzt")
        let vorher = try await warte { () -> Int? in
            let zahl = inbox.rooms.first { $0.id == Self.stillerRaum }?.unreadMessages ?? 0
            return zahl > 0 ? zahl : nil
        }
        let (diffs, melden) = AsyncStream.makeStream(of: [String].self)
        inbox.labDiffRaeume = { melden.yield($0) }
        print("labor.nurquittung vorher=\(vorher) sdk=\(await inbox.labRoomCounters(Self.stillerRaum))")
        let start = ContinuousClock.now
        _ = try await abrufen("/_perf/fremdgeraet?raum=\(Self.stillerIndex)")
        // The SDK took the receipt: its own count fell. Without this the lab would not test the app at all.
        let sdkGelesen = await Warten.bis(takt: .milliseconds(50)) {
            await inbox.labRoomCounters(Self.stillerRaum).hasPrefix("messages=0 ")
        }
        let gelesen = await Warten.bis(takt: .milliseconds(50)) {
            inbox.rooms.first { $0.id == Self.stillerRaum }?.unreadMessages == 0
        }
        let dauer = ContinuousClock.now - start
        melden.finish()
        var genannt = 0
        for await diff in diffs where diff.contains(Self.stillerRaum) { genannt += 1 }
        print("labor.nurquittung sdk_gelesen=\(sdkGelesen) gelesen=\(gelesen) dauer_ms=\(dauer.components.seconds * 1000 + dauer.components.attoseconds / 1_000_000_000_000_000) raum_genannt=\(genannt) sdk=\(await inbox.labRoomCounters(Self.stillerRaum))")
        try #require(sdkGelesen, "Das SDK übernahm die Quittung nicht; das Labor prüft so nicht die App")
        #expect(gelesen, "Die Zeile behielt \(vorher) ungelesene Nachrichten, obwohl das SDK 0 meldet")
        #expect(dauer <= Self.frist, "Die Zeile folgte erst nach \(dauer)")
    }

    // MARK: - Lab plumbing

    private func abrufen(_ pfad: String) async throws -> Data {
        let base = try #require(Self.server)
        let url = try #require(URL(string: base.absoluteString + pfad))
        return try await URLSession.shared.data(from: url).0
    }

    private func angemeldet() async throws -> InboxModel {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-fremdgelesen-\(UUID().uuidString)")
        let defaults = Testsuite.defaults("fremdgelesen")
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: ordner, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}),
                               repairTokens: MemoryRepairTokenStore())
        await inbox.login(homeserver: base.absoluteString, username: "ich", password: "erfunden")
        _ = try await warte { inbox.rooms.contains { $0.id == Self.raum } ? true : nil }
        return inbox
    }

    /// The other device's receipt for the newest message, sent with the lab account's invented token.
    private func fremdQuittung(raum: String, ereignis: String) async throws {
        let base = try #require(Self.server)
        let erlaubt = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "!:$/"))
        let raum = try #require(raum.addingPercentEncoding(withAllowedCharacters: erlaubt))
        let ereignis = try #require(ereignis.addingPercentEncoding(withAllowedCharacters: erlaubt))
        let url = try #require(URL(string: "\(base.absoluteString)/_matrix/client/v3/rooms/\(raum)/receipt/m.read/\(ereignis)"))
        var anfrage = URLRequest(url: url)
        anfrage.httpMethod = "POST"
        anfrage.setValue("Bearer erfundener-token", forHTTPHeaderField: "Authorization")
        anfrage.setValue("application/json", forHTTPHeaderField: "Content-Type")
        anfrage.httpBody = Data("{}".utf8)
        let (_, antwort) = try await URLSession.shared.data(for: anfrage)
        #expect((antwort as? HTTPURLResponse)?.statusCode == 200)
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
