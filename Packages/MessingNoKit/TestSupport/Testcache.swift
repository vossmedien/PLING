import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The one place where tests get throw-away media and transcript folders, and the guard that keeps a test from
/// reaching the cache of the machine running it.
///
/// The product resolves its default caches through Foundation: `MedienCache.standardOrdner()` and
/// `GeschuetzterOrdner.standard` end up under `<Caches>/MessingNo/medien-cache` (and the protected account folder).
/// A test that leaves `InboxModel.medienCache` or `ConversationModel.standbildCache` at their defaults therefore
/// signs out of the real cache: `logout()` clears it. `Testcache` gives every test its own folder instead and
/// refuses a folder below the account's real home.
///
/// The guard compares against the password database, not `HOME`: an isolated `HOME`/`CFFIXED_USER_HOME` does not
/// hide the real `/Users/<name>/Library`, and that is exactly the path that must never be touched.
public enum Testcache {
    /// What the guard refuses: a folder below the account's real home.
    public enum Fehler: Error, Equatable, CustomStringConvertible {
        case echterBenutzerordner(String)

        public var description: String {
            switch self {
            case .echterBenutzerordner(let pfad):
                return "Testcache: \(pfad) liegt im echten Benutzerordner; ein Test darf den Standardcache nicht benutzen."
            }
        }
    }

    private static let sperre = NSLock()
    /// Every folder this process handed out, removed once at the process end.
    nonisolated(unsafe) private static var angelegt: [URL] = []
    nonisolated(unsafe) private static var waechterEingerichtet = false

    /// The path the product resolves when no folder is injected: `<Caches>/MessingNo/medien-cache`, exactly like
    /// `MedienCache.standardOrdner()`. Only the guard and its test read it; no test uses it as a cache.
    public static func standardPfad() -> URL {
        let basis = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return basis.appendingPathComponent("MessingNo", isDirectory: true)
            .appendingPathComponent("medien-cache", isDirectory: true)
    }

    /// The account's real home from the password database. An isolated `HOME` changes `NSHomeDirectory()`, not this.
    public static func echtesHeim() -> URL {
        #if canImport(Darwin)
        if let eintrag = getpwuid(getuid()), let pfad = eintrag.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: pfad), isDirectory: true)
        }
        #endif
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// Aborts the calling test when `pfad` lies below the real home. Symlinks are resolved first, so `/tmp` and
    /// `/private/tmp` (or a not yet created cache folder) cannot pass as different places.
    public static func pruefe(_ pfad: URL) throws {
        let ziel = aufgeloest(pfad)
        let heim = aufgeloest(echtesHeim())
        if ziel.path == heim.path || ziel.path.hasPrefix(heim.path + "/") {
            throw Fehler.echterBenutzerordner(ziel.path)
        }
    }

    /// A fresh throw-away folder for one cache, its own per call. The process removes it at the end.
    ///
    /// A folder that cannot be created or that the guard would refuse stops the test process: without a safe folder
    /// there is no test, and a fallback to the standard cache is exactly what this helper exists to prevent.
    public static func ordner(_ zweck: String) -> URL {
        let name = "mn-testcache-\(bereinigt(zweck))-\(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // The folder this helper hands out must pass the same guard: a wrong temporary directory fails loudly.
            try pruefe(url)
        } catch {
            preconditionFailure("Testcache: kein sicherer Testordner: \(error)")
        }
        merke(url)
        return url
    }

    /// The folders this process handed out and has not removed yet; for the helper's own test and diagnostics.
    public static var offeneOrdner: [URL] {
        sperre.lock()
        defer { sperre.unlock() }
        return angelegt
    }

    private static func aufgeloest(_ pfad: URL) -> URL {
        pfad.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func bereinigt(_ zweck: String) -> String {
        let erlaubt = zweck.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }
        let name = String(erlaubt)
        return name.isEmpty ? "cache" : name
    }

    private static func merke(_ url: URL) {
        sperre.lock()
        angelegt.append(url)
        let starten = !waechterEingerichtet
        waechterEingerichtet = true
        sperre.unlock()
        if starten { atexit(raeumeBeimProzessendeAuf) }
    }

    fileprivate static func raeumeAlleAuf() {
        sperre.lock()
        let ordner = angelegt
        angelegt.removeAll()
        sperre.unlock()
        for url in ordner { try? FileManager.default.removeItem(at: url) }
    }
}

/// C function pointer for `atexit`: it may not capture anything, so it reaches the helper through this function.
private func raeumeBeimProzessendeAuf() {
    Testcache.raeumeAlleAuf()
}
