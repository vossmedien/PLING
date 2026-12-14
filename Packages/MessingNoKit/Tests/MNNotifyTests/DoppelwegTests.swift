import Foundation
import MNCore
import Testing
import UserNotifications
@testable import MNNotify

/// Everything the service hands to the system and writes to its log, and the time it reads.
@MainActor
private final class Labor {
    /// Every request handed over, in order.
    var anfragen: [UNNotificationRequest] = []
    /// What the notification centre holds afterwards: one per identifier, minus what was removed.
    var zugestellt: [UNNotificationRequest] = []
    /// Removed pending requests (the daily overview) and removed delivered notifications.
    var entfernt: [[String]] = []
    var abgeraeumt: [[String]] = []
    /// How often a notification sounded.
    var toene: Int { anfragen.filter { $0.content.sound != nil }.count }
    var zeilen: [String] = []
    var jetzt = Date(timeIntervalSince1970: 1_800_000_000)
    /// What the system answers to the next add; a refused request is not delivered.
    var fehler: Error?
    /// The system takes its time: adds wait here until `antworte` answers them.
    var haelt = false
    private var unbeantwortet: [(anfrage: UNNotificationRequest, fertig: @Sendable (Error?) -> Void)] = []
    /// With `haeltWeb` a page's notice waits here until `aufschubVorbei` ends its wait (`NotificationService.webAufschub`).
    let haeltWeb: Bool
    private var aufgeschoben: [@MainActor () -> Void] = []
    /// Every banner the system showed: each add of a message presents one, a passive one (list only) excepted.
    var banner: Int { anfragen.filter { $0.trigger == nil && $0.content.interruptionLevel != .passive }.count }

    init(haeltWeb: Bool = false) {
        self.haeltWeb = haeltWeb
    }

    /// The wait of every page's notice so far is over.
    func aufschubVorbei() async {
        let faellig = aufgeschoben
        aufgeschoben.removeAll()
        faellig.forEach { $0() }
        await gehoert()
    }

    private(set) lazy var dienst: NotificationService = .init(
        zentrale: Mitteilungszentrale(
            hinzufuegen: { [unowned self] anfrage, fertig in
                self.anfragen.append(anfrage)
                if self.haelt {
                    self.unbeantwortet.append((anfrage, fertig))
                } else {
                    self.beantworte(anfrage, fertig, mit: self.fehler)
                }
            },
            wartendeEntfernen: { [unowned self] in self.entfernt.append($0) },
            zugestellteEntfernen: { [unowned self] kennungen in
                self.abgeraeumt.append(kennungen)
                self.zugestellt.removeAll { kennungen.contains($0.identifier) }
            }),
        ablage: Ablage(),
        uhr: { [unowned self] in self.jetzt },
        protokoll: { [unowned self] in self.zeilen.append($0) },
        aufschieben: haeltWeb ? { [unowned self] in self.aufgeschoben.append($0) } : nil)

    let konto = UUID()
    let raum = "!erfunden:labor.invalid"

    private func beantworte(_ anfrage: UNNotificationRequest, _ fertig: (Error?) -> Void, mit fehler: Error?) {
        if anfrage.trigger == nil, fehler == nil {
            zugestellt.removeAll { $0.identifier == anfrage.identifier }
            zugestellt.append(anfrage)
        }
        fertig(fehler)
    }

    /// The system answers a held add, the oldest unless `stelle` names another.
    func antworte(_ stelle: Int = 0, mit fehler: Error? = nil) async {
        let offen = unbeantwortet.remove(at: stelle)
        beantworte(offen.anfrage, offen.fertig, mit: fehler)
        await gehoert()
    }

    /// The system answers an add off the main actor and the service hears it in a task of its own. Tasks of the main
    /// actor run in the order they were made, so behind this one every answer so far has arrived.
    func gehoert() async {
        await Task { @MainActor in }.value
    }

    /// `AppModel.handle(_:from:)`: a page's notice, named by its tag, never remembered.
    @discardableResult
    func web(titel: String = "Kontakt 7", text: String, tag: String? = "chat-7", dienst netz: String? = "whatsapp") async -> Bool {
        defer { fehler = nil }
        let gezeigt = dienst.post(target: .webAccount(konto), source: "Labor-Web", title: titel, body: text, thread: konto.uuidString,
                    canReply: false, kennung: Mitteilungskennung.fuerWeb(konto: konto.uuidString, tag: tag), merken: false,
                    abgleich: .web(dienst: netz, titel: titel, text: text))
        await gehoert()
        return gezeigt
    }

    /// `AppModel`'s `inbox.onNotify`: a message of the room list, named by room and server time and remembered.
    @discardableResult
    func nativ(absender: String = "Kontakt 7", raumName: String = "Kontakt 7", text: String, zeit: TimeInterval,
               dienst netz: String = "whatsapp", sichtbar: String? = nil) async -> Bool {
        defer { fehler = nil }
        let kennung = Mitteilungskennung.fuerNachricht(raum: raum, ereignis: nil, serverzeit: Date(timeIntervalSince1970: zeit),
                                                       absender: absender, text: text)
        let gezeigt = dienst.post(target: .room(raum), source: "Labor · Direkt", title: absender, body: sichtbar ?? text,
                                  thread: raum, canReply: true, kennung: kennung,
                                  abgleich: .nativ(dienst: netz, absender: absender, raum: raumName, text: text))
        await gehoert()
        return gezeigt
    }
}

private final class Ablage: MitteilungsMerkerAblage, @unchecked Sendable {
    private let lock = NSLock()
    private var daten: Data?
    func merkerDaten() -> Data? { lock.withLock { daten } }
    func sichereMerkerDaten(_ neu: Data) { lock.withLock { daten = neu } }
}

/// A service connected as web page and as bridge reports every message on both ways (#34, 12 Nov 2026): the page with
/// its tag as name (the same for every notice of the chat), the room list with room and server time (new per
/// message). Every test runs the real `NotificationService.post` with the two call shapes of `AppModel`. One message
/// is one notification in the centre and one sound.
@MainActor
@Suite struct DoppelwegTests {
    @Test func theSameMessageOverBothWaysIsPostedOnce() async {
        // The order the device log shows 19 times of 20: the page first, the room list 0.1 to 0.5 s later.
        let labor = Labor()
        #expect(await labor.web(text: "Bis gleich"))
        labor.jetzt += 0.2
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        #expect(labor.zugestellt.count == 1)
        #expect(labor.toene == 1)
    }

    @Test func theRoomListsReportTakesThePlaceOfThePagesNotice() async throws {
        // What stays is the notification with the reply field that goes when its chat is read.
        let labor = Labor()
        await labor.web(text: "Bis gleich")
        let seite = try #require(labor.zugestellt.first)
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(labor.abgeraeumt == [[seite.identifier]])
        let bleibt = try #require(labor.zugestellt.first)
        #expect(labor.zugestellt.count == 1)
        #expect(MitteilungsRaum.raum(Mitteilungsherkunft(thread: bleibt.content.threadIdentifier,
                                                         kind: bleibt.content.userInfo["kind"] as? String,
                                                         id: bleibt.content.userInfo["id"] as? String)) == labor.raum)
        #expect(bleibt.content.categoryIdentifier == NotificationService.replyCategory)
        #expect(seite.content.sound != nil && bleibt.content.sound == nil)
        #expect(labor.banner == 1)
    }

    @Test func theRoomListFirstAndThePageSecondIsPostedOnce() async {
        let labor = Labor()
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        labor.jetzt += 0.15
        #expect(await !labor.web(text: "Bis gleich"))
        #expect(labor.anfragen.count == 1)
        #expect(labor.abgeraeumt.isEmpty)
        #expect(labor.zugestellt.first?.content.categoryIdentifier == NotificationService.replyCategory)
    }

    @Test func twoDifferentMessagesArePostedTwice() async {
        let labor = Labor()
        await labor.web(text: "Bis gleich")
        await labor.nativ(text: "Bis gleich", zeit: 1)
        labor.jetzt += 2
        await labor.web(text: "Bin da")
        await labor.nativ(text: "Bin da", zeit: 3)
        #expect(labor.zugestellt.map(\.content.body) == ["Bis gleich", "Bin da"])
        #expect(labor.toene == 2)
    }

    @Test func tenMessagesOverBothWaysArePostedTenTimes() async {
        // Ten messages, „Ok“ twice among them, the ways in changing order.
        let labor = Labor()
        let texte = ["Hallo", "Ok", "Kommst du?", "Ok", "Fünf", "Sechs", "Sieben", "Acht", "Neun", "Zehn"]
        for (nummer, text) in texte.enumerated() {
            if nummer.isMultiple(of: 3) {
                await labor.nativ(text: text, zeit: TimeInterval(nummer + 1))
                await labor.web(text: text)
            } else {
                await labor.web(text: text)
                await labor.nativ(text: text, zeit: TimeInterval(nummer + 1))
            }
            labor.jetzt += 1.5
        }
        #expect(labor.zugestellt.map(\.content.body) == texte)
        #expect(labor.toene == 10)
    }

    @Test func aWebNoticeWithoutANativeTwinShows() async {
        // A chat the bridge does not carry, or a page of a service without a bridge network.
        let labor = Labor()
        #expect(await labor.web(text: "Nur im Web"))
        labor.jetzt += 1
        #expect(await labor.web(titel: "Kontakt 9", text: "Auch nur im Web", tag: "chat-9"))
        #expect(await labor.web(titel: "Kontakt 5", text: "Ohne Dienst", tag: "chat-5", dienst: nil))
        #expect(labor.zugestellt.count == 3)
        #expect(labor.toene == 3)
        #expect(labor.abgeraeumt.isEmpty)
    }

    @Test func aNativeEventWithoutAWebNoticeShows() async {
        // The page sleeps or does not report the chat.
        let labor = Labor()
        #expect(await labor.nativ(text: "Nur nativ", zeit: 1))
        labor.jetzt += 1
        #expect(await labor.nativ(text: "Noch eine", zeit: 2))
        #expect(labor.zugestellt.count == 2)
        #expect(labor.toene == 2)
    }

    @Test func aReusedTagForANewMessageShows() async {
        // The page names every notice of a chat by the same tag. The second and the third message must show, whether
        // or not the room list reports them too; a tag replaces its earlier notice, as on the web.
        let labor = Labor()
        #expect(await labor.web(text: "Erste"))
        await labor.nativ(text: "Erste", zeit: 1)
        labor.jetzt += 3
        #expect(await labor.web(text: "Zweite"))
        #expect(labor.zugestellt.map(\.content.body) == ["Erste", "Zweite"])
        labor.jetzt += 3
        #expect(await labor.web(text: "Dritte"))
        #expect(labor.zugestellt.map(\.content.body) == ["Erste", "Dritte"])
        #expect(labor.toene == 3)
    }

    @Test func theSameTextTwiceLeavesTwoNotifications() async {
        // „Ok“ and „Ok“: each report meets exactly one from the other way.
        let labor = Labor()
        await labor.web(text: "Ok")
        await labor.web(text: "Ok")
        await labor.nativ(text: "Ok", zeit: 1)
        await labor.nativ(text: "Ok", zeit: 2)
        #expect(labor.zugestellt.count == 2)
        #expect(labor.toene == 2)
        // The first notice was already replaced by the second of the same tag: removed is only what is on screen.
        #expect(labor.abgeraeumt.count == 1)
        // A third „Ok“ only the room list reports is no twin of anything.
        #expect(await labor.nativ(text: "Ok", zeit: 3))
        #expect(labor.zugestellt.count == 3 && labor.toene == 3)
    }

    @Test func aRepeatOnTheSameWayTakesNothingFromTheOtherWay() async {
        // The room list reports its message a second time (row back in the list): the memory keeps it silent, and the
        // page's own second message afterwards still shows.
        let labor = Labor()
        await labor.nativ(text: "Hallo", zeit: 1)
        #expect(await !labor.nativ(text: "Hallo", zeit: 1))
        #expect(await !labor.web(text: "Hallo"))
        #expect(await labor.web(text: "Hallo"))
        #expect(labor.zugestellt.count == 2 && labor.toene == 2)
    }

    @Test func anotherServiceWithTheSameTextIsNoTwin() async {
        let labor = Labor()
        await labor.web(text: "Ok", dienst: "telegram")
        #expect(await labor.nativ(text: "Ok", zeit: 1, dienst: "whatsapp"))
        #expect(labor.zugestellt.count == 2 && labor.toene == 2)
    }

    @Test func aTwinIsOnlyATwinForSeconds() async {
        let labor = Labor()
        await labor.web(text: "Ok")
        labor.jetzt += Doppelweg.textFenster + 1
        #expect(await labor.nativ(text: "Ok", zeit: 1))
        #expect(labor.zugestellt.count == 2 && labor.toene == 2)
    }

    @Test func aGroupMessageThePageWritesWithItsSenderIsATwin() async {
        // The page: title the group, text „Kontakt 3: Hallo zusammen“; the row keeps sender and text apart.
        let labor = Labor()
        await labor.web(titel: "Laborgruppe", text: "Kontakt 3:  Hallo zusammen")
        await labor.nativ(absender: "Kontakt 3", raumName: "Laborgruppe", text: "Hallo zusammen", zeit: 1)
        #expect(labor.zugestellt.count == 1 && labor.toene == 1)
    }

    @Test func aLongTextOneWayCutsIsATwin() async {
        let labor = Labor()
        let lang = String(repeating: "Ein langer Satz ohne Ende. ", count: 12)
        await labor.web(titel: "Kontakt 4", text: String(lang.prefix(80)) + "…")
        await labor.nativ(text: lang, zeit: 1)
        #expect(labor.zugestellt.count == 1 && labor.toene == 1)
    }

    @Test func aHiddenPreviewStillFindsItsTwin() async {
        // „Nachrichtentext in Mitteilungen“ cuts what the banner shows, not what is compared.
        let labor = Labor()
        #expect(await labor.nativ(text: "Geheim", zeit: 1, sichtbar: "Neue Nachricht"))
        #expect(await !labor.web(titel: "Kontakt 4", text: "Geheim"))
        labor.jetzt += 2
        await labor.web(titel: "Kontakt 4", text: "Auch geheim")
        await labor.nativ(text: "Auch geheim", zeit: 2, sichtbar: "Neue Nachricht")
        #expect(labor.zugestellt.map(\.content.body) == ["Neue Nachricht", "Neue Nachricht"])
    }

    @Test func aPhotoBothWaysNameDifferentlyIsATwinByItsChatWithinSeconds() async {
        let labor = Labor()
        await labor.web(text: "📷 Foto")
        labor.jetzt += 0.3
        await labor.nativ(text: "Bild", zeit: 1)
        #expect(labor.zugestellt.count == 1 && labor.toene == 1)
        // Later the same chat's name alone proves nothing.
        await labor.web(text: "📷 Foto")
        labor.jetzt += Doppelweg.namenFenster + 1
        #expect(await labor.nativ(text: "Bild", zeit: 2))
        #expect(labor.zugestellt.count == 3 && labor.toene == 3)
    }

    @Test func aReportTheSystemRefusedIsNoTwin() async {
        // Nothing reached the screen, so the other way's report of the same message must show.
        let labor = Labor()
        struct Abgelehnt: Error {}
        labor.fehler = Abgelehnt()
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(labor.zugestellt.isEmpty)
        #expect(await labor.web(text: "Bis gleich"))
        #expect(labor.zugestellt.count == 1 && labor.toene == 2)
        // The room list may report it again: the refusal released its claim.
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
    }

    @Test func aRefusedReplacementLeavesThePagesNotice() async {
        let labor = Labor()
        struct Abgelehnt: Error {}
        await labor.web(text: "Bis gleich")
        labor.fehler = Abgelehnt()
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(labor.abgeraeumt.isEmpty)
        #expect(labor.zugestellt.map(\.content.body) == ["Bis gleich"])
        #expect(labor.zugestellt.first?.content.userInfo["kind"] as? String == "web")
    }

    @Test func aNewerNoticeUnderTheSameTagIsNotRemoved() async {
        // The page shows its next message under the same tag before the system has answered the replacement.
        let labor = Labor()
        await labor.web(text: "Erste")
        labor.dienst.post(target: .room(labor.raum), source: "Labor · Direkt", title: "Kontakt 7", body: "Erste", thread: labor.raum,
                          canReply: true, kennung: "messingno.erfunden-erste",
                          abgleich: .nativ(dienst: "whatsapp", absender: "Kontakt 7", raum: "Kontakt 7", text: "Erste"))
        await labor.web(text: "Zweite")
        #expect(labor.abgeraeumt.isEmpty)
        #expect(labor.zugestellt.map(\.content.body) == ["Erste", "Zweite"])
    }

    @Test func aPagesNoticeBehindARefusedRoomListReportShowsAfterAll() async throws {
        // The page's notice arrives while the system has not answered the room list's report yet.
        let labor = Labor()
        struct Abgelehnt: Error {}
        labor.haelt = true
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        #expect(await !labor.web(text: "Bis gleich"))
        #expect(labor.anfragen.count == 1)
        await labor.antworte(mit: Abgelehnt())
        #expect(labor.anfragen.count == 2)
        await labor.antworte()
        let bleibt = try #require(labor.zugestellt.first)
        #expect(labor.zugestellt.count == 1)
        #expect(bleibt.content.userInfo["kind"] as? String == "web" && bleibt.content.sound != nil)
    }

    @Test func aPagesNoticeBehindAnAcceptedRoomListReportStaysSilent() async {
        let labor = Labor()
        labor.haelt = true
        await labor.nativ(text: "Bis gleich", zeit: 1)
        await labor.web(text: "Bis gleich")
        await labor.antworte()
        #expect(labor.anfragen.count == 1 && labor.zugestellt.count == 1 && labor.toene == 1)
    }

    @Test func aRepeatAfterARefusedReplacementStillReplaces() async throws {
        // The refusal released the room list's claim, so its next sync reports the message again.
        let labor = Labor()
        struct Abgelehnt: Error {}
        await labor.web(text: "Bis gleich")
        let seite = try #require(labor.zugestellt.first)
        labor.fehler = Abgelehnt()
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        #expect(labor.abgeraeumt == [[seite.identifier]])
        #expect(labor.zugestellt.count == 1 && labor.toene == 1)
        #expect(labor.zugestellt.first?.content.userInfo["kind"] as? String == "room")
    }

    @Test func aRefusedNoticeUnderTheSameTagLeavesTheOlderOneToReplace() async throws {
        // The page's second notice never reached the screen: the first is still what its tag shows.
        let labor = Labor()
        struct Abgelehnt: Error {}
        await labor.web(text: "Erste")
        let seite = try #require(labor.zugestellt.first)
        labor.fehler = Abgelehnt()
        await labor.web(text: "Zweite")
        await labor.nativ(text: "Erste", zeit: 1)
        #expect(labor.abgeraeumt == [[seite.identifier]])
        #expect(labor.zugestellt.count == 1)
        #expect(labor.zugestellt.first?.content.userInfo["kind"] as? String == "room")
    }

    @Test func anOlderReplacementDoesNotRemoveANewerNoticeThatLostItsOwn() async {
        // Two messages of one chat, the page's notices under one tag, and the system answers late: the first
        // replacement must not take the second notice away, whose own replacement is then refused.
        let labor = Labor()
        struct Abgelehnt: Error {}
        await labor.web(text: "Erste")
        labor.haelt = true
        await labor.nativ(text: "Erste", zeit: 1)
        await labor.web(text: "Zweite")
        await labor.nativ(text: "Zweite", zeit: 2)
        await labor.antworte(1)
        await labor.antworte()
        #expect(labor.abgeraeumt.isEmpty)
        await labor.antworte(mit: Abgelehnt())
        #expect(labor.abgeraeumt.isEmpty)
        #expect(labor.zugestellt.map(\.content.body).sorted() == ["Erste", "Zweite"])
        #expect(labor.zugestellt.map { $0.content.userInfo["kind"] as? String }.sorted { ($0 ?? "") < ($1 ?? "") } == ["room", "web"])
    }

    @Test func theLogNamesWayAndKindOfNameButNoContent() async {
        let labor = Labor()
        await labor.web(titel: "Kontakt 7", text: "Streng geheim")
        await labor.nativ(absender: "Kontakt 7", text: "Streng geheim", zeit: 1)
        await labor.nativ(absender: "Kontakt 7", text: "Streng geheim", zeit: 1)
        await labor.nativ(absender: "Kontakt 8", raumName: "Kontakt 8", text: "Anders", zeit: 5)
        await labor.web(text: "Ohne Tag", tag: nil)
        await labor.nativ(absender: "Kontakt 6", raumName: "Kontakt 6", text: "Zuerst nativ", zeit: 6)
        await labor.web(titel: "Kontakt 6", text: "Zuerst nativ", tag: nil)
        labor.dienst.post(target: .room(labor.raum), source: "Labor", title: "Erinnerung", body: "Streng geheim",
                          thread: labor.raum, canReply: false)
        labor.dienst.post(target: .room(labor.raum, eventID: "$e1"), source: "Labor", title: "Kontakt 7 👍", body: "auf Streng geheim",
                          thread: labor.raum, canReply: false, kennung: Mitteilungskennung.fuer(raum: labor.raum, ereignis: "$r1"))
        let ohneKurz = labor.zeilen.map { $0.replacing(#/kurz=\S+/#, with: "kurz=…") }
        #expect(ohneKurz == [
            "mitteilung herkunft=web kennung=web-tag kurz=… ergebnis=gezeigt abgleich=neu",
            "mitteilung herkunft=raum kennung=raumzeit kurz=… ergebnis=ersetzt abgleich=text",
            "mitteilung herkunft=raum kennung=raumzeit kurz=… ergebnis=wiederholung abgleich=ohne",
            "mitteilung herkunft=raum kennung=raumzeit kurz=… ergebnis=gezeigt abgleich=neu",
            "mitteilung herkunft=web kennung=web-ohne kurz=… ergebnis=gezeigt abgleich=nachbar",
            "mitteilung herkunft=raum kennung=raumzeit kurz=… ergebnis=gezeigt abgleich=nachbar",
            "mitteilung herkunft=web kennung=web-ohne kurz=… ergebnis=doppelweg abgleich=text",
            "mitteilung herkunft=raum kennung=ohne kurz=… ergebnis=gezeigt abgleich=ohne",
            "mitteilung herkunft=raum kennung=ereignis kurz=… ergebnis=gezeigt abgleich=ohne",
        ])
        // The same name ends the same way, so a fixed name can be counted.
        #expect(labor.zeilen[1].firstMatch(of: #/kurz=\S+/#)?.output == labor.zeilen[2].firstMatch(of: #/kurz=\S+/#)?.output)
        for wort in ["Kontakt", "geheim", "Labor", "erfunden", labor.raum, labor.konto.uuidString, "chat-7", "whatsapp"] {
            #expect(!labor.zeilen.contains { $0.localizedCaseInsensitiveContains(wort) }, "\(wort) steht im Protokoll")
        }
    }

    @Test func theDailyOverviewIsHandedOverOnlyWhenItChanges() async {
        let labor = Labor()
        // The host's 30 s tick with unchanged numbers.
        for _ in 1 ... 20 { labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "3 Chats ungelesen.") }
        #expect(labor.anfragen.count == 1)
        #expect(labor.entfernt.count == 1)
        labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "4 Chats ungelesen.")
        labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "4 Chats ungelesen.", hour: 19)
        labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "4 Chats ungelesen.", hour: 19)
        #expect(labor.anfragen.count == 3)
        #expect(labor.anfragen.allSatisfy { $0.identifier == "messingno.digest" })
        #expect((labor.anfragen.last?.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour == 19)
        // Cancelled, the same text is a new plan.
        labor.dienst.cancelDailyDigest()
        labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "4 Chats ungelesen.", hour: 19)
        #expect(labor.anfragen.count == 4)
    }

    @Test func aDailyOverviewTheSystemRefusedIsHandedOverAgain() async {
        let labor = Labor()
        struct Abgelehnt: Error {}
        labor.fehler = Abgelehnt()
        labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "3 Chats ungelesen.")
        // The refusal reaches the service on the main actor, after this call.
        await Task.yield()
        for _ in 0 ..< 100 where labor.anfragen.count < 2 {
            labor.dienst.scheduleDailyDigest(title: "Dein Tagesrückblick", body: "3 Chats ungelesen.")
            await Task.yield()
        }
        #expect(labor.anfragen.count == 2)
    }
}

/// A page's notice waits `NotificationService.webAufschub` before it shows (16 Nov 2026): shown at once, the page's
/// notice and the room list's replacement were two banners for one message, and a page that reported one notice twice
/// in a millisecond played two sounds. These tests count banners, every add the system presents, not only what the
/// notification centre holds at the end.
@MainActor
@Suite struct WebAufschubTests {
    @Test func thePageFirstAndTheRoomListSecondIsOneBanner() async throws {
        // The device log's order: the page first, the room list 0.2 s later.
        let labor = Labor(haeltWeb: true)
        #expect(await labor.web(text: "Bis gleich"))
        #expect(labor.anfragen.isEmpty)
        labor.jetzt += 0.2
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        await labor.aufschubVorbei()
        #expect(labor.banner == 1 && labor.toene == 1)
        #expect(labor.abgeraeumt.isEmpty)
        let bleibt = try #require(labor.zugestellt.first)
        #expect(bleibt.content.userInfo["kind"] as? String == "room")
        #expect(bleibt.content.categoryIdentifier == NotificationService.replyCategory)
    }

    @Test func thePageReportingOneNoticeTwiceIsOneBanner() async {
        // 14:14:40.833 and .834: two notices under one tag, no room list report.
        let labor = Labor(haeltWeb: true)
        #expect(await labor.web(text: "Hallo"))
        #expect(await !labor.web(text: "Hallo"))
        await labor.aufschubVorbei()
        #expect(labor.banner == 1 && labor.toene == 1)
        #expect(labor.zugestellt.map(\.content.body) == ["Hallo"])
    }

    @Test func aWebNoticeWithoutATwinShowsAfterItsWait() async {
        let labor = Labor(haeltWeb: true)
        await labor.web(text: "Nur im Web")
        await labor.web(titel: "Kontakt 9", text: "Auch nur im Web", tag: "chat-9")
        #expect(labor.anfragen.isEmpty)
        await labor.aufschubVorbei()
        #expect(labor.zugestellt.map(\.content.body) == ["Nur im Web", "Auch nur im Web"])
        #expect(labor.banner == 2 && labor.toene == 2)
        // The tag shows its next message as before, after its own wait.
        labor.jetzt += 3
        await labor.web(text: "Zweite")
        await labor.aufschubVorbei()
        #expect(labor.zugestellt.map(\.content.body) == ["Auch nur im Web", "Zweite"])
    }

    @Test func theRoomListFirstStaysOneBanner() async {
        let labor = Labor(haeltWeb: true)
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(await !labor.web(text: "Bis gleich"))
        await labor.aufschubVorbei()
        #expect(labor.banner == 1 && labor.toene == 1)
    }

    @Test func tenMessagesInChangingOrderAreTenBanners() async {
        let labor = Labor(haeltWeb: true)
        let texte = ["Hallo", "Ok", "Kommst du?", "Ok", "Fünf", "Sechs", "Sieben", "Acht", "Neun", "Zehn"]
        for (nummer, text) in texte.enumerated() {
            if nummer.isMultiple(of: 3) {
                await labor.nativ(text: text, zeit: TimeInterval(nummer + 1))
                await labor.web(text: text)
            } else {
                await labor.web(text: text)
                await labor.nativ(text: text, zeit: TimeInterval(nummer + 1))
            }
            await labor.aufschubVorbei()
            labor.jetzt += 1.5
        }
        #expect(labor.zugestellt.map(\.content.body) == texte)
        #expect(labor.banner == 10 && labor.toene == 10)
    }

    @Test func aRefusedRoomListReportLetsTheWaitingNoticeShow() async {
        let labor = Labor(haeltWeb: true)
        struct Abgelehnt: Error {}
        labor.haelt = true
        await labor.web(text: "Bis gleich")
        await labor.nativ(text: "Bis gleich", zeit: 1)
        await labor.antworte(mit: Abgelehnt())
        await labor.antworte()
        await labor.aufschubVorbei()
        #expect(labor.zugestellt.map { $0.content.userInfo["kind"] as? String } == ["web"])
        labor.haelt = false
        // The room list's next report of it takes the notice's place, without a second sound.
        #expect(await labor.nativ(text: "Bis gleich", zeit: 1))
        #expect(labor.zugestellt.map { $0.content.userInfo["kind"] as? String } == ["room"])
        #expect(labor.toene == 2)
    }

    @Test func thePagesRepeatAfterTheRoomListStaysSilent() async {
        // The page's second report of its notice comes only after the room list took the notice's place.
        let labor = Labor(haeltWeb: true)
        await labor.web(text: "Hallo")
        await labor.nativ(text: "Hallo", zeit: 1)
        #expect(await !labor.web(text: "Hallo"))
        await labor.aufschubVorbei()
        #expect(labor.banner == 1 && labor.toene == 1)
        // After the wait the tag shows its next notice again.
        labor.jetzt += 3
        #expect(await labor.web(text: "Hallo"))
        await labor.aufschubVorbei()
        #expect(labor.banner == 2)
    }

    @Test func anotherMessageUnderTheWaitingTagTakesItsPlace() async {
        // Two messages of one chat within the wait: the tag shows the newer, and the room list's report of the
        // older, which the page's text no longer names, is a message of its own with sound that removes nothing.
        let labor = Labor(haeltWeb: true)
        await labor.web(text: "Erste")
        labor.jetzt += 0.5
        #expect(await labor.web(text: "Zweite"))
        await labor.aufschubVorbei()
        // Past the name window: within it the chat's name alone pairs them (`Doppelweg`'s ceiling).
        labor.jetzt += Doppelweg.namenFenster + 1
        #expect(await labor.nativ(text: "Erste", zeit: 1))
        #expect(labor.abgeraeumt.isEmpty)
        #expect(labor.zugestellt.map(\.content.body) == ["Zweite", "Erste"])
        #expect(labor.banner == 2 && labor.toene == 2)
    }

    @Test func aRefusedRoomListReportLeavesTheNewerWaitingNoticeAlone() async {
        let labor = Labor(haeltWeb: true)
        struct Abgelehnt: Error {}
        labor.haelt = true
        await labor.web(text: "Erste")
        await labor.nativ(text: "Erste", zeit: 1)
        await labor.web(text: "Zweite")
        await labor.antworte(mit: Abgelehnt())
        // The pushed-aside first notice does not show beside the waiting second one.
        #expect(labor.anfragen.count == 1)
        labor.haelt = false
        await labor.aufschubVorbei()
        #expect(labor.zugestellt.map(\.content.body) == ["Zweite"])
        #expect(labor.banner == 2 && labor.toene == 2)
    }

    @Test func aRoomListReportLaterThanTheWaitReplacesWithoutABanner() async throws {
        // Later than `webAufschub` the page's notice is up: the room list's report takes its place in the list only,
        // without a second banner or sound, and keeps the reply field.
        let labor = Labor(haeltWeb: true)
        await labor.web(text: "Bis gleich")
        await labor.aufschubVorbei()
        labor.jetzt += 2.5
        await labor.nativ(text: "Bis gleich", zeit: 1)
        #expect(labor.zugestellt.count == 1 && labor.toene == 1 && labor.banner == 1)
        let bleibt = try #require(labor.zugestellt.first)
        #expect(bleibt.content.userInfo["kind"] as? String == "room")
        #expect(bleibt.content.interruptionLevel == .passive)
        #expect(bleibt.content.categoryIdentifier == NotificationService.replyCategory)
    }

    @Test func aNewMessageIsNeverPassive() async {
        let labor = Labor(haeltWeb: true)
        await labor.nativ(text: "Nur nativ", zeit: 1)
        await labor.web(titel: "Kontakt 9", text: "Nur im Web", tag: "chat-9")
        await labor.aufschubVorbei()
        #expect(labor.anfragen.allSatisfy { $0.content.interruptionLevel != .passive })
    }

    @Test func aPageWithoutABridgeFoldsItsRepeatToo() async {
        let labor = Labor(haeltWeb: true)
        await labor.web(titel: "Kontakt 5", text: "Ohne Dienst", tag: "chat-5", dienst: nil)
        #expect(await !labor.web(titel: "Kontakt 5", text: "Ohne Dienst", tag: "chat-5", dienst: nil))
        await labor.aufschubVorbei()
        #expect(labor.banner == 1 && labor.toene == 1)
    }

    @Test func theLogNamesTheWait() async {
        let labor = Labor(haeltWeb: true)
        await labor.web(text: "Streng geheim")
        await labor.web(text: "Streng geheim")
        await labor.nativ(text: "Streng geheim", zeit: 1)
        await labor.web(titel: "Kontakt 9", text: "Anders", tag: "chat-9")
        await labor.aufschubVorbei()
        let ohneKurz = labor.zeilen.map { $0.replacing(#/kurz=\S+/#, with: "kurz=…") }
        #expect(ohneKurz == [
            "mitteilung herkunft=web kennung=web-tag kurz=… ergebnis=gehalten abgleich=neu",
            "mitteilung herkunft=web kennung=web-tag kurz=… ergebnis=zusammengefasst abgleich=ohne",
            "mitteilung herkunft=raum kennung=raumzeit kurz=… ergebnis=vorweg abgleich=text",
            "mitteilung herkunft=web kennung=web-tag kurz=… ergebnis=gehalten abgleich=neu",
            "mitteilung herkunft=web kennung=web-tag kurz=… ergebnis=gezeigt abgleich=ohne",
        ])
    }
}
