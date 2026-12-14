import Foundation
import MNAccess
import SQLite3
import Testing
@testable import MNSearch

/// Stage 2a index core with invented messages only. Each test owns a throw-away folder and an in-memory key store,
/// so no test reaches the user's keychain or the app's folders.
@Suite struct SuchIndexTests {
    let ordner = FileManager.default.temporaryDirectory
        .appendingPathComponent("mn-suchindex-\(UUID().uuidString)", isDirectory: true)

    private func eintrag(_ id: String, _ text: String, raum: String = "!raum-a:labor.invalid",
                         zeit: TimeInterval = 1_800_000_000) -> SuchEintrag {
        SuchEintrag(eventID: id, raumID: raum, absender: "@erfunden:labor.invalid",
                    zeit: Date(timeIntervalSince1970: zeit), text: text)
    }

    private func aufraeumen() { try? FileManager.default.removeItem(at: ordner) }

    @Test func einfuegenBearbeitenLoeschenUndSuchen() async throws {
        defer { aufraeumen() }
        let index = try SuchIndex(ordner: ordner, secrets: MemorySecretStorage())
        #expect(index.start == .leer)
        try await index.einfuegen([eintrag("$1", "Treffen am Bahnhof um acht"),
                                   eintrag("$2", "Grüße aus München", raum: "!raum-b:labor.invalid"),
                                   eintrag("$3", "Bahnhofsuhr ist kaputt")])
        #expect(try await index.anzahl() == 3)
        #expect(Set(try await index.suchen("bahnhof").map(\.eventID)) == ["$1", "$3"])
        #expect(try await index.suchen("grüße munchen").map(\.eventID) == ["$2"]) // diacritics folded
        #expect(try await index.suchen("bahnhof", raumID: "!raum-b:labor.invalid").isEmpty)

        // Edit: the old words leave the index, the new ones arrive.
        #expect(try await index.bearbeiten(eventID: "$1", text: "Treffen am Hafen"))
        #expect(try await index.suchen("bahnhof").map(\.eventID) == ["$3"])
        #expect(try await index.suchen("hafen").map(\.eventID) == ["$1"])
        #expect(try await index.bearbeiten(eventID: "$unbekannt", text: "x") == false)

        // Re-inserting an event id replaces it instead of duplicating it.
        try await index.einfuegen([eintrag("$3", "Uhr repariert")])
        #expect(try await index.anzahl() == 3)
        #expect(try await index.suchen("bahnhofsuhr").isEmpty)

        try await index.loeschen(eventIDs: ["$3"])
        #expect(try await index.suchen("uhr").isEmpty)
        #expect(try await index.anzahl() == 2)
    }

    @Test func nutzereingabeIstNieFTSSyntax() async throws {
        defer { aufraeumen() }
        let index = try SuchIndex(ordner: ordner, secrets: MemorySecretStorage())
        try await index.einfuegen([eintrag("$1", "Er sagte \"NOT\" OR text: hallo*")])
        // Operators, quotes, column filters and a stray quote must neither throw nor change the meaning.
        for anfrage in ["\"", "NOT", "text: hallo", "OR", "hallo*)", "NEAR(a b)", "  "] {
            _ = try await index.suchen(anfrage)
        }
        #expect(try await index.suchen("NOT").map(\.eventID) == ["$1"])
        #expect(try await index.suchen("text:").map(\.eventID) == ["$1"])
        #expect(try await index.suchen("   ").isEmpty)
        #expect(try await index.suchen("\" ) *").isEmpty)
    }

    @Test func indexUeberstehtNeustart() async throws {
        defer { aufraeumen() }
        let secrets = MemorySecretStorage()
        do {
            let index = try SuchIndex(ordner: ordner, secrets: secrets)
            try await index.einfuegen([eintrag("$1", "Kaffee morgen früh"), eintrag("$2", "Kuchen am Sonntag")])
            try await index.bearbeiten(eventID: "$2", text: "Torte am Sonntag")
            try await index.loeschen(eventIDs: ["$1"])
        }
        let neu = try SuchIndex(ordner: ordner, secrets: secrets)
        #expect(neu.start == .geladen)
        #expect(try await neu.anzahl() == 1)
        #expect(try await neu.suchen("torte").map(\.eventID) == ["$2"])
        #expect(try await neu.suchen("kuchen").isEmpty)
        #expect(try await neu.suchen("kaffee").isEmpty)
        // Still writable after the restart, and that survives the next one too.
        try await neu.einfuegen([eintrag("$4", "Nachher noch Tee")])
        let dritter = try SuchIndex(ordner: ordner, secrets: secrets)
        #expect(try await dritter.suchen("tee").map(\.eventID) == ["$4"])
    }

    @Test func ohneSchluesselUnlesbar() async throws {
        defer { aufraeumen() }
        let secrets = MemorySecretStorage()
        let index = try SuchIndex(ordner: ordner, secrets: secrets)
        try await index.einfuegen([eintrag("$1", "Geheimwortzebra steht hier")])

        let roh = try Data(contentsOf: index.dateiURL)
        #expect(!roh.isEmpty)
        #expect(roh.range(of: Data("Geheimwortzebra".utf8)) == nil)
        #expect(roh.range(of: Data("SQLite format 3".utf8)) == nil)
        #expect(roh.range(of: Data("nachrichten".utf8)) == nil)
        let rechte = try FileManager.default.attributesOfItem(atPath: index.dateiURL.path)[.posixPermissions] as? Int
        #expect(rechte == 0o600)

        // SQLite itself cannot open the file as a database.
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        _ = sqlite3_open_v2(index.dateiURL.path, &db, SQLITE_OPEN_READONLY, nil)
        #expect(sqlite3_exec(db, "SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_NOTADB)

        // Another key store (no key) gets nothing out of it.
        let fremd = try SuchIndex(ordner: ordner, secrets: MemorySecretStorage())
        #expect(fremd.start == .neuAufgebaut)
        #expect(try await fremd.suchen("geheimwortzebra").isEmpty)
    }

    @Test func schluesselverlustFuehrtZumNeuaufbau() async throws {
        defer { aufraeumen() }
        let secrets = MemorySecretStorage()
        do {
            let index = try SuchIndex(ordner: ordner, secrets: secrets)
            try await index.einfuegen([eintrag("$1", "Altbestand vor dem Verlust")])
            try await index.setzeReindexMarke()
            #expect(index.hatReindexMarke)
        }
        secrets.delete(SuchIndex.schluesselKonto)

        let neu = try SuchIndex(ordner: ordner, secrets: secrets)
        #expect(neu.start == .neuAufgebaut)
        #expect(try await neu.anzahl() == 0)
        #expect(!neu.hatReindexMarke) // a rebuilt index needs a new reindex
        #expect(!FileManager.default.fileExists(atPath: neu.dateiURL.path))

        // The rebuilt index works with a fresh key and survives a restart.
        try await neu.einfuegen([eintrag("$2", "Neu nach dem Verlust")])
        #expect(secrets.read(SuchIndex.schluesselKonto) != nil)
        let danach = try SuchIndex(ordner: ordner, secrets: secrets)
        #expect(danach.start == .geladen)
        #expect(try await danach.suchen("verlust").map(\.eventID) == ["$2"])
    }

    @Test func falscherSchluesselOderKaputteDateiFuehrtZumNeuaufbau() async throws {
        defer { aufraeumen() }
        let secrets = MemorySecretStorage()
        let index = try SuchIndex(ordner: ordner, secrets: secrets)
        try await index.einfuegen([eintrag("$1", "irgendwas")])
        try secrets.write(Data(repeating: 7, count: 32), account: SuchIndex.schluesselKonto)
        #expect(try SuchIndex(ordner: ordner, secrets: secrets).start == .neuAufgebaut)
        // The wrong key was discarded with the file.
        #expect(secrets.read(SuchIndex.schluesselKonto) == nil)

        let zweiter = try SuchIndex(ordner: ordner, secrets: secrets)
        try await zweiter.einfuegen([eintrag("$2", "noch was")])
        try Data("kaputt".utf8).write(to: zweiter.dateiURL)
        #expect(try SuchIndex(ordner: ordner, secrets: secrets).start == .neuAufgebaut)
    }

    @Test func loeschenEntferntReindexMarke() async throws {
        defer { aufraeumen() }
        let secrets = MemorySecretStorage()
        let index = try SuchIndex(ordner: ordner, secrets: secrets)
        try await index.einfuegen([eintrag("$1", "Notiz eins"), eintrag("$2", "Notiz zwei")])
        try await index.setzeReindexMarke()

        // Deleting single messages keeps the mark: the rest of the index is still complete.
        try await index.loeschen(eventIDs: ["$1"])
        #expect(index.hatReindexMarke)

        try await index.allesLoeschen()
        #expect(!index.hatReindexMarke)
        #expect(!FileManager.default.fileExists(atPath: index.dateiURL.path))
        #expect(secrets.read(SuchIndex.schluesselKonto) == nil)
        #expect(try await index.anzahl() == 0)

        // Nothing comes back after a restart, and the emptied index is usable again.
        let neu = try SuchIndex(ordner: ordner, secrets: secrets)
        #expect(neu.start == .leer)
        #expect(!neu.hatReindexMarke)
        try await neu.einfuegen([eintrag("$3", "frisch")])
        #expect(try await neu.suchen("notiz").isEmpty)
        #expect(try await neu.suchen("frisch").map(\.eventID) == ["$3"])
    }
}
