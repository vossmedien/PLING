import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// The phone report of 3.11.: pushes name the sender but show „Neue Nachricht“ instead of the text, and the text should
/// be switchable, also per service. Invented events and rooms only, no network.
@Suite struct PushVorschauTests {
    private func raum(_ id: String, _ network: Network) -> RoomSummary {
        RoomSummary(id: id, name: "Raum", network: network, preview: "Text", lastSender: "Anna", timestamp: Date(),
                    unread: 1, mentions: 0, isDirect: true, isEncrypted: false, isArchived: false, isMuted: false)
    }

    // MARK: Cause

    /// What the homeserver hands the extension for a message in an encrypted portal (Signal, Telegram, Messenger and
    /// Instagram portals are all encrypted, docs/BRIDGE-WEG.md): sender yes, text no. This is the reported notification.
    @Test func verschluesseltesEreignisNenntAbsenderAberKeinenText() {
        let gelesen = Mitteilungsereignis.lies([
            "type": "m.room.encrypted", "sender": "@signal_4915550001:lab.local", "event_id": "$v1",
            "content": ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAErfunden", "session_id": "s"],
        ])
        #expect(gelesen.istVerschluesselt)
        #expect(gelesen.isMessage)
        #expect(gelesen.body == nil)
        #expect(gelesen.senderID == "@signal_4915550001:lab.local")
        let text = MitteilungsPush.text(gespeichert: nil, eventText: gelesen.body, absender: "Mira", raumName: "Mira")
        #expect(text.title == "Mira")
        #expect(text.body == "Neue Nachricht")
    }

    /// The SDK's `rawEvent` of the same push after decryption: the same reading now yields the text.
    @Test func entschluesseltesRohereignisTraegtDenText() throws {
        let roh = #"{"type":"m.room.message","sender":"@signal_4915550001:lab.local","event_id":"$v1","room_id":"!r:lab.local","content":{"msgtype":"m.text","body":"Treffen um acht?"}}"#
        let gelesen = try #require(Mitteilungsereignis.lies(json: roh))
        #expect(!gelesen.istVerschluesselt)
        #expect(gelesen.body == "Treffen um acht?")
        let text = MitteilungsPush.text(gespeichert: nil, eventText: gelesen.body, absender: "Mira", raumName: nil)
        #expect(text.body == "Treffen um acht?")
        #expect(Mitteilungsereignis.lies(json: "kein json") == nil)
    }

    /// The second suspected path, `isMessage`: bridge notices, captions and replies speak; edits and reactions do not.
    @Test func bridgeFormenDieSprechenUndDieSchweigen() {
        func lies(_ content: [String: Any], type: String = "m.room.message") -> Mitteilungsereignis.Gelesen {
            Mitteilungsereignis.lies(["type": type, "sender": "@whatsapp_1:lab.local", "content": content])
        }
        #expect(lies(["msgtype": "m.notice", "body": "Hinweis der Bridge"]).body == "Hinweis der Bridge")
        #expect(lies(["msgtype": "m.image", "body": "Schau mal", "filename": "bild.jpg"]).body == "Schau mal")
        #expect(lies(["msgtype": "m.text", "body": "Ja!", "m.relates_to": ["m.in_reply_to": ["event_id": "$a"]]]).body == "Ja!")
        #expect(lies(["msgtype": "m.text", "body": "Ab in den Thread",
                      "m.relates_to": ["rel_type": "m.thread", "event_id": "$a"]]).body == "Ab in den Thread")
        let edit = lies(["msgtype": "m.text", "body": "* neu", "m.new_content": ["msgtype": "m.text", "body": "neu"],
                         "m.relates_to": ["rel_type": "m.replace", "event_id": "$a"]])
        #expect(!edit.isMessage)
        #expect(edit.body == nil)
        let reaktion = lies(["m.relates_to": ["rel_type": "m.annotation", "event_id": "$a", "key": "👍"]], type: "m.reaction")
        #expect(!reaktion.isMessage)
        #expect(reaktion.emoji == "👍")
    }

    // MARK: Choice

    @Test func standardZeigtDenText() {
        let policy = NotificationPolicy()
        #expect(policy.previewDefault == .text)
        #expect(policy.preview(for: .whatsapp) == .text)
        #expect(policy.preview(for: nil) == .text)
        #expect(policy.isDefault)
    }

    @Test func globalUndJeDienstUebersteuerbar() throws {
        var policy = NotificationPolicy()
        policy.previewDefault = .absender
        policy.setPreview(.text, for: .whatsapp)
        policy.setPreview(.nichts, for: .signal)
        #expect(!policy.isDefault)
        #expect(policy.preview(for: .whatsapp) == .text)
        #expect(policy.preview(for: .signal) == .nichts)
        #expect(policy.preview(for: .telegram) == .absender)
        #expect(policy.preview(for: nil) == .absender)
        // Syncs between Mac and iPhone through the same account data and survives the round trip.
        let wieder = try #require(NotificationPolicy(encoded: try policy.encoded()))
        #expect(wieder == policy)
        // Back to following the general choice.
        policy.setPreview(nil, for: .signal)
        #expect(policy.preview(for: .signal) == .absender)
        #expect(policy.ownPreview(for: .signal) == nil)
    }

    /// An older build keeps every value in `off_services` and reads these as nothing; a value this build cannot read
    /// is left out instead of guessed.
    @Test func unbekannteWerteBleibenOhneWirkung() throws {
        let json = #"{"version":1,"updated_at":1,"off_services":["~vorschau:spaeter","~vorschau-dienst:whatsapp:spaeter","~vorschau-dienst:signal:nichts"],"off_kinds":[]}"#
        let policy = try #require(NotificationPolicy(encoded: Data(json.utf8)))
        #expect(policy.previewDefault == .text)
        #expect(policy.preview(for: .whatsapp) == .text)
        #expect(policy.preview(for: .signal) == .nichts)
        #expect(policy.isOn(.whatsapp), "kein Wert wird zum ausgeschalteten Dienst")
    }

    @Test func zuruecksetzenZeigtWiederText() {
        var policy = NotificationPolicy()
        policy.previewDefault = .nichts
        policy.setPreview(.absender, for: .whatsapp)
        policy = NotificationPolicy()
        #expect(policy.preview(for: .whatsapp) == .text)
    }

    // MARK: What a notification may show

    @Test func sichtbarJeWahl() {
        let voll = MitteilungsPush.sichtbar(title: "Mira", subtitle: "Signal · Familie", body: "Treffen um acht?", vorschau: .text)
        #expect(voll == .init(title: "Mira", subtitle: "Signal · Familie", body: "Treffen um acht?"))
        let absender = MitteilungsPush.sichtbar(title: "Mira", subtitle: "Signal · Familie", body: "Treffen um acht?", vorschau: .absender)
        #expect(absender == .init(title: "Mira", subtitle: "Signal · Familie", body: "Neue Nachricht"))
        let nichts = MitteilungsPush.sichtbar(title: "Mira", subtitle: "Signal · Familie", body: "Treffen um acht?", vorschau: .nichts)
        #expect(nichts == .init(title: "Neue Nachricht", subtitle: "", body: ""))
        let reaktion = MitteilungsPush.sichtbar(title: "Tobi ❤️", subtitle: "", body: "auf „Treffen um acht?“",
                                                vorschau: .absender, reaktion: true)
        #expect(!reaktion.body.contains("Treffen"))
    }

    /// The expiry hands over whatever the content holds at that moment, e.g. the app's cached text from before the
    /// network. The same cut applies there: with the text off, no text leaves the extension.
    @Test func ablaufZeigtNieTextWennAus() {
        let zwischenstand = (title: "Mira", subtitle: "Signal · Familie", body: "Geheimer Text aus dem Cache")
        for wahl in [MitteilungsVorschau.absender, .nichts] {
            let ende = MitteilungsPush.sichtbar(title: zwischenstand.title, subtitle: zwischenstand.subtitle,
                                                body: zwischenstand.body, vorschau: wahl)
            #expect(!ende.body.contains("Geheimer"), "\(wahl)")
            #expect(!ende.title.contains("Geheimer"), "\(wahl)")
        }
    }

    // MARK: Bridge to the extension

    @Test func erweiterungLiestDieWahlJeRaum() {
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        #expect(shared.vorschau(roomID: "!a", senderID: nil) == .ungeschrieben, "vor dem ersten Spiegel: Text, aber ungeschrieben")
        var policy = NotificationPolicy()
        policy.previewDefault = .absender
        policy.setPreview(.text, for: .whatsapp)
        let rooms = [raum("!wa", .whatsapp), raum("!sig", .signal)]
        let spiegel = InboxModel.vorschauSpiegel(rooms, policy: policy)
        #expect(spiegel.raeume == ["!wa": .text, "!sig": .absender], "jeder bekannte Raum, nur ids")
        shared.saveVorschau(spiegel)
        #expect(shared.vorschau(roomID: "!wa", senderID: nil) == PushVorschau(wahl: .text, geschrieben: true))
        #expect(shared.vorschau(roomID: "!sig", senderID: nil).wahl == .absender)
        shared.clear()
        #expect(shared.vorschau(roomID: "!sig", senderID: nil) == .ungeschrieben)
    }

    /// Review finding 4: allgemein „Text zeigen“, WhatsApp „Nur ‚Neue Nachricht‘“. A WhatsApp chat the app has not
    /// listed yet must not show its text: the sender's prefix places it, and without a recognisable sender the
    /// strictest stored choice applies. On 5c57aa43 the new room followed the general choice and showed the text.
    @Test func neuerRaumFolgtSeinemDienstOderDerStrengstenWahl() {
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        var policy = NotificationPolicy()
        policy.setPreview(.nichts, for: .whatsapp)
        policy.setPreview(.absender, for: .signal)
        shared.saveVorschau(InboxModel.vorschauSpiegel([raum("!bekannt", .telegram)], policy: policy))
        #expect(shared.vorschau(roomID: "!neu", senderID: "@whatsapp_4915550002:lab").wahl == .nichts)
        #expect(shared.vorschau(roomID: "!neu", senderID: "@whatsapp_lid-4959:lab").wahl == .nichts)
        #expect(shared.vorschau(roomID: "!neu", senderID: "@signal_4915550001:lab").wahl == .absender)
        #expect(shared.vorschau(roomID: "!neu", senderID: "@telegram_42:lab").wahl == .text)
        #expect(shared.vorschau(roomID: "!neu", senderID: "@anna:lab").wahl == .nichts, "nicht eindeutig: die strengste")
        #expect(shared.vorschau(roomID: "!neu", senderID: nil).wahl == .nichts, "vor dem Ereignis: die strengste")
        #expect(shared.vorschau(roomID: "!bekannt", senderID: "@anna:lab").wahl == .text, "ein bekannter Raum hat seine Wahl")
        #expect(MitteilungsVorschau.strengste([.text, .absender]) == .absender)
        #expect(MitteilungsVorschau.strengste([]) == .text)
    }

    /// Review finding 6: the extension opens the crypto store only for „Text zeigen“, with a written choice, for a
    /// ciphertext, and when the app has not left that event's text already.
    @Test func entschluesseltNurBeiTextZeigen() {
        let text = PushVorschau(wahl: .text, geschrieben: true)
        #expect(MitteilungsPush.darfEntschluesseln(verschluesselt: true, vorschau: text, zwischengespeichert: false))
        for wahl in [MitteilungsVorschau.absender, .nichts] {
            #expect(!MitteilungsPush.darfEntschluesseln(verschluesselt: true, vorschau: PushVorschau(wahl: wahl, geschrieben: true),
                                                        zwischengespeichert: false), "\(wahl)")
        }
        #expect(!MitteilungsPush.darfEntschluesseln(verschluesselt: true, vorschau: .ungeschrieben, zwischengespeichert: false),
                "vor dem ersten Spiegel der App")
        #expect(!MitteilungsPush.darfEntschluesseln(verschluesselt: false, vorschau: text, zwischengespeichert: false))
        #expect(!MitteilungsPush.darfEntschluesseln(verschluesselt: true, vorschau: text, zwischengespeichert: true))
    }

    /// Review finding 6: every hand-over of a message push is cut to the choice, the expiry's included. Only the empty
    /// content that keeps a push off the screen and a push without a message pass unchanged.
    @Test func jedeUebergabeIstBegrenzt() {
        let geheim = (title: "Mira", subtitle: "Signal · Familie", body: "Geheimer Text")
        for wahl in [MitteilungsVorschau.absender, .nichts] {
            let ende = MitteilungsPush.uebergabe(title: geheim.title, subtitle: geheim.subtitle, body: geheim.body,
                                                 reaktion: false, nachricht: true, begrenzen: true, vorschau: wahl)
            #expect(!ende.body.contains("Geheimer") && !ende.title.contains("Geheimer"), "\(wahl)")
        }
        let nichts = MitteilungsPush.uebergabe(title: geheim.title, subtitle: geheim.subtitle, body: geheim.body,
                                               reaktion: false, nachricht: true, begrenzen: true, vorschau: .nichts)
        #expect(nichts == .init(title: "Neue Nachricht", subtitle: "", body: ""))
        let voll = MitteilungsPush.uebergabe(title: geheim.title, subtitle: geheim.subtitle, body: geheim.body,
                                             reaktion: false, nachricht: true, begrenzen: true, vorschau: .text)
        #expect(voll.body == geheim.body)
        let leer = MitteilungsPush.uebergabe(title: "", subtitle: "", body: "", reaktion: false, nachricht: true,
                                             begrenzen: false, vorschau: .nichts)
        #expect(leer == .init(title: "", subtitle: "", body: ""), "die leere Übergabe bleibt leer")
    }

    /// Review finding 7: a room whose choice shows no text leaves no plain text for the extension.
    @Test func zwischenspeicherNurBeiTextZeigen() {
        var policy = NotificationPolicy()
        policy.setPreview(.absender, for: .signal)
        policy.setPreview(.nichts, for: .whatsapp)
        #expect(InboxModel.darfZwischenspeichern(raum("!t", .telegram), policy: policy))
        #expect(!InboxModel.darfZwischenspeichern(raum("!s", .signal), policy: policy))
        #expect(!InboxModel.darfZwischenspeichern(raum("!w", .whatsapp), policy: policy))
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        shared.saveNotification(roomID: "!s", eventID: "$1", title: "Mira", body: "Klartext")
        shared.saveNotification(roomID: "!t", eventID: "$2", title: "Tom", body: "Erlaubt")
        shared.removeNotifications(roomIDs: ["!s", "!w"])
        #expect(shared.notification(roomID: "!s", eventID: "$1") == nil)
        #expect(shared.notification(roomID: "!t", eventID: "$2")?.body == "Erlaubt")
    }

    /// Review finding 3: the store lies in the shared container, so the sync stops in the background and nothing
    /// starts it there — not the first start after a launch by a push, not a backoff restart.
    @Test func syncRuhtImHintergrund() {
        var lauf = SyncImHintergrund()
        #expect(lauf.darfStarten)
        #expect(lauf.wechsel(imVordergrund: false, syncDa: true) == .anhalten)
        #expect(!lauf.darfStarten, "kein Neustart im Hintergrund")
        #expect(lauf.wechsel(imVordergrund: false, syncDa: true) == .nichts, "einmal angehalten genügt")
        #expect(lauf.wechsel(imVordergrund: true, syncDa: true) == .fortsetzen)
        #expect(lauf.darfStarten)
        #expect(lauf.wechsel(imVordergrund: true, syncDa: true) == .nichts)
        var start = SyncImHintergrund()
        #expect(start.wechsel(imVordergrund: false, syncDa: false) == .nichts)
        #expect(!start.darfStarten, "im Hintergrund gestartet: der erste Start wartet")
        #expect(start.wechsel(imVordergrund: true, syncDa: true) == .fortsetzen)
    }

    /// N2 (Re-Review 6e017560): stopping the sync leaves the send queues and the stores' file locks; the client pauses
    /// after the sync (`Client.pause()`), and in front resumes before the sync starts again.
    @MainActor
    @Test func imHintergrundPausiertDerClientNachDemSync() async {
        let schritte = Schritte()
        let pausiert = await Hintergrundpause.anhalten(stoppeSync: { await schritte.merke("sync.stop") },
                                                       pausiere: { await schritte.merke("client.pause") })
        #expect(pausiert)
        #expect(await schritte.liste == ["sync.stop", "client.pause"])
        await Hintergrundpause.fortsetzen(pausiert: pausiert, setzeFort: { await schritte.merke("client.resume") },
                                          starteSync: { await schritte.merke("sync.start") })
        #expect(await schritte.liste == ["sync.stop", "client.pause", "client.resume", "sync.start"])
    }

    /// A failed pause may have released part of the stores: the client is resumed anyway. Without a pause, nothing
    /// is resumed.
    @MainActor
    @Test func auchNachFehlgeschlagenerPauseWirdFortgesetzt() async {
        let schritte = Schritte()
        struct Fehler: Error {}
        var gemeldet = 0
        let pausiert = await Hintergrundpause.anhalten(stoppeSync: nil, pausiere: { throw Fehler() }, fehler: { _ in gemeldet += 1 })
        #expect(pausiert && gemeldet == 1)
        await Hintergrundpause.fortsetzen(pausiert: false, setzeFort: { await schritte.merke("client.resume") }, starteSync: nil)
        #expect(await schritte.liste.isEmpty)
    }

    /// Review S2: a shortcut's send in the background borrows the paused client and releases it again; one that came
    /// to the front meanwhile stays running, and without a pause the send runs as it is.
    @MainActor
    @Test func einSendenImHintergrundLeihtDenClientUndGibtIhnZurueck() async {
        let schritte = Schritte()
        let gesendet = await Hintergrundpause.geliehen(pausiert: true, setzeFort: { await schritte.merke("client.resume") },
                                                        arbeit: { await schritte.merke("senden"); return true },
                                                        nochPausiert: { true },
                                                        pausiere: { await schritte.merke("client.pause") })
        #expect(gesendet)
        #expect(await schritte.liste == ["client.resume", "senden", "client.pause"])

        let vorne = Schritte()
        _ = await Hintergrundpause.geliehen(pausiert: true, setzeFort: { await vorne.merke("client.resume") },
                                            arbeit: { await vorne.merke("senden") }, nochPausiert: { false },
                                            pausiere: { await vorne.merke("client.pause") })
        #expect(await vorne.liste == ["client.resume", "senden"], "inzwischen vorne: keine neue Pause")

        let ohne = Schritte()
        let ergebnis = await Hintergrundpause.geliehen(pausiert: false, setzeFort: { await ohne.merke("client.resume") },
                                                       arbeit: { false }, nochPausiert: { true },
                                                       pausiere: { await ohne.merke("client.pause") })
        #expect(!ergebnis, "ein Fehlschlag kommt unverändert durch")
        #expect(await ohne.liste.isEmpty)
    }

    /// Review N3: two overlapping borrows resume once and pause once, after the last one finished.
    @MainActor
    @Test func ueberlappendeLeihenPausierenErstNachDerLetzten() async {
        let schritte = Schritte()
        let zaehler = Leihzaehler()
        let (signal, ausloeser) = AsyncStream<Void>.makeStream()
        let (begonnen, meldeBeginn) = AsyncStream<Void>.makeStream()
        async let lesen: Bool = Hintergrundpause.geliehen(
            pausiert: true, setzeFort: { await schritte.merke("client.resume") },
            arbeit: {
                await schritte.merke("lesen beginnt")
                meldeBeginn.yield()
                for await _ in signal { break }
                await schritte.merke("lesen endet")
                return true
            },
            nochPausiert: { true }, pausiere: { await schritte.merke("client.pause") }, zaehler: zaehler)
        for await _ in begonnen { break }
        let gesendet = await Hintergrundpause.geliehen(
            pausiert: true, setzeFort: { await schritte.merke("client.resume") },
            arbeit: { await schritte.merke("senden"); return true },
            nochPausiert: { true }, pausiere: { await schritte.merke("client.pause") }, zaehler: zaehler)
        ausloeser.yield()
        let gelesen = await lesen
        #expect(gesendet && gelesen)
        #expect(await schritte.liste == ["client.resume", "lesen beginnt", "senden", "lesen endet", "client.pause"])
    }

    /// Review W2-G4b N2: a borrow that ended after a move to the front leaves no stale "running"; back in the
    /// background, a second borrow waits for the first one's resume instead of working on the paused client.
    @MainActor
    @Test func nachDemVordergrundWartetDieZweiteLeiheAufsFortsetzen() async {
        let zaehler = Leihzaehler()
        _ = await Hintergrundpause.geliehen(pausiert: true, setzeFort: {}, arbeit: { true }, nochPausiert: { false },
                                            pausiere: {}, zaehler: zaehler)
        let schritte = Schritte()
        let (frei, gibFrei) = AsyncStream<Void>.makeStream()
        let (haengt, meldeHaengen) = AsyncStream<Void>.makeStream()
        async let erste: Bool = Hintergrundpause.geliehen(
            pausiert: true,
            setzeFort: {
                meldeHaengen.yield()
                for await _ in frei { break }
                await schritte.merke("client.resume")
            },
            arbeit: { await schritte.merke("erste"); return true },
            nochPausiert: { true }, pausiere: { await schritte.merke("client.pause") }, zaehler: zaehler)
        for await _ in haengt { break }
        async let zweite: Bool = Hintergrundpause.geliehen(
            pausiert: true, setzeFort: { await schritte.merke("zweites resume") },
            arbeit: { await schritte.merke("zweite"); return true },
            nochPausiert: { true }, pausiere: { await schritte.merke("client.pause") }, zaehler: zaehler)
        for _ in 0..<20 { await Task.yield() }
        #expect(await schritte.liste.isEmpty, "die zweite arbeitet nicht auf dem pausierten Client")
        gibFrei.yield()
        _ = await (erste, zweite)
        let liste = await schritte.liste
        #expect(liste.first == "client.resume")
        #expect(liste.last == "client.pause")
        #expect(!liste.contains("zweites resume"))
        #expect(liste.filter { $0 == "client.pause" }.count == 1)
    }

    /// F1 (Review cc57a7fd): at the recovery gate the client waits in `recoveryClient`, not in `client`; the
    /// background pauses that one, and resumes it only while it is still the one in use.
    @MainActor
    @Test func anDerSchrankePausiertDerWartendeClient() {
        final class Stub {}
        let laufend = Stub(), wartend = Stub()
        #expect(Hintergrundpause.ziel(client: nil, wiederherstellung: wartend) === wartend)
        #expect(Hintergrundpause.ziel(client: laufend, wiederherstellung: wartend) === laufend)
        #expect(Hintergrundpause.ziel(client: Stub?.none, wiederherstellung: nil) == nil)
        #expect(Hintergrundpause.fortzusetzen(pausiert: wartend, aktiv: wartend) === wartend, "die Schranke kommt zurück")
        #expect(Hintergrundpause.fortzusetzen(pausiert: wartend, aktiv: laufend) == nil, "ersetzter Client bleibt frei")
        #expect(Hintergrundpause.fortzusetzen(pausiert: wartend, aktiv: nil) == nil)
    }

    /// The extension opens the crypto store only as this very device; every token write carries user and device.
    @Test func sitzungFuerDieErweiterungTraegtGeraet() {
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        shared.save(homeserver: "https://hs.invalid/", accessToken: "erfunden", userID: "@ich:lab", deviceID: "GERAET")
        let session = shared.session()
        #expect(session?.homeserver == "https://hs.invalid")
        #expect(session?.userID == "@ich:lab")
        #expect(session?.deviceID == "GERAET")
    }
}

private actor Schritte {
    private(set) var liste: [String] = []
    func merke(_ schritt: String) { liste.append(schritt) }
}

/// N1 (Re-Review 6e017560): a store copy put aside after a downgrade holds a device's keys; sign-out takes it along,
/// by its exact name, and leaves every other directory beside the store alone.
@MainActor
@Suite struct SpeicherResteTests {
    @Test func abmeldenEntferntAbgelegteSpeicher() async throws {
        let suite = Testsuite.name("speicherreste")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let basis = FileManager.default.temporaryDirectory.appendingPathComponent("mn-reste-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: basis) }
        let speicher = basis.appendingPathComponent("matrix", isDirectory: true)
        let abgelegt = basis.appendingPathComponent("matrix-abgelegt-1000", isDirectory: true)
        let fremd = basis.appendingPathComponent("matrix-anders", isDirectory: true)
        for ordner in [speicher, abgelegt, fremd] {
            try FileManager.default.createDirectory(at: ordner.appendingPathComponent("data"), withIntermediateDirectories: true)
            try Data("erfunden".utf8).write(to: ordner.appendingPathComponent("data/matrix-sdk-crypto.sqlite3"))
        }
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: speicher, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
        await inbox.logout()
        #expect(!FileManager.default.fileExists(atPath: abgelegt.path), "abgelegter Speicher entfernt")
        #expect(!FileManager.default.fileExists(atPath: speicher.path))
        #expect(FileManager.default.fileExists(atPath: fremd.path), "nur das exakte Muster")
    }

    /// Review fa136414: signing out in the held start (`PushAblage.zumStart`, no client) signs the device out on the
    /// server by its token, and only then removes the store copy of the session that the first clean-up spared. Also
    /// with an expired access token (soft logout): renewed once with the refresh token, then signed out.
    @Test(arguments: AbmeldeServer.Fall.allCases)
    func abmeldenImAngehaltenenStartMeldetAbUndRaeumtKontrolliertAuf(fall: AbmeldeServer.Fall) async throws {
        let suite = Testsuite.name("speicherreste")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let basis = FileManager.default.temporaryDirectory.appendingPathComponent("mn-reste-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: basis) }
        let speicher = basis.appendingPathComponent("matrix", isDirectory: true)
        let eigener = basis.appendingPathComponent("matrix-abgelegt-1000", isDirectory: true)
        let fremder = basis.appendingPathComponent("matrix-abgelegt-2000", isDirectory: true)
        for (ordner, geraet) in [(eigener, "GERAET"), (fremder, "ANDERES")] {
            try FileManager.default.createDirectory(at: ordner.appendingPathComponent("data"), withIntermediateDirectories: true)
            try Data("erfunden".utf8).write(to: ordner.appendingPathComponent("data/matrix-sdk-crypto.sqlite3"))
            try JSONSerialization.data(withJSONObject: ["userID": "@ich:abmelden-lab.invalid", "deviceID": geraet])
                .write(to: ordner.appendingPathComponent("store-identity.json"))
        }
        let server = AbmeldeServer.anmelden(beobachtet: eigener, fall: fall)
        defer { server.abmelden() }
        let session = StoredSession(homeserverURL: "https://\(AbmeldeServer.host)", userID: "@ich:abmelden-lab.invalid",
                                    deviceID: "GERAET", accessToken: "erfunden-\(server.kennung)",
                                    refreshToken: "auffrischen-\(server.kennung)")
        // The real token sign-out of `.system`, here answered by the stub instead of a server.
        let inbox = InboxModel(store: MemorySessionStore(session), dataDirectory: speicher, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {},
                                                              serverLogoutWithoutClient: { await InboxModel.abmeldenOhneClient($0) })).mitEigenenCaches()
        await inbox.logout()
        let anfragen = server.anfragen
        let erwartet = fall == .abgelaufen
            ? ["/_matrix/client/v3/logout", "/_matrix/client/v3/refresh", "/_matrix/client/v3/logout"]
            : ["/_matrix/client/v3/logout"]
        #expect(anfragen.map(\.pfad) == erwartet)
        #expect(anfragen.allSatisfy { $0.kopieDa }, "die Kopie stand noch, solange der Server gefragt wurde")
        if fall == .abgelaufen {
            #expect(server.abgemeldetMitNeuemToken, "das zweite Abmelden nutzt den erneuerten Token")
        }
        #expect(!FileManager.default.fileExists(atPath: eigener.path), "danach geht die geschonte Kopie, ob der Server antwortet oder nicht")
        #expect(!FileManager.default.fileExists(atPath: fremder.path))
        #expect(inbox.state == .signedOut)
    }

    /// A cleanup without its own server sign-out (tests, labs) sends nothing: no request, so no name lookup either.
    @Test func eigeneAufraeumungMeldetNichtAmServerAb() async throws {
        let suite = Testsuite.name("speicherreste")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let basis = FileManager.default.temporaryDirectory.appendingPathComponent("mn-reste-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: basis) }
        let server = AbmeldeServer.anmelden(beobachtet: basis, fall: .erreichbar)
        defer { server.abmelden() }
        let session = StoredSession(homeserverURL: "https://\(AbmeldeServer.host)", userID: "@ich:abmelden-lab.invalid",
                                    deviceID: "GERAET", accessToken: "erfunden-\(server.kennung)", refreshToken: nil)
        let inbox = InboxModel(store: MemorySessionStore(session), dataDirectory: basis.appendingPathComponent("matrix"),
                               defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
        await inbox.logout()
        #expect(server.anfragen.isEmpty)
        #expect(inbox.state == .signedOut)
    }
}

/// Answers the sign-out of one test, by its tokens, like a homeserver: 200 `{}`, a failed connection, or first an
/// expired token (`soft_logout`) and a renewal. Requests of other tests (other tokens, other hosts) pass by untouched.
final class AbmeldeServer: URLProtocol, @unchecked Sendable {
    static let host = "abmelden-lab.invalid"
    enum Fall: CaseIterable, Sendable { case erreichbar, nichtErreichbar, abgelaufen }
    struct Anfrage: Sendable { let pfad: String; let kopieDa: Bool }
    final class Lauf: @unchecked Sendable {
        let kennung = UUID().uuidString
        let beobachtet: URL
        let fall: Fall
        private let sperre = NSLock()
        private var liste: [Anfrage] = []
        private var neu = false
        init(beobachtet: URL, fall: Fall) { self.beobachtet = beobachtet; self.fall = fall }
        var anfragen: [Anfrage] { sperre.withLock { liste } }
        var abgemeldetMitNeuemToken: Bool { sperre.withLock { neu } }
        func merke(_ anfrage: Anfrage, neuerToken: Bool = false) {
            sperre.withLock { liste.append(anfrage); if neuerToken { neu = true } }
        }
        func abmelden() {
            AbmeldeServer.sperre.withLock { _ = AbmeldeServer.laeufe.removeValue(forKey: kennung) }
        }
    }
    nonisolated(unsafe) static var laeufe: [String: Lauf] = [:]
    static let sperre = NSLock()
    nonisolated(unsafe) static var registriert = false

    static func anmelden(beobachtet: URL, fall: Fall) -> Lauf {
        let lauf = Lauf(beobachtet: beobachtet, fall: fall)
        sperre.withLock {
            laeufe[lauf.kennung] = lauf
            if !registriert { URLProtocol.registerClass(AbmeldeServer.self); registriert = true }
        }
        return lauf
    }

    /// The test's run from the access token (`erfunden-<id>`, renewed `erfunden-<id>-neu`) or the refresh token
    /// in the body (`auffrischen-<id>`).
    static func zuordnen(_ request: URLRequest) -> (lauf: Lauf, neuerToken: Bool)? {
        guard request.url?.host == host else { return nil }
        var schluessel: String?
        var neu = false
        if let kopf = request.value(forHTTPHeaderField: "Authorization"), kopf.hasPrefix("Bearer erfunden-") {
            var token = String(kopf.dropFirst("Bearer erfunden-".count))
            if token.hasSuffix("-neu") { token.removeLast("-neu".count); neu = true }
            schluessel = token
        } else if let koerper = koerper(request),
                  let json = try? JSONSerialization.jsonObject(with: koerper) as? [String: Any],
                  let refresh = json["refresh_token"] as? String, refresh.hasPrefix("auffrischen-") {
            schluessel = String(refresh.dropFirst("auffrischen-".count))
        }
        guard let schluessel, let lauf = sperre.withLock({ laeufe[schluessel] }) else { return nil }
        return (lauf, neu)
    }

    /// URLSession hands the body to a protocol as a stream.
    static func koerper(_ request: URLRequest) -> Data? {
        if let daten = request.httpBody { return daten }
        guard let strom = request.httpBodyStream else { return nil }
        strom.open()
        defer { strom.close() }
        var daten = Data()
        var puffer = [UInt8](repeating: 0, count: 1024)
        while strom.hasBytesAvailable {
            let n = strom.read(&puffer, maxLength: puffer.count)
            if n <= 0 { break }
            daten.append(puffer, count: n)
        }
        return daten
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let (lauf, neu) = Self.zuordnen(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        lauf.merke(Anfrage(pfad: url.path, kopieDa: FileManager.default.fileExists(atPath: lauf.beobachtet.path)),
                   neuerToken: neu && url.path.hasSuffix("/logout"))
        switch (lauf.fall, url.path.hasSuffix("/refresh"), neu) {
        case (.nichtErreichbar, _, _):
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case (.abgelaufen, false, false):
            antworte(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"abgelaufen","soft_logout":true}"#)
        case (.abgelaufen, true, _):
            antworte(200, #"{"access_token":"erfunden-\#(lauf.kennung)-neu","refresh_token":"auffrischen-\#(lauf.kennung)"}"#)
        default:
            antworte(200, "{}")
        }
    }

    private func antworte(_ status: Int, _ text: String) {
        let antwort = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                      headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: antwort, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
