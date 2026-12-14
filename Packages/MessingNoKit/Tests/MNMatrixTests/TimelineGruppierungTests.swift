import Foundation
import Testing
@testable import MNMatrix

private let kalender: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private func zeit(_ stunde: Int, _ minute: Int, tag: Int = 10) -> Date {
    kalender.date(from: DateComponents(year: 2026, month: 11, day: tag, hour: stunde, minute: minute))!
}

private func nachricht(_ id: String, _ absender: String = "@mira:example.org", name: String = "Mira",
                       zeit: Date, eigen: Bool = false, art: MessageKind = .text,
                       antwort: String? = nil, reaktionen: [ChatMessage.Reaction] = []) -> ChatMessage {
    ChatMessage(id: id, eventID: id, senderID: absender, senderName: name, body: "Text", kind: art,
                timestamp: zeit, isOwn: eigen, replyPreview: antwort, reactions: reaktionen)
}

/// The rule reads the user's calendar; the tests pin a UTC calendar so a day boundary is not machine-dependent.
private func info(fuer message: ChatMessage, vorherige: TimelineRow? = nil, nachherige: TimelineRow? = nil) -> Nachrichtengruppe {
    TimelineGruppierung.info(fuer: message, vorherige: vorherige, nachherige: nachherige, calendar: kalender)
}

private func same(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
    TimelineGruppierung.gleicheGruppe(a, b, calendar: kalender)
}

@Test func ersteNachrichtBeginntUndZeigtDenAbsender() {
    let gruppe = info(fuer: nachricht("a", zeit: zeit(10, 0)), vorherige: nil)
    #expect(gruppe.beginnt)
    #expect(gruppe.zeigtAbsender)
    #expect(gruppe.zeigtAvatar)
    #expect(!gruppe.istSystem)
}

@Test func gleicherAbsenderImKurzenAbstandBleibtEineGruppe() {
    let erste = nachricht("a", zeit: zeit(10, 0))
    let zweite = nachricht("b", zeit: zeit(10, 1))
    let gruppe = info(fuer: zweite, vorherige: .message(erste))
    #expect(!gruppe.beginnt)
    #expect(!gruppe.zeigtAbsender)
    #expect(!gruppe.zeigtAvatar)
}

@Test func grosserAbstandBeginntEineNeueGruppe() {
    let erste = nachricht("a", zeit: zeit(10, 0))
    let knapp = nachricht("b", zeit: zeit(10, 4).addingTimeInterval(59))
    let grenze = nachricht("c", zeit: zeit(10, 5))
    #expect(!info(fuer: knapp, vorherige: .message(erste)).beginnt)
    #expect(info(fuer: grenze, vorherige: .message(erste)).beginnt)
}

@Test func andererAbsenderBeginntEineNeueGruppe() {
    let erste = nachricht("a", "@mira:example.org", name: "Mira", zeit: zeit(10, 0))
    let zweite = nachricht("b", "@jonas:example.org", name: "Jonas", zeit: zeit(10, 1))
    #expect(info(fuer: zweite, vorherige: .message(erste)).beginnt)
}

@Test func tageswechselBeginntEineNeueGruppe() {
    let erste = nachricht("a", zeit: zeit(23, 59, tag: 10))
    let zweite = nachricht("b", zeit: zeit(0, 1, tag: 11))
    #expect(info(fuer: zweite, vorherige: .message(erste)).beginnt)
}

@Test func tagUndLesemarkeTrennenDieGruppe() {
    let erste = nachricht("a", zeit: zeit(10, 0))
    let zweite = nachricht("b", zeit: zeit(10, 1))
    #expect(info(fuer: zweite, vorherige: .day(zeit(10, 0))).beginnt)
    #expect(info(fuer: zweite, vorherige: .readMarker).beginnt)
}

@Test func eineAntwortBeginntEineNeueGruppe() {
    let erste = nachricht("a", zeit: zeit(10, 0))
    let antwort = nachricht("b", zeit: zeit(10, 1), antwort: "Mira: Der Satz davor")
    #expect(info(fuer: antwort, vorherige: .message(erste)).beginnt)
}

@Test func eigeneNachrichtenZeigenKeinenAbsenderUndKeinenAvatar() {
    let eigene = nachricht("a", "@ich:example.org", name: "Ich", zeit: zeit(10, 0), eigen: true)
    let gruppe = info(fuer: eigene, vorherige: nil)
    #expect(gruppe.beginnt)
    #expect(!gruppe.zeigtAbsender)
    #expect(!gruppe.zeigtAvatar)
}

@Test func systemzeilenStehenAllein() {
    for art: MessageKind in [.notice, .redacted, .undecryptable] {
        let system = nachricht("s", zeit: zeit(10, 0), art: art)
        let davor = nachricht("a", zeit: zeit(9, 59))
        let gruppe = info(fuer: system, vorherige: .message(davor))
        #expect(gruppe.istSystem)
        #expect(gruppe.beginnt)
        #expect(!gruppe.zeigtAbsender)
        #expect(!same(davor, system))
    }
}

/// A poll arrives as `.other("poll")` but is a message from a person: it is not a system row and, when it opens
/// a run, carries its sender.
@Test func umfragenSindKeineSystemzeilen() {
    let davor = nachricht("a", zeit: zeit(10, 0))
    let umfrage = nachricht("poll", zeit: zeit(10, 1), art: .other("poll"))
    let gruppe = info(fuer: umfrage, vorherige: .message(davor))
    #expect(!gruppe.istSystem)
    #expect(same(davor, umfrage))

    let eigene = nachricht("eigen", "@ich:example.org", name: "Ich", zeit: zeit(10, 2), eigen: true)
    #expect(info(fuer: umfrage, vorherige: .message(eigene)).zeigtAbsender)
}

@Test func medienUndReaktionenTrennenDieGruppeNicht() {
    let erste = nachricht("a", zeit: zeit(10, 0), reaktionen: [.init(key: "👍", count: 1, mine: false)])
    let bild = nachricht("b", zeit: zeit(10, 1), art: .image("foto.jpg"))
    #expect(same(erste, bild))
}

@Test func brueckenAbsenderMitGleicherKennungBleibenZusammen() {
    let erste = nachricht("a", "@whatsapp_49123:example.org", name: "Mira (WhatsApp)", zeit: zeit(10, 0))
    let zweite = nachricht("b", "@whatsapp_49123:example.org", name: "Mira", zeit: zeit(10, 1))
    #expect(same(erste, zweite))
}

@Test func ohneKennungEntscheidetDerName() {
    let erste = nachricht("a", "", name: "Mira", zeit: zeit(10, 0))
    let gleiche = nachricht("b", "", name: "Mira", zeit: zeit(10, 1))
    let andere = nachricht("c", "", name: "Jonas", zeit: zeit(10, 1))
    #expect(same(erste, gleiche))
    #expect(!same(erste, andere))
}

@Test func dasEndeDerGruppeWirdAusDerNaechstenZeileBestimmt() {
    let erste = nachricht("a", zeit: zeit(10, 0))
    let zweite = nachricht("b", zeit: zeit(10, 1))
    #expect(!info(fuer: erste, vorherige: nil, nachherige: .message(zweite)).endet)
    #expect(info(fuer: erste, vorherige: nil, nachherige: .day(zeit(10, 0))).endet)
    #expect(info(fuer: erste, vorherige: nil, nachherige: nil).endet)
}
