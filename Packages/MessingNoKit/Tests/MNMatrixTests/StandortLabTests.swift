import CryptoKit
import Foundation
import MatrixRustSDK
import Testing
import UniformTypeIdentifiers
import MNCore
import MNTestSupport
@testable import MNMatrix

/// #44 through the real send path against the invented lab homeserver: the real SDK uploads what `ConversationModel`
/// hands it, and the test reads back the bytes the server received. Invented pictures and coordinates, an invented
/// account and room; nothing of a real account.
///
/// ```
/// python3 Scripts/perf/fake_homeserver.py --port 18471 --rooms 6 --long-rooms 0 --latency-ms 0 &
/// MN_FAKE_HOMESERVER=http://127.0.0.1:18471 swift test --filter StandortLabTests
/// ```
@MainActor @Suite(.serialized) struct StandortLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    private static let raum = "!raum0:fake.local"
    private static let ich = "@ich:fake.local"

    @Test(.enabled(if: StandortLabTests.server != nil), .timeLimit(.minutes(5)))
    func derHomeserverBekommtKeinenStandort() async throws {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-standort-lab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }

        let client = try await ClientBuilder().homeserverUrl(url: base.absoluteString)
            .slidingSyncVersionBuilder(versionBuilder: .native).build()
        try await client.login(username: "ich", password: "erfunden", initialDeviceName: "Labor", deviceId: nil)
        let sync = try await client.syncService().finish()
        await sync.start()
        let zimmer = try await warte { try? client.getRoom(roomId: Self.raum) }
        let chat = ConversationModel(room: zimmer, client: client, ownUserID: Self.ich, summary: nil,
                                     ausgang: Sendeausgang(ordner: ordner.appendingPathComponent("ausgang")))
        await chat.open()
        _ = try await warte { chat.rows.isEmpty ? nil : true }
        _ = try await abrufen("/_perf/uploads-clear")

        var zeilen: [String] = []
        let faelle: [(String, UTType, Bool)] = [("jpg", .jpeg, true), ("heic", .heic, true), ("png", .png, true),
                                                ("tiff", .tiff, true), ("jpg", .jpeg, false), ("heic", .heic, false)]
        for (nummer, fall) in faelle.enumerated() {
            let (endung, typ, mitStandort) = fall
            let name = "labor-\(mitStandort ? "mit" : "ohne")-standort.\(endung)"
            let quelle = ordner.appendingPathComponent(name)
            try Standortbild.schreibe(typ, nach: quelle, mitStandort: mitStandort)
            let original = try Data(contentsOf: quelle)
            let vorher = Standortbild.befund(original)
            #expect(vorher.standort.isEmpty != mitStandort)

            #expect(await chat.sendAttachment(quelle), "\(name): \(chat.errorMessage ?? "ohne Meldung")")

            // `sendAttachment` returns when the event stands in the send queue; the server counts the finished upload.
            _ = try await warte { try await self.hochladungen().count > nummer ? true : nil }
            let angekommen = try await abrufen("/_matrix/client/v1/media/download/fake.local/upload-\(nummer + 1)")
            let nachher = Standortbild.befund(angekommen)
            #expect(nachher.standort.isEmpty && !nachher.datumInBytes, "\(name) kam mit GPS-Block an: \(nachher)")
            #expect(nachher.ausrichtung == Standortbild.ausrichtung && nachher.profil == Standortbild.profil)
            #expect(nachher.aufnahmezeit == Standortbild.aufnahmezeit && nachher.kamera == Standortbild.kamera)
            #expect(Standortbild.rohpixel(angekommen) == Standortbild.rohpixel(original), "\(name): Pixel verändert")
            if !mitStandort { #expect(sha(angekommen) == sha(original), "\(name) ging nicht bytegleich hinaus") }
            zeilen.append("LABOR \(name): vorher [\(vorher)] sha \(sha(original).prefix(12)) → am Server [\(nachher)] "
                + "sha \(sha(angekommen).prefix(12)), Pixel gleich \(Standortbild.rohpixel(angekommen) == Standortbild.rohpixel(original))")
        }
        // The evidence for the issue: what went in and what the server holds.
        for zeile in zeilen { print(zeile) }
        chat.abbrechen()
        await sync.stop()
    }

    // MARK: - Lab plumbing

    private func sha(_ daten: Data) -> String {
        SHA256.hash(data: daten).map { String(format: "%02x", $0) }.joined()
    }

    private struct Hochladung: Decodable { let name: String; let size: Int64; let accepted: Bool }

    private func hochladungen() async throws -> [Hochladung] {
        struct Antwort: Decodable { let uploads: [Hochladung] }
        return try JSONDecoder().decode(Antwort.self, from: try await abrufen("/_perf/uploads")).uploads
    }

    private func abrufen(_ pfad: String) async throws -> Data {
        let base = try #require(Self.server)
        let url = try #require(URL(string: base.absoluteString + pfad))
        let (daten, antwort) = try await URLSession.shared.data(from: url)
        guard (antwort as? HTTPURLResponse)?.statusCode == 200 else { throw LaborFehler("\(pfad) antwortete nicht mit 200") }
        return daten
    }

    /// Waits for a lab state; each probe may ask the lab server, so it polls every 100 ms.
    private func warte<T>(_ pruefung: () async throws -> T?) async throws -> T {
        guard let wert = try await Warten.wert(takt: .milliseconds(100), pruefung) else {
            throw LaborFehler("Zustand trat bis zur Hängegrenze nicht ein")
        }
        return wert
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
