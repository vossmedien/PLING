import Foundation
import MNCore
@testable import MNMatrix
import MNTestSupport
import Testing

/// The Mac's real report path up to the post: `notifyAboutNewMessages` → `onNotify` → the host names the message with
/// `mitteilungsKennung` and claims it in `mitteilungsMerker` (what `NotificationService.post` does before the add).
@MainActor @Suite struct MacMitteilungDoppeltTests {
    private let suite = Testsuite.name("mitteilung-doppelt")

    private func inbox(_ keychain: MemoryExtensionKeychain, defaults: UserDefaults) -> InboxModel {
        InboxModel(store: MemorySessionStore(nil),
                   dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-doppelt-\(UUID().uuidString)"),
                   defaults: defaults, extensionSession: SharedExtensionSession(keychain: keychain),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    /// A room as the room list shows it: no event id (only a look-up or the open timeline names one).
    private func raum(_ zeit: Date, text: String = "Erfundene Nachricht", absender: String = "Kontakt 1",
                      ereignis: String? = nil, unread: Int = 1) -> RoomSummary {
        var raum = RoomSummary(id: "!labor-doppelt:fake.local", name: "Kontakt 1", network: .whatsapp, preview: text,
                               lastSender: absender, timestamp: zeit, unread: unread, isDirect: true)
        raum.lastEventID = ereignis
        return raum
    }

    /// One message reported twice: first as `erst`, then, after the row was out of the list and is back (a reconnect,
    /// a rebuilt list: `previous` does not name it), as `dann`. Returns how many notifications reached the system.
    private func zweimalGemeldet(erst: RoomSummary, dann: RoomSummary) -> Int {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let model = inbox(MemoryExtensionKeychain(), defaults: defaults)
        model.show([erst])
        let erster = melde(model)
        model.show([dann])
        let zweiter = melde(model)
        #expect(erster.berichte == 1 && zweiter.berichte == 1, "both states must reach the host, or the test proves nothing")
        return erster.posts + zweiter.posts
    }

    /// Runs the host's part for every `onNotify` and returns what reached the system.
    private func melde(_ inbox: InboxModel, previous: [String: RoomSummary] = [:]) -> (berichte: Int, posts: Int) {
        var berichte = 0
        var posts = 0
        inbox.onNotify = { roomID, _, _, _, isMessage in
            berichte += 1
            guard isMessage, let kennung = inbox.mitteilungsKennung(roomID: roomID) else { posts += 1; return }
            if MitteilungsMerkerZugriff.beanspruche(kennung, ablage: inbox.mitteilungsMerker) { posts += 1 }
        }
        inbox.notifyAboutNewMessages(previous: previous)
        return (berichte, posts)
    }

    @Test func theSameRoomStateReportedTwicePostsOnce() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let model = inbox(MemoryExtensionKeychain(), defaults: defaults)
        model.show([raum(Date())])
        let erster = melde(model)
        // The row was out of the list (dropped, hidden, list rebuilt) and is back: `previous` does not name it, the
        // message is younger than two minutes, so `shouldNotify` reports it again. That is the second banner of 813.
        let zweiter = melde(model)
        #expect(erster.berichte == 1 && zweiter.berichte == 1)
        #expect(erster.posts + zweiter.posts == 1)
    }

    @Test func aRestartRemembersTheReportedMessage() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let keychain = MemoryExtensionKeychain()
        let zeit = Date()
        let vorher = inbox(keychain, defaults: defaults)
        vorher.show([raum(zeit)])
        #expect(melde(vorher).posts == 1)
        let nachher = inbox(keychain, defaults: defaults)
        nachher.show([raum(zeit)])
        #expect(melde(nachher).posts == 0)
    }

    @Test func aNewMessageWithTheSameTextStillPosts() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let model = inbox(MemoryExtensionKeychain(), defaults: defaults)
        let zeit = Date().addingTimeInterval(-5) // warte-ok: Zeitstempel einer erfundenen Nachricht, kein Warten
        model.show([raum(zeit, text: "Ok")])
        #expect(melde(model).posts == 1)
        let vorher = Dictionary(uniqueKeysWithValues: model.rooms.map { ($0.id, $0) })
        var neu = raum(zeit.addingTimeInterval(3), text: "Ok")
        neu.unread = 2
        model.show([neu])
        #expect(melde(model, previous: vorher).posts == 1)
    }

    // MARK: #34 – the name of one message must not change between two reports

    /// The look-up names the event only after the first report (`RoomSummary.lastEventID`); the row comes back.
    @Test func anEventIDThatArrivesLaterDoesNotPostAgain() {
        let zeit = Date()
        #expect(zweimalGemeldet(erst: raum(zeit), dann: raum(zeit, ereignis: "$erfunden-1")) == 1)
    }

    /// The other direction: the first report knew the event, a reconnect lost the look-up's answer.
    @Test func aReconnectThatForgetsTheEventDoesNotPostAgain() {
        let zeit = Date()
        #expect(zweimalGemeldet(erst: raum(zeit, ereignis: "$erfunden-1"), dann: raum(zeit)) == 1)
    }

    /// The member's profile loads after the message: first the Matrix id, then the name.
    @Test func aSenderNameThatLoadsLaterDoesNotPostAgain() {
        let zeit = Date()
        #expect(zweimalGemeldet(erst: raum(zeit, absender: "@whatsapp_4900000000:fake.local"),
                                dann: raum(zeit, absender: "Kontakt 1")) == 1)
    }

    /// The preview line of the same message changes: a voice message gets its short version, a key arrives.
    @Test func aPreviewThatChangesDoesNotPostAgain() {
        let zeit = Date()
        #expect(zweimalGemeldet(erst: raum(zeit, text: "Sprachnachricht"), dann: raum(zeit, text: "Bin gleich da")) == 1)
    }

    /// Two real messages with the same text stay two notifications, also when the list was rebuilt between them.
    @Test func theSameTextTwiceAfterARebuiltListPostsTwice() {
        let zeit = Date().addingTimeInterval(-5) // warte-ok: Zeitstempel einer erfundenen Nachricht, kein Warten
        #expect(zweimalGemeldet(erst: raum(zeit, text: "Ok"),
                                dann: raum(zeit.addingTimeInterval(3), text: "Ok", unread: 2)) == 2)
    }

    /// A third message that carries the first one's server time (two senders' clocks, a bridge that only knows
    /// seconds) is a real message: the memory compares with the room's last report, like `shouldNotify`.
    @Test func aLaterMessageAtAnEarlierMessagesTimeStillPosts() {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let model = inbox(MemoryExtensionKeychain(), defaults: defaults)
        let zeit = Date().addingTimeInterval(-10) // warte-ok: Zeitstempel erfundener Nachrichten, kein Warten
        var posts = 0
        for (nummer, versatz) in [0.0, 1, 0].enumerated() {
            let vorher = Dictionary(uniqueKeysWithValues: model.rooms.map { ($0.id, $0) })
            model.show([raum(zeit.addingTimeInterval(versatz), text: "Nachricht \(nummer + 1)", unread: nummer + 1)])
            posts += melde(model, previous: vorher).posts
        }
        #expect(posts == 3)
    }

    /// The issue's sequence on the Mac: ten messages, „Ok“ twice, a reconnect in the middle and an event id that
    /// arrives late. Every state is reported twice (the list is rebuilt after each message): ten notifications.
    @Test func tenMessagesWithReconnectAndLateEventIDsPostTenTimes() {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let model = inbox(MemoryExtensionKeychain(), defaults: defaults)
        let start = Date().addingTimeInterval(-60) // warte-ok: Zeitstempel erfundener Nachrichten, kein Warten
        let texte = ["Hallo", "Ok", "Ok", "Bis gleich", "Foto", "Sprachnachricht", "Ja", "Nein", "Danke", "Tschüss"]
        var posts = 0
        for (nummer, text) in texte.enumerated() {
            let zeit = start.addingTimeInterval(Double(nummer) * 2)
            model.show([raum(zeit, text: text, absender: "@whatsapp_4900000000:fake.local", unread: nummer + 1)])
            posts += melde(model).posts
            // The same message again after the list came back: name loaded, event known, preview replaced.
            model.show([raum(zeit, text: text == "Sprachnachricht" ? "Bin gleich da" : text, absender: "Kontakt 1",
                             ereignis: nummer.isMultiple(of: 2) ? "$erfunden-\(nummer)" : nil, unread: nummer + 1)])
            posts += melde(model).posts
        }
        #expect(posts == texte.count)
    }

    @Test func signOutForgetsTheReportedEvents() async throws {
        let keychain = MemoryExtensionKeychain()
        let session = SharedExtensionSession(keychain: keychain)
        #expect(MitteilungsMerkerZugriff.beanspruche("k", ablage: session))
        session.clear()
        #expect(session.merkerDaten() == nil)
        #expect(MitteilungsMerkerZugriff.beanspruche("k", ablage: session))
    }
}

/// A focused timeline never receives new messages: its last row names the current message only at the room's time.
@Suite struct ZeitleistePasstTests {
    @Test func sameTextAtAnotherTimeIsAnotherMessage() {
        let jetzt = Date()
        #expect(InboxModel.zeitleistePasst(ereignisZeit: jetzt, raumZeit: jetzt.addingTimeInterval(0.2),
                                           ereignisVorschau: "Ok", raumVorschau: "Ok"))
        #expect(!InboxModel.zeitleistePasst(ereignisZeit: jetzt.addingTimeInterval(-60), raumZeit: jetzt,
                                            ereignisVorschau: "Ok", raumVorschau: "Ok"))
        #expect(!InboxModel.zeitleistePasst(ereignisZeit: jetzt, raumZeit: jetzt, ereignisVorschau: "Ok", raumVorschau: "Ja"))
        #expect(!InboxModel.zeitleistePasst(ereignisZeit: nil, raumZeit: jetzt, ereignisVorschau: "Ok", raumVorschau: "Ok"))
    }
}

/// Which remembered pushers this device deletes before it registers a new one.
@Suite struct PusherAufraeumenTests {
    private let dev = InboxModel.pusherAppID(sandbox: true)
    private let prod = InboxModel.pusherAppID(sandbox: false)

    @Test func aSwitchBetweenDevAndProductionRemovesTheOldPusher() {
        let alt = InboxModel.PusherEintrag(pushkey: "aa", appID: dev, geraet: "GERAET1")
        let neu = InboxModel.PusherEintrag(pushkey: "bb", appID: prod, geraet: "GERAET1")
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [alt], neu: neu) == [alt])
        // Same key, other build: still two pushers on the server.
        let gleicherKey = InboxModel.PusherEintrag(pushkey: "aa", appID: prod, geraet: "GERAET1")
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [alt], neu: gleicherKey) == [alt])
    }

    @Test func anInPlaceUpdateDeletesNothing() {
        let gleich = InboxModel.PusherEintrag(pushkey: "aa", appID: prod, geraet: "GERAET1")
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [gleich], neu: gleich).isEmpty)
    }

    @Test func theDeviceIDProtectsAnotherPhonesPusher() {
        let neu = InboxModel.PusherEintrag(pushkey: "bb", appID: prod, geraet: "GERAET2")
        // A restored backup brings the other phone's record.
        let fremd = InboxModel.PusherEintrag(pushkey: "aa", appID: prod, geraet: "GERAET1")
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [fremd], neu: neu).isEmpty)
        // A record from before the binding cannot prove its owner.
        let ohne = InboxModel.PusherEintrag(pushkey: "aa", appID: dev, geraet: nil)
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [ohne], neu: neu).isEmpty)
    }

    @Test func aFailedRemovalAndTheCurrentRecordAreDeletedOnce() {
        let alt = InboxModel.PusherEintrag(pushkey: "aa", appID: dev, geraet: "G")
        let neu = InboxModel.PusherEintrag(pushkey: "cc", appID: prod, geraet: "G")
        #expect(InboxModel.zuEntfernendePusher(gemerkt: [alt, alt], neu: neu) == [alt])
    }
}
