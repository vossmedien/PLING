import Foundation

/// The bounded local copy of played media. One file per `mxc`, never per viewer: a film that was
/// watched once opens from here without a request.
///
/// Only *finished and verified* files live here (`<sha256(mxc)>.medien`). An unfinished download
/// writes `<sha256(mxc)>.teil` and is thrown away when it stops: without byte ranges the server
/// cannot continue an interrupted body, so a partial file would only pretend to be useful.
public actor MedienCache {
    public static let shared = MedienCache()

    /// Two gigabytes is far more than a chat history needs and small enough for a phone.
    public static let standardGrenze: Int64 = 2 * 1024 * 1024 * 1024

    private let ordner: URL
    private let grenze: Int64
    private let dateiverwaltung = FileManager.default

    public init(ordner: URL? = nil, grenze: Int64 = MedienCache.standardGrenze) {
        self.ordner = ordner ?? Self.standardOrdner()
        self.grenze = grenze
    }

    /// Where the cache lives. iOS keeps it in the app's caches, the Mac in its container — both
    /// inside the sandbox, both protected as far as the platform allows.
    public static func standardOrdner() -> URL {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return basis.appendingPathComponent("PlingSource", isDirectory: true)
            .appendingPathComponent("medien-cache", isDirectory: true)
    }

    /// A finished, verified file for this media, touched so the LRU sees the use.
    public func vollstaendigeDatei(fuer schluessel: String) -> URL? {
        guard let name = fertigeDateien(fuer: schluessel).first else { return nil }
        // Built from `ordner`, so the caller sees the same path it would have written itself.
        let datei = ordner.appendingPathComponent(name)
        beruehre(datei)
        return datei
    }

    /// The working file of a running download. Unique per stream: a stream that ends must never
    /// delete the working file of a newer one for the same media.
    public func teilDatei(fuer schluessel: String) -> URL {
        pfad(fuer: schluessel, endung: "teil", eindeutig: true)
    }

    /// Promotes a verified download. A hard link, not a move: a reader that was already waiting on
    /// the working file must still find it. The working file is removed when the stream ends.
    ///
    /// The file keeps the sender's name so sharing and saving hand out a real `.mp4`, not a hash.
    public func vollenden(schluessel: String, von teil: URL, name: String) throws -> URL {
        let ziel = pfad(fuer: schluessel, endung: "medien", name: MedienName.dateiname(fuer: name))
        try? dateiverwaltung.removeItem(at: ziel)
        do {
            try dateiverwaltung.linkItem(at: teil, to: ziel)
        } catch {
            try dateiverwaltung.copyItem(at: teil, to: ziel)
        }
        do { try schuetze(ziel) } catch {
            // A decrypted film without protection is not kept quietly — the rule `medienDatei` keeps.
            try? dateiverwaltung.removeItem(at: ziel)
            throw MedienFehler.schreiben
        }
        MedienHerkunft.alsDownloadMarkieren(ziel)
        beruehre(ziel)
        raeumeAuf()
        return ziel
    }

    /// A still kept for an event. Its own key namespace (`standbild:<event>`) shares the protected cache and its
    /// ceiling, so a row preview is written once per event and survives a restart.
    public func standbild(fuer schluessel: String) -> Data? {
        guard let datei = vollstaendigeDatei(fuer: Self.standbildSchluessel(schluessel)) else { return nil }
        return try? Data(contentsOf: datei)
    }

    /// Stores a still under the event's key. The file goes through the same verify-and-protect path as every film:
    /// a preview that cannot be protected is not kept quietly. Only the first still of an event wins.
    @discardableResult
    public func speichereStandbild(_ daten: Data, fuer schluessel: String) throws -> URL {
        let key = Self.standbildSchluessel(schluessel)
        if let vorhanden = vollstaendigeDatei(fuer: key) { return vorhanden }
        let teil = teilDatei(fuer: key)
        try daten.write(to: teil)
        do {
            let ziel = try vollenden(schluessel: key, von: teil, name: "vorschau.jpg")
            try? dateiverwaltung.removeItem(at: teil)
            return ziel
        } catch {
            try? dateiverwaltung.removeItem(at: teil)
            throw error
        }
    }

    /// The event key of a still, kept apart from a film's own media key.
    public static func standbildSchluessel(_ schluessel: String) -> String {
        "standbild:\(schluessel)"
    }

    /// Logging out and removing an account take the whole cache with them.
    public func loescheAlle() {
        try? dateiverwaltung.removeItem(at: ordner)
    }

    /// Keeps the folder under its ceiling: oldest finished files go first, stale working files go
    /// always. Called after a download and on a viewer's first open.
    public func raeumeAuf() {
        guard let inhalt = try? dateiverwaltung.contentsOfDirectory(
            at: ordner, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else { return }
        var fertig: [(url: URL, datum: Date, groesse: Int64)] = []
        let jetzt = Date()
        for datei in inhalt {
            let werte = try? datei.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let datum = werte?.contentModificationDate ?? .distantPast
            let groesse = Int64(werte?.fileSize ?? 0)
            if datei.pathExtension == "teil" {
                // A working file without a running stream is worthless: no ranges, no resume.
                if jetzt.timeIntervalSince(datum) > 3600 { try? dateiverwaltung.removeItem(at: datei) }
                continue
            }
            guard datei.pathExtension != "teil" else { continue }
            fertig.append((datei, datum, groesse))
        }
        var summe = fertig.reduce(Int64(0)) { $0 + $1.groesse }
        guard summe > grenze else { return }
        for eintrag in fertig.sorted(by: { $0.datum < $1.datum }) {
            guard summe > grenze else { break }
            try? dateiverwaltung.removeItem(at: eintrag.url)
            summe -= eintrag.groesse
        }
    }

    // MARK: - Internals

    /// A finished file is `<sha256(schluessel)>-<sender name>`: the hash keeps the identity, the tail
    /// keeps the name and extension a share or a save needs. Working files carry `.teil` instead and
    /// are never mistaken for a finished film.
    private func pfad(fuer schluessel: String, endung: String, name: String? = nil,
                      eindeutig: Bool = false) -> URL {
        try? dateiverwaltung.createDirectory(at: ordner, withIntermediateDirectories: true)
        let kennung = AESCTR.sha256(Data(schluessel.utf8)).map { String(format: "%02x", $0) }.joined()
        if eindeutig { return ordner.appendingPathComponent("\(kennung)-\(UUID().uuidString).\(endung)") }
        return ordner.appendingPathComponent("\(kennung)-\(name ?? "anhang")")
    }

    private func fertigeDateien(fuer schluessel: String) -> [String] {
        let kennung = AESCTR.sha256(Data(schluessel.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let inhalt = try? dateiverwaltung.contentsOfDirectory(atPath: ordner.path) else { return [] }
        return inhalt.filter { $0.hasPrefix(kennung + "-") && !$0.hasSuffix(".teil") }
    }

    private func beruehre(_ datei: URL) {
        try? dateiverwaltung.setAttributes([.modificationDate: Date()], ofItemAtPath: datei.path)
    }

    private func schuetze(_ datei: URL) throws {
        #if os(iOS)
        try dateiverwaltung.setAttributes([.protectionKey: FileProtectionType.complete],
                                          ofItemAtPath: datei.path)
        #endif
    }

    /// For tests and diagnosis only: what the cache itself holds, not working files of running streams.
    public func belegt() -> Int64 {
        guard let inhalt = try? dateiverwaltung.contentsOfDirectory(
            at: ordner, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]) else { return 0 }
        return inhalt.reduce(Int64(0)) { summe, datei in
            guard datei.pathExtension != "teil" else { return summe }
            return summe + Int64((try? datei.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }
}

/// Keeps one stream per media alive across viewer opens. Closing the viewer stops reading, not the
/// download: reopening the same film continues at the byte that is already there.
public actor MedienStromVerwaltung {
    public static let shared = MedienStromVerwaltung()
    private var laufend: [String: MedienStrom] = [:]

    public init() {}

    public func strom(fuer quelle: MedienQuelle, abruf: MedienAbruf, cache: MedienCache,
                      name: String) async -> MedienStrom {
        // Finished streams are dropped here: they would keep their request and token alive for the
        // rest of the app run, and a new open must start a new one anyway.
        for (kennung, alter) in laufend where await !alter.istBrauchbar {
            laufend[kennung] = nil
        }
        if let vorhanden = laufend[quelle.cacheSchluessel], await vorhanden.istBrauchbar { return vorhanden }
        let teil = await cache.teilDatei(fuer: quelle.cacheSchluessel)
        let neu = MedienStrom(quelle: quelle, abruf: abruf, ziel: teil, cache: cache, name: name)
        laufend[quelle.cacheSchluessel] = neu
        return neu
    }

}
