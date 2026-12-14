import CryptoKit
import Foundation
import MNAccess
import SQLite3

/// One message as the index stores it. Only text the app already shows; no media, no keys.
public struct SuchEintrag: Sendable, Equatable {
    public let eventID: String
    public let raumID: String
    public let absender: String
    public let zeit: Date
    public let text: String

    public init(eventID: String, raumID: String, absender: String, zeit: Date, text: String) {
        self.eventID = eventID
        self.raumID = raumID
        self.absender = absender
        self.zeit = zeit
        self.text = text
    }
}

/// How the index came up. `neuAufgebaut` means an index file existed but could not be opened (key lost, wrong key,
/// damaged file): it was discarded together with its reindex mark, and the caller fills it again from the sync.
public enum SuchIndexStart: Sendable, Equatable {
    case leer
    case geladen
    case neuAufgebaut
}

public enum SuchIndexFehler: Error, Equatable {
    case sqlite(String)
    case schluesselNichtGespeichert
    case schreibenFehlgeschlagen
}

/// Stage 2a search index: SQLite FTS5 in memory, on disk only as one AES-GCM sealed file with its key in the
/// keychain (`SecretStorage`, the app passes `SchluesselSpeicher.geheimerSpeicher`). No plaintext page ever touches
/// the disk, because the system SQLite has no encryption of its own; the database is serialized and sealed whole.
///
/// Known ceiling: every change rewrites the whole sealed file (`sqlite3_serialize`), and the in-memory database is
/// bounded by SQLite's memdb limit (1 GiB by default). That is fine for a few hundred thousand short messages; if
/// the index grows past that, the upgrade path is a page-level encrypted store (SQLCipher or an encrypting VFS)
/// behind the same API. While the app runs, key and plaintext live in this process (docs/MCP-PLAN.md).
///
/// One writer: exactly one instance per folder, in the app process. A second process writing the same file would
/// overwrite the other's changes (whole-file writes). `SecretStorage.read` cannot tell a missing key from a locked
/// keychain, so the index must be opened only while the keychain is readable (the app runs unlocked); otherwise it
/// is discarded and rebuilt like after a key loss, which costs coverage but never leaks.
public actor SuchIndex {
    public static let schluesselKonto = "search.index.key"
    public static let dateiname = "suchindex.sealed"
    /// Present once a full reindex (backfill) filled the index. "Gesamten Index löschen" removes it with the index,
    /// so a later backfill does not believe the old content is still there.
    public static let reindexMarkeName = "reindexed-v1"

    public nonisolated let ordner: URL
    public nonisolated let start: SuchIndexStart
    private let secrets: any SecretStorage
    private var verbindung: Verbindung
    private var db: OpaquePointer { verbindung.db }

    public nonisolated var dateiURL: URL { ordner.appendingPathComponent(Self.dateiname, isDirectory: false) }
    public nonisolated var reindexMarkeURL: URL { ordner.appendingPathComponent(Self.reindexMarkeName, isDirectory: false) }

    public init(ordner: URL, secrets: any SecretStorage) throws {
        self.ordner = ordner
        self.secrets = secrets
        let datei = ordner.appendingPathComponent(Self.dateiname, isDirectory: false)
        let marke = ordner.appendingPathComponent(Self.reindexMarkeName, isDirectory: false)
        let fm = FileManager.default
        if fm.fileExists(atPath: datei.path) {
            if let key = secrets.read(Self.schluesselKonto),
               let geladen = try? Self.oeffne(versiegelt: Data(contentsOf: datei), key: key) {
                verbindung = Verbindung(geladen)
                start = .geladen
                return
            }
            // Key gone, wrong key or damaged file: discard index, mark and key, never keep half a state.
            try? fm.removeItem(at: datei)
            try? fm.removeItem(at: marke)
            secrets.delete(Self.schluesselKonto)
            verbindung = try Verbindung(Self.leereDatenbank())
            start = .neuAufgebaut
        } else {
            // A mark without its index is meaningless.
            try? fm.removeItem(at: marke)
            verbindung = try Verbindung(Self.leereDatenbank())
            start = .leer
        }
    }

    // MARK: Changes

    /// Adds messages or replaces the text of messages already indexed (same event id).
    public func einfuegen(_ eintraege: [SuchEintrag]) throws {
        guard !eintraege.isEmpty else { return }
        try transaktion {
            let sql = """
            INSERT INTO nachrichten(event_id, raum_id, absender, zeit_ms, text) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(event_id) DO UPDATE SET raum_id = excluded.raum_id, absender = excluded.absender,
                zeit_ms = excluded.zeit_ms, text = excluded.text
            """
            for eintrag in eintraege {
                try ausfuehren(sql, [eintrag.eventID, eintrag.raumID, eintrag.absender,
                                     Int64((eintrag.zeit.timeIntervalSince1970 * 1000).rounded()), eintrag.text])
            }
        }
        try sichern()
    }

    /// An edit replaces the text. Returns false when the event is not in the index (nothing to change).
    @discardableResult
    public func bearbeiten(eventID: String, text: String) throws -> Bool {
        try ausfuehren("UPDATE nachrichten SET text = ? WHERE event_id = ?", [text, eventID])
        guard sqlite3_changes(db) > 0 else { return false }
        try sichern()
        return true
    }

    /// A redaction or a deleted message leaves the index completely.
    public func loeschen(eventIDs: [String]) throws {
        guard !eventIDs.isEmpty else { return }
        try transaktion {
            for id in eventIDs {
                try ausfuehren("DELETE FROM nachrichten WHERE event_id = ?", [id])
            }
        }
        try sichern()
    }

    /// "Gesamten Index löschen": file, key and reindex mark. The index stays usable and empty.
    public func allesLoeschen() throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dateiURL)
        try? fm.removeItem(at: reindexMarkeURL)
        secrets.delete(Self.schluesselKonto)
        verbindung = try Verbindung(Self.leereDatenbank())
    }

    // MARK: Reindex mark

    public func setzeReindexMarke() throws {
        try bereiteOrdner()
        guard FileManager.default.createFile(atPath: reindexMarkeURL.path, contents: Data(),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw SuchIndexFehler.schreibenFehlgeschlagen
        }
    }

    public nonisolated var hatReindexMarke: Bool { FileManager.default.fileExists(atPath: reindexMarkeURL.path) }

    // MARK: Queries

    public func anzahl() throws -> Int {
        var anzahl = 0
        try abfragen("SELECT count(*) FROM nachrichten", []) { anzahl = Int(sqlite3_column_int64($0, 0)) }
        return anzahl
    }

    /// Every word of `anfrage` must occur (as a word prefix). The input is never passed as FTS5 syntax: each word is
    /// quoted, so operators, quotes or column filters in user text stay plain text. Best matches first.
    public func suchen(_ anfrage: String, raumID: String? = nil, limit: Int = 50) throws -> [SuchEintrag] {
        guard let ausdruck = Self.ftsAusdruck(anfrage), limit > 0 else { return [] }
        var sql = """
        SELECT n.event_id, n.raum_id, n.absender, n.zeit_ms, n.text FROM nachrichten_fts f
        JOIN nachrichten n ON n.rowid = f.rowid WHERE nachrichten_fts MATCH ?
        """
        var werte: [Any] = [ausdruck]
        if let raumID {
            sql += " AND n.raum_id = ?"
            werte.append(raumID)
        }
        sql += " ORDER BY bm25(nachrichten_fts), n.zeit_ms DESC LIMIT ?"
        werte.append(Int64(limit))
        var treffer: [SuchEintrag] = []
        try abfragen(sql, werte) { stmt in
            treffer.append(SuchEintrag(eventID: Self.text(stmt, 0), raumID: Self.text(stmt, 1),
                                       absender: Self.text(stmt, 2),
                                       zeit: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 3)) / 1000),
                                       text: Self.text(stmt, 4)))
        }
        return treffer
    }

    static func ftsAusdruck(_ anfrage: String) -> String? {
        // A word without letters or digits yields no token; FTS5 would only see an empty phrase.
        let woerter = anfrage.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
        guard !woerter.isEmpty else { return nil }
        return woerter.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " ")
    }

    // MARK: Persistence

    private func sichern() throws {
        var groesse: sqlite3_int64 = 0
        guard let roh = sqlite3_serialize(db, "main", &groesse, 0) else {
            throw SuchIndexFehler.sqlite("serialize")
        }
        let klartext = Data(bytes: roh, count: Int(groesse))
        sqlite3_free(roh)

        let key: Data
        if let vorhanden = secrets.read(Self.schluesselKonto) {
            key = vorhanden
        } else {
            key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            do { try secrets.write(key, account: Self.schluesselKonto) } catch {
                throw SuchIndexFehler.schluesselNichtGespeichert
            }
        }
        guard let versiegelt = try? AES.GCM.seal(klartext, using: SymmetricKey(data: key)).combined else {
            throw SuchIndexFehler.schreibenFehlgeschlagen
        }
        do {
            try bereiteOrdner()
            try versiegelt.write(to: dateiURL, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dateiURL.path)
        } catch {
            throw SuchIndexFehler.schreibenFehlgeschlagen
        }
    }

    private func bereiteOrdner() throws {
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var werte = URLResourceValues()
        werte.isExcludedFromBackup = true // the index is rebuilt from the sync; it never travels in a backup
        var ziel = ordner
        try? ziel.setResourceValues(werte)
    }

    private static func oeffne(versiegelt: Data, key: Data) throws -> OpaquePointer {
        let box = try AES.GCM.SealedBox(combined: versiegelt)
        let klartext = try AES.GCM.open(box, using: SymmetricKey(data: key))
        guard !klartext.isEmpty else { throw SuchIndexFehler.sqlite("leer") }
        let db = try speicherVerbindung()
        // SQLite takes ownership of this buffer (FREEONCLOSE) and may grow it (RESIZEABLE); it must come from
        // sqlite3_malloc64 (https://www.sqlite.org/c3ref/deserialize.html).
        guard let puffer = sqlite3_malloc64(UInt64(klartext.count)) else {
            sqlite3_close_v2(db)
            throw SuchIndexFehler.sqlite("malloc")
        }
        klartext.withUnsafeBytes { puffer.copyMemory(from: $0.baseAddress!, byteCount: klartext.count) }
        let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE)
        let n = sqlite3_int64(klartext.count)
        guard sqlite3_deserialize(db, "main", puffer.assumingMemoryBound(to: UInt8.self), n, n, flags) == SQLITE_OK
        else {
            sqlite3_close_v2(db)
            throw SuchIndexFehler.sqlite("deserialize")
        }
        // A decrypted file that is not our schema counts as damaged.
        var stmt: OpaquePointer?
        let ok = sqlite3_prepare_v2(db, "SELECT count(*) FROM nachrichten_fts", -1, &stmt, nil) == SQLITE_OK
            && sqlite3_step(stmt) == SQLITE_ROW
        sqlite3_finalize(stmt)
        guard ok else {
            sqlite3_close_v2(db)
            throw SuchIndexFehler.sqlite("schema")
        }
        return db
    }

    private static func speicherVerbindung() throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            sqlite3_close_v2(db)
            throw SuchIndexFehler.sqlite("open")
        }
        return db
    }

    /// External-content FTS5 table kept in step by triggers, as in https://www.sqlite.org/fts5.html §4.4.3.
    private static func leereDatenbank() throws -> OpaquePointer {
        let db = try speicherVerbindung()
        let schema = """
        CREATE TABLE nachrichten(rowid INTEGER PRIMARY KEY, event_id TEXT NOT NULL UNIQUE, raum_id TEXT NOT NULL,
            absender TEXT NOT NULL, zeit_ms INTEGER NOT NULL, text TEXT NOT NULL);
        CREATE INDEX nachrichten_raum ON nachrichten(raum_id);
        CREATE VIRTUAL TABLE nachrichten_fts USING fts5(text, content='nachrichten', content_rowid='rowid',
            tokenize='unicode61 remove_diacritics 2');
        CREATE TRIGGER nachrichten_ai AFTER INSERT ON nachrichten BEGIN
            INSERT INTO nachrichten_fts(rowid, text) VALUES (new.rowid, new.text);
        END;
        CREATE TRIGGER nachrichten_ad AFTER DELETE ON nachrichten BEGIN
            INSERT INTO nachrichten_fts(nachrichten_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
        END;
        CREATE TRIGGER nachrichten_au AFTER UPDATE ON nachrichten BEGIN
            INSERT INTO nachrichten_fts(nachrichten_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
            INSERT INTO nachrichten_fts(rowid, text) VALUES (new.rowid, new.text);
        END;
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            let meldung = String(cString: sqlite3_errmsg(db))
            sqlite3_close_v2(db)
            throw SuchIndexFehler.sqlite(meldung)
        }
        return db
    }

    // MARK: SQLite helpers

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func transaktion(_ arbeit: () throws -> Void) throws {
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw fehler() }
        do {
            try arbeit()
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw fehler()
        }
    }

    private func ausfuehren(_ sql: String, _ werte: [Any]) throws {
        try abfragen(sql, werte) { _ in }
    }

    private func abfragen(_ sql: String, _ werte: [Any], zeile: (OpaquePointer) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw fehler() }
        defer { sqlite3_finalize(stmt) }
        for (i, wert) in werte.enumerated() {
            let stelle = Int32(i + 1)
            switch wert {
            case let s as String: sqlite3_bind_text(stmt, stelle, s, -1, Self.transient)
            case let n as Int64: sqlite3_bind_int64(stmt, stelle, n)
            default: preconditionFailure("unsupported bind type")
            }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: zeile(stmt)
            case SQLITE_DONE: return
            default: throw fehler()
            }
        }
    }

    private func fehler() -> SuchIndexFehler {
        .sqlite(String(cString: sqlite3_errmsg(db)))
    }

    private static func text(_ stmt: OpaquePointer, _ spalte: Int32) -> String {
        guard let roh = sqlite3_column_text(stmt, spalte) else { return "" }
        return String(cString: roh)
    }
}

/// Owns one SQLite connection; closing it frees the deserialized buffer. Only the actor touches it.
private final class Verbindung: @unchecked Sendable {
    let db: OpaquePointer
    init(_ db: OpaquePointer) { self.db = db }
    deinit { sqlite3_close_v2(db) }
}
