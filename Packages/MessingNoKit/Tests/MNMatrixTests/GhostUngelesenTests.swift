import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Review K2: a message under the ghost of the user's own login (`Eigenschaft`) is the user's own, also for the unread
/// count. Invented account, ghosts and rooms; the server is `Laborserver`.
@Suite @MainActor struct GhostUngelesenTests {
    private let ich = "@ich:hs.invalid"
    private let ghost = "@telegram_123456789:hs.invalid"
    private let zweiterGhost = "@whatsapp_4915550000001:hs.invalid"
    private let anna = "@telegram_987654321:hs.invalid"
    private let bert = "@telegram_555:hs.invalid"
    private let zeit = Date(timeIntervalSince1970: 1_700_000_000)
    private var ghosts: Set<String> { [ghost, zweiterGhost] }
    private let name = Testsuite.name("messingno.ghost-ungelesen")

    /// A row as `InboxModel.summary` builds it from the SDK's raw counts.
    private func raum(_ id: String = "!tg-anna", zuletzt sender: String, nachrichten: Int, server: Int,
                      erwaehnt: Int = 0, gruppe: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Erfunden", network: .telegram, preview: "Erfunden", timestamp: zeit,
                               unread: max(nachrichten, server), mentions: erwaehnt, isDirect: !gruppe)
        room.isGroup = gruppe
        room.unreadMessages = nachrichten
        room.unreadOnServer = server
        room.lastSenderID = sender
        return room
    }

    /// The rest of the refresh after the rule: the mode derives `unread`, the badges read the row.
    private func nachRefresh(_ room: RoomSummary, stand: GhostLesestand.Stand? = nil)
        -> (room: RoomSummary, pruefung: GhostLesestand.Pruefung) {
        var room = room
        let pruefung = GhostLesestand.anwenden(to: &room, eigeneGhosts: ghosts, stand: stand)
        InboxModel.applyUnreadMode(to: &room, policy: nil)
        return (room, pruefung)
    }

    private func seite(_ paare: [(String, String)]) -> [LastMessagePage.Event] {
        paare.map { LastMessagePage.Event(id: $0.0, sender: $0.1) }
    }

    private func badge(_ room: RoomSummary) -> Int { BadgeRule.count(for: room, snoozed: { _ in false }) }

    // MARK: nur Ghost nach dem Lesestand

    @Test func nurGhostNachDemLesestandIstGelesen() {
        let (room, pruefung) = nachRefresh(raum(zuletzt: ghost, nachrichten: 1, server: 1))
        #expect(!room.hasUnread, "kein Ungelesen-Filter")
        #expect(room.badgeUnread == 0 && room.rowUnread == 0, "keine Zahl in der Zeile")
        #expect(!room.isNew, "nicht in „Neu“")
        #expect(badge(room) == 0, "nicht im Dock- und Statusleistenzähler")
        #expect(room.isOwnLast, "die neueste Nachricht ist die eigene: keine Mitteilung")
        // The server still counts it: asked once for the receipt that brings it to zero there too.
        #expect(pruefung == .noetig(gemeldet: 1))
        let auswertung = GhostLesestand.auswerten(seite([("$ghost", ghost), ("$alt", anna)]), gemeldet: 1,
                                                  eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(auswertung == .init(fremde: 0, ghostEreignis: "$ghost"))
        let gefragt = nachRefresh(raum(zuletzt: ghost, nachrichten: 1, server: 1),
                                  stand: .init(gemeldet: 1, zeit: zeit, fremde: 0))
        #expect(gefragt.pruefung == .keine, "einmal je Zählerstand, nicht bei jedem Sync")
        #expect(gefragt.room.badgeUnread == 0)
    }

    /// The explicit "mark unread" of the user is a choice, not a count: it stays.
    @Test func manuellUngelesenBleibtTrotzGhost() {
        var room = raum(zuletzt: ghost, nachrichten: 1, server: 1)
        room.isMarkedUnread = true
        #expect(nachRefresh(room).room.hasUnread)
    }

    // MARK: Ghost plus fremde Nachricht

    @Test func ghostPlusFremdeNachrichtZaehltNurDieFremde() {
        // Read up to "$alt"; then the user wrote on the phone ("$ghost"), then Anna answered ("$anna").
        let roh = raum(zuletzt: anna, nachrichten: 2, server: 2)
        let vorher = nachRefresh(roh)
        #expect(vorher.pruefung == .noetig(gemeldet: 2), "zwei gemeldet, eine davon kann eigen sein")
        let auswertung = GhostLesestand.auswerten(seite([("$anna", anna), ("$ghost", ghost), ("$alt", anna)]),
                                                  gemeldet: 2, eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(auswertung == .init(fremde: 1, ghostEreignis: nil), "keine Quittung: Annas Nachricht ist ungelesen")
        let nachher = nachRefresh(roh, stand: .init(gemeldet: 2, zeit: zeit, fremde: auswertung?.fremde ?? 2))
        #expect(nachher.room.hasUnread && nachher.room.isNew)
        #expect(nachher.room.badgeUnread == 1 && badge(nachher.room) == 1, "genau die fremde Nachricht")
        #expect(nachher.pruefung == .keine)
        // After the ghost's receipt the server counts from the ghost on: one, newest foreign, nothing to ask.
        let nachQuittung = nachRefresh(raum(zuletzt: anna, nachrichten: 1, server: 1))
        #expect(nachQuittung.pruefung == .keine && nachQuittung.room.badgeUnread == 1)
        // A newer message changes the count: the old answer no longer applies.
        let neu = nachRefresh(raum(zuletzt: anna, nachrichten: 3, server: 3), stand: .init(gemeldet: 2, zeit: zeit, fremde: 1))
        #expect(neu.pruefung == .noetig(gemeldet: 3))
    }

    /// Without an own message in reach the page proves no read position: the reported count stands, never more.
    @Test func ohneEigeneNachrichtBleibtDieGemeldeteZahl() {
        let nurFremd = GhostLesestand.auswerten(seite([("$b", bert), ("$a", anna)]), gemeldet: 5,
                                                eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(nurFremd == .init(fremde: 5, ghostEreignis: nil))
        #expect(GhostLesestand.auswerten([], gemeldet: 2, eigeneKennung: ich, eigeneGhosts: ghosts) == nil)
        // An own Matrix message behind the foreign ones also ends the count; it needs no receipt from here.
        let eigen = GhostLesestand.auswerten(seite([("$a", anna), ("$ich", ich)]), gemeldet: 2,
                                             eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(eigen == .init(fremde: 1, ghostEreignis: nil))
    }

    // MARK: mehrere Ghosts

    @Test func mehrereGhostsZaehlenNicht() {
        // Two own messages from two own logins in a row, nothing after them.
        let (room, _) = nachRefresh(raum(zuletzt: zweiterGhost, nachrichten: 3, server: 3))
        #expect(room.badgeUnread == 0 && !room.isNew && badge(room) == 0)
        let zuletzt = GhostLesestand.auswerten(seite([("$g2", zweiterGhost), ("$g1", ghost), ("$a", anna)]),
                                               gemeldet: 3, eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(zuletzt == .init(fremde: 0, ghostEreignis: "$g2"), "die Quittung geht auf die neueste")
        // Foreign messages after several ghosts count from the newest ghost on.
        let danach = GhostLesestand.auswerten(seite([("$b", bert), ("$a", anna), ("$g2", ghost), ("$g1", ghost),
                                                     ("$alt", anna)]),
                                              gemeldet: 5, eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(danach == .init(fremde: 2, ghostEreignis: nil))
    }

    // MARK: Ghost im Gruppenchat

    @Test func ghostImGruppenchat() {
        // A group reports its unread often only as the server count (thread replies); the user's ghost wrote last.
        let gelesen = nachRefresh(raum("!tg-gruppe", zuletzt: ghost, nachrichten: 0, server: 2, erwaehnt: 1, gruppe: true))
        #expect(gelesen.room.badgeUnread == 0 && badge(gelesen.room) == 0 && !gelesen.room.isNew)
        #expect(gelesen.room.mentions == 0, "eine Erwähnung vor der eigenen Nachricht ist gelesen")
        // Another member is a ghost of the same bridge, but not of the user's login: foreign.
        let fremd = nachRefresh(raum("!tg-gruppe", zuletzt: bert, nachrichten: 1, server: 1, gruppe: true))
        #expect(fremd.room.badgeUnread == 1 && badge(fremd.room) == 1 && fremd.pruefung == .keine)
        let auswertung = GhostLesestand.auswerten(seite([("$b", bert), ("$ghost", ghost), ("$a", anna)]),
                                                  gemeldet: 3, eigeneKennung: ich, eigeneGhosts: ghosts)
        #expect(auswertung == .init(fremde: 1, ghostEreignis: nil))
    }

    /// The silent read's server check sees an own ghost after the read message as the user's own, not as news.
    @Test func serverstandZaehltEigenenGhostNichtAlsNeu() {
        let events = seite([("$ghost", ghost), ("$gelesen", anna)])
        #expect(InboxModel.stand(events, gelesen: "$gelesen", eigen: ich, ghosts: ghosts) == .neuestes("$gelesen"))
        #expect(InboxModel.stand(seite([("$b", bert), ("$gelesen", anna)]), gelesen: "$gelesen", eigen: ich,
                                 ghosts: ghosts) == .neuer)
    }

    // MARK: Lesestand über Geräte

    /// The ghost's newest message gets a private receipt, so the server count and the other device reach zero as well.
    /// A foreign message after the ghost gets none: tuwunel would clear the whole count with it.
    /// An inbox on the lab server, signed in as the invented account, with short ceilings for the look-ups.
    private func machInbox(_ geteilt: SharedExtensionSession = SharedExtensionSession(keychain: MemoryExtensionKeychain()))
        -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: ich, deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        let inbox = InboxModel(store: MemorySessionStore(session),
                               dataDirectory: FileManager.default.temporaryDirectory
                                   .appendingPathComponent("mn-ghost-\(UUID().uuidString)"),
                               defaults: Testsuite.defaults(name: name),
                               extensionSession: geteilt,
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        inbox.ghostStaffel = .zero
        inbox.ghostWiederholungen = [.milliseconds(10), .milliseconds(10)]
        inbox.ghostEntprellung = .milliseconds(10)
        return inbox
    }

    @Test func ghostZuletztQuittiertPrivatFuerAlleGeraete() async throws {
        defer { Testsuite.entferne(name) }
        let geteilt = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        geteilt.saveBadge(.init(count: 0, rooms: [], status: [],
                                gesenkt: ["!tg-anna": .init(zahl: 0, server: 1), "!tg-bert": .init(zahl: 1, server: 2)]))
        let inbox = machInbox(geteilt)
        var privat: [String] = []
        inbox.privateQuittungTransport = { raum, ereignis in privat.append("\(raum)|\(ereignis)"); return true }
        inbox.leiheTransport = { true }
        let server = Laborserver(neueste: [("$ghost", ghost), ("$alt", anna)])
        inbox.quittungsServerTransport = server.transport
        inbox.show([raum(zuletzt: ghost, nachrichten: 1, server: 1)])

        let erste = try #require(inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 1, zeit: zeit, ghosts: ghosts))
        await erste.value
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["!tg-anna|$ghost"])
        #expect(inbox.ghostStaende["!tg-anna"] == .init(gemeldet: 1, zeit: zeit, fremde: 0))
        // The server counts from the receipt on: the saved lowering of this room is gone, the other room keeps its own.
        #expect(geteilt.badge()?.gesenkt == ["!tg-bert": .init(zahl: 1, server: 2)])

        server.setze(neueste: [("$anna", anna), ("$ghost", ghost), ("$alt", anna)])
        let zweite = try #require(inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 2, zeit: zeit, ghosts: ghosts))
        await zweite.value
        await inbox.quittungslaufAbwarten()
        #expect(privat == ["!tg-anna|$ghost"], "keine weitere Quittung, Annas Nachricht bleibt überall ungelesen")
        #expect(inbox.ghostStaende["!tg-anna"]?.fremde == 1)
    }

    // MARK: N1 – Quittung nie über eine danach eingetroffene Nachricht

    /// The ghost is the newest at the first look; a foreign message arrives before the receipt goes out. The second
    /// look sees it and drops the receipt: nothing is sent, no later message is read anywhere.
    @Test func quittungNieUeberEineDanachEingetroffeneNachricht() async throws {
        defer { Testsuite.entferne(name) }
        let inbox = machInbox()
        let privat = Liste()
        inbox.privateQuittungTransport = { raum, ereignis in privat.add("\(raum)|\(ereignis)"); return true }
        inbox.leiheTransport = { true }
        let server = Laborserver(neueste: [("$ghost", ghost), ("$alt", anna)])
        let abrufe = Liste()
        let anna = anna, ghost = ghost
        server.waehrendAbruf = { [server] in
            // The second request is the check right before the receipt: Anna answered in between.
            if abrufe.add("abruf") == 2 { server.setze(neueste: [("$anna", anna), ("$ghost", ghost), ("$alt", anna)]) }
        }
        inbox.quittungsServerTransport = server.transport
        inbox.show([raum(zuletzt: ghost, nachrichten: 1, server: 1)])

        let pruefung = try #require(inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 1, zeit: zeit, ghosts: ghosts))
        await pruefung.value
        await inbox.quittungslaufAbwarten()
        #expect(abrufe.werte.count == 2, "Lesestand und Prüfung vor der Quittung")
        #expect(privat.werte.isEmpty, "keine Quittung, Annas Nachricht bleibt ungelesen")
        #expect(inbox.vorgemerkteQuittungen.isEmpty, "die überholte Quittung ist verworfen")
    }

    // MARK: M1 – Badge der NSE wie in der App

    /// The count-only push reads the server's raw per-room counts. The app counts the ghost room lower and leaves both
    /// numbers in the badge state; the extension takes the minimum. App 1, server 2: badge 1.
    @Test func nseBadgeNimmtJeRaumDieGesenkteZahl() throws {
        let (room, _) = nachRefresh(raum(zuletzt: anna, nachrichten: 2, server: 2),
                                    stand: .init(gemeldet: 2, zeit: zeit, fremde: 1))
        #expect(room.badgeUnread == 1 && room.ghostServerZahl == 2)
        var anderer = raum("!tg-bert", zuletzt: bert, nachrichten: 3, server: 3)
        InboxModel.applyUnreadMode(to: &anderer, policy: nil)
        let zustand = BadgeRule.state([room, anderer], snoozed: { _ in false })
        #expect(zustand.count == 4)
        #expect(zustand.gesenkt == ["!tg-anna": .init(zahl: 1, server: 2)], "nur der gesenkte Raum")

        // Saved and read back the way the extension reads it.
        let gelesen = try JSONDecoder().decode(MitteilungsPush.BadgeState.self, from: JSONEncoder().encode(zustand))
        let zahlen = MitteilungsPush.gesenkt(["!tg-anna": 2, "!tg-bert": 3], saved: gelesen)
        #expect(zahlen == ["!tg-anna": 1, "!tg-bert": 3])
        #expect(zahlen.values.reduce(0, +) == zustand.count, "dieselbe Zahl wie die App")
        // A newer message the server counted since still raises it; a read elsewhere lowers it; never above the app.
        #expect(MitteilungsPush.gesenkt(["!tg-anna": 3], saved: gelesen) == ["!tg-anna": 2])
        #expect(MitteilungsPush.gesenkt(["!tg-anna": 0], saved: gelesen) == ["!tg-anna": 0])
        // An out-of-date state (review R2-M2): the app saved {0, 2}, the chat was read since and F1 arrived. The server
        // count below the saved one shows the read: the raw count stands, badge 1, F1's notification stays.
        let veraltet = MitteilungsPush.BadgeState(count: 0, rooms: [], status: [],
                                                  gesenkt: ["!a": .init(zahl: 0, server: 2)])
        let nachF1 = MitteilungsPush.gesenkt(["!a": 1], saved: veraltet)
        #expect(nachF1 == ["!a": 1])
        // `NotificationCleanup.roomsToClear` clears exactly the rooms at zero: none here.
        #expect(!nachF1.values.contains(0), "F1 wird nicht gelöscht")
        #expect(MitteilungsPush.gesenkt(["!a": 2], saved: .init(count: 1, rooms: [], status: [],
                                                                gesenkt: ["!a": .init(zahl: 1, server: 3)])) == ["!a": 2])
        // An older state without the field decodes, and then the server's counts stand.
        let alt = try JSONDecoder().decode(MitteilungsPush.BadgeState.self,
                                           from: Data(#"{"count":2,"rooms":["!a"],"status":[]}"#.utf8))
        #expect(alt.gesenkt.isEmpty && MitteilungsPush.gesenkt(["!a": 2], saved: alt) == ["!a": 2])
    }

    // MARK: M2 – Begrenzung

    /// One more foreign message, one more count: the sync's newest message fills the step, no look-up. A rise by more
    /// is a gap and asks again. Also in a room without any own ghost in reach.
    @Test func einNeuerZaehlerstandOhneLueckeFragtNichtNeu() {
        let spaeter = zeit.addingTimeInterval(60)
        var mitGhost = raum(zuletzt: anna, nachrichten: 3, server: 3)
        mitGhost.timestamp = spaeter
        // An answer that lowered the count is not carried on: a read in between could have restarted the server's
        // count (review R2-M1). Stand {2, 0}, the receipt cleared it, three foreign messages: 3, not 1.
        let nachQuittung = nachRefresh(mitGhost, stand: .init(gemeldet: 2, zeit: zeit, fremde: 0))
        #expect(nachQuittung.pruefung == .noetig(gemeldet: 3))
        #expect(nachQuittung.room.badgeUnread == 3, "die Rohzahl bis zur Antwort, nie zu niedrig")
        #expect(nachRefresh(mitGhost, stand: .init(gemeldet: 2, zeit: zeit, fremde: 1)).pruefung == .noetig(gemeldet: 3))
        // Nothing unread any more: the kept answer is dropped and cannot apply to a later count.
        #expect(nachRefresh(raum(zuletzt: anna, nachrichten: 0, server: 0),
                            stand: .init(gemeldet: 2, zeit: zeit, fremde: 0)).pruefung == .verworfen)
        #expect(nachRefresh(raum(zuletzt: anna, nachrichten: 0, server: 0)).pruefung == .keine)
        var ohneGhost = raum(zuletzt: bert, nachrichten: 6, server: 6)
        ohneGhost.timestamp = spaeter
        let fremd = nachRefresh(ohneGhost, stand: .init(gemeldet: 5, zeit: zeit, fremde: 5))
        #expect(fremd.pruefung == .fortgeschrieben(.init(gemeldet: 6, zeit: spaeter, fremde: 6)))
        #expect(fremd.room.badgeUnread == 6, "nie mehr als gemeldet")
        var luecke = raum(zuletzt: anna, nachrichten: 4, server: 4)
        luecke.timestamp = spaeter
        #expect(nachRefresh(luecke, stand: .init(gemeldet: 2, zeit: zeit, fremde: 1)).pruefung == .noetig(gemeldet: 4))
    }

    /// Many unread chats at a cold start: at most `ghostGleichzeitig` look-ups reach the server at once, every one is
    /// answered, and only an answer that lowers a count plans the one bundled refresh.
    @Test func hoechstensDreiAbfragenGleichzeitig() async {
        defer { Testsuite.entferne(name) }
        let inbox = machInbox()
        let server = Laborserver(neueste: [("$b", bert), ("$a", anna)])
        let zaehler = Gleichzeitig()
        server.waehrendAbruf = {
            zaehler.rein()
            try? await Task.sleep(for: .milliseconds(30)) // warte-ok: hält die Anfrage im Server, damit sich Abfragen überlappen
            zaehler.raus()
        }
        inbox.quittungsServerTransport = server.transport
        let raeume = (1...8).map { "!tg-\($0)" }
        let laeufe = raeume.compactMap { inbox.pruefeGhostLesestand($0, gemeldet: 2, zeit: zeit, ghosts: ghosts) }
        #expect(laeufe.count == 8)
        for lauf in laeufe { await lauf.value }
        #expect(zaehler.hoechstens <= InboxModel.ghostGleichzeitig && zaehler.hoechstens >= 2)
        #expect(inbox.ghostHoechstGleichzeitig <= InboxModel.ghostGleichzeitig)
        #expect(raeume.allSatisfy { inbox.ghostStaende[$0] == .init(gemeldet: 2, zeit: zeit, fremde: 2) })
        #expect(await inbox.ghostNeuaufbauAbwarten() == false, "keine eigene Nachricht: nichts neu aufzubauen")

        server.setze(neueste: [("$b", bert), ("$ghost", ghost), ("$a", anna)])
        inbox.ghostEntprellung = .milliseconds(300) // both answers land inside one window
        let a = inbox.pruefeGhostLesestand("!tg-a", gemeldet: 2, zeit: zeit, ghosts: ghosts)
        let b = inbox.pruefeGhostLesestand("!tg-b", gemeldet: 2, zeit: zeit, ghosts: ghosts)
        await a?.value
        await b?.value
        #expect(await inbox.ghostNeuaufbauAbwarten(), "eine gesenkte Zahl: ein gebündelter Neuaufbau")
        #expect(await inbox.ghostNeuaufbauAbwarten() == false, "zwei Antworten, ein Neuaufbau")
    }

    /// Look-ups start one stagger apart.
    @Test func abfragenStartenGestaffelt() async {
        defer { Testsuite.entferne(name) }
        let inbox = machInbox()
        inbox.ghostStaffel = .milliseconds(80)
        let server = Laborserver(neueste: [("$a", anna)])
        inbox.quittungsServerTransport = server.transport
        let beginn = ContinuousClock.now
        let laeufe = (1...3).compactMap { inbox.pruefeGhostLesestand("!tg-\($0)", gemeldet: 2, zeit: zeit, ghosts: ghosts) }
        for lauf in laeufe { await lauf.value }
        #expect(ContinuousClock.now - beginn >= .milliseconds(150), "drei Starts, zwei Abstände")
    }

    /// The row changes while its look-up runs (review R2-N1): the second request is not lost, the answer plans a
    /// refresh that asks again, even when the answer itself changes no count.
    @Test func aenderungWaehrendDerAbfrageWirdNachgeprueft() async {
        defer { Testsuite.entferne(name) }
        let inbox = machInbox()
        let server = Laborserver(neueste: [("$b", bert), ("$a", anna)])
        let tor = Liste()
        server.waehrendAbruf = {
            try? await Task.sleep(for: .milliseconds(50)) // warte-ok: hält die erste Abfrage offen
            tor.add("abruf")
        }
        inbox.quittungsServerTransport = server.transport
        let lauf = inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 2, zeit: zeit, ghosts: ghosts)
        #expect(inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 3, zeit: zeit, ghosts: ghosts) == nil)
        await lauf?.value
        #expect(tor.werte.count == 1)
        #expect(await inbox.ghostNeuaufbauAbwarten(), "ein Neuaufbau prüft die neue Zahl")
        // Without a change meanwhile, the same answer plans nothing.
        await inbox.pruefeGhostLesestand("!tg-bert", gemeldet: 2, zeit: zeit, ghosts: ghosts)?.value
        #expect(await inbox.ghostNeuaufbauAbwarten() == false)
    }

    // MARK: N2 – begrenzter zweiter Versuch

    @Test func gescheiterteAbfrageWirdBegrenztWiederholt() async {
        defer { Testsuite.entferne(name) }
        let inbox = machInbox()
        let server = Laborserver(neueste: [("$anna", anna), ("$ghost", ghost), ("$alt", anna)])
        let abrufe = Liste()
        server.waehrendAbruf = { [server] in server.status = abrufe.add("abruf") == 1 ? 503 : 200 }
        inbox.quittungsServerTransport = server.transport
        await inbox.pruefeGhostLesestand("!tg-anna", gemeldet: 2, zeit: zeit, ghosts: ghosts)?.value
        #expect(abrufe.werte.count == 2, "ein zweiter Versuch nach dem Fehler")
        #expect(inbox.ghostStaende["!tg-anna"]?.fremde == 1, "die Antwort des zweiten Versuchs zählt")

        // Failing every time: three tries in all, then the reported count stands until the count changes.
        let immer = Laborserver(neueste: [])
        immer.status = 503
        inbox.quittungsServerTransport = immer.transport
        await inbox.pruefeGhostLesestand("!tg-b", gemeldet: 2, zeit: zeit, ghosts: ghosts)?.value
        #expect(immer.beantwortet == 3)
        #expect(inbox.ghostStaende["!tg-b"] == .init(gemeldet: 2, zeit: zeit, fremde: 2))

        // A final refusal (left, removed) is not tried again.
        let weg = Laborserver(neueste: [])
        weg.status = 404
        inbox.quittungsServerTransport = weg.transport
        await inbox.pruefeGhostLesestand("!tg-c", gemeldet: 2, zeit: zeit, ghosts: ghosts)?.value
        #expect(weg.beantwortet == 1)
    }
}

/// A list several tasks write to; `add` returns the new count.
private final class Liste: @unchecked Sendable {
    private let sperre = NSLock()
    private var inhalt: [String] = []
    @discardableResult func add(_ wert: String) -> Int { sperre.withLock { inhalt.append(wert); return inhalt.count } }
    var werte: [String] { sperre.withLock { inhalt } }
}

/// How many requests were inside the server at once, at most.
private final class Gleichzeitig: @unchecked Sendable {
    private let sperre = NSLock()
    private var jetzt = 0
    private var hoechst = 0
    func rein() { sperre.withLock { jetzt += 1; hoechst = max(hoechst, jetzt) } }
    func raus() { sperre.withLock { jetzt -= 1 } }
    var hoechstens: Int { sperre.withLock { hoechst } }
}
