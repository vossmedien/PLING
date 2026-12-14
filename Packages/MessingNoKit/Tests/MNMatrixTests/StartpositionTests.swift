import Foundation
import Testing
@testable import MNMatrix

/// Where every kind of room opens: at the first unread message, at the newest one when nothing is unread, and never
/// at the top of whatever happens to be loaded. Invented rows only.
private let kalender: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private let basis = Date(timeIntervalSince1970: 1_790_000_000)

/// Event ids for the start rule; the tests use the same id in both columns unless they check a different row id.
private func alsEreignisse(_ ids: [String]) -> [String?] { ids.map { Optional($0) } }

private func nachricht(_ index: Int, eigen: Bool = false) -> ChatMessage {
    ChatMessage(id: "n\(index)", eventID: "n\(index)",
                senderID: eigen ? "@ich:labor" : "@mira:labor", senderName: eigen ? "Ich" : "Mira",
                body: "Erfundene Nachricht \(index)", kind: .text,
                timestamp: basis.addingTimeInterval(Double(index) * 60), isOwn: eigen)
}

private func posten(_ messages: [ChatMessage]) -> [Zeilenposten] {
    messages.map { Zeilenposten(row: .message($0), day: kalender.startOfDay(for: $0.timestamp)) }
}

/// Rows with the given number and an own message every fourth, like a bridged chat.
private func verlauf(_ anzahl: Int) -> [ChatMessage] {
    (1...anzahl).map { nachricht($0, eigen: $0 % 4 == 3) }
}

@Suite struct StartpositionTests {
    @Test func auchDreihundertUngeleseneBekommenPlatzFuerDieLesemarke() {
        let seiten = ReadMarker.seitenlimit(ungelesen: 300)
        #expect(seiten * 50 > 300)
        #expect(ReadMarker.seitenlimit(ungelesen: Int.max) == 20)
        let zeilen = (1 ... 301).map { TimelineRow.message(nachricht($0)) }
        #expect(ReadMarker.firstUnreadID(in: zeilen, unread: 300) == nachricht(2).id)
    }

    // MARK: The status/broadcast feed

    /// The reported case: WhatsApp's status broadcast carries the server's count of its whole feed history. The room
    /// opens at its newest post, not at a marker far above. The count itself stays for the receipt decision.
    @Test func einStatusFeedOeffnetAnDerNeuestenNachricht() {
        var feed = RoomSummary(id: "!status", name: "WhatsApp Status Broadcast", network: .whatsapp, preview: "",
                               unread: 9)
        feed.isStatusFeed = true
        feed.unreadOnServer = 9
        #expect(ReadMarker.unreadAtOpen(feed) == 9)
        #expect(ReadMarker.unreadForStart(feed, unreadAtOpen: ReadMarker.unreadAtOpen(feed)) == 0)

        let start = ReadMarker.unreadForStart(feed, unreadAtOpen: ReadMarker.unreadAtOpen(feed))
        let bild = Zeilenaufbau.baue(posten(verlauf(12)), unread: start, ersterUngelesener: nil, calendar: kalender)
        #expect(bild.markeIndex == nil)
        #expect(!bild.startetAnMarke)
        #expect(bild.rows.last?.id == "n12")
    }

    /// A normal room keeps its count, so the start rule did not quietly turn every chat into "open at the end".
    @Test func eineGruppeBehaeltIhrenZaehlerFuerDieStartposition() {
        var gruppe = RoomSummary(id: "!gruppe", name: "Erfundene Gruppe", network: .whatsapp, preview: "", unread: 5)
        gruppe.unreadOnServer = 5
        #expect(ReadMarker.unreadForStart(gruppe, unreadAtOpen: ReadMarker.unreadAtOpen(gruppe)) == 5)
        #expect(ReadMarker.unreadForStart(nil, unreadAtOpen: 3) == 3)
    }

    /// A status feed is a story feed, not a conversation: it opens at its first unseen story once that is proved. A
    /// seen head above the unseen tail proves it; everything seen opens at the newest story.
    @Test func einStatusFeedOeffnetAmErstenUngesehenenStory() {
        let ids = ["s1", "s2", "s3", "s4"]
        #expect(StatusStoryState.startposition(zeilen: ids, ereignisse: alsEreignisse(ids), seen: ["s1", "s2"],
                                               reachedStart: false) == .ziel("s3"))
        // Nothing unseen: the feed opens at its newest story.
        #expect(StatusStoryState.startposition(zeilen: ids, ereignisse: alsEreignisse(ids), seen: Set(ids),
                                               reachedStart: false) == .neueste)
        #expect(StatusStoryState.startposition(zeilen: [], ereignisse: [], seen: [],
                                               reachedStart: false) == .neueste)
        // A seen id that is no longer in the feed does not shift the target.
        #expect(StatusStoryState.startposition(zeilen: ["s5"], ereignisse: ["s5"], seen: ["s1", "s2"],
                                               reachedStart: false) == .weiterLaden)
    }

    /// A partly loaded window must not fix the target: the oldest loaded story is no proof of the first unseen one.
    /// Only the seen head above the unseen tail proves it, and then the target is that tail's first story.
    @Test func einTeilfensterLegtDasZielNichtFest() {
        let alle = (1...120).map { "s\($0)" }
        let seen = Set((1...110).map { "s\($0)" })
        // The newest five stories are all unseen: no seen story above, the start is not reached.
        let teil = Array(alle.suffix(5))
        #expect(StatusStoryState.startposition(zeilen: teil, ereignisse: alsEreignisse(teil), seen: seen,
                                               reachedStart: false) == .weiterLaden)
        // Loading deeper brings the seen head into the window: now 111 is proved as the first unseen story.
        let tief = Array(alle.suffix(55))
        #expect(StatusStoryState.startposition(zeilen: tief, ereignisse: alsEreignisse(tief), seen: seen,
                                               reachedStart: false) == .ziel("s111"))
    }

    /// A feed the user never opened has nothing seen: without proof it opens at the newest story, not at the oldest
    /// loaded one. Reaching the start of the history is the proof that makes the oldest story the first unseen one.
    @Test func einNieGeoeffneterFeedOeffnetNichtAmGeladenenRand() {
        let ids = ["s1", "s2", "s3"]
        #expect(StatusStoryState.startposition(zeilen: ids, ereignisse: alsEreignisse(ids), seen: [],
                                               reachedStart: false) == .weiterLaden)
        #expect(StatusStoryState.startposition(zeilen: ids, ereignisse: alsEreignisse(ids), seen: [],
                                               reachedStart: true) == .ziel("s1"))
    }

    /// Scroll target and view identity are one: the decision returns the row id, never the event id, and a room
    /// where both differ still finds its row. Everything seen opens at the newest story.
    @Test func dieStartpositionNutztDieZeilenID() {
        let zeilen = ["zeile-1", "zeile-2"]
        let ereignisse: [String?] = ["$e-1", "$e-2"]
        #expect(StatusStoryState.startposition(zeilen: zeilen, ereignisse: ereignisse, seen: ["$e-1"],
                                               reachedStart: false) == .ziel("zeile-2"))
        #expect(StatusStoryState.startposition(zeilen: zeilen, ereignisse: ereignisse, seen: ["$e-1", "$e-2"],
                                               reachedStart: false) == .neueste)
    }

    /// The repeated opening jump stops at the reader's first own scroll and after its short window; it must not pull
    /// the feed back under the reader's finger.
    @Test func derSprungEndetMitDerNutzergeste() {
        let geoeffnet = Date(timeIntervalSince1970: 1_000)
        #expect(StatusStoryState.darfSpringen(nutzerRollt: false, geoeffnet: geoeffnet,
                                              jetzt: geoeffnet.addingTimeInterval(1)))
        #expect(!StatusStoryState.darfSpringen(nutzerRollt: true, geoeffnet: geoeffnet,
                                               jetzt: geoeffnet.addingTimeInterval(1)))
        #expect(!StatusStoryState.darfSpringen(nutzerRollt: false, geoeffnet: geoeffnet,
                                               jetzt: geoeffnet.addingTimeInterval(4)))
    }

    /// The count rule is the shared place: a later recomputation from the raw SDK counters must not turn the feed
    /// unread again (that was the cause: `RoomSummary.apply` set zero, the recomputation put the server count back).
    @Test func einStatusFeedBleibtTrotzServerzaehlerOhneUngelesene() {
        #expect(RoomUnread.count(messages: 4, notifications: 9, mentions: 0, markedUnread: false,
                                 isStatusFeed: true) == 0)
        #expect(RoomUnread.effectiveUnread(messages: 4, notifications: 9, mentions: 0, markedUnread: false,
                                           muted: false, mode: .all, isStatusFeed: true) == 0)
        #expect(RoomUnread.effectiveUnread(messages: 4, notifications: 9, mentions: 0, markedUnread: false,
                                           muted: true, mode: .mute, isStatusFeed: true) == 0)
    }

    // MARK: The channel / broadcast list

    /// A followed channel with more history than one page: the marker sits in front of the fifth-from-last incoming
    /// message, and a read message stays above it.
    @Test func einKanalMitFuenfUngelesenenOeffnetAnDerErsten() {
        let rows = verlauf(30)
        let bild = Zeilenaufbau.baue(posten(rows), unread: 5, ersterUngelesener: nil, calendar: kalender)
        let marke = bild.markeIndex ?? -1
        #expect(marke > 0)
        #expect(bild.startetAnMarke)
        #expect(bild.ersterUngelesener == "n25")
        // The message above the marker is read and from someone else.
        if case .message(let oberhalb) = bild.rows[marke - 1] {
            #expect(!oberhalb.isOwn)
        } else {
            Issue.record("Über der Marke steht kein Lesetrenner")
        }
        #expect(bild.rows.last?.id == "n30")
    }

    // MARK: Never at the top of the loaded window

    /// Ten incoming messages, ten unread, no proof that the timeline begins above them: the top of the loaded window
    /// must not pose as the first unread. The chat opens at its newest message instead.
    @Test func nieObenImGeladenenVerlauf() {
        let rows = verlauf(13) // 10 incoming, 3 own
        #expect(ReadMarker.firstUnreadID(in: rows.map { TimelineRow.message($0) }, unread: 10) == nil)
        let bild = Zeilenaufbau.baue(posten(rows), unread: 10, ersterUngelesener: nil, calendar: kalender)
        #expect(bild.markeIndex == nil)
        #expect(!bild.startetAnMarke)
    }

    /// The same rows with the start of the timeline reached: now the marker may open the room, because nothing older
    /// can lie above it.
    @Test func amAnfangDesVerlaufsDarfDieMarkeObenStehen() {
        let rows = verlauf(13).map { TimelineRow.message($0) }
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 10, reachedStart: true) == "n1")
        let bild = Zeilenaufbau.baue(posten(verlauf(13)), unread: 10, ersterUngelesener: nil,
                                     reachedStart: true, calendar: kalender)
        #expect(bild.markeIndex != nil)
        #expect(bild.startetAnMarke)
    }

    /// A count that fits into the loaded window keeps its exact place; the proof rule must not push it to the end.
    @Test func eineNachrichtUeberDerMarkeGenuegt() {
        let rows = verlauf(13).map { TimelineRow.message($0) }
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 9) == "n2")
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 11) == nil)
    }

    /// Own messages between the incoming ones do not shift the anchor: the count refers to incoming messages only.
    @Test func eigeneNachrichtenVerschiebenDieMarkeNicht() {
        var rows = verlauf(9).map { TimelineRow.message($0) } // 6 incoming, own at 3, 7, ...
        rows.append(TimelineRow.message(nachricht(99, eigen: true)))
        #expect(ReadMarker.firstUnreadID(in: rows, unread: 2) == "n8")
    }
}
