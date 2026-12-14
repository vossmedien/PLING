import CryptoKit
import Foundation
import MatrixRustSDK
import Testing
import UniformTypeIdentifiers
@testable import MNMatrix
import MNCore
import MNTestSupport

private final class Griff: TaskHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func cancel() {}
}

private final class Eingereiht: SendAttachmentJoinHandle, @unchecked Sendable {
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func join() async throws {}
    override func cancel() {}
}

/// A timeline that keeps the bytes of the file it is asked to upload, read at the moment of the call: exactly what
/// the SDK would send to the homeserver.
private final class BytesTimeline: Timeline, @unchecked Sendable {
    struct Upload { let art: String; let name: String; let bytes: Data }
    private let lock = NSLock()
    private var liste: [Upload] = []
    var uploads: [Upload] { lock.withLock { liste } }

    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func addListener(listener: TimelineListener) async -> TaskHandle { Griff() }
    override func fetchMembers() async {}
    override func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }

    private func merke(_ art: String, _ params: UploadParameters) -> SendAttachmentJoinHandle {
        if case .file(let pfad) = params.source {
            let url = URL(fileURLWithPath: pfad)
            let bytes = (try? Data(contentsOf: url)) ?? Data()
            lock.withLock { liste.append(Upload(art: art, name: url.lastPathComponent, bytes: bytes)) }
        }
        return Eingereiht()
    }

    override func sendImage(params: UploadParameters, thumbnailSource: UploadSource?,
                            imageInfo: ImageInfo) throws -> SendAttachmentJoinHandle {
        merke("bild", params)
    }

    override func sendFile(params: UploadParameters, fileInfo: FileInfo) throws -> SendAttachmentJoinHandle {
        merke("datei", params)
    }
}

private final class BytesRoom: Room, @unchecked Sendable {
    let timeline = BytesTimeline()
    init() { super.init(noHandle: .init()) }
    required init(unsafeFromHandle handle: UInt64) { fatalError("no SDK object") }
    override func id() -> String { "!erfunden:hs" }
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { timeline }
    override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle { Griff() }
    override func typingNotice(isTyping: Bool) async throws {}
}

/// #44 at the one place every attachment passes (`ConversationModel.sende`): what reaches the upload carries no GPS
/// block, a picture without one goes out byte for byte, and a picture whose place cannot be removed is not uploaded.
/// Invented pictures and coordinates, no network.
@Suite @MainActor struct StandortSendewegTests {
    private let ordner: URL
    private let konto = "https://hs.invalid|@ich:hs"
    /// Events that went out the direct way, with a known mxc URI instead of an upload.
    private let direkt = Direkt()

    private final class Direkt: @unchecked Sendable {
        private let lock = NSLock()
        private var liste: [String] = []
        var inhalte: [String] { lock.withLock { liste } }
        func merke(_ json: String) { lock.withLock { liste.append(json) } }
    }

    /// What the cleaning makes of this file, without touching it: the bytes an upload must carry.
    private func bereinigt(_ quelle: URL) throws -> Data {
        let kopie = ordner.appendingPathComponent("erwartet-\(UUID().uuidString)-\(quelle.lastPathComponent)")
        try FileManager.default.copyItem(at: quelle, to: kopie)
        #expect(Standortbereinigung.bereinige(kopie) != .gescheitert)
        return try Data(contentsOf: kopie)
    }

    init() throws {
        ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-standort-weg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
    }

    private func sha(_ daten: Data) -> String {
        SHA256.hash(data: daten).map { String(format: "%02x", $0) }.joined()
    }

    private func chat(unverschluesselt: Bool = false, index: MedienIndex? = nil) async -> (ConversationModel, BytesRoom) {
        let room = BytesRoom()
        let chat = ConversationModel(room: room, client: nil, ownUserID: "@ich:hs", summary: nil, bridge: nil,
                                     ausgang: Sendeausgang(ordner: ordner.appendingPathComponent("ausgang-\(UUID().uuidString)")))
        chat.verschluesselungsPruefung = { unverschluesselt }
        if let index {
            chat.medienIndex = index
            chat.medienKonto = konto
            chat.medienVorhanden = { _ in true }
            let direkt = direkt
            chat.rohesEreignis = { _, json, _ in
                direkt.merke(json)
                return .gesendet(ereignisID: nil)
            }
        }
        await chat.open()
        return (chat, room)
    }

    @Test(arguments: StandortSendewegTests.formate)
    func einBildGehtOhneStandortInDenUpload(endung: String, typ: String) async throws {
        let quelle = ordner.appendingPathComponent("foto.\(endung)")
        try Standortbild.schreibe(try #require(UTType(typ)), nach: quelle)
        let original = try Data(contentsOf: quelle)
        let pixel = try #require(Standortbild.rohpixel(original))
        let (chat, room) = await chat()

        #expect(await chat.sendAttachment(quelle))

        let upload = try #require(room.timeline.uploads.first)
        #expect(room.timeline.uploads.count == 1 && upload.art == "bild" && upload.name == "foto.\(endung)")
        let befund = Standortbild.befund(upload.bytes)
        #expect(befund.standort.isEmpty && !befund.datumInBytes, "der Upload trägt keinen GPS-Block: \(befund)")
        #expect(befund.ausrichtung == Standortbild.ausrichtung && befund.profil == Standortbild.profil)
        #expect(befund.aufnahmezeit == Standortbild.aufnahmezeit && befund.kamera == Standortbild.kamera)
        #expect(Standortbild.rohpixel(upload.bytes) == pixel)
        // The user's own file is not ours to change: only the outbox copy is cleaned.
        #expect(try Data(contentsOf: quelle) == original)
    }

    nonisolated static let formate = [("jpg", "public.jpeg"), ("heic", "public.heic"), ("png", "public.png"),
                                      ("tiff", "public.tiff")]

    @Test(arguments: StandortSendewegTests.formate)
    func einBildOhneStandortGehtBytegleichHinaus(endung: String, typ: String) async throws {
        let quelle = ordner.appendingPathComponent("ohne.\(endung)")
        try Standortbild.schreibe(try #require(UTType(typ)), nach: quelle, mitStandort: false)
        let (chat, room) = await chat()
        #expect(await chat.sendAttachment(quelle))
        let upload = try #require(room.timeline.uploads.first)
        #expect(sha(upload.bytes) == sha(try Data(contentsOf: quelle)))
    }

    /// The failure case: no lossless way for this format. Nothing is uploaded, the row says why, and the retry from
    /// the outbox copy does not upload either.
    @Test func laesstSichDerStandortNichtEntfernenWirdNichtGesendet() async throws {
        let quelle = ordner.appendingPathComponent("bewegt.gif")
        try Standortbild.schreibe(.gif, nach: quelle)
        let (chat, room) = await chat()

        #expect(await chat.sendAttachment(quelle) == false)

        #expect(room.timeline.uploads.isEmpty, "nichts erreicht den Upload")
        let eintrag = try #require(chat.ausgang.eintraege.first)
        #expect(eintrag.zustand == .fehler && eintrag.meldung == Standortbereinigung.meldung(dateiname: "bewegt.gif"))
        #expect(chat.errorMessage == Standortbereinigung.meldung(dateiname: "bewegt.gif"))
        await chat.erneutSenden(eintrag.id)
        #expect(room.timeline.uploads.isEmpty, "auch „Erneut senden“ lädt die Kopie mit Standort nicht hoch")
        #expect(chat.ausgang.eintrag(eintrag.id)?.zustand == .fehler)
    }

    /// Decided by the content: a photo without a file extension goes out as a document and is cleaned all the same.
    @Test func einBildAlsDokumentWirdAuchBereinigt() async throws {
        let quelle = ordner.appendingPathComponent("foto-ohne-endung")
        try Standortbild.schreibe(.jpeg, nach: quelle)
        let (chat, room) = await chat()
        #expect(await chat.sendAttachment(quelle))
        let upload = try #require(room.timeline.uploads.first)
        #expect(upload.art == "datei")
        #expect(Standortbild.befund(upload.bytes).standort.isEmpty && !Standortbild.befund(upload.bytes).datumInBytes)
    }

    /// An older build uploaded this very photo with its place and remembered the mxc URI under the original's hash.
    /// That upload must not be sent again, whatever size the entry carries: the cleaned bytes have their own hash
    /// and upload anew.
    @Test func einFruehererUploadMitStandortWirdNichtWiederverwendet() async throws {
        let quelle = ordner.appendingPathComponent("foto.jpg")
        try Standortbild.schreibe(.jpeg, nach: quelle)
        let original = try Data(contentsOf: quelle)
        let sauber = try bereinigt(quelle)
        let index = MedienIndex(datei: ordner.appendingPathComponent("index.json"))
        for groesse in [original.count, sauber.count] {
            index.merke(konto: konto, hash: sha(original), size: Int64(groesse), mxc: "mxc://hs/mit-standort",
                        mimetype: "image/jpeg", verschluesselt: false)
        }
        let (chat, room) = await chat(unverschluesselt: true, index: index)

        #expect(await chat.sendAttachment(quelle))

        #expect(direkt.inhalte.isEmpty, "die alte URI geht nicht noch einmal hinaus")
        let upload = try #require(room.timeline.uploads.first, "ein neuer Upload statt der alten URI")
        #expect(upload.bytes == sauber && Standortbild.befund(upload.bytes).standort.isEmpty)
    }

    /// The other side of the same rule: the hash that is looked up belongs to the cleaned bytes, so a photo cleaned
    /// and uploaded before is found again and not uploaded twice.
    @Test func derHashGiltDenBereinigtenBytes() async throws {
        let quelle = ordner.appendingPathComponent("foto.jpg")
        try Standortbild.schreibe(.jpeg, nach: quelle)
        let sauber = try bereinigt(quelle)
        let index = MedienIndex(datei: ordner.appendingPathComponent("index.json"))
        index.merke(konto: konto, hash: sha(sauber), size: Int64(sauber.count), mxc: "mxc://hs/ohne-standort",
                    mimetype: "image/jpeg", verschluesselt: false)
        let (chat, room) = await chat(unverschluesselt: true, index: index)

        #expect(await chat.sendAttachment(quelle))

        #expect(room.timeline.uploads.isEmpty, "kein zweiter Upload derselben bereinigten Bytes")
        let inhalt = try #require(direkt.inhalte.first.flatMap { $0.data(using: .utf8) })
        let ereignis = try JSONSerialization.jsonObject(with: inhalt) as? [String: Any]
        #expect(direkt.inhalte.count == 1 && ereignis?["url"] as? String == "mxc://hs/ohne-standort")
    }

    /// Decided by the content, not the name: a photo under a film's extension takes the video way and is cleaned.
    @Test func einBildUnterFilmendungWirdAuchBereinigt() async throws {
        let quelle = ordner.appendingPathComponent("foto.mov")
        try Standortbild.schreibe(.jpeg, nach: quelle)
        let (chat, room) = await chat()
        let gesehen = Direkt()
        chat.videoSendePort = { params, _, _ in
            guard case .file(let pfad) = params.source,
                  let bytes = try? Data(contentsOf: URL(fileURLWithPath: pfad)) else { return }
            let befund = Standortbild.befund(bytes)
            gesehen.merke(befund.standort.isEmpty && !befund.datumInBytes ? "sauber" : "mit Standort")
        }

        #expect(await chat.sendAttachment(quelle))

        #expect(gesehen.inhalte == ["sauber"] && room.timeline.uploads.isEmpty)
    }

    /// A failed entry stored by an older build still holds a copy with the place; "Erneut senden" cleans it first.
    @Test func eineAlteKopieImAusgangWirdBeimErneutenSendenBereinigt() async throws {
        let (chat, room) = await chat()
        let quelle = ordner.appendingPathComponent("alt.jpg")
        try Standortbild.schreibe(.jpeg, nach: quelle)
        let eintrag = chat.ausgang.anlegen(url: quelle, roomID: "!erfunden:hs", art: .bild)
        let kopie = try #require(chat.ausgang.datei(eintrag.id))
        try FileManager.default.createDirectory(at: kopie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: quelle, to: kopie)
        chat.ausgang.zustand(eintrag.id, .fehler, meldung: "Beim Schließen der App unterbrochen – nicht gesendet.")

        await chat.erneutSenden(eintrag.id)

        let upload = try #require(room.timeline.uploads.first)
        #expect(Standortbild.befund(upload.bytes).standort.isEmpty && !Standortbild.befund(upload.bytes).datumInBytes)
    }
}
