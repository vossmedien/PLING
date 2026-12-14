import Foundation
import Testing
import MatrixRustSDK
import UniformTypeIdentifiers
@testable import MNMatrix
import MNCore

/// The large-attachment path: the server's own ceiling is read, the outbox refuses before copying, and a failure is
/// classified so "zu groß", "Zeitüberschreitung" and "Netzwerk" no longer read the same. No account, no network.
@Suite @MainActor struct GrosseAnhaengeTests {
    private let mb: Int64 = 1024 * 1024

    private func ordner() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-gross-\(UUID().uuidString)", isDirectory: true)
    }

    private func datei(_ name: String, bytes: Int) throws -> URL {
        let quelle = FileManager.default.temporaryDirectory.appendingPathComponent("mn-gross-quelle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: quelle, withIntermediateDirectories: true)
        let url = quelle.appendingPathComponent(name)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    // MARK: - Server limit

    @Test func theServerLimitIsReadFromTheMediaConfig() throws {
        let request = try MedienkonfigurationAbruf.request(homeserver: "https://hs.invalid/", accessToken: "erfunden")
        #expect(request.url?.absoluteString == "https://hs.invalid/_matrix/client/v1/media/config")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer erfunden")
        #expect(request.httpMethod == "GET")
    }

    @Test func theUploadSizeIsDecoded() {
        let daten = Data(#"{"m.upload.size": 268435456}"#.utf8)
        #expect(MedienkonfigurationAbruf.decode(daten).uploadSize == 256 * mb)
        // A server without the key, with zero or with the wrong type stays unknown instead of blocking every send.
        #expect(MedienkonfigurationAbruf.decode(Data("{}".utf8)).uploadSize == nil)
        #expect(MedienkonfigurationAbruf.decode(Data(#"{"m.upload.size": 0}"#.utf8)).uploadSize == nil)
        #expect(MedienkonfigurationAbruf.decode(Data(#"{"m.upload.size": "viel"}"#.utf8)).uploadSize == nil)
        #expect(MedienkonfigurationAbruf.decode(Data("kein json".utf8)).uploadSize == nil)
    }

    @Test func aReadingServerAndAMissingEndpointBothEndWell() async {
        let antwort = HTTPURLResponse(url: URL(string: "https://hs.invalid/_matrix/client/v1/media/config")!,
                                      statusCode: 200, httpVersion: nil, headerFields: nil)!
        let gelesen = await MedienkonfigurationAbruf.laden(
            homeserver: "https://hs.invalid", accessToken: "erfunden",
            transport: { _ in (Data(#"{"m.upload.size": 104857600}"#.utf8), antwort) })
        #expect(gelesen.uploadSize == 100 * mb)

        // An older homeserver answers 404: unknown, not an error, and the send falls back to the service limit.
        let fehlt = HTTPURLResponse(url: URL(string: "https://hs.invalid/_matrix/client/v1/media/config")!,
                                    statusCode: 404, httpVersion: nil, headerFields: nil)!
        let unbekannt = await MedienkonfigurationAbruf.laden(
            homeserver: "https://hs.invalid", accessToken: "erfunden",
            transport: { _ in (Data(#"{"errcode":"M_UNRECOGNIZED"}"#.utf8), fehlt) })
        #expect(unbekannt.uploadSize == nil)
    }

    // MARK: - Refusal before the upload

    @Test func aFileOverTheServerLimitIsRefusedBeforeItIsCopied() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: try datei("film.mp4", bytes: 8192), roomID: "!r", art: .video)
        let ergebnis = await ausgang.kopiere(eintrag.id, von: try datei("film.mp4", bytes: 8192),
                                             klasse: .video, server: 4096, dienst: nil)
        guard case .zuGross(let groesse, let grenze) = ergebnis else {
            Issue.record("über der Servergrenze muss vor dem Kopieren abgelehnt werden"); return
        }
        #expect(groesse == 8192)
        #expect(grenze.herkunft == .server)
        #expect(grenze.bytes == 4096)
        // Nothing was copied: no upload can start from the outbox copy.
        #expect(!FileManager.default.fileExists(atPath: ausgang.datei(eintrag.id)?.path ?? ""))
    }

    @Test func theServiceLimitRefusesWithItsOwnName() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let whatsapp = DienstMediengrenze(dienstID: "whatsapp", name: "WhatsApp", medien: 4096, video: 4096,
                                          datei: 1_000_000, quelle: "Labor", stand: "2026-11-03")
        let eintrag = ausgang.anlegen(url: try datei("bild.png", bytes: 8192), roomID: "!r", art: .bild)
        let ergebnis = await ausgang.kopiere(eintrag.id, von: try datei("bild.png", bytes: 8192),
                                             klasse: .bild, server: 256 * mb, dienst: whatsapp)
        guard case .zuGross(_, let grenze) = ergebnis else {
            Issue.record("über der Dienstgrenze muss abgelehnt werden"); return
        }
        #expect(grenze.dienst == "WhatsApp")
        let text = MedienGrenzen.meldung(dateiname: "bild.png", groesse: 8192, grenze: grenze)
        #expect(text.contains("WhatsApp"))
    }

    @Test func aLongVideoIsCopiedAsADocument() async throws {
        let ausgang = Sendeausgang(ordner: ordner())
        let whatsapp = DienstMediengrenze(dienstID: "whatsapp", name: "WhatsApp", medien: 4096, video: 4096,
                                          datei: 100_000, quelle: "Labor", stand: "2026-11-03")
        let eintrag = ausgang.anlegen(url: try datei("urlaub.mp4", bytes: 8192), roomID: "!r", art: .video)
        let ergebnis = await ausgang.kopiere(eintrag.id, von: try datei("urlaub.mp4", bytes: 8192),
                                             klasse: .video, server: 256 * mb, dienst: whatsapp)
        guard case .alsDatei(let kopie, let grenze, _) = ergebnis else {
            Issue.record("Video über der Mediengrenze muss als Datei durchgehen"); return
        }
        #expect(grenze.bytes == 100_000)
        #expect(FileManager.default.fileExists(atPath: kopie.path))
        ausgang.artSetzen(eintrag.id, .datei)
        #expect(ausgang.eintrag(eintrag.id)?.art == .datei)
    }

    // MARK: - Classification

    @Test func aServerRefusalReadsAsTooLarge() {
        let fehler = ClientError.MatrixApi(kind: .tooLarge, code: "M_TOO_LARGE", msg: "too large", details: nil)
        #expect(Sendefehler.art(fuer: fehler) == .zuGross)
        #expect(Sendefehler.meldung(dateiname: "film.mp4", art: .zuGross).contains("zu groß"))
    }

    @Test func aTimeoutReadsAsTimeout() {
        #expect(Sendefehler.art(fuer: URLError(.timedOut)) == .zeitueberschreitung)
        #expect(Sendefehler.art(fuer: ClientError.MatrixApi(kind: .connectionTimeout, code: "M_UNKNOWN",
                                                           msg: "timed out", details: nil)) == .zeitueberschreitung)
        let text = Sendefehler.meldung(dateiname: "film.mp4", art: .zeitueberschreitung)
        #expect(text.contains("zu lange gedauert"))
    }

    @Test func aLostConnectionReadsAsNetwork() {
        #expect(Sendefehler.art(fuer: URLError(.notConnectedToInternet)) == .netzwerk)
        #expect(Sendefehler.art(fuer: URLError(.networkConnectionLost)) == .netzwerk)
        let text = Sendefehler.meldung(dateiname: "film.mp4", art: .netzwerk)
        #expect(text.contains("keine Verbindung"))
    }

    @Test func anUnknownFailureStaysGeneric() {
        struct EigenerFehler: Error {}
        #expect(Sendefehler.art(fuer: EigenerFehler()) == .anderer)
        #expect(Sendefehler.meldung(dateiname: "film.mp4", art: .anderer).contains("konnte nicht gesendet werden"))
    }

    /// The stored row carries the reason, so the chat and the outbox show the same text after a restart.
    @Test func theOutboxKeepsTheReason() {
        let ausgang = Sendeausgang(ordner: ordner())
        let eintrag = ausgang.anlegen(url: URL(fileURLWithPath: "/tmp/film.mp4"), roomID: "!r", art: .video)
        ausgang.zustand(eintrag.id, .fehler, meldung: "zu groß", art: .zuGross)
        #expect(ausgang.eintrag(eintrag.id)?.fehlerart == .zuGross)
    }
}
