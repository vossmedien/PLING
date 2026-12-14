import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// Thread replies in the main timeline as a quote onto the thread's start (audit S7, P7b). Invented thread events only.
@Suite struct ThreadzitatTests {
    private let basis = Date(timeIntervalSince1970: 1_790_000_000)

    private func inhalt(_ text: String, threadRoot: String?) -> MsgLikeContent {
        MsgLikeContent(kind: .message(content: MessageContent(msgType: .text(content: TextMessageContent(body: text, formatted: nil)),
                                                              body: text, isEdited: false, mentions: nil)),
                       inReplyTo: nil, threadRoot: threadRoot, threadSummary: nil)
    }

    private func nachricht(_ id: String, _ minute: Int, von sender: String, name: String, text: String,
                           threadRoot: String? = nil) -> ChatMessage {
        let zitat = SDKMapping.zitat(inhalt(text, threadRoot: threadRoot), ownUserID: "@ich:pling.example")
        return ChatMessage(id: id, eventID: id, senderID: sender, senderName: name, body: text, kind: .text,
                           timestamp: basis.addingTimeInterval(Double(minute) * 60), isOwn: false,
                           replyPreview: zitat.text, threadRoot: threadRoot)
    }

    @Test func eineThreadAntwortTraegtEinZitat() {
        #expect(SDKMapping.zitat(inhalt("Ja, passt", threadRoot: "$frage"), ownUserID: "@ich:pling.example").text
            == Threadzitat.ohneAnfang)
        #expect(SDKMapping.zitat(inhalt("Normal", threadRoot: nil), ownUserID: "@ich:pling.example").text == nil)
    }

    /// The audit's scenario: Jonas answers at 14:05 in the thread of a question from 09:00, between two messages of
    /// his own about something else. The answer quotes the question and starts its own group.
    @Test func antwortImHauptverlaufZitiertDenThreadAnfang() {
        let jonas = "@slack_t0-u1:pling.example"
        let rows = [
            nachricht("$frage", 0, von: "@slack_t0-u2:pling.example", name: "Mira", text: "Wer kommt morgen?"),
            nachricht("$a", 5 * 60 + 4, von: jonas, name: "Jonas", text: "Das Paket ist da"),
            nachricht("$antwort", 5 * 60 + 5, von: jonas, name: "Jonas", text: "Ja, passt", threadRoot: "$frage"),
            nachricht("$b", 5 * 60 + 6, von: jonas, name: "Jonas", text: "Steht im Flur"),
        ]
        let bild = Zeilenaufbau.baue(rows.map { Zeilenposten(row: .message($0), day: nil) }, unread: 0, ersterUngelesener: nil)
        let zeilen = Dictionary(uniqueKeysWithValues: bild.zeilen.map { ($0.id, $0) })
        guard case .message(let antwort)? = zeilen["$antwort"]?.row else { Issue.record("Antwort fehlt"); return }
        #expect(antwort.replyPreview == "Im Thread · Mira: Wer kommt morgen?")
        #expect(zeilen["$antwort"]?.gruppe?.beginnt == true)
        #expect(zeilen["$antwort"]?.gruppe?.zeigtAbsender == true)
        // The next message of Jonas about something else is no longer grouped under the thread answer's quote alone.
        #expect(zeilen["$a"]?.gruppe?.endet == true)
    }

    @Test func ohneGeladenenAnfangBleibtDasKurzeZitat() {
        let antwort = nachricht("$antwort", 1, von: "@slack_t0-u1:pling.example", name: "Jonas", text: "Ja",
                                threadRoot: "$nicht-geladen")
        let bild = Zeilenaufbau.baue([Zeilenposten(row: .message(antwort), day: nil)], unread: 0, ersterUngelesener: nil)
        guard case .message(let zeile)? = bild.zeilen.last?.row else { Issue.record("Zeile fehlt"); return }
        #expect(zeile.replyPreview == Threadzitat.ohneAnfang)
    }

    @Test func eineEchteAntwortImThreadBehaeltIhrZitat() {
        var antwort = nachricht("$antwort", 1, von: "@x:pling.example", name: "Jonas", text: "Ja", threadRoot: "$frage")
        antwort.replyPreview = "Mira: genau diese Zeile"
        let frage = nachricht("$frage", 0, von: "@y:pling.example", name: "Mira", text: "Frage")
        let gefuellt = Threadzitat.fuellen([frage, antwort].map { Zeilenposten(row: .message($0), day: nil) })
        guard case .message(let zeile)? = gefuellt.last?.row else { Issue.record("Zeile fehlt"); return }
        #expect(zeile.replyPreview == "Mira: genau diese Zeile")
    }

    @Test func einBildAlsThreadAnfangZeigtSeineVorschau() {
        let bild = ChatMessage(id: "$foto", eventID: "$foto", senderID: "@m:pling.example", senderName: "Mira", body: "x.png",
                               kind: .image("x.png"), timestamp: basis, isOwn: false)
        #expect(Threadzitat.text(anfang: bild) == "Im Thread · Mira: 📷 Bild")
    }
}
