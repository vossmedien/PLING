import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// End-to-end lab for read receipts: a disposable Tuwunel, invented accounts, invented messages only.
///
/// ```
/// MN_LAB_HOMESERVER=http://127.0.0.1:28018 swift test --filter LesequittungLabTests
/// ```
///
/// The account that sends opens a real `ConversationModel`; the second account marks the message as read over the
/// real Matrix API. The test proves the receipt reaches the timeline with its time, that the info view names the
/// reader, and that a third member without a receipt appears under "Noch nicht gelesen".
@MainActor @Suite struct LesequittungLabTests {
    private nonisolated static var lab: URL? {
        ProcessInfo.processInfo.environment["MN_LAB_HOMESERVER"].flatMap(URL.init(string:))
    }

    private struct Konto {
        var api: LabAPI
        var client: Client
        var userID: String
        var sync: SyncService?

        static func laden(base: URL, benutzer: String, passwort: String, token: String, geraet: String) async throws -> Self {
            var api = LabAPI(base: base)
            _ = try await api.register(benutzer, passwort, token: token)
            let userID = try await api.login(benutzer, passwort)
            let client = try await ClientBuilder().homeserverUrl(url: base.absoluteString)
                .slidingSyncVersionBuilder(versionBuilder: .native).build()
            try await client.login(username: benutzer, password: passwort, initialDeviceName: geraet, deviceId: nil)
            let sync = try await client.syncService().finish()
            await sync.start()
            return .init(api: api, client: client, userID: userID, sync: sync)
        }
    }

    @Test(.enabled(if: LesequittungLabTests.lab != nil), .timeLimit(.minutes(4)))
    func einZweitesKontoLiestUndDieInfoNenntEs() async throws {
        let base = try #require(Self.lab)
        let token = "mcp-lab-registration-token-2026"
        let lauf = UUID().uuidString.prefix(8)
        let passwort = "labor-\(lauf)"

        let ich = try await Konto.laden(base: base, benutzer: "leser-ich-\(lauf)", passwort: passwort,
                                        token: token, geraet: "Labor-Absender")
        let gelesen = try await Konto.laden(base: base, benutzer: "leser-du-\(lauf)", passwort: passwort,
                                            token: token, geraet: "Labor-Leser")
        let dritter = try await Konto.laden(base: base, benutzer: "leser-noch-\(lauf)", passwort: passwort,
                                            token: token, geraet: "Labor-Still")

        // An invented group of three: the second account reads, the third does not.
        let raum = try await ich.api.createRoom(name: "Labor Lesebestätigung",
                                                invite: [gelesen.userID, dritter.userID])
        try await gelesen.api.join(raum)
        try await dritter.api.join(raum)
        // The server's own view decides, not a pause: all three are members, then the reader can see the message.
        let mitglieder = await Warten.bis(takt: .milliseconds(100)) {
            (try? await ich.api.mitglieder(raum).count) == 3
        }
        try #require(mitglieder, "Die erfundene Gruppe hatte keine drei Mitglieder")
        let gesendet = try await ich.api.send(raum, "Erfundene Nachricht aus dem Labor.")
        let eventID = try #require(gesendet)
        let sichtbar = await Warten.bis(takt: .milliseconds(100)) {
            await gelesen.api.kennt(raum, eventID)
        }
        try #require(sichtbar, "Das zweite Konto sah die Nachricht nicht")
        try await gelesen.api.markiereGelesen(raum, eventID)

        // The sending account opens the real chat model and waits for the receipt to reach its timeline.
        let zimmer = try await warteAufRaum(ich.client, raum)
        var summary = RoomSummary(id: raum, name: "Labor Lesebestätigung", network: .matrix,
                                  preview: "", unread: 0, isEncrypted: false)
        summary.isGroup = true
        let modell = ConversationModel(room: zimmer, client: ich.client, ownUserID: ich.userID,
                                       summary: summary, unreadAtOpen: 0)
        await modell.open()
        let quittung = try await warte {
            modell.rows.compactMap { row -> ChatMessage? in
                guard case .message(let message) = row, message.eventID == eventID else { return nil }
                return message
            }.first.flatMap { $0.readBy.isEmpty ? nil : $0 }
        }
        #expect(quittung.readBy.count == 1, "Die Lesebestätigung des zweiten Kontos kam nicht an")
        #expect(quittung.readBy.first?.userID == gelesen.userID)
        #expect(quittung.readBy.first?.timestamp != nil, "Die Quittung trug keine Zeit")
        let leser = quittung.readBy.map { $0.userID }
        print("LAB gelesen_von=\(leser) zeit=\(quittung.readBy.first?.timestamp != nil)")

        // The member list reaches the model after the first frame; the info view then names reader and non-reader.
        _ = try await warte { modell.mitglieder.count >= 3 ? true : nil }
        let info = modell.leseInfo(fuer: quittung)
        #expect(info.istGruppe)
        #expect(info.gelesen.count == 1)
        #expect(info.gelesen.first?.name.isEmpty == false)
        #expect(info.offen.map { $0.userID } == [dritter.userID], "Der stille Dritte fehlt unter „Noch nicht gelesen“")
        #expect(!info.gelesen.contains { $0.userID == ich.userID }, "Das eigene Konto steht in der Leserliste")
        print("LAB info_gelesen=\(info.gelesen.count) offen=\(info.offen.count) name=\(info.gelesen.first?.name ?? "-")")

        // A real receipt from a real second account is the two colored checks.
        let haken = Lesequittungsregel.haken(quittung, eigeneKennung: ich.userID)
        #expect(haken == .gelesen)
        print("LAB haken=\(haken)")

        modell.abbrechen()
        try? await gelesen.client.logout()
        try? await dritter.client.logout()
        try? await ich.client.logout()
    }

    private func warteAufRaum(_ client: Client, _ raum: String) async throws -> Room {
        try await warte { try? client.getRoom(roomId: raum) }
    }

    private func warte<T>(_ pruefung: () -> T?) async throws -> T {
        guard let wert = await Warten.wert(takt: .milliseconds(100), pruefung) else {
            throw LabFehler("Zustand trat bis zur Hängegrenze nicht ein")
        }
        return wert
    }
}

private struct LabFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}

/// The few Matrix calls the lab needs; no message body ever leaves this test except the invented one.
private struct LabAPI {
    let base: URL
    var token: String?
    var userID: String?

    private func request(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: base) else { throw LabFehler("\(path) ist keine URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (daten, antwort) = try await URLSession.shared.data(for: request)
        guard let http = antwort as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LabFehler("\(method) \(path) fehlgeschlagen")
        }
        return (try? JSONSerialization.jsonObject(with: daten)) as? [String: Any] ?? [:]
    }

    func register(_ benutzer: String, _ passwort: String, token registrierung: String) async throws -> String {
        let antwort = try await request("POST", "_matrix/client/v3/register?kind=user", [
            "username": benutzer, "password": passwort,
            "auth": ["type": "m.login.registration_token", "token": registrierung],
        ])
        return antwort["user_id"] as? String ?? ""
    }

    mutating func login(_ benutzer: String, _ passwort: String) async throws -> String {
        let antwort = try await request("POST", "_matrix/client/v3/login", [
            "type": "m.login.password",
            "identifier": ["type": "m.id.user", "user": benutzer],
            "password": passwort, "initial_device_display_name": "Labor",
        ])
        guard let zugang = antwort["access_token"] as? String, let id = antwort["user_id"] as? String else {
            throw LabFehler("Login ohne Token")
        }
        token = zugang
        userID = id
        return id
    }

    func createRoom(name: String, invite: [String]) async throws -> String {
        let antwort = try await request("POST", "_matrix/client/v3/createRoom", [
            "name": name, "preset": "private_chat", "invite": invite,
        ])
        guard let id = antwort["room_id"] as? String else { throw LabFehler("createRoom ohne ID") }
        return id
    }

    func join(_ raum: String) async throws {
        _ = try await request("POST", "_matrix/client/v3/rooms/\(Self.pfad(raum))/join", [:])
    }

    @discardableResult
    func send(_ raum: String, _ text: String) async throws -> String? {
        let antwort = try await request("PUT", "_matrix/client/v3/rooms/\(Self.pfad(raum))/send/m.room.message/\(UUID().uuidString)",
                                        ["msgtype": "m.text", "body": text])
        return antwort["event_id"] as? String
    }

    /// User ids of the joined members, as the server sees them.
    func mitglieder(_ raum: String) async throws -> [String] {
        let antwort = try await request("GET", "_matrix/client/v3/rooms/\(Self.pfad(raum))/joined_members", nil)
        return ((antwort["joined"] as? [String: Any]) ?? [:]).keys.sorted()
    }

    /// Whether this account can fetch the event.
    func kennt(_ raum: String, _ eventID: String) async -> Bool {
        (try? await request("GET", "_matrix/client/v3/rooms/\(Self.pfad(raum))/event/\(Self.pfad(eventID))", nil)) != nil
    }

    func markiereGelesen(_ raum: String, _ eventID: String) async throws {
        _ = try await request("POST", "_matrix/client/v3/rooms/\(Self.pfad(raum))/receipt/m.read/\(Self.pfad(eventID))", [:])
    }

    static func pfad(_ teil: String) -> String { teil.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? teil }
}
