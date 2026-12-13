import CommonCrypto
import Foundation

/// One media file arriving while it is already being read: the download writes sequentially, readers
/// wait for the byte they need and are woken as it lands.
///
/// Integrity: the sender's SHA-256 is a hash of the **ciphertext** (Matrix `EncryptedFile`), so it is
/// taken over the bytes as they arrive, before decryption. Only a file whose hash matches may enter
/// the cache; an encrypted file without a hash never takes this path at all.
public actor MedienStrom {
    public enum Zustand: Sendable, Equatable {
        case leer, laeuft, fertig
    }

    private struct Wartender {
        let id: UUID
        let braucht: Int64
        let fortsetzung: CheckedContinuation<Void, Error>
    }

    public nonisolated let quelle: MedienQuelle
    /// Declared plaintext length. Without it there is no progress and no end to trust.
    public nonisolated let gesamt: Int64
    /// The sender's file name, so the cache file is a real `.mp4` for sharing and saving.
    public nonisolated let name: String

    private let abruf: MedienAbruf
    private let ziel: URL
    private let cache: MedienCache
    private let verwaltung = FileManager.default

    private var zustand: Zustand = .leer
    private var geschrieben: Int64 = 0
    private var fehler: Error?
    private var lauf: Task<Void, Error>?
    private var schreibHandle: FileHandle?
    private var leseHandle: FileHandle?
    private var wartende: [Wartender] = []
    private var fertigeDatei: URL?

    public init(quelle: MedienQuelle, abruf: MedienAbruf, ziel: URL, cache: MedienCache,
                name: String = "anhang.mp4") {
        self.quelle = quelle
        self.abruf = abruf
        self.ziel = ziel
        self.cache = cache
        self.gesamt = quelle.groesse ?? 0
        self.name = name
    }

    /// True once the download ended, successfully or not. `datei` tells the two apart.
    public var istFertig: Bool { zustand == .fertig }

    public var istFehler: Bool { fehler != nil }

    public var istBrauchbar: Bool {
        guard zustand != .fertig else { return false }
        guard let fehler else { return true }
        return !(fehler is MedienFehler)
    }

    public var verfuegbar: Int64 { geschrieben }

    public var fortschritt: Double {
        guard gesamt > 0 else { return 0 }
        return min(1, Double(geschrieben) / Double(gesamt))
    }

    /// Starts the download once. A second call does nothing while it runs.
    public func starte() {
        guard zustand == .leer, lauf == nil else { return }
        zustand = .laeuft
        lauf = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.laden()
                await self.abschluss()
            } catch {
                await self.scheitern(error)
            }
        }
    }

    /// Bytes `[von, von+laenge)`. Waits until they have arrived; throws when the stream fails or
    /// ends early.
    public func lies(von: Int64, laenge: Int64) async throws -> Data {
        guard von >= 0, laenge >= 0 else { throw MedienFehler.unbekannt }
        guard laenge > 0 else { return Data() }
        if zustand == .leer { starte() }
        let ende = von + laenge
        try await warte(bis: ende)
        guard let handle = leseHandle ?? oeffneLeser() else { throw MedienFehler.schreiben }
        do {
            try handle.seek(toOffset: UInt64(von))
            guard let daten = try handle.read(upToCount: Int(laenge)), daten.count == Int(laenge) else {
                throw MedienFehler.unbekannt
            }
            return daten
        } catch let fehler as MedienFehler {
            throw fehler
        } catch {
            throw MedienFehler.schreiben
        }
    }

    /// The complete file, once verification passed. Nil while it still runs.
    public var datei: URL? { fertigeDatei }

    /// Ends the download. The working file goes away; a finished film lives on in the cache as its
    /// own link, an unfinished one could not be continued without byte ranges.
    public func beende() {
        lauf?.cancel()
        lauf = nil
        // Mark it ended right here: a quick reopen must not get this dead stream back from the
        // registry, and a reader still waiting gets the cancellation instead of a missing file.
        if zustand != .fertig {
            zustand = .fertig
            fehler = CancellationError()
            wecke()
        }
        schliesse()
        try? verwaltung.removeItem(at: ziel)
    }

    // MARK: - Download

    private func laden() async throws {
        try oeffneSchreiber()
        var hash = CC_SHA256_CTX()
        CC_SHA256_Init(&hash)
        for try await stueck in abruf.strom(quelle) {
            try Task.checkCancellation()
            // The hash belongs to the ciphertext, as the sender computed it.
            stueck.withUnsafeBytes { _ = CC_SHA256_Update(&hash, $0.baseAddress, CC_LONG(stueck.count)) }
            var daten = stueck
            if let schluessel = quelle.schluessel {
                guard let klar = AESCTR.entschluessle(daten, ab: geschrieben, schluessel: schluessel) else {
                    throw MedienFehler.unbekannt
                }
                daten = klar
            }
            guard geschrieben + Int64(daten.count) <= gesamt else { throw MedienFehler.zuGross }
            try schreibHandle?.write(contentsOf: daten)
            geschrieben += Int64(daten.count)
            wecke()
        }
        guard geschrieben == gesamt else { throw MedienFehler.unbekannt }
        if let erwartet = quelle.schluessel?.sha256 {
            var ist = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
            ist.withUnsafeMutableBytes { puffer in
                _ = CC_SHA256_Final(puffer.baseAddress?.assumingMemoryBound(to: UInt8.self), &hash)
            }
            guard ist == erwartet else { throw MedienFehler.unbekannt }
        }
    }

    private func abschluss() async {
        schliesseSchreiber()
        // `.fertig` only after the file is in the cache: while `vollenden` runs the actor is free,
        // and a watcher must not see "done" without a file.
        if let voll = try? await cache.vollenden(schluessel: quelle.cacheSchluessel, von: ziel, name: name) {
            fertigeDatei = voll
        } else {
            fehler = MedienFehler.schreiben
        }
        zustand = .fertig
        wecke()
    }

    private func scheitern(_ error: Error) {
        fehler = error is CancellationError ? CancellationError() : error
        zustand = .fertig
        schliesseSchreiber()
        wecke()
    }

    // MARK: - Waiting

    private func warte(bis ende: Int64) async throws {
        // The error comes first: a failed hash check must stop playback even though the bytes are
        // already there — otherwise a tampered film would keep playing.
        if let fehler { throw fehler }
        if geschrieben >= ende { return }
        guard gesamt > 0 else { throw MedienFehler.unbekannt }
        let kennung = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (fortsetzung: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    fortsetzung.resume(throwing: CancellationError())
                } else if let fehler {
                    fortsetzung.resume(throwing: fehler)
                } else if geschrieben >= ende {
                    fortsetzung.resume(returning: ())
                } else {
                    wartende.append(Wartender(id: kennung, braucht: ende, fortsetzung: fortsetzung))
                }
            }
        } onCancel: {
            Task { await self.entferneWartenden(kennung) }
        }
    }

    /// Only the waiter with this id is removed. Two requests that end at the same byte are normal —
    /// `AVPlayer` re-asks for the tail — and cancelling one must never cancel the other.
    private func entferneWartenden(_ kennung: UUID) {
        guard let index = wartende.firstIndex(where: { $0.id == kennung }) else { return }
        let eintrag = wartende.remove(at: index)
        eintrag.fortsetzung.resume(throwing: CancellationError())
    }

    private func wecke() {
        guard !wartende.isEmpty else { return }
        var bleiben: [Wartender] = []
        for eintrag in wartende {
            if let fehler { eintrag.fortsetzung.resume(throwing: fehler) }
            else if geschrieben >= eintrag.braucht { eintrag.fortsetzung.resume(returning: ()) }
            else { bleiben.append(eintrag) }
        }
        wartende = bleiben
    }

    // MARK: - Files

    private func oeffneSchreiber() throws {
        guard schreibHandle == nil else { return }
        try? verwaltung.createDirectory(at: ziel.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        verwaltung.createFile(atPath: ziel.path, contents: nil)
        #if os(iOS)
        do {
            try verwaltung.setAttributes([.protectionKey: FileProtectionType.complete],
                                         ofItemAtPath: ziel.path)
        } catch {
            // A decrypted film without protection is not kept quietly — the same rule as `medienDatei`.
            try? verwaltung.removeItem(at: ziel)
            throw MedienFehler.schreiben
        }
        #endif
        guard let handle = try? FileHandle(forWritingTo: ziel) else { throw MedienFehler.schreiben }
        schreibHandle = handle
    }

    private func oeffneLeser() -> FileHandle? {
        if leseHandle == nil { leseHandle = try? FileHandle(forReadingFrom: ziel) }
        return leseHandle
    }

    private func schliesseSchreiber() {
        try? schreibHandle?.close()
        schreibHandle = nil
    }

    private func schliesse() {
        schliesseSchreiber()
        try? leseHandle?.close()
        leseHandle = nil
    }
}
