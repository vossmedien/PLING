import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// Report 8.11.2026 (build 1342): at 12:49 a bridged chat showed messages at 12:54 and 12:57 and, below them, the
/// newest one at 12:48. A bridge stamps the event with the time the service names, and the sender's device can be
/// minutes ahead. The rule (`Anzeigezeit`, decision 8.11. after review W3-C): server order in the chat, each message at
/// `min(own time, next message)`, the last one at `min(own time, now)`, a backfill more than an hour old sorted in by
/// its time. Invented senders and times only.
@Suite struct AnzeigezeitTests {
    private static let kalender: Calendar = {
        var kalender = Calendar(identifier: .gregorian)
        kalender.timeZone = TimeZone(secondsFromGMT: 0)!
        return kalender
    }()

    private static func zeit(_ tag: Int, _ stunde: Int, _ minute: Int) -> Date {
        kalender.date(from: DateComponents(year: 2026, month: 11, day: tag, hour: stunde, minute: minute))!
    }

    private static func posten(_ id: String, _ zeit: Date, eigen: Bool = false) -> Zeilenposten {
        let sender = eigen ? "@ich:hs.invalid" : "@whatsapp_erfunden:hs.invalid"
        let message = ChatMessage(id: id, eventID: id, senderID: sender, senderName: eigen ? "Ich" : "Kontakt",
                                  body: "Text \(id)", kind: .text, timestamp: zeit, isOwn: eigen)
        return Zeilenposten(row: .message(message), day: kalender.startOfDay(for: zeit))
    }

    private static func gezeigt(_ bild: Zeilenbild) -> [ChatMessage] {
        bild.rows.compactMap { row -> ChatMessage? in
            if case .message(let message) = row { message } else { nil }
        }
    }

    private static func baue(_ posten: [Zeilenposten], jetzt: Date) -> Zeilenbild {
        Zeilenaufbau.baue(posten, unread: 0, ersterUngelesener: nil, calendar: kalender, jetzt: jetzt)
    }

    /// The report's chat in server order: 11:42, five messages the sender's device stamped 12:54 to 12:57, then the
    /// own reply at 12:48. Order stays, nothing lies after 12:49, and time never runs backwards.
    @Test func derVerlaufAusDemBefundIstInSichStimmig() {
        let reihe = [Self.posten("a", Self.zeit(8, 11, 42)), Self.posten("bild", Self.zeit(8, 12, 54)),
                     Self.posten("e1", Self.zeit(8, 12, 54)), Self.posten("e2", Self.zeit(8, 12, 54)),
                     Self.posten("e3", Self.zeit(8, 12, 57)), Self.posten("e4", Self.zeit(8, 12, 57)),
                     Self.posten("antwort", Self.zeit(8, 12, 48), eigen: true)]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 12, 49)))
        #expect(nachrichten.map(\.id) == ["a", "bild", "e1", "e2", "e3", "e4", "antwort"])
        #expect(nachrichten.allSatisfy { $0.anzeigezeit <= Self.zeit(8, 12, 49) }, "keine Zeit nach 12:49")
        #expect(zip(nachrichten, nachrichten.dropFirst()).allSatisfy { $0.anzeigezeit <= $1.anzeigezeit },
                "Reihenfolge und Zeit widersprechen sich")
        #expect(nachrichten.dropFirst().allSatisfy { $0.anzeigezeit == Self.zeit(8, 12, 48) })
    }

    /// The same events give the same times later and on another device: nothing depends on when they were first seen.
    /// Only the newest message follows the clock until its own time has passed.
    @Test func dieRegelHaengtNichtVomErstenSehenAb() {
        let reihe = [Self.posten("f", Self.zeit(8, 12, 57)), Self.posten("r", Self.zeit(8, 12, 48))]
        let frueh = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 12, 49)))
        let spaet = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 15, 0)))
        #expect(frueh.map(\.id) == ["f", "r"] && spaet.map(\.id) == ["f", "r"])
        #expect(frueh.map(\.anzeigezeit) == spaet.map(\.anzeigezeit))
        let allein = Self.gezeigt(Self.baue([Self.posten("f", Self.zeit(8, 12, 57))], jetzt: Self.zeit(8, 12, 49)))
        #expect(allein.first?.anzeigezeit == Self.zeit(8, 12, 49))
    }

    /// A backfill from yesterday delivered after today's messages stands under its own day and does not pull today's
    /// times back (chat-feed audit 4.11.2026, S1).
    @Test func eineNachreichungZiehtDieZeitenNichtZurueck() {
        let reihe = [Self.posten("heute1", Self.zeit(8, 10, 0)), Self.posten("heute2", Self.zeit(8, 10, 5)),
                     Self.posten("gestern", Self.zeit(7, 9, 0))]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 10, 6)))
        #expect(nachrichten.map(\.id) == ["gestern", "heute1", "heute2"])
        #expect(nachrichten.map(\.anzeigezeit) == [Self.zeit(7, 9, 0), Self.zeit(8, 10, 0), Self.zeit(8, 10, 5)])
    }

    /// The documented ceiling: a sender clock more than an hour ahead makes the real reply look like a backfill; it is
    /// sorted in by time above that message, as before the rule. Still no time after now and no contradiction.
    @Test func eineUhrMehrAlsEineStundeVorIstDieGrenze() {
        let reihe = [Self.posten("f", Self.zeit(8, 14, 30)), Self.posten("r", Self.zeit(8, 12, 48))]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 12, 49)))
        #expect(nachrichten.map(\.id) == ["r", "f"])
        #expect(nachrichten.map(\.anzeigezeit) == [Self.zeit(8, 12, 48), Self.zeit(8, 12, 49)])
    }

    /// The rule alone, as Siri and MCP apply it to a page: times without a value keep their place.
    @Test func dieRegelUeberEineSeite() {
        let regel = Anzeigezeit.regel([Self.zeit(8, 12, 57), nil, Self.zeit(8, 12, 48), Self.zeit(7, 9, 0)],
                                      jetzt: Self.zeit(8, 12, 49))
        #expect(regel.map(\.zeit) == [Self.zeit(8, 12, 48), nil, Self.zeit(8, 12, 48), Self.zeit(7, 9, 0)])
        #expect(regel.map(\.nachgereicht) == [false, false, false, true])
    }

    /// Review 8.11.2026 (M1): only the shown time is capped. The own message at 12:00 stands above a reply its sender's
    /// clock stamped 11:40 and shows 11:40, but its network time stays 12:00: at 12:05 WhatsApp's 15-minute edit window
    /// is still open, and the deadline (`ConversationModel.bearbeitungsZustand`) reads `timestamp`.
    @Test func dieFristRechnetMitDerNetzwerkzeit() {
        let reihe = [Self.posten("eigen", Self.zeit(8, 12, 0), eigen: true), Self.posten("antwort", Self.zeit(8, 11, 40))]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 12, 5)))
        let eigen = nachrichten.first { $0.id == "eigen" }
        #expect(eigen?.anzeigezeit == Self.zeit(8, 11, 40))
        #expect(eigen?.timestamp == Self.zeit(8, 12, 0))
        let regel = Bearbeitungsregel.regel(netz: .whatsapp, features: nil)
        let alter = Self.zeit(8, 12, 5).timeIntervalSince(eigen?.timestamp ?? .distantPast)
        #expect(Bearbeitungsregel.zustand(regel, netz: .whatsapp, alter: alter) == .erlaubt)
    }

    private static func echo(_ id: String, _ zeit: Date, _ zustand: SendState) -> Zeilenposten {
        let echo = ChatMessage(id: id, eventID: nil, transactionID: "txn-\(id)", senderID: "@ich:hs.invalid",
                               senderName: "Ich", body: "Text \(id)", kind: .text, timestamp: zeit, isOwn: true,
                               sendState: zustand)
        return Zeilenposten(row: .message(echo), day: kalender.startOfDay(for: zeit))
    }

    /// Review 8.11.2026 (N1): a send that still runs stays last, and nothing above it shows a later time.
    @Test func einLaufendesEchoBegrenztDieZeitenDavor() {
        let reihe = [Self.posten("e1", Self.zeit(8, 12, 54)), Self.posten("e2", Self.zeit(8, 12, 57)),
                     Self.echo("echo", Self.zeit(8, 12, 48), .sending)]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 12, 49)))
        #expect(nachrichten.map(\.id) == ["e1", "e2", "echo"])
        #expect(nachrichten.map(\.anzeigezeit) == [Self.zeit(8, 12, 48), Self.zeit(8, 12, 48), Self.zeit(8, 12, 48)])
    }

    /// Review 2 (M-A): a send that failed yesterday at 18:00 keeps its retry button. It stands under yesterday and
    /// leaves today's times alone.
    @Test func einAltesFehlgeschlagenesEchoZiehtNichtsZurueck() {
        let reihe = [Self.posten("gestern", Self.zeit(7, 17, 0)), Self.posten("h1", Self.zeit(8, 9, 0)),
                     Self.posten("h2", Self.zeit(8, 14, 0)), Self.echo("fehler", Self.zeit(7, 18, 0), .failed)]
        let bild = Self.baue(reihe, jetzt: Self.zeit(8, 14, 5))
        let nachrichten = Self.gezeigt(bild)
        #expect(nachrichten.map(\.id) == ["gestern", "fehler", "h1", "h2"])
        #expect(nachrichten.map(\.anzeigezeit) == [Self.zeit(7, 17, 0), Self.zeit(7, 18, 0), Self.zeit(8, 9, 0),
                                                   Self.zeit(8, 14, 0)])
        let tage = bild.rows.filter { if case .day = $0 { true } else { false } }.count
        #expect(tage == 2, "Trenner gestern und heute")
    }

    /// A send that failed just now (12:48) stands by its time above messages a clock ahead stamped 12:54/12:57, which
    /// show 12:54/12:57 only while that is not after now.
    @Test func einFrischFehlgeschlagenesEchoStehtNachSeinerZeit() {
        let reihe = [Self.posten("e1", Self.zeit(8, 12, 54)), Self.posten("e2", Self.zeit(8, 12, 57)),
                     Self.echo("fehler", Self.zeit(8, 12, 48), .failed)]
        let nachrichten = Self.gezeigt(Self.baue(reihe, jetzt: Self.zeit(8, 13, 30)))
        #expect(nachrichten.map(\.id) == ["fehler", "e1", "e2"])
        #expect(zip(nachrichten, nachrichten.dropFirst()).allSatisfy { $0.anzeigezeit <= $1.anzeigezeit })
    }

    /// Review 2 (N-A): one `jetzt` per sort. Two rooms in the future show the same time and keep their order, however
    /// often the list is sorted.
    @Test func dieListeSortiertMitEinerUhrzeit() {
        let jetzt = Date()
        let raeume = [RoomSummary(id: "!b:hs.invalid", name: "B", network: .whatsapp, preview: "",
                                  timestamp: jetzt.addingTimeInterval(5 * 60), unread: 0),
                      RoomSummary(id: "!a:hs.invalid", name: "A", network: .whatsapp, preview: "",
                                  timestamp: jetzt.addingTimeInterval(9 * 60), unread: 0)]
        #expect(raeume[0].anzeigezeit(jetzt: jetzt) == raeume[1].anzeigezeit(jetzt: jetzt))
        for _ in 0 ..< 50 {
            let zeit = Date()
            let ordnung = InboxOrder.sorted(raeume, section: \.section, date: { $0.anzeigezeit(jetzt: zeit) }, id: \.id)
            #expect(ordnung.map(\.id) == ["!b:hs.invalid", "!a:hs.invalid"])
        }
    }

    /// The rule over a page as Siri and MCP read it (newest first). The documented ceiling: the page's oldest message
    /// is judged without the live message before it. In the chat, 10:00 after a live 11:10 is a backfill and keeps
    /// 10:00; on a page that starts with it, the page's next message 9:30 caps it.
    @Test func dieSeitengrenzeVonSiriUndMCP() {
        let seite = Anzeigezeit.seite([Self.zeit(8, 9, 30), Self.zeit(8, 10, 0)], jetzt: Self.zeit(8, 12, 0))
        #expect(seite == [Self.zeit(8, 9, 30), Self.zeit(8, 9, 30)])
        let chat = Anzeigezeit.regel([Self.zeit(8, 11, 10), Self.zeit(8, 10, 0), Self.zeit(8, 9, 30)],
                                     jetzt: Self.zeit(8, 12, 0))
        #expect(chat.map(\.nachgereicht) == [false, true, true])
        #expect(chat[1].zeit == Self.zeit(8, 10, 0), "im Chat behält die Nachreichung ihre Zeit")
        // A page that starts at a live message gives the chat's times.
        let live = Anzeigezeit.seite([Self.zeit(8, 12, 48), Self.zeit(8, 12, 57), Self.zeit(8, 11, 42)],
                                     jetzt: Self.zeit(8, 12, 49))
        #expect(live == [Self.zeit(8, 12, 48), Self.zeit(8, 12, 48), Self.zeit(8, 11, 42)])
    }

    /// The chat list shows the newest message's time never after now, and keeps its network time.
    @Test func dieChatlisteZeigtKeineZukunftszeit() {
        let roh = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 8 * 60).rounded(.down))
        let raum = Self.raum(roh)
        #expect(raum.timestamp == roh)
        #expect((raum.anzeigezeit ?? .distantFuture) <= Date(), "Zeit in der Zukunft: \(String(describing: raum.anzeigezeit))")
    }

    /// Review 8.11.2026 (M2): the same future event gives the same room data at every refresh. The look-up marker does
    /// not ask again, and the watermark written once still covers the room after a restart, which classifies it anew.
    @Test func eineZukunftszeitIstKeinNeuerStand() {
        let roh = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 8 * 60).rounded(.down))
        let erster = Self.fakt(roh)
        var laeufe = LastMessageRuns()
        _ = laeufe.isDue("!lese:hs.invalid", LastMessageMarker(.nonMessage(roh), unread: 1))
        let zweiter = Self.fakt(roh)
        #expect(erster == zweiter, "der Raum hängt nicht von der Uhrzeit der Aktualisierung ab")
        let nochmal = laeufe.isDue("!lese:hs.invalid", LastMessageMarker(.nonMessage(roh), unread: 1))
        #expect(!nochmal, "kein neuer Look-up ohne neues Event")
        let vorher = Self.raum(roh)
        let wasserzeichen = vorher.timestamp
        #expect(wasserzeichen == roh)
        // After the restart the room is classified again from the same event: still read.
        #expect(RoomUnread.countsAsRead(Self.raum(roh), watermark: wasserzeichen), "nach dem Neustart wieder ungelesen")
        // A really newer message is still unread.
        #expect(!RoomUnread.countsAsRead(Self.raum(roh.addingTimeInterval(1)), watermark: wasserzeichen))
    }

    private static func fakt(_ roh: Date) -> LatestFact {
        LatestFact(.remote(timestamp: UInt64(roh.timeIntervalSince1970 * 1000), sender: "@whatsapp_lese:hs.invalid",
                           isOwn: false, profile: .unavailable, content: Self.text))
    }

    /// A room as the room list builds it: classified from the newest event and applied to the row.
    private static func raum(_ roh: Date) -> RoomSummary {
        var raum = RoomSummary(id: "!lese:hs.invalid", name: "Lese", network: .whatsapp, preview: "", unread: 1)
        raum.apply(RoomClassifier.classify(RoomFacts(homeserver: "hs.invalid", name: "Lese", topic: nil, isInvite: false,
                                                     isDirectFlag: true, inviter: nil, heroes: ["@whatsapp_lese:hs.invalid"],
                                                     serviceMembers: [], joinedMembers: 2, memberEstimate: 2, canSend: true,
                                                     bridgeType: .dm, latest: fakt(roh))))
        return raum
    }

    private static var text: TimelineItemContent { .msgLike(content: MsgLikeContent(
        kind: .message(content: MessageContent(msgType: .text(content: TextMessageContent(body: "Hallo", formatted: nil)),
                                               body: "Hallo", isEdited: false, mentions: nil)),
        inReplyTo: nil, threadRoot: nil, threadSummary: nil)) }
}
