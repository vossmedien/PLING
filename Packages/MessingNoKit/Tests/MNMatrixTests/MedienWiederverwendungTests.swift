import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix
import MNCore
import MNTestSupport

private final class StubHandle: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

private struct UploadVersuch: Error {}

/// A timeline that records an upload attempt instead of talking to a server.
private final class UploadTimeline: Timeline, @unchecked Sendable {
    private let lock = NSLock()
    private var zaehler = 0
    private var parameter: UploadParameters?
    var uploads: Int { lock.withLock { zaehler } }
    var letzteParameter: UploadParameters? { lock.withLock { parameter } }
    /// body, description and reply target of the last `sendLocation`.
    var standort: (body: String, beschreibung: String?, antwortAuf: String?)?
    var umfragen = 0
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { StubHandle() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    override func sendFile(params: UploadParameters, fileInfo: FileInfo) throws -> SendAttachmentJoinHandle {
        lock.withLock { zaehler += 1; parameter = params }
        throw UploadVersuch()
    }
    override func sendLocation(body: String, geoUri: String, description: String?, zoomLevel: UInt8?,
                               assetType: AssetType?, repliedToEventId: String?) async throws {
        standort = (body, description, repliedToEventId)
    }
    override func createPoll(question: String, answers: [String], maxSelections: UInt8, pollKind: PollKind) async throws {
        umfragen += 1
    }
}

private final class UploadRoom: Room, @unchecked Sendable {
    let timeline = UploadTimeline()
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { StubHandle() }
    /// A sent location or poll ends the typing notice; without this the stub would call into an empty SDK handle.
    override func typingNotice(isTyping: Bool) async throws {}
}

/// Nothing is uploaded twice: the same bytes reuse their mxc URI, a failed bridge delivery is sent again with the known
/// URI, and an encrypted room uploads anew. Invented files, no network.
@Suite @MainActor struct MedienWiederverwendungTests {
    private func verzeichnis() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-wv-\(UUID().uuidString)", isDirectory: true)
    }

    private func datei(_ name: String, inhalt: String) throws -> URL {
        let ordner = verzeichnis()
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let url = ordner.appendingPathComponent(name)
        try Data(inhalt.utf8).write(to: url)
        return url
    }

    private final class Gesendet: @unchecked Sendable {
        var inhalte: [[String: Any]] = []
        var transaktionen: [String] = []
        var antwort: RohErgebnis = .gesendet(ereignisID: nil)
        var verzoegerung: Duration = .zero
    }

    private final class Zustand: @unchecked Sendable {
        var unverschluesselt: Bool
        var vorhanden: Bool?
        /// Answers of the next checks, consumed in order; afterwards `unverschluesselt` applies.
        var reihe: [Bool] = []
        var abfragen = 0
        init(unverschluesselt: Bool, vorhanden: Bool? = true) { self.unverschluesselt = unverschluesselt; self.vorhanden = vorhanden }
        func naechste() -> Bool {
            abfragen += 1
            return reihe.isEmpty ? unverschluesselt : reihe.removeFirst()
        }
    }

    private let konto = "https://hs.invalid|@ich:hs"

    private func chat(index: MedienIndex, zustand: Zustand?, gesendet: Gesendet,
                      bridge: BridgeRoomInfo? = nil) async -> (ConversationModel, UploadRoom) {
        let room = UploadRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, bridge: bridge,
                                     ausgang: Sendeausgang(ordner: verzeichnis()))
        chat.medienIndex = index
        chat.medienKonto = konto
        chat.rohesEreignis = { _, json, txn in
            try? await Task.sleep(for: gesendet.verzoegerung)
            gesendet.transaktionen.append(txn)
            if let daten = json.data(using: .utf8),
               let objekt = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] {
                gesendet.inhalte.append(objekt)
            }
            return gesendet.antwort
        }
        if let zustand {
            chat.verschluesselungsPruefung = { zustand.naechste() }
            chat.medienVorhanden = { _ in zustand.vorhanden }
        }
        await chat.open()
        return (chat, room)
    }

    private func merkeBekannt(_ index: MedienIndex, _ url: URL, mxc: String = "mxc://hs/schon-da") {
        index.merke(konto: konto, hash: MedienHash.sha256(url) ?? "", size: Int64(((try? Data(contentsOf: url)) ?? Data()).count),
                    mxc: mxc, mimetype: "application/pdf", verschluesselt: false)
    }

    private func nachricht() -> ChatMessage {
        ChatMessage(id: "$e", eventID: "$e", senderID: "@ich:hs", senderName: "Ich", body: "film.mp4",
                    kind: .video("film.mp4"), timestamp: Date(), isOwn: true,
                    mediaSize: 120, mediaMime: "video/mp4", mediaURL: "mxc://hs/v")
    }

    @Test func theHashIsStableAndStreamed() throws {
        let a = try datei("a.txt", inhalt: "gleicher Inhalt")
        let b = try datei("b.txt", inhalt: "gleicher Inhalt")
        let c = try datei("c.txt", inhalt: "anderer Inhalt")
        #expect(MedienHash.sha256(a) == MedienHash.sha256(b))
        #expect(MedienHash.sha256(a) != MedienHash.sha256(c))
        let leer = try datei("leer.txt", inhalt: "")
        #expect(MedienHash.sha256(leer) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func theIndexKeepsNoNamesAndExpires() throws {
        let datei = verzeichnis().appendingPathComponent("index.json")
        let jetzt = Date()
        let index = MedienIndex(datei: datei, haltbarkeit: 100)
        index.merke(konto: konto, hash: "abc", size: 5, mxc: "mxc://hs/x", mimetype: "video/mp4", verschluesselt: false, jetzt: jetzt)
        #expect(index.eintrag(konto: konto, hash: "abc", size: 5, jetzt: jetzt)?.mxc == "mxc://hs/x")
        #expect(index.eintrag(konto: konto, hash: "abc", size: 6, jetzt: jetzt) == nil, "andere Größe, anderer Eintrag")
        #expect(index.eintrag(konto: konto, hash: "abc", size: 5, jetzt: jetzt.addingTimeInterval(101)) == nil, "abgelaufen")
        let neu = MedienIndex(datei: datei, haltbarkeit: 100)
        #expect(neu.eintrag(konto: konto, hash: "abc", size: 5)?.mxc == "mxc://hs/x")
        #expect(!(try String(contentsOf: datei, encoding: .utf8)).contains("urlaub"))
    }

    /// M1: another account never gets the first account's URI, and sign-out empties memory and file together.
    @Test func theIndexIsSeparatedPerAccountAndEmptiedOnSignOut() throws {
        let datei = verzeichnis().appendingPathComponent("index.json")
        let index = MedienIndex(datei: datei)
        index.merke(konto: "hsA|@a:hsA", hash: "h", size: 1, mxc: "mxc://hsA/x", mimetype: "x/y", verschluesselt: false)
        #expect(index.eintrag(konto: "hsB|@b:hsB", hash: "h", size: 1) == nil, "anderes Konto, kein Treffer")
        #expect(index.eintrag(konto: "hsA|@a:hsA", hash: "h", size: 1) != nil)
        index.leeren()
        #expect(index.eintraege.isEmpty, "Speicher geleert")
        #expect(!FileManager.default.fileExists(atPath: datei.path), "Datei gelöscht")
        #expect(index.eintrag(konto: "hsA|@a:hsA", hash: "h", size: 1) == nil)
        // The next account writes a clean file: nothing of the first one comes back.
        index.merke(konto: "hsB|@b:hsB", hash: "h2", size: 1, mxc: "mxc://hsB/y", mimetype: "x/y", verschluesselt: false)
        #expect(!(try String(contentsOf: datei, encoding: .utf8)).contains("hsA"))
    }

    @Test func anEncryptedUploadIsNeverReused() {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        index.merke(konto: konto, hash: "h", size: 1, mxc: "mxc://hs/e", mimetype: "x/y", verschluesselt: true)
        #expect(index.eintrag(konto: konto, hash: "h", size: 1) == nil)
        index.merke(konto: konto, hash: "h2", size: 1, mxc: "mxc://hs/p", mimetype: "x/y", verschluesselt: false)
        #expect(MedienWiederverwendung.treffer(index: index, konto: konto, hash: "h2", groesse: 1, verschluesselt: true) == nil)
        #expect(MedienWiederverwendung.treffer(index: index, konto: konto, hash: "h2", groesse: 1, verschluesselt: false) != nil)
    }

    @Test func theEventKeepsTheKnownUriInfoCaptionAndReply() {
        let inhalt = MedienEreignis.inhalt(fuer: .video, dateiName: "film.mp4", mxc: "mxc://hs/v",
                                           mimetype: "video/mp4", groesse: 120, breite: 640, hoehe: 360, dauer: 2.5)
        #expect(inhalt["msgtype"] as? String == "m.video")
        #expect(inhalt["url"] as? String == "mxc://hs/v")
        #expect(inhalt["body"] as? String == "film.mp4")
        let info = inhalt["info"] as? [String: Any]
        #expect(info?["size"] as? Int64 == 120)
        #expect(info?["duration"] as? Int == 2500)
        #expect(info?["w"] as? Int == 640 && info?["h"] as? Int == 360)
        let mitText = MedienEreignis.inhalt(fuer: .bild, dateiName: "bild.png", mxc: "mxc://hs/b", mimetype: "image/png",
                                            groesse: 3, caption: "Schau mal", antwortAuf: "$vorher")
        #expect(mitText["body"] as? String == "Schau mal")
        #expect(mitText["filename"] as? String == "bild.png")
        let bezug = (mitText["m.relates_to"] as? [String: Any])?["m.in_reply_to"] as? [String: Any]
        #expect(bezug?["event_id"] as? String == "$vorher")
    }

    /// H1: the wording mautrix's bridge bot really sends (bridgev2 `ToNoticeEvent`, mautrix v0.32), not a field of the
    /// original event.
    @Test func theBridgeFailureNoticeIsRecognisedAsMautrixSendsIt() {
        #expect(MedienEreignis.istBridgeFehlerNotice(body: "\u{26A0}\u{FE0F} Your message was not bridged: failed to download media"))
        #expect(MedienEreignis.istBridgeFehlerNotice(body: "\u{26A0}\u{FE0F} Your message may not have been bridged: timeout"))
        #expect(!MedienEreignis.istBridgeFehlerNotice(body: "Hallo, Your message was not bridged"))
        #expect(!MedienEreignis.istBridgeFehlerNotice(body: "Dein Video war schön"))
    }

    @Test func theRawAnswerMapsToTheThreeOutcomes() {
        #expect(InboxModel.rohErgebnis(status: 200) == .gesendet(ereignisID: nil))
        #expect(InboxModel.rohErgebnis(status: 500) == .unklar)
        #expect(InboxModel.rohErgebnis(status: 429) == .unklar)
        #expect(InboxModel.rohErgebnis(status: 403) == .abgelehnt)
        #expect(InboxModel.rohErgebnis(status: 413) == .abgelehnt)
    }

    @Test func theSameFileSkipsTheUpload() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        let ok = await chat.sendAttachment(url)
        #expect(ok)
        #expect(room.timeline.uploads == 0, "kein zweiter Upload")
        #expect(gesendet.inhalte.count == 1)
        #expect(gesendet.inhalte.first?["url"] as? String == "mxc://hs/schon-da")
        #expect(gesendet.inhalte.first?["msgtype"] as? String == "m.file")
    }

    /// H2: encrypted, unknown or changed since open: never the direct way; the SDK path takes over.
    @Test func anEncryptedRoomNeverTakesTheDirectWay() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: false), gesendet: gesendet)
        _ = await chat.sendAttachment(url)
        #expect(gesendet.inhalte.isEmpty, "im verschlüsselten Raum keine fremde URI")
        #expect(room.timeline.uploads == 1, "stattdessen läuft der SDK-Upload")
    }

    @Test func anUnknownEncryptionStateCountsAsEncrypted() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        // No check wired, no session: the state cannot be confirmed, so the raw way stays closed.
        let (chat, room) = await chat(index: index, zustand: nil, gesendet: gesendet)
        #expect(chat.verschluesselt, "ohne Bestätigung gilt der Raum als verschlüsselt")
        _ = await chat.sendAttachment(url)
        #expect(gesendet.inhalte.isEmpty)
        #expect(room.timeline.uploads == 1)
        #expect(await chat.erneutZustellen(nachricht()) == false)
        #expect(gesendet.inhalte.isEmpty)
    }

    @Test func aRoomThatBecomesEncryptedWhileOpenIsCheckedAgainBeforeEverySend() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let zustand = Zustand(unverschluesselt: true)
        let (chat, room) = await chat(index: index, zustand: zustand, gesendet: gesendet)
        #expect(!chat.verschluesselt, "beim Öffnen bestätigt unverschlüsselt")
        zustand.unverschluesselt = false // the room switched on encryption while the chat stayed open
        _ = await chat.sendAttachment(url)
        #expect(gesendet.inhalte.isEmpty, "der Zustand wird vor jedem Versand neu gelesen")
        #expect(room.timeline.uploads == 1)
        #expect(await chat.erneutZustellen(nachricht()) == false)
        #expect(gesendet.inhalte.isEmpty)
    }

    /// M5: a server that no longer has the file (404): the entry goes, the file uploads normally.
    @Test func aDeletedMxcIsDroppedAndTheFileUploads() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true, vorhanden: false), gesendet: gesendet)
        _ = await chat.sendAttachment(url)
        #expect(gesendet.inhalte.isEmpty)
        #expect(room.timeline.uploads == 1)
        #expect(index.eintraege.isEmpty, "der veraltete Eintrag ist entfernt")
    }

    @Test func anUnknownExistenceUploadsInsteadOfGuessing() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true, vorhanden: nil), gesendet: gesendet)
        _ = await chat.sendAttachment(url)
        #expect(gesendet.inhalte.isEmpty)
        #expect(room.timeline.uploads == 1)
        #expect(index.eintraege.count == 1, "bei Unklarheit bleibt der Eintrag")
    }

    /// M4: caption and reply survive the reuse.
    @Test func captionAndReplySurviveTheReuse() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, _) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        chat.replyingTo = nachricht()
        _ = await chat.sendAttachment(url, caption: "Hier der Bericht")
        let inhalt = gesendet.inhalte.first
        #expect(inhalt?["body"] as? String == "Hier der Bericht")
        #expect(inhalt?["filename"] as? String == "bericht.pdf")
        let bezug = (inhalt?["m.relates_to"] as? [String: Any])?["m.in_reply_to"] as? [String: Any]
        #expect(bezug?["event_id"] as? String == "$e")
    }

    /// A bridge without replies (Slack) loses no reference: the quote goes in front of the caption, no relation.
    private let ohneAntworten = BridgeRoomInfo(features: BridgeRoomFeatures(reply: false))

    @Test func withoutRepliesTheReuseCarriesTheQuoteInTheCaption() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        let (chat, _) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet,
                                   bridge: ohneAntworten)
        chat.replyingTo = nachricht()
        _ = await chat.sendAttachment(url, caption: "Hier der Bericht")
        let inhalt = gesendet.inhalte.first
        #expect(inhalt?["body"] as? String == "> Ich: Video\n\nHier der Bericht")
        #expect(inhalt?["m.relates_to"] == nil)
    }

    @Test func theUploadAsksTheSameRuleForCaptionAndRelation() async throws {
        let faelle: [(BridgeRoomInfo?, String, String?)] = [(nil, "Hier der Bericht", "$e"),
                                                            (ohneAntworten, "> Ich: Video\n\nHier der Bericht", nil)]
        for (bridge, caption, antwortAuf) in faelle {
            let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
            let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
            let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: Gesendet(),
                                          bridge: bridge)
            chat.replyingTo = nachricht()
            _ = await chat.sendAttachment(url, caption: "Hier der Bericht")
            #expect(room.timeline.letzteParameter?.caption == caption)
            #expect(room.timeline.letzteParameter?.inReplyTo == antwortAuf)
        }
    }

    @Test func aLocationWithoutRepliesQuotesInItsText() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let punkt = try #require(GeoPunkt(breite: 52.5, laenge: 13.4))
        let (nativ, raum) = await chat(index: index, zustand: nil, gesendet: Gesendet())
        nativ.replyingTo = nachricht()
        _ = await nativ.sendLocation(punkt)
        #expect(raum.timeline.standort?.body == "Standort")
        #expect(raum.timeline.standort?.beschreibung == nil)
        #expect(raum.timeline.standort?.antwortAuf == "$e")
        let (zitat, zitatRaum) = await chat(index: index, zustand: nil, gesendet: Gesendet(), bridge: ohneAntworten)
        zitat.replyingTo = nachricht()
        _ = await zitat.sendLocation(punkt)
        #expect(zitatRaum.timeline.standort?.body == "> Ich: Video\n\nStandort")
        #expect(zitatRaum.timeline.standort?.beschreibung == "> Ich: Video\n\nStandort")
        #expect(zitatRaum.timeline.standort?.antwortAuf == nil)
    }

    /// A poll has no reply relation anywhere: the pending reply stays instead of vanishing with the poll.
    @Test func aPollKeepsThePendingReply() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let (chat, room) = await chat(index: index, zustand: nil, gesendet: Gesendet())
        chat.replyingTo = nachricht()
        #expect(await chat.createPoll(frage: "Wann?", optionen: ["Acht", "Neun"], mehrfach: false, verdeckt: false))
        #expect(room.timeline.umfragen == 1)
        #expect(chat.replyingTo?.eventID == "$e")
    }

    /// M3: a timeout never leads to a second upload and repeats with the same transaction id.
    @Test func aTimeoutRepeatsTheSameTransactionAndNeverUploads() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        gesendet.antwort = .unklar
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        let ok = await chat.sendAttachment(url)
        #expect(!ok)
        #expect(room.timeline.uploads == 0, "kein Upload nach einem unklaren Versand")
        #expect(Set(gesendet.transaktionen).count == 1 && gesendet.transaktionen.count == 3, "dieselbe Transaktions-ID")
        // "Erneut senden" repeats the very same transaction; once it goes through, the server dedups the earlier try.
        gesendet.antwort = .gesendet(ereignisID: nil)
        let eintrag = try #require(chat.ausgang.eintraege.first)
        await chat.erneutSenden(eintrag.id)
        #expect(room.timeline.uploads == 0)
        #expect(Set(gesendet.transaktionen).count == 1, "die Wiederholung nutzt dieselbe ID")
    }

    @Test func theRedeliverButtonIsLockedWhileSendingAndGoneAfterwards() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let gesendet = Gesendet()
        gesendet.verzoegerung = .milliseconds(200)
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        let n = nachricht()
        async let erster = chat.erneutZustellen(n)
        try await Task.sleep(for: .milliseconds(50))
        #expect(chat.zustellungLaeuft.contains("$e"), "während des Versands gesperrt")
        let zweiter = await chat.erneutZustellen(n) // a second tap while the first runs
        #expect(zweiter == false)
        #expect(await erster)
        #expect(gesendet.inhalte.count == 1, "kein doppeltes Ereignis")
        #expect(room.timeline.uploads == 0)
        #expect(chat.zugestellt.contains("$e"))
        #expect(await chat.erneutZustellen(n) == false, "nach Erfolg kein weiterer Versand")
        #expect(gesendet.inhalte.count == 1)
        #expect(gesendet.transaktionen == [ConversationModel.rohTransaktion("rd", "$e")])
    }

    @Test func aFailedBridgeDeliveryIsSentAgainWithoutAnUpload() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        let ok = await chat.erneutZustellen(nachricht())
        #expect(ok)
        #expect(room.timeline.uploads == 0)
        #expect(gesendet.inhalte.first?["url"] as? String == "mxc://hs/v")
    }

    @Test func aMissingFileIsNotRedelivered() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let gesendet = Gesendet()
        let (chat, _) = await chat(index: index, zustand: Zustand(unverschluesselt: true, vorhanden: false), gesendet: gesendet)
        #expect(await chat.erneutZustellen(nachricht()) == false)
        #expect(gesendet.inhalte.isEmpty)
        #expect(chat.errorMessage != nil)
    }

    /// M2: the fallback of the clone is reached, checks the room, and a cancelled copy leaves nothing behind.
    @Test func theCopyFallbackChecksRoomAndLeavesNoHalfFile() throws {
        let quelle = try datei("gross.bin", inhalt: "xxxxxxxx")
        let ziel = verzeichnis()
        try FileManager.default.createDirectory(at: ziel, withIntermediateDirectories: true)
        let k = ziel.appendingPathComponent("k.bin")
        // Clone impossible (another volume): the fallback copies when there is room.
        #expect(DateiKopie.kopiere(von: quelle, nach: k, klonen: { _, _ in false }, freierPlatz: { _ in 100_000_000 }) == .ok)
        #expect(try Data(contentsOf: k) == Data("xxxxxxxx".utf8))
        // Clone impossible and no room: refused up front, nothing at the target.
        let voll = ziel.appendingPathComponent("voll.bin")
        let ergebnis = DateiKopie.kopiere(von: quelle, nach: voll, reserve: 100, klonen: { _, _ in false }, freierPlatz: { _ in 50 })
        #expect(ergebnis == .keinPlatz(groesse: 8, frei: 50))
        #expect(!FileManager.default.fileExists(atPath: voll.path))
        // The copy breaks half way (ENOSPC): the partial file is removed.
        struct Abbruch: Error {}
        let halb = ziel.appendingPathComponent("halb.bin")
        let abgebrochen = DateiKopie.kopiere(von: quelle, nach: halb, klonen: { _, _ in false }, freierPlatz: { _ in 100_000_000 },
                                             kopieren: { _, z in try Data("xx".utf8).write(to: z); throw Abbruch() })
        #expect(abgebrochen == .fehler)
        #expect(!FileManager.default.fileExists(atPath: halb.path), "keine halbe Kopie bleibt liegen")
    }

    @Test func aRetryWithoutTheCopyDoesNotSendAnythingBroken() async throws {
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        let gesendet = Gesendet()
        let (chat, room) = await chat(index: index, zustand: Zustand(unverschluesselt: true), gesendet: gesendet)
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let eintrag = chat.ausgang.anlegen(url: url, roomID: chat.roomID, art: .datei)
        chat.ausgang.zustand(eintrag.id, .fehler, meldung: "Platz", art: .anderer) // its copy was deleted after ENOSPC
        await chat.erneutSenden(eintrag.id)
        #expect(room.timeline.uploads == 0 && gesendet.inhalte.isEmpty, "nichts wird gesendet")
        #expect(chat.ausgang.eintrag(eintrag.id)?.zustand == .fehler)
    }

    /// N1: after an unclear direct send "Erneut senden" repeats only that PUT. Whatever the existence or encryption
    /// checks say now, there is no upload and no second event; an encrypted room gets no plaintext at all.
    @Test func afterAnUnclearDirectSendTheRetryNeverUploads() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        gesendet.antwort = .unklar
        let zustand = Zustand(unverschluesselt: true)
        let (chat, room) = await chat(index: index, zustand: zustand, gesendet: gesendet)
        #expect(await chat.sendAttachment(url) == false)
        let eintrag = try #require(chat.ausgang.eintraege.first)
        let offen = try #require(eintrag.rohOffen, "die offene Transaktion hängt am Eintrag")
        #expect(offen.transaktion == ConversationModel.rohTransaktion("wv", eintrag.id.uuidString))
        let versuche = gesendet.transaktionen.count

        // The existence check cannot answer (load) or says the file is gone, and the encryption check fails for a
        // moment: each of them used to lead into the SDK upload.
        for vorhanden in [nil, false] as [Bool?] {
            zustand.vorhanden = vorhanden
            zustand.reihe = [false] // the first check of the retry throws or answers "not confirmed"
            await chat.erneutSenden(eintrag.id)
            #expect(room.timeline.uploads == 0, "kein Upload nach einem unklaren Direktversand (vorhanden = \(String(describing: vorhanden)))")
            #expect(gesendet.transaktionen.count == versuche, "unverschlüsselt nicht bestätigt: kein Klartext")
            let jetzt = try #require(chat.ausgang.eintrag(eintrag.id))
            #expect(jetzt.zustand == .fehler && jetzt.rohOffen != nil)
            #expect(jetzt.meldung?.contains("Nicht zugestellt") == true)
        }
        // The room really turned encrypted: still nothing in plaintext, still no upload.
        zustand.unverschluesselt = false
        await chat.erneutSenden(eintrag.id)
        #expect(gesendet.transaktionen.count == versuche && room.timeline.uploads == 0)
        // Back to a confirmed plaintext room: the very same PUT goes out and the entry is done.
        zustand.unverschluesselt = true
        zustand.vorhanden = nil
        gesendet.antwort = .gesendet(ereignisID: nil)
        await chat.erneutSenden(eintrag.id)
        #expect(room.timeline.uploads == 0)
        #expect(Set(gesendet.transaktionen) == [offen.transaktion], "immer dieselbe Transaktions-ID")
        #expect(chat.ausgang.eintrag(eintrag.id) == nil)
    }

    /// The state is read before every one of the up to three attempts.
    @Test func theEncryptionStateIsCheckedBeforeEveryAttempt() async throws {
        let url = try datei("bericht.pdf", inhalt: "erfundene Bytes")
        let index = MedienIndex(datei: verzeichnis().appendingPathComponent("i.json"))
        merkeBekannt(index, url)
        let gesendet = Gesendet()
        gesendet.antwort = .unklar
        let zustand = Zustand(unverschluesselt: true)
        let (chat, room) = await chat(index: index, zustand: zustand, gesendet: gesendet)
        // After open (check 1): send start (2), attempt 1 (3) ok, attempt 2 (4) says encrypted.
        zustand.reihe = [true, true, false]
        zustand.abfragen = 0
        #expect(await chat.sendAttachment(url) == false)
        #expect(gesendet.transaktionen.count == 1, "der zweite Versuch geht nicht mehr im Klartext hinaus")
        #expect(room.timeline.uploads == 0)
        #expect(zustand.abfragen >= 3)
    }

    @Test func onlyAConfirmedPlaintextStateOpensTheDirectWay() async {
        #expect(await ConversationModel.istUnverschluesselt { .notEncrypted })
        #expect(!(await ConversationModel.istUnverschluesselt { .encrypted }))
        #expect(!(await ConversationModel.istUnverschluesselt { .unknown }))
        struct Fehler: Error {}
        #expect(!(await ConversationModel.istUnverschluesselt { throw Fehler() }))
    }

    @Test func theRoomStateFromTheSdkDecidesAtOpen() async throws {
        for (zustand, erwartet) in [(EncryptionState.notEncrypted, false), (.encrypted, true), (.unknown, true)] {
            let room = UploadRoom()
            let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil,
                                         ausgang: Sendeausgang(ordner: verzeichnis()))
            chat.zustandAbfrage = { zustand }
            await chat.open()
            #expect(chat.verschluesselt == erwartet)
        }
    }

    // MARK: - Network seams

    private func inbox() throws -> InboxModel {
        let sitzung = StoredSession(homeserverURL: "https://hs.invalid/", userID: "@ich:hs", deviceID: "GERAET",
                                    accessToken: "erfundener-token", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(sitzung), dataDirectory: verzeichnis(),
                          defaults: Testsuite.defaults("mn-wv"),
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }

    private final class Anfragen: @unchecked Sendable { var liste: [URLRequest] = [] }

    @Test func theDirectSendUsesPathTransactionAndToken() async throws {
        let inbox = try inbox()
        let anfragen = Anfragen()
        inbox.medienVersandTransport = { anfrage in
            anfragen.liste.append(anfrage)
            let http = HTTPURLResponse(url: anfrage.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("{}".utf8), http)
        }
        let ergebnis = await inbox.sendeRohesEreignis(raum: "!raum:hs", inhalt: #"{"msgtype":"m.file"}"#, transaktion: "pling-wv-abc")
        #expect(ergebnis == .gesendet(ereignisID: nil))
        let anfrage = try #require(anfragen.liste.first)
        #expect(anfrage.httpMethod == "PUT")
        #expect(anfrage.url?.path == "/_matrix/client/v3/rooms/!raum:hs/send/m.room.message/pling-wv-abc")
        #expect(anfrage.value(forHTTPHeaderField: "Authorization") == "Bearer erfundener-token")
        #expect(anfrage.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(anfrage.httpBody == Data(#"{"msgtype":"m.file"}"#.utf8))
        // A lost connection or timeout is unclear, never "refused".
        inbox.medienVersandTransport = { _ in throw URLError(.timedOut) }
        #expect(await inbox.sendeRohesEreignis(raum: "!raum:hs", inhalt: "{}", transaktion: "t") == .unklar)
    }

    @Test func theExistenceCheckAsksForOneByteAndReadsOnlyTheStatus() async throws {
        let inbox = try inbox()
        let anfragen = Anfragen()
        let status = StatusFolge()
        inbox.medienStatusTransport = { anfrage in
            anfragen.liste.append(anfrage)
            return HTTPURLResponse(url: anfrage.url!, statusCode: status.naechster(), httpVersion: nil, headerFields: nil)!
        }
        status.werte = [206, 200, 404, 503]
        #expect(await inbox.medienVorhanden(mxc: "mxc://hs.invalid/abc123") == true)
        #expect(await inbox.medienVorhanden(mxc: "mxc://hs.invalid/abc123") == true)
        #expect(await inbox.medienVorhanden(mxc: "mxc://hs.invalid/abc123") == false)
        #expect(await inbox.medienVorhanden(mxc: "mxc://hs.invalid/abc123") == nil, "5xx ist unklar")
        let anfrage = try #require(anfragen.liste.first)
        #expect(anfrage.url?.path == "/_matrix/client/v1/media/download/hs.invalid/abc123")
        #expect(anfrage.value(forHTTPHeaderField: "Range") == "bytes=0-0")
        #expect(anfrage.value(forHTTPHeaderField: "Authorization") == "Bearer erfundener-token")
        #expect(await inbox.medienVorhanden(mxc: "kein-mxc") == nil)
        inbox.medienStatusTransport = { _ in throw URLError(.notConnectedToInternet) }
        #expect(await inbox.medienVorhanden(mxc: "mxc://hs.invalid/abc123") == nil)
    }

    private final class StatusFolge: @unchecked Sendable {
        var werte: [Int] = []
        func naechster() -> Int { werte.isEmpty ? 500 : werte.removeFirst() }
    }

    // MARK: - Bridge failure notice

    private func zeile(_ id: String, von: String, name: String, art: MessageKind = .text, body: String = "x", eigen: Bool = false,
                       mxc: String? = nil, fehlerFuer: String? = nil, minute: Double = 0) -> TimelineRow {
        .message(ChatMessage(id: id, eventID: id, senderID: von, senderName: name, body: body, kind: art,
                             timestamp: Date(timeIntervalSince1970: 1_800_000_000 + minute * 60), isOwn: eigen,
                             mediaURL: mxc, bridgeFehlerFuer: fehlerFuer))
    }

    @Test func aBridgeNoticeMarksOnlyTheEventItNamesAndOnlyFromTheBot() {
        let notiz = "\u{26A0}\u{FE0F} Your message was not bridged: failed to download media"
        let original = zeile("$v", von: "@ich:hs", name: "Ich", art: .video("film.mp4"), eigen: true, mxc: "mxc://hs/v")
        let vomBot = zeile("$n", von: "@whatsappbot:hs", name: "WhatsApp bridge bot", art: .notice, body: notiz, fehlerFuer: "$v", minute: 1)
        #expect(ConversationModel.bridgeAbgelehnte(in: [original, vomBot]) == ["$v"])
        // A room member copying the wording does not trigger the button.
        let nachgemacht = zeile("$m", von: "@mallory:hs", name: "Mallory", art: .notice, body: notiz, fehlerFuer: "$v", minute: 1)
        #expect(ConversationModel.bridgeAbgelehnte(in: [original, nachgemacht]).isEmpty)
        // After the resend (a later own event with the same file) the old row is not offered again, also after reopening.
        let neu = zeile("$v2", von: "@ich:hs", name: "Ich", art: .video("film.mp4"), eigen: true, mxc: "mxc://hs/v", minute: 5)
        #expect(ConversationModel.bridgeAbgelehnte(in: [original, vomBot, neu]).isEmpty)
    }
}
