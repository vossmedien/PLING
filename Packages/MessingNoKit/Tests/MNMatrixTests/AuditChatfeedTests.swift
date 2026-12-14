import Foundation
import Testing
@testable import MNMatrix

/// Acceptance tests from the chat-feed audit (4.11.2026, `pling-chatfeed-audit.md`). Every test was red on d2e1225c
/// and describes the display order the chat must have. Two expectations changed with the decision of 8.11.2026
/// (`Anzeigezeit`, server order instead of network time): a confirmed echo and a message with an older network time
/// stay where the server delivered them (`lokalesEchoBleibtAmEndeBisZurBestaetigung`,
/// `nachrichtMitAeltererNetzwerkzeitGiltAlsAnkunft`). The backfill tests (S1) are unchanged. Invented rows only.
private let kalender: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private func zeit(_ tag: Int, _ stunde: Int, _ minute: Int) -> Date {
    kalender.date(from: DateComponents(year: 2026, month: 11, day: tag, hour: stunde, minute: minute))!
}

private func nachricht(_ id: String, _ zeitpunkt: Date, eigen: Bool = false,
                       art: MessageKind = .text, transaktion: String? = nil,
                       sendState: SendState = .sent) -> ChatMessage {
    ChatMessage(id: id, eventID: id, transactionID: transaktion,
                senderID: eigen ? "@ich:example.org" : "@mira:example.org",
                senderName: eigen ? "Ich" : "Mira", body: "Text \(id)", kind: art,
                timestamp: zeitpunkt, isOwn: eigen, sendState: sendState)
}

private func posten(_ messages: [ChatMessage]) -> [Zeilenposten] {
    messages.map { Zeilenposten(row: .message($0), day: kalender.startOfDay(for: $0.timestamp)) }
}

/// Only the message rows, so a test about order is not distracted by day dividers.
private func nurNachrichten(_ bild: Zeilenbild) -> [ChatZeile] {
    bild.zeilen.filter { if case .message = $0.row { true } else { false } }
}

/// S1: a bridge backfills an old message after newer ones. Day dividers must stay unique, and the message must
/// stand under its own day instead of below a newer one.
private func nachgereichterVerlauf() -> [ChatMessage] {
    [
        nachricht("a", zeit(10, 10, 0)),
        nachricht("b", zeit(11, 9, 0)),
        nachricht("alt", zeit(10, 23, 0)), // delivered last, although its network time is older
        nachricht("c", zeit(11, 9, 5)),
    ]
}

// The dates lie after the day these tests were written against; `jetzt` keeps them from being capped to the real clock
// (`Anzeigezeit`, the newest message is never shown after now).
private let nachDemVerlauf = zeit(12, 0, 0)

@Test func auditTagestrennerIDsBleibenBeiNachgereichterNachrichtEindeutig() {
    let bild = Zeilenaufbau.baue(posten(nachgereichterVerlauf()), unread: 0, ersterUngelesener: nil,
                                 calendar: kalender, jetzt: nachDemVerlauf)
    let ids = bild.zeilen.map(\.id)
    #expect(Set(ids).count == ids.count, "doppelte Zeilen-IDs: \(ids)")
}

@Test func auditNachgereichteNachrichtStehtUnterDemRichtigenTag() {
    let bild = Zeilenaufbau.baue(posten(nachgereichterVerlauf()), unread: 0, ersterUngelesener: nil,
                                 calendar: kalender, jetzt: nachDemVerlauf)
    let ids = bild.zeilen.map(\.id)
    let alt = ids.firstIndex(of: "alt") ?? -1
    let b = ids.firstIndex(of: "b") ?? -1
    #expect(alt >= 0 && b >= 0)
    #expect(alt < b, "nachgereichte Nachricht steht unter der neueren: \(ids)")

    var trenner: Date?
    for zeile in bild.zeilen[..<max(alt, 0)].reversed() {
        if case .day(let tag) = zeile.row { trenner = tag; break }
    }
    #expect(trenner == kalender.startOfDay(for: zeit(10, 23, 0)))
}

/// S2: two messages in one minute by one sender are one run. Only the last one carries the bubble tip.
@Test func auditGruppenendeImEchtenAufbau() {
    let rows = [nachricht("a", zeit(10, 10, 0)), nachricht("b", zeit(10, 10, 1))]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    let a = bild.zeilen.first { $0.id == "a" }
    #expect(a?.gruppe?.endet == false)
    #expect(bild.zeilen.first { $0.id == "b" }?.gruppe?.endet == true)
}

/// S9: a poll is a message from a person and shows its sender inside a group.
@Test func auditUmfrageZeigtIhrenAbsender() {
    let rows = [nachricht("eigen", zeit(10, 9, 59), eigen: true),
                nachricht("poll", zeit(10, 10, 0), art: .other("poll"))]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(bild.zeilen.first { $0.id == "poll" }?.gruppe?.zeigtAbsender == true)
}

/// The order rule itself: a local echo has no network time yet and stays at the end until it is confirmed. Once
/// confirmed it stands where the server delivered it, at a time no later than the next message (`Anzeigezeit`,
/// decision 8.11.2026; before that the display sorted it by its network time).
@Test func lokalesEchoBleibtAmEndeBisZurBestaetigung() {
    let rows = [nachricht("a", zeit(10, 10, 0)),
                nachricht("echo", zeit(10, 9, 0), eigen: true, transaktion: "txn-1", sendState: .sending),
                nachricht("b", zeit(10, 10, 1))]
    let bild = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(nurNachrichten(bild).map(\.id).suffix(2) == ["b", "echo"])

    let bestaetigt = [nachricht("a", zeit(10, 10, 0)),
                      nachricht("echo", zeit(10, 10, 2), eigen: true),
                      nachricht("b", zeit(10, 10, 1))]
    let danach = Zeilenaufbau.baue(posten(bestaetigt), unread: 0, ersterUngelesener: nil, calendar: kalender,
                                   jetzt: nachDemVerlauf)
    #expect(nurNachrichten(danach).map(\.id) == ["a", "echo", "b"])
    let zeiten = nurNachrichten(danach).compactMap { zeile -> Date? in
        if case .message(let message) = zeile.row { message.anzeigezeit } else { nil }
    }
    #expect(zip(zeiten, zeiten.dropFirst()).allSatisfy { $0 <= $1 })
}

/// Equal network times keep the order the SDK delivered (its index), never an accidental reorder.
@Test func gleicheNetzwerkzeitBehaeltDieSDKReihenfolge() {
    let gleich = zeit(10, 10, 0)
    let rows = [nachricht("erst", gleich), nachricht("zweit", gleich), nachricht("dritt", gleich)]
    let vorwaerts = Zeilenaufbau.baue(posten(rows), unread: 0, ersterUngelesener: nil, calendar: kalender)
    let rueckwaerts = Zeilenaufbau.baue(posten(rows.reversed()), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(nurNachrichten(vorwaerts).map(\.id) == ["erst", "zweit", "dritt"])
    #expect(nurNachrichten(rueckwaerts).map(\.id) == ["dritt", "zweit", "erst"])
}

/// The arrival rule reads the row order. A page of older messages lies entirely above the oldest message already
/// on screen and is no arrival. A message the bridge timestamped a moment before the newest row is newer than that
/// boundary: the display puts it above the last row, yet it arrived now and must still be announced.
@Test func aeltereSeiteGiltNichtAlsAnkunft() {
    let seite = [nachricht("x", zeit(11, 8, 0)), nachricht("y", zeit(11, 8, 30)),
                 nachricht("b", zeit(11, 9, 0)), nachricht("c", zeit(11, 9, 5))]
    let bild = Zeilenaufbau.baue(posten(seite), unread: 0, ersterUngelesener: nil, calendar: kalender)
    #expect(NeueNachrichtenRegel.eingetroffen(vorher: ["b", "c"], jetzt: bild.geliefert).isEmpty)
}

/// A bridge backfill is hours or days old; it belongs above in the display, but it is not a fresh arrival and must
/// not set off the glitch or the sound.
@Test func nachgereichterAlterBeitragGiltNichtAlsAnkunft() {
    let bild = Zeilenaufbau.baue(posten(nachgereichterVerlauf()), unread: 0, ersterUngelesener: nil,
                                 calendar: kalender)
    #expect(NeueNachrichtenRegel.eingetroffen(vorher: ["a", "b", "c"], jetzt: bild.geliefert).isEmpty)
}

@Test func nachrichtMitAeltererNetzwerkzeitGiltAlsAnkunft() {
    let a = nachricht("a", zeit(10, 10, 0))
    let eigen = nachricht("eigen", zeit(10, 10, 5), eigen: true)
    let spaet = nachricht("spaet", zeit(10, 10, 3))
    let bild = Zeilenaufbau.baue(posten([a, eigen, spaet]), unread: 0, ersterUngelesener: nil, calendar: kalender,
                                 jetzt: nachDemVerlauf)
    // Server order since 8.11.2026 (`Anzeigezeit`): "spaet" stays last and the own message takes its time.
    #expect(nurNachrichten(bild).map(\.id) == ["a", "eigen", "spaet"])
    #expect(NeueNachrichtenRegel.eingetroffen(vorher: ["a", "eigen"], jetzt: bild.geliefert) == ["spaet"])
}
