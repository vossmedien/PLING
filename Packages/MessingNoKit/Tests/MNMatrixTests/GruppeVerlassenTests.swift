import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Issue #84: leaving a group takes the user out at the server, the chat is gone on every device and stays gone after
/// a sync or restart, and a failure is said instead of swallowed. Invented values only.
@Suite struct GruppeVerlassenTests {
    private func gruppe(_ network: Network) -> ChatActionFacts {
        ChatActionFacts(network: network, isDirect: false, isGroup: true, isStatusFeed: false, isFollowed: false)
    }

    /// Bridge path without `bridge_matrix_leave` (Discord, X, Reddit): the bridge drops the leave and its next
    /// participant sync brings the group back, so "Gruppe verlassen" must not promise a leave at the service.
    @Test(arguments: [Network.discord, .x, .reddit])
    func verlassenNurWoDieBridgeEsWeitergibt(_ network: Network) throws {
        let leave = ChatActionCatalog.capability(.leave, in: gruppe(network))
        #expect(leave.reach == .missing)
        #expect(leave.note.contains("Chat entfernen"))
        let menu = ChatActionCatalog.capabilities(for: gruppe(network))
        #expect(!menu.map(\.action).contains(.leave))
        let remove = try #require(menu.first { $0.action == .removeChat })
        #expect(remove.reach == .matrixOnly)
        #expect(remove.note.contains("bleibst du Mitglied"))
        let prompt = ChatActionPrompt.message(.removeChat, roomName: "Erfundene Gruppe", network: network,
                                              facts: gruppe(network))
        #expect(prompt.contains("Bei \(network.displayName) bleibst du Mitglied"))
        #expect(!prompt.contains("auch in \(network.displayName)"))
    }

    /// The bridges that forward the leave keep offering it as a network effect.
    @Test(arguments: [Network.whatsapp, .signal, .telegram, .messenger, .instagram, .slack])
    func weitergegebenesVerlassenBleibtAngeboten(_ network: Network) {
        let leave = ChatActionCatalog.capability(.leave, in: gruppe(network))
        #expect(leave.reach == .network)
        #expect(leave.note.contains("in Pling vergessen"))
    }

    /// Leave and forget: the confirmation says the chat disappears on every device, for Matrix and bridges alike.
    @Test(arguments: [Network.matrix, .whatsapp, .telegram, .signal])
    func verlassenSagtDassDerChatUeberallVerschwindet(_ network: Network) {
        let message = ChatActionPrompt.message(.leave, roomName: "Erfundene Gruppe", network: network,
                                               facts: gruppe(network))
        #expect(message.contains("in Pling vergessen und verschwindet auf allen deinen Geräten"))
        #expect(ChatActionCatalog.capability(.leave, in: gruppe(network)).note.contains("vergessen"))
    }

    /// A group joined again after the user left it in Pling is a refused leave at the service: one visible message
    /// with the service's name; the record survives a restart until it was said.
    @Test func zurueckgekehrteGruppeBekommtEinenHinweis() throws {
        var left = LeftByUser()
        left.record("!gruppe:lab.invalid", network: .whatsapp)
        left.record("!raum:lab.invalid", network: .matrix)
        left.record("!x:lab.invalid", network: .x)
        let restored = try JSONDecoder().decode(LeftByUser.self, from: JSONEncoder().encode(left))
        #expect(restored == left)

        #expect(ChatRemovalRule.noticeAfterReturn(leftIn: restored.network(of: "!gruppe:lab.invalid"),
                                                  membership: .joined)
                == "WhatsApp hat das Verlassen nicht übernommen oder dich wieder hinzugefügt; du bist dort Mitglied.")
        // Still left: nothing came back.
        #expect(ChatRemovalRule.noticeAfterReturn(leftIn: .whatsapp, membership: .left) == nil)
        // A Matrix room is joined again only by the user; a bridge without forwarded leave was never asked.
        #expect(ChatRemovalRule.noticeAfterReturn(leftIn: restored.network(of: "!raum:lab.invalid"),
                                                  membership: .joined) == nil)
        #expect(ChatRemovalRule.noticeAfterReturn(leftIn: restored.network(of: "!x:lab.invalid"),
                                                  membership: .joined) == nil)
        // A room never left in Pling gets no note.
        #expect(ChatRemovalRule.noticeAfterReturn(leftIn: restored.network(of: "!fremd:lab.invalid"),
                                                  membership: .joined) == nil)
        // A volatile, per-test suite (Testsuite); nothing reaches a real domain.
        let defaults = Testsuite.defaults("gruppe-verlassen")
        left.save(to: defaults)
        #expect(LeftByUser.load(from: defaults) == left)
        // Only a group of a bridge that forwards the leave is recorded.
        var only = LeftByUser()
        only.recordLeave("!dm:lab.invalid", network: .whatsapp, isGroup: false)
        only.recordLeave("!xg:lab.invalid", network: .x, isGroup: true)
        only.recordLeave("!mx:lab.invalid", network: .matrix, isGroup: true)
        only.recordLeave("!wg:lab.invalid", network: .whatsapp, isGroup: true)
        #expect(only.network(of: "!wg:lab.invalid") == .whatsapp)
        #expect(only.network(of: "!dm:lab.invalid") == nil && only.network(of: "!xg:lab.invalid") == nil
                && only.network(of: "!mx:lab.invalid") == nil)
        left.clear("!gruppe:lab.invalid")
        #expect(left.network(of: "!gruppe:lab.invalid") == nil)
    }

    /// The message is an error alert, names each group (cleaned foreign text) and is nil when nothing came back.
    @Test func rueckkehrMeldungNenntGruppeUndDienst() throws {
        #expect(ChatRemovalRule.returnMessage([]) == nil)
        let note = ChatRemovalRule.leaveNotTakenNotice(.telegram)
        let one = try #require(ChatRemovalRule.returnMessage([(name: "Erfundene\u{202E}Gruppe", note: note)]))
        #expect(one.isError)
        #expect(one.title == "Gruppe wieder da")
        #expect(one.text.contains("Telegram hat das Verlassen nicht übernommen"))
        #expect(!one.text.contains("\u{202E}"))
        let two = try #require(ChatRemovalRule.returnMessage([(name: "A", note: note), (name: "B", note: note)]))
        #expect(two.title == "Gruppen wieder da")
        // A second return before the user dismissed the first joins it; nothing said is lost.
        let joined = ChatRemovalRule.joining(two, to: one)
        #expect(joined.text.contains(one.text) && joined.text.contains(two.text))
        #expect(joined.isError)
        #expect(ChatRemovalRule.joining(one, to: nil) == one)
    }
}

/// Opt-in only: `docs/abnahme/2026-11-21-gruppe-verlassen/lauf.sh` supplies a fresh loopback Tuwunel. One invented
/// owner, an own test bot and an invented bridge bot; no real account, chat or bridge.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PLING_GRUPPE_LAB"] == "1"))
@MainActor struct GruppeVerlassenLaborTests {
    @Test func matrixGruppeUndBridgeGruppe() async throws {
        let base = try #require(URL(string: ProcessInfo.processInfo.environment["LAB_URL"] ?? ""))
        try #require(base.host == "127.0.0.1" && base.port == 28052)
        let password = "erfunden-\(UUID())"
        var owner = GruppeAPI(base: base)
        var testbot = GruppeAPI(base: base)
        var testbot2 = GruppeAPI(base: base)
        var bridgebot = GruppeAPI(base: base)
        let userID = try await owner.register("gruppe-owner", password)
        let botID = try await testbot.register("gruppe-testbot", password)
        // A Matrix room counts as a group from three members on (`RoomClassifier`): a second own lab bot.
        let bot2ID = try await testbot2.register("gruppe-testbot2", password)
        _ = try await bridgebot.register("whatsappbot", password)
        try await owner.login("gruppe-owner", password)
        try await testbot.login("gruppe-testbot", password)
        try await testbot2.login("gruppe-testbot2", password)
        try await bridgebot.login("whatsappbot", password)
        let device = try VerlassenUmgebung()
        do {
            await device.inbox.login(homeserver: base.absoluteString, username: "gruppe-owner", password: password)

            // Matrix-native: a group of the owner and the own lab bots only.
            let matrixID = try await owner.createGroup("Erfundene Testgruppe", invite: [botID, bot2ID])
            _ = try await testbot.request("POST", "/rooms/\(matrixID)/join", [:])
            _ = try await testbot2.request("POST", "/rooms/\(matrixID)/join", [:])
            // Control: a group the owner leaves on the server without forgetting it.
            let controlID = try await owner.createGroup("Erfundene Kontrollgruppe", invite: [botID, bot2ID])
            _ = try await testbot.request("POST", "/rooms/\(controlID)/join", [:])
            _ = try await testbot2.request("POST", "/rooms/\(controlID)/join", [:])
            // Stays joined: after a restart the list is loaded once this row is back.
            let stayID = try await owner.createGroup("Erfundene Bleibegruppe", invite: [botID, bot2ID])
            _ = try await testbot.request("POST", "/rooms/\(stayID)/join", [:])
            _ = try await testbot2.request("POST", "/rooms/\(stayID)/join", [:])
            // With a message it is a listed row: leaving another group must not take its preview (#84).
            _ = try await testbot.request("PUT", "/rooms/\(stayID)/send/m.room.message/bleibt-1",
                                          ["msgtype": "m.text", "body": "Erfundene Labornachricht"])
            // Bridge path: a portal shaped like the WhatsApp bridge's, owner and bridge bot only.
            let bridgeID = try await bridgebot.createPortal("Erfundene Bridge-Gruppe", invite: [userID])
            _ = try await owner.request("POST", "/rooms/\(bridgeID)/join", [:])

            for id in [matrixID, bridgeID, stayID] {
                let listed = await Warten.bis {
                    device.inbox.rooms.contains { $0.id == id && $0.membership == .joined && $0.isGroup }
                }
                try #require(listed, "\(id) nicht als Gruppe gelistet: \(device.inbox.state)")
            }
            try #require(device.inbox.rooms.first { $0.id == matrixID }?.network == .matrix)
            try #require(device.inbox.rooms.first { $0.id == bridgeID }?.network == .whatsapp)

            let listedBefore = await Warten.bis { device.inbox.listedRooms.contains { $0.id == stayID } }
            try #require(listedBefore, "Bleibegruppe vor dem Verlassen nicht gelistet: \(device.inbox.state)")
            // Leave both groups through the confirmed action.
            for id in [matrixID, bridgeID] {
                device.inbox.requestChatAction(.leave, on: id)
                try #require(device.inbox.pendingChatAction?.action == .leave)
                await device.inbox.confirmPendingChatAction()
                let notice = try #require(device.inbox.chatActionNotice)
                #expect(!notice.isError, "\(id): \(notice.text)")
                let reader = id == bridgeID ? bridgebot : testbot
                let membership = try await reader.membership(id, userID)
                #expect(membership == "leave")
                #expect(!device.inbox.rooms.contains { $0.id == id })
            }
            // The other chats keep their preview and stay listed: forgetting one room must not reset the others'
            // event caches (SDK 26.10.27 `Room.forget()`, #84).
            // The SDK resets them while forgetting and the next refresh shows it, so watch a window instead of
            // taking the first matching state.
            let previewLost = await Warten.bis(grenze: .seconds(8)) {
                !device.inbox.listedRooms.contains { $0.id == stayID }
                    || !device.inbox.rooms.allSatisfy { $0.section.appearsInList || $0.id == controlID }
            }
            let others = !previewLost
            #expect(others, "Chats ohne Vorschau nach dem Verlassen: \(device.inbox.rooms.map { "\($0.name)/\($0.section)" })")
            _ = try await owner.request("POST", "/rooms/\(controlID)/leave", [:])
            print("LAB GRUPPE leave matrix=leave bridge=leave rows=absent others=\(others ? "listed" : "missing")")

            // Forgotten on the server: the left-room section of a sync lists the control, not the forgotten room.
            let leftRooms = try await owner.leftRooms()
            #expect(leftRooms.contains(controlID), "Kontrolle fehlt; der Server listet verlassene Räume nicht")
            #expect(!leftRooms.contains(matrixID), "Matrix-Gruppe nur verlassen, nicht vergessen")
            #expect(!leftRooms.contains(bridgeID), "Bridge-Gruppe nur verlassen, nicht vergessen")
            func zustand(_ id: String) -> String { leftRooms.contains(id) ? "left" : "forgotten" }
            print("LAB GRUPPE forget control=\(zustand(controlID)) matrix=\(zustand(matrixID)) bridge=\(zustand(bridgeID))")

            // Restart: neither group comes back.
            await device.inbox.labAbandonClient()
            await device.inbox.restore()
            let reloaded = await Warten.bis { device.inbox.rooms.contains { $0.id == stayID } }
            try #require(reloaded, "Neustart: \(device.inbox.state)")
            #expect(!device.inbox.rooms.contains { $0.id == matrixID })
            #expect(!device.inbox.rooms.contains { $0.id == bridgeID })
            func liste(_ id: String) -> String { device.inbox.rooms.contains { $0.id == id } ? "listed" : "absent" }
            print("LAB GRUPPE restart matrix=\(liste(matrixID)) bridge=\(liste(bridgeID))")

            // The service refused the leave: the bridge's participant sync invites the owner again and the double
            // puppet joins. Pling says so once, naming the service, and the group stays an ordinary, writable row
            // (a row notice would mark it removed and hide the composer).
            device.inbox.chatActionNotice = nil
            _ = try await bridgebot.request("POST", "/rooms/\(bridgeID)/invite", ["user_id": userID])
            _ = try await owner.request("POST", "/rooms/\(bridgeID)/join", [:])
            let expected = ChatRemovalRule.leaveNotTakenNotice(.whatsapp)
            let said = await Warten.bis { device.inbox.chatActionNotice?.text.contains(expected) == true }
            try #require(said, "Meldung fehlt: \(String(describing: device.inbox.chatActionNotice?.text))")
            #expect(device.inbox.chatActionNotice?.isError == true)
            #expect(device.inbox.chatActionNotice?.text.contains("E2E") == false)
            let row = try #require(device.inbox.rooms.first { $0.id == bridgeID && $0.membership == .joined })
            #expect(row.removalNotice == nil, "Die zurückgekehrte Gruppe bleibt beschreibbar")
            // Said once: the record is gone, a restart lists the group without a second message.
            device.inbox.chatActionNotice = nil
            await device.inbox.labAbandonClient()
            await device.inbox.restore()
            let back = await Warten.bis { device.inbox.rooms.contains { $0.id == bridgeID && $0.membership == .joined } }
            #expect(back)
            #expect(device.inbox.chatActionNotice == nil)
            #expect(!device.inbox.rooms.contains { $0.id == matrixID })
            print("LAB GRUPPE bridge_return message=once row=writable restart=\(back ? "listed" : "absent") matrix=\(liste(matrixID))")
        } catch {
            await device.inbox.logout()
            device.entferneDateien()
            throw error
        }
        await device.inbox.logout()
        device.entferneDateien()
        print("LAB ENDE gruppe-verlassen")
    }
}

/// Public Matrix endpoints of the disposable lab server; credentials and rooms exist only there.
@MainActor private struct GruppeAPI {
    let base: URL
    var token: String?

    func register(_ user: String, _ password: String) async throws -> String {
        let result = try await request("POST", "/register?kind=user", [
            "username": user, "password": password,
            "auth": ["type": "m.login.registration_token", "token": "cockpit-lab-registration-token-2026"],
        ])
        return try #require(result["user_id"] as? String)
    }

    mutating func login(_ user: String, _ password: String) async throws {
        let result = try await request("POST", "/login", [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": user],
            "password": password, "initial_device_display_name": "Gruppe-Labor",
        ])
        token = try #require(result["access_token"] as? String)
    }

    func createGroup(_ name: String, invite: [String]) async throws -> String {
        let result = try await request("POST", "/createRoom", [
            "name": name, "preset": "private_chat", "invite": invite,
        ])
        return try #require(result["room_id"] as? String)
    }

    func createPortal(_ name: String, invite: [String]) async throws -> String {
        let state: [[String: Any]] = [
            ["type": "m.bridge", "state_key": "mautrix-whatsapp", "content": [
                "com.beeper.room_type.v2": "group", "protocol": ["id": "whatsapp", "displayname": "WhatsApp"],
            ]],
            ["type": "io.element.functional_members", "state_key": "", "content": [
                "service_members": ["@whatsappbot:cockpit-lab.local"],
            ]],
        ]
        let result = try await request("POST", "/createRoom", [
            "name": name, "preset": "private_chat", "invite": invite, "initial_state": state,
        ])
        return try #require(result["room_id"] as? String)
    }

    /// The membership as this member of the room sees it.
    func membership(_ id: String, _ userID: String) async throws -> String {
        let result = try await request("GET", "/rooms/\(id)/state/m.room.member/\(userID)", nil)
        return try #require(result["membership"] as? String)
    }

    /// Room IDs in the `leave` section of a full sync that asks for left rooms. A forgotten room is not listed.
    func leftRooms() async throws -> Set<String> {
        let filter = #"{"room":{"include_leave":true,"timeline":{"limit":1}}}"#
        let encoded = try #require(filter.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let result = try await request("GET", "/sync?full_state=true&timeout=0&filter=\(encoded)", nil)
        let rooms = result["rooms"] as? [String: Any]
        let leave = rooms?["leave"] as? [String: Any] ?? [:]
        return Set(leave.keys)
    }

    func request(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        let url = try #require(URL(string: base.absoluteString + "/_matrix/client/v3" + path))
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        try #require((200..<300).contains(status), "Labor-HTTP \(method) -> \(status)")
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
