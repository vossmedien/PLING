import Foundation
import Testing
@testable import MNMatrix

/// Own messages under a bridge ghost of the user's own login (audit S6). The expected ghost ids are the output of
/// mautrix-go v0.32.0 `FormatUsername(template, id.EncodeUserLocalpart(userID))` for invented login ids
/// (`pling-chatfeed-anker.ergebnis.md`, Ghost-Labor), so the Swift encoding is checked against the bridge's own.
@Suite struct EigenschaftTests {
    private let ich = "@ich:pling.example"

    @Test func ghostsWieDieBridgeSieBildet() {
        let faelle: [(Network, String, String)] = [
            (.telegram, "123456789", "@telegram_123456789:pling.example"),
            (.whatsapp, "4915550000001", "@whatsapp_4915550000001:pling.example"),
            (.signal, "0f1e2d3c-4b5a-4968-8776-655443322110", "@signal_0f1e2d3c-4b5a-4968-8776-655443322110:pling.example"),
            (.messenger, "100000000000001", "@facebook_100000000000001:pling.example"),
            (.instagram, "4242424242", "@instagram_4242424242:pling.example"),
            (.slack, "T0ERFUNDEN-U0ERFUNDEN", "@slack_t0erfunden-u0erfunden:pling.example"),
            (.x, "1234567890123456789", "@twitter_1234567890123456789:pling.example"),
            (.linkedin, "ACoAAErfunden", "@linkedin__a_co_a_a_erfunden:pling.example"),
        ]
        for (netz, login, ghost) in faelle {
            let ghosts = Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: netz, loginID: login)], eigeneKennung: ich)
            #expect(ghosts == [ghost], "\(netz): \(ghosts)")
        }
    }

    @Test func kodierungDerSonderzeichen() {
        #expect(Eigenschaft.kodiere("a_b") == "a__b")
        #expect(Eigenschaft.kodiere("x@y/ä") == "x=40y=2f=c3=a4")
        #expect(Eigenschaft.kodiere("+49.1-2") == "+49.1-2")
    }

    @Test func ohneEigeneKennungGibtEsKeineGhosts() {
        let logins = [BridgeLogin(network: .telegram, loginID: "1")]
        #expect(Eigenschaft.eigeneGhosts(logins: logins, eigeneKennung: nil).isEmpty)
        #expect(Eigenschaft.eigeneGhosts(logins: logins, eigeneKennung: "@ich").isEmpty)
        #expect(Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: .matrix, loginID: "1")], eigeneKennung: ich).isEmpty)
    }

    @Test func fremderGhostBleibtFremd() {
        let ghosts = Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: .telegram, loginID: "123456789")], eigeneKennung: ich)
        #expect(Eigenschaft.istEigen(sender: "@telegram_123456789:pling.example", eigeneKennung: ich, eigeneGhosts: ghosts))
        #expect(Eigenschaft.istEigen(sender: ich, eigeneKennung: ich, eigeneGhosts: ghosts))
        #expect(!Eigenschaft.istEigen(sender: "@telegram_1234567890:pling.example", eigeneKennung: ich, eigeneGhosts: ghosts))
        // The same localpart on a foreign homeserver is someone else.
        #expect(!Eigenschaft.istEigen(sender: "@telegram_123456789:anders.example", eigeneKennung: ich, eigeneGhosts: ghosts))
    }

    /// The acceptance: an invented ghost message of the own account stands on the right, without a sender name, and
    /// does not count as unread (marker and jump-button count).
    @Test func eigeneGhostNachrichtStehtRechtsUndIstNichtUngelesen() {
        let ghost = "@telegram_123456789:pling.example"
        let basis = Date(timeIntervalSince1970: 1_790_000_000)
        func nachricht(_ id: String, _ minute: Int, von sender: String, name: String) -> ChatMessage {
            ChatMessage(id: id, eventID: id, senderID: sender, senderName: name, body: "Text \(id)", kind: .text,
                        timestamp: basis.addingTimeInterval(Double(minute) * 60), isOwn: sender == ich)
        }
        let rows = [nachricht("a", 0, von: "@telegram_555:pling.example", name: "Mira"),
                    nachricht("b", 1, von: ghost, name: "Ich bei Telegram")]
        let posten = rows.map { Zeilenposten(row: .message($0), day: nil) }

        // The whole room is loaded (`reachedStart`), so the marker may stand in front of its first message.
        let vorher = Zeilenaufbau.baue(posten, unread: 1, ersterUngelesener: nil, reachedStart: true)
        #expect(vorher.eingehend == 2) // the old state: the own ghost message counted as incoming and unread
        #expect(vorher.ersterUngelesener == "b")

        let ghosts = Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: .telegram, loginID: "123456789")], eigeneKennung: ich)
        let bild = Zeilenaufbau.baue(posten, unread: 1, ersterUngelesener: nil, eigeneGhosts: ghosts, reachedStart: true)
        guard case .message(let eigene)? = bild.zeilen.last?.row, let gruppe = bild.zeilen.last?.gruppe else {
            Issue.record("keine Zeile"); return
        }
        #expect(eigene.angezeigtEigen)
        #expect(!eigene.isOwn) // shown as own, but the Matrix event belongs to the ghost
        #expect(!gruppe.zeigtAbsender)
        #expect(bild.eingehend == 1)
        #expect(bild.letzteEingehende?.id == "a")
        // The server counted the ghost message as the one unread message: it is the user's own, so no marker.
        #expect(bild.ersterUngelesener == nil)
        #expect(bild.markeIndex == nil)
        #expect(bild.geliefertEingehendAb.first == 1)
        // Two unread in the server's view: Mira's message and the own one; the marker stands in front of Mira's.
        let zwei = Zeilenaufbau.baue(posten, unread: 2, ersterUngelesener: nil, eigeneGhosts: ghosts, reachedStart: true)
        #expect(zwei.ersterUngelesener == "a")
    }

    /// The marker never moves up over messages the user had read because own ghost messages followed them.
    @Test func eigeneGhostNachrichtVerschiebtDieLesemarkeNichtNachOben() {
        let ghost = "@telegram_123456789:pling.example"
        let basis = Date(timeIntervalSince1970: 1_790_000_000)
        let rows = ["a", "b", "c"].enumerated().map { nummer, id in
            ChatMessage(id: id, eventID: id, senderID: id == "c" ? ghost : "@telegram_555:pling.example",
                        senderName: id == "c" ? "Ich" : "Mira", body: id, kind: .text,
                        timestamp: basis.addingTimeInterval(Double(nummer) * 60), isOwn: false)
        }
        let posten = rows.map { Zeilenposten(row: .message($0), day: nil) }
        let ghosts = Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: .telegram, loginID: "123456789")], eigeneKennung: ich)
        // One unread in the server's view is "c", the own one: "b" was read and keeps no marker in front of it.
        let bild = Zeilenaufbau.baue(posten, unread: 1, ersterUngelesener: nil, eigeneGhosts: ghosts)
        #expect(bild.ersterUngelesener == nil)
    }

    /// Review F1: display and authorship are separate. A ghost message stands on the right, but editing and deleting
    /// follow the rules of someone else's event (`m.replace` needs the same sender; the redaction is a moderator's).
    @MainActor @Test func ghostNachrichtStehtRechtsAberGiltRechtlichAlsFremde() {
        let ghost = "@whatsapp_4915550000001:pling.example"
        let alt = Date().addingTimeInterval(-3 * 24 * 3600) // warte-ok: Sendezeit, kein Warten
        let echt = ChatMessage(id: "$e", eventID: "$e", senderID: ich, senderName: "Ich", body: "Hallo", kind: .text,
                               timestamp: alt, isOwn: true)
        let vomGhost = ChatMessage(id: "$g", eventID: "$g", senderID: ghost, senderName: "Ich bei WhatsApp", body: "Hallo",
                                   kind: .text, timestamp: alt, isOwn: false)
        let ghosts = Eigenschaft.eigeneGhosts(logins: [BridgeLogin(network: .whatsapp, loginID: "4915550000001")], eigeneKennung: ich)
        let bild = Zeilenaufbau.baue([Zeilenposten(row: .message(vomGhost), day: nil)], unread: 0, ersterUngelesener: nil,
                                     eigeneGhosts: ghosts)
        guard case .message(let nachricht)? = bild.zeilen.first(where: { if case .message = $0.row { true } else { false } })?.row,
              let gruppe = bild.zeilen.first(where: { if case .message = $0.row { true } else { false } })?.gruppe else {
            Issue.record("keine Zeile"); return
        }
        // Display: right side, no name.
        #expect(nachricht.angezeigtEigen)
        #expect(!gruppe.zeigtAbsender)
        // Authorship: not sent by the Matrix account.
        #expect(!nachricht.isOwn)
        #expect(nachricht.senderID == ghost)
        // No "Bearbeiten", no "Info"; the Matrix account's own message still has both.
        #expect(!Bearbeitungsregel.istBearbeitbar(nachricht))
        #expect(Bearbeitungsregel.istBearbeitbar(echt))
        let aktionen = Nachrichtenaktion.verfuegbar(fuer: nachricht, kannLoeschen: true, kannBearbeiten: true)
        #expect(!aktionen.contains(.bearbeiten))
        #expect(!aktionen.contains(.info))
        #expect(Nachrichtenaktion.verfuegbar(fuer: echt, kannLoeschen: true, kannBearbeiten: true).contains(.bearbeiten))
        // Deletion takes the path of a foreign message: three days old is past WhatsApp's own-message window, yet the
        // ghost message is judged by the room's moderation right, not by that window.
        let summary = RoomSummary(id: "!labor", name: "Labor", network: .whatsapp, preview: "")
        let modell = ConversationModel(labRoomID: "!labor", summary: summary,
                                       rows: [.message(echt), .message(nachricht)])
        #expect(modell.redaktionsZustand(fuer: echt) != .erlaubt)
        #expect(modell.redaktionsZustand(fuer: nachricht) == .erlaubt)
        #expect(!modell.kannBearbeiten(nachricht))
        // A ghost message of someone else's login stays an incoming message on the left.
        let fremd = ChatMessage(id: "$f", eventID: "$f", senderID: "@whatsapp_1:pling.example", senderName: "Mira",
                                body: "Hi", kind: .text, timestamp: alt, isOwn: false)
        let links = Zeilenaufbau.baue([Zeilenposten(row: .message(fremd), day: nil)], unread: 0, ersterUngelesener: nil,
                                      eigeneGhosts: ghosts)
        #expect(links.eingehend == 1)
    }
}
