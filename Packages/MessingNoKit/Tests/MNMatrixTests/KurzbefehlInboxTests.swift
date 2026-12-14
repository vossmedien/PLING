import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// A-40: what the App Intents do with the real inbox model, invented rooms, no session and no network.
@Suite @MainActor struct KurzbefehlInboxTests {
    private let name = Testsuite.name("messingno.kurzbefehle")

    private func inbox(_ konto: String = "@ich:hs.invalid") -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: konto, deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-kurz-\(UUID().uuidString)"),
                          defaults: Testsuite.defaults(name: name),
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    private func raum(_ id: String, unread: Int) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Anna", network: .whatsapp, preview: "Erfunden", unread: unread)
        room.timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        room.unreadOnServer = unread
        return room
    }

    @Test func gelesenNurInPlingLeertDenZaehlerOhneSitzung() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        inbox.quittungsServerTransport = Laborserver(neueste: []).transport
        inbox.leiheTransport = { false }
        inbox.show([raum("!wa-anna", unread: 3)])
        #expect(inbox.badgeChats.map(\.id) == ["!wa-anna"])
        // No SDK room exists here: a receipt path would fail. The local path succeeds, so no request was needed.
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna"))
        #expect(inbox.badgeChats.isEmpty)
        #expect(await !inbox.markiereNurInPlingGelesen("!gibt-es-nicht"))
    }

    /// 8.11.2026: read on the iPhone only in Pling, the Mac kept the chat under "Neu". A silent read tells the
    /// account's server with a private receipt, so every own device counts 0; the service still learns nothing.
    /// Review L1: the receipt runs inside the client borrow; Review L2: it names exactly the event the caller read.
    @Test func gelesenNurInPlingQuittiertPrivatGenauDasGeleseneEreignisImGeliehenenClient() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        var privat: [String] = []
        var leihen = 0
        inbox.privateQuittungTransport = { raum, ereignis in privat.append("\(raum)|\(ereignis)"); return true }
        inbox.leiheTransport = { leihen += 1; return true }
        inbox.quittungsServerTransport = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")]).transport
        inbox.show([raum("!wa-anna", unread: 3)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["!wa-anna|$vorgelesen"], "die eigenen Geräte erfahren es über m.read.private")
        #expect(leihen == 1, "die Quittung läuft im geliehenen Client, kein freier Task")
        #expect(inbox.vorgemerkteQuittungen.isEmpty)
        #expect(inbox.badgeChats.isEmpty)
        // An unknown room is no read at all: no receipt either.
        #expect(await !inbox.markiereNurInPlingGelesen("!gibt-es-nicht", bis: "$x"))
        #expect(privat == ["!wa-anna|$vorgelesen"])
    }

    /// Review L2: a message that arrives after Siri read the chat aloud stays unread on the other devices. The receipt
    /// names the read message, never "the newest at send time"; and since tuwunel clears the whole count on any
    /// receipt, one whose message is no longer the newest is left out altogether.
    @Test func neueNachrichtNachDemVorlesenBleibtUngelesen() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        var privat: [String] = []
        let server = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")])
        inbox.privateQuittungTransport = { _, ereignis in privat.append(ereignis); return true }
        inbox.quittungsServerTransport = server.transport
        inbox.show([raum("!wa-anna", unread: 2)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["$vorgelesen"], "genau die vorgelesene Nachricht, solange sie die neueste ist")

        // An own message after the read-out leaves nothing foreign unheard (Review W4 N3): still marked.
        server.setze(neueste: [("$eigen", "@ich:hs.invalid"), ("$vorgelesen", "@anna:hs.invalid")])
        inbox.show([raum("!wa-anna", unread: 1)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["$vorgelesen", "$vorgelesen"])

        // A newer message ($neu) arrived after the read-out: nothing is marked, no device and no server counts it read.
        privat = ["$vorgelesen"]
        inbox.show([raum("!wa-anna", unread: 3)])
        server.setze(neueste: [("$neu", "@anna:hs.invalid"), ("$vorgelesen", "@anna:hs.invalid")])
        #expect(await !inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        #expect(privat == ["$vorgelesen"], "keine Quittung, die die neue Nachricht mitnähme")
        #expect(inbox.badgeChats.map(\.id) == ["!wa-anna"], "bleibt auch hier ungelesen")

        // Noted earlier and sent only now, after a newer message: left out and dropped.
        inbox.vorgemerkteQuittungen = ["!wa-anna": "$vorgelesen"]
        await inbox.sendeVorgemerkteQuittungen()
        #expect(privat == ["$vorgelesen"])
        #expect(inbox.vorgemerkteQuittungen.isEmpty, "verworfen, nicht für später aufgehoben")
    }

    /// Review L1: without background time left the receipt is noted, survives a restart and goes out exactly once on
    /// the next return to the front.
    @Test func ohneHintergrundzeitWirdDieQuittungVorgemerktUndImVordergrundGesendet() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        var privat: [String] = []
        inbox.privateQuittungTransport = { raum, ereignis in privat.append("\(raum)|\(ereignis)"); return true }
        inbox.leiheTransport = { false }  // the window ran out before the work could run
        inbox.quittungsServerTransport = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")]).transport
        inbox.show([raum("!wa-anna", unread: 3)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat.isEmpty)
        #expect(inbox.badgeChats.isEmpty, "lokal sofort gelesen")
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"])

        let neu = self.inbox()  // same defaults: the note survives a restart
        #expect(neu.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"])
        var gesendet: [String] = []
        neu.privateQuittungTransport = { raum, ereignis in gesendet.append("\(raum)|\(ereignis)"); return true }
        neu.leiheTransport = { true }
        neu.quittungsServerTransport = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")]).transport
        neu.show([raum("!wa-anna", unread: 0)])
        await neu.appImVordergrund()
        await neu.appImVordergrund()  // a second front while the first send runs: no second receipt (Review W4 N2)
        await neu.quittungslaufAbwarten()
        #expect(gesendet == ["!wa-anna|$vorgelesen"])
        #expect(neu.vorgemerkteQuittungen.isEmpty)
        await neu.appImVordergrund()
        await neu.quittungslaufAbwarten()
        #expect(gesendet == ["!wa-anna|$vorgelesen"], "genau einmal")
    }

    // MARK: - Review W4 Paket A (M1–M3)

    /// Review W4 M1: on the iPhone in the background the sync is stopped and Siri reads through its own `/messages`,
    /// so the local timeline still ends at an older message. The check "nothing new since the read-out" asks the
    /// server; Siri marks, a noted receipt goes out in front, and the shortcut confirms the server's newest message.
    @Test func veralteteTimelineHaeltDenLesestandNichtAuf() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        // The server already has the read-out message; the local timeline (no SDK room here) knows nothing of it.
        let server = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid"), ("$alt", "@anna:hs.invalid")])
        var privat: [String] = []
        inbox.quittungsServerTransport = server.transport
        inbox.privateQuittungTransport = { _, ereignis in privat.append(ereignis); return true }
        inbox.leiheTransport = { true }
        inbox.show([raum("!wa-anna", unread: 2)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"), "Siri markiert")
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["$vorgelesen"])
        #expect(inbox.badgeChats.isEmpty)

        // Noted without background time, sent in front while the timeline still lags: not dropped as "overtaken".
        var leihe = false
        inbox.leiheTransport = { leihe }
        inbox.show([raum("!wa-anna", unread: 1)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"])
        leihe = true
        await inbox.appImVordergrund()
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["$vorgelesen", "$vorgelesen"], "die Vormerkung geht im Vordergrund hinaus")
        #expect(inbox.vorgemerkteQuittungen.isEmpty)

        // The shortcut read nothing: it confirms the server's newest message, never the stale local one.
        server.setze(neueste: [("$y", "@anna:hs.invalid"), ("$vorgelesen", "@anna:hs.invalid")])
        inbox.show([raum("!wa-anna", unread: 1)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: nil))
        await inbox.quittungslaufAbwarten()
        #expect(privat.last == "$y")

        // A foreign message after the read-out on the server: nothing is marked, even though the local timeline
        // does not know it either.
        server.setze(neueste: [("$neu", "@anna:hs.invalid"), ("$vorgelesen", "@anna:hs.invalid")])
        inbox.show([raum("!wa-anna", unread: 2)])
        let vorher = privat
        #expect(await !inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat == vorher)
        #expect(inbox.badgeChats.map(\.id) == ["!wa-anna"])
    }

    /// Review W4 M2: a note belongs to the account that read. A sign-out while the look-up runs writes nothing back,
    /// another account never sends it, and a room that is gone (left, refused by the server) is dropped.
    @Test func vormerkungGehoertDemKontoUndRaeumtSichAuf() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        var privat: [String] = []
        inbox.privateQuittungTransport = { raum, ereignis in privat.append("\(raum)|\(ereignis)"); return true }
        inbox.leiheTransport = { true }
        let server = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")])
        server.waehrendAbruf = { await MainActor.run { inbox.clearAccountData() } }
        inbox.quittungsServerTransport = server.transport
        inbox.show([raum("!wa-anna", unread: 2)])
        _ = await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen")
        await inbox.quittungslaufAbwarten()
        #expect(inbox.vorgemerkteQuittungen.isEmpty, "nach dem Abmelden wird nichts zurückgeschrieben")
        #expect(privat.isEmpty, "nichts geht nach dem Abmelden hinaus")

        // Noted by account A, the app later signed in as B on the same defaults: B never sends it.
        let a = self.inbox("@a:hs.invalid")
        a.leiheTransport = { false }
        a.quittungsServerTransport = Laborserver(neueste: [("$a", "@anna:hs.invalid")]).transport
        a.show([raum("!wa-anna", unread: 1)])
        #expect(await a.markiereNurInPlingGelesen("!wa-anna", bis: "$a"))
        await a.quittungslaufAbwarten()
        #expect(a.vorgemerkteQuittungen == ["!wa-anna": "$a"])
        let b = self.inbox("@b:hs.invalid")
        var vonB: [String] = []
        b.privateQuittungTransport = { raum, ereignis in vonB.append("\(raum)|\(ereignis)"); return true }
        b.leiheTransport = { true }
        b.quittungsServerTransport = Laborserver(neueste: [("$a", "@anna:hs.invalid")]).transport
        b.show([raum("!wa-anna", unread: 1)])
        #expect(b.vorgemerkteQuittungen.isEmpty)
        await b.appImVordergrund()
        await b.quittungslaufAbwarten()
        #expect(vonB.isEmpty, "die Vormerkung von A geht nie mit Bs Token hinaus")

        // A room that left the list, and one the server refuses (403): both dropped, not retried forever.
        let c = self.inbox("@c:hs.invalid")
        var vonC: [String] = []
        c.privateQuittungTransport = { raum, ereignis in vonC.append("\(raum)|\(ereignis)"); return true }
        c.leiheTransport = { true }
        let verweigert = Laborserver(neueste: [("$x", "@anna:hs.invalid")])
        verweigert.status = 403
        c.quittungsServerTransport = verweigert.transport
        c.show([raum("!wa-anna", unread: 0), raum("!tg-bob", unread: 0)])
        c.vorgemerkteQuittungen = ["!weg": "$x", "!tg-bob": "$x"]
        await c.appImVordergrund()
        await c.quittungslaufAbwarten()
        #expect(vonC.isEmpty)
        #expect(c.vorgemerkteQuittungen.isEmpty, "verlassen und verweigert werden verworfen")
    }

    /// Review W4 M3: Siri and the shortcut never wait without a deadline. With the server hanging, the read returns
    /// within the step's time, the chat is read here and the receipt stays noted for later.
    @Test func stillesLesenWartetNieLaengerAlsSeineFrist() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        // The server never answers. The check is no wall-clock bound (the main actor is shared with the parallel
        // suite): the read returns without the server's answer and without waiting for the receipt.
        let server = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")])
        server.haengt = true
        var quittungen = 0
        inbox.quittungsServerTransport = server.transport
        inbox.privateQuittungTransport = { _, _ in quittungen += 1; return false }
        inbox.leiheTransport = { true }
        inbox.stillesLesenFrist = .milliseconds(300)
        inbox.show([raum("!wa-anna", unread: 2)])
        let gelesen = await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen")
        #expect(gelesen)
        #expect(server.beantwortet == 0, "Siri wartet nicht auf den Server")
        #expect(quittungen == 0, "Siri wartet nicht auf die Quittung")
        #expect(inbox.badgeChats.isEmpty, "lokal sofort gelesen")
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"], "was in der Frist nicht klappt, bleibt vorgemerkt")
        inbox.leiheTransport = { false }  // the background window is over before the late send could run
        await inbox.quittungslaufAbwarten()
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"])
    }

    /// Nachreview A N1: a receipt that hangs (the SDK call has no deadline of its own) must not hold the chain of
    /// sends until the app restarts. After `quittungsSendefrist` it stays noted and the next run goes out.
    @Test(.timeLimit(.minutes(1))) func haengendeQuittungHaeltDieKetteNichtAuf() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        let (haken, loese) = AsyncStream<Void>.makeStream()
        var versuche = 0
        // Hangs until the test releases it, also when its task is cancelled (like an FFI call that ignores it).
        inbox.privateQuittungTransport = { _, _ in
            versuche += 1
            await Task { for await _ in haken {} }.value
            return true
        }
        inbox.leiheTransport = { true }
        inbox.quittungsServerTransport = Laborserver(neueste: [("$vorgelesen", "@anna:hs.invalid")]).transport
        inbox.quittungsSendefrist = .milliseconds(200)
        inbox.show([raum("!wa-anna", unread: 2)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(versuche == 1)
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"], "nach der Frist bleibt sie vorgemerkt")

        // The chain is free again: the next run sends it.
        var gesendet: [String] = []
        inbox.privateQuittungTransport = { _, ereignis in gesendet.append(ereignis); return true }
        await inbox.appImVordergrund()
        await inbox.quittungslaufAbwarten()
        #expect(gesendet == ["$vorgelesen"])
        #expect(inbox.vorgemerkteQuittungen.isEmpty)
        loese.finish()
    }

    /// Nachreview A N3: a page the filter empties completely (edits, deletions) proves nothing about newer messages.
    /// It counts as unknown: read here, noted, and no receipt that tuwunel would widen to the whole room.
    @Test func leereSeiteNachDemFilterGiltAlsUnbekannt() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        var privat: [String] = []
        inbox.privateQuittungTransport = { _, ereignis in privat.append(ereignis); return true }
        inbox.leiheTransport = { true }
        inbox.quittungsServerTransport = Laborserver(neueste: []).transport
        inbox.show([raum("!wa-anna", unread: 2)])
        #expect(await inbox.markiereNurInPlingGelesen("!wa-anna", bis: "$vorgelesen"))
        await inbox.quittungslaufAbwarten()
        #expect(privat.isEmpty, "keine Quittung ohne Beleg vom Server")
        #expect(inbox.badgeChats.isEmpty, "lokal gelesen")
        #expect(inbox.vorgemerkteQuittungen == ["!wa-anna": "$vorgelesen"], "vorgemerkt für die nächste Prüfung")
    }

    /// Review W4 M2: the notes are bounded, by count and by age.
    @Test func vormerkungenSindBegrenzt() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        let jetzt = Date()
        for i in 0..<(InboxModel.vormerkungenHoechstens + 5) {
            inbox.notiereQuittung(raum: "!r\(i)", ereignis: "$e\(i)", seit: jetzt.addingTimeInterval(Double(i)))
        }
        #expect(inbox.vorgemerkteQuittungen.count == InboxModel.vormerkungenHoechstens)
        #expect(inbox.vorgemerkteQuittungen["!r0"] == nil, "die ältesten fallen zuerst")
        inbox.notiereQuittung(raum: "!alt", ereignis: "$alt",
                              seit: jetzt.addingTimeInterval(-InboxModel.vormerkungHoechstensAlter - 60))
        #expect(inbox.vorgemerkteQuittungen["!alt"] == nil, "zu alt, verworfen")
    }

    @Test func sendenInUnbekanntenRaumMeldetFehlschlag() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        #expect(await inbox.send("Hallo", toRoom: "!gibt-es-nicht") == false)
    }

    /// Review S1: the open chat cannot send (no timeline here, as when the server is gone). The shortcut must hear
    /// the failure instead of „Gesendet“, and the reply the user started in that chat stays untouched.
    @Test func sendenInDenOffenenChatMeldetFehlschlagUndLaesstDieAntwortStehen() async {
        defer { Testsuite.entferne(name) }
        let inbox = inbox()
        let anna = raum("!wa-anna", unread: 0)
        inbox.show([anna])
        inbox.selectRoom(id: anna.id)
        inbox.labSeedConversation(roomID: anna.id, summary: anna, rows: [])
        #expect(inbox.selectedRoomID == anna.id)
        let conversation = try! #require(inbox.conversation)
        let zitat = ChatMessage(id: "alt", eventID: "$alt", senderID: "@anna:hs.invalid", senderName: "Anna",
                                body: "Erfundene Frage", kind: .text, timestamp: Date(timeIntervalSince1970: 1),
                                isOwn: false, sendState: .sent)
        conversation.replyingTo = zitat
        #expect(await inbox.send("Hallo", toRoom: anna.id) == false)
        #expect(conversation.replyingTo?.eventID == "$alt")
        #expect(await conversation.send("Hallo") == false)
    }
}

/// An invented homeserver for a silent read: `/messages` answers with the newest events (newest first), the
/// hand-written receipt with `status`. Nothing leaves the process.
final class Laborserver: @unchecked Sendable {
    private let sperre = NSLock()
    private var neueste: [(String, String)]
    var status = 200
    /// Never answers; the request ends only when its task is cancelled.
    var haengt = false
    var waehrendAbruf: (@Sendable () async -> Void)?

    init(neueste: [(String, String)]) { self.neueste = neueste }

    private var antworten = 0

    func setze(neueste: [(String, String)]) { sperre.withLock { self.neueste = neueste } }
    /// Requests this server answered; a request cancelled while it waited does not count.
    var beantwortet: Int { sperre.withLock { antworten } }

    var transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) {
        { [self] request in
            if haengt {
                for await _ in AsyncStream<Void> { _ in } {}  // ends on cancellation
                throw CancellationError()
            }
            if let waehrendAbruf { await waehrendAbruf() }
            let url = try #require(request.url)
            let chunk = sperre.withLock { neueste }.enumerated().map { index, paar in
                ["event_id": paar.0, "sender": paar.1, "type": "m.room.message",
                 "origin_server_ts": 1_700_000_000_000 - index, "content": ["msgtype": "m.text", "body": "Erfunden"]]
                    as [String: Any]
            }
            let body = url.path.contains("/messages") ? ["chunk": chunk] as [String: Any] : [:]
            sperre.withLock { antworten += 1 }
            let antwort = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (try JSONSerialization.data(withJSONObject: body), antwort)
        }
    }
}
