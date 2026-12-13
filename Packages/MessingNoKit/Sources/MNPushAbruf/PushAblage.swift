import Foundation

/// Where the iPhone keeps its Matrix store. The notification extension can only read a push in an encrypted room
/// with the room keys of this device, and those live in the SDK's crypto store; an extension reaches the app's files
/// only through a shared App Group container. The Mac keeps its store where it was.
public enum PushAblage {
    public static let gruppe = "group.org.example.pling.source"
    static let unterpfad = "Library/Application Support/PlingSource/matrix"
    static let identitaet = "store-identity.json"
    static let reparatur = "repair-journal.json"
    static let kryptoSpeicher = "data/matrix-sdk-crypto.sqlite3"

    /// The store directory in the shared container; nil without the App Group entitlement.
    public static func gemeinsam(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: gruppe)?
            .appendingPathComponent(unterpfad, isDirectory: true)
    }

    /// The shared container itself, where the extension keeps its result words (`PushErgebnisse`); nil without the
    /// App Group entitlement.
    public static func container(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: gruppe)
    }

    public enum Umzug: Equatable, Sendable {
        case keinerNoetig
        case umgezogen
        /// The rename failed: the app keeps the old place, the extension then shows pushes without decrypting.
        case fehlgeschlagen
    }

    /// The directory the app opens its store in. Moves the old one into the shared container once, before any SDK
    /// opens it: one rename of the whole directory on the same volume, so either everything moved or nothing did.
    /// A failed rename keeps the old place; nothing is copied, so no second crypto store can exist.
    public static func verzeichnis(alt: URL, neu: URL?, fileManager: FileManager = .default) -> (verzeichnis: URL, umzug: Umzug) {
        guard let neu else { return (alt, .keinerNoetig) }
        if fileManager.fileExists(atPath: neu.path) { return (neu, .keinerNoetig) }
        guard fileManager.fileExists(atPath: alt.path) else { return (neu, .keinerNoetig) }
        do {
            try fileManager.createDirectory(at: neu.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: alt, to: neu)
            return (neu, .umgezogen)
        } catch {
            return (alt, .fehlgeschlagen)
        }
    }

    /// Only a store this very session wrote, outside a device switch, may be opened by the extension. Anything else
    /// (another account, a half-finished repair, no crypto store yet) is no store for this push.
    public static func gehoert(_ verzeichnis: URL, userID: String, deviceID: String, fileManager: FileManager = .default) -> Bool {
        !fileManager.fileExists(atPath: verzeichnis.appendingPathComponent(reparatur).path)
            && traegt(verzeichnis, userID: userID, deviceID: deviceID, fileManager: fileManager)
    }

    public enum Aufloesung: Equatable, Sendable {
        /// Only one store, or the shared one is this session's: nothing moves. A second store stays untouched.
        case keineNoetig
        /// The old place held this session's store (an older build signed in again there): it takes the shared place,
        /// and the store that stood there waits beside it under `abgelegt` until `nachAufloesung` removes it.
        case altUebernommen(abgelegt: URL)
        /// Neither store is this session's, or a move failed: nothing moves, the sign-in check decides as before.
        case unentschieden
    }

    /// Both places hold a store after a downgrade and an update again: the older build found no store in the shared
    /// container and signed in anew at the old place. The store that belongs to the signed-in session wins, so its
    /// room keys stay and no further device is created; the other one is put aside first, so a failed second move can
    /// put everything back, and `nachAufloesung` removes it afterwards. Runs before any SDK opens the store, and never
    /// during a repair of the shared one.
    public static func aufloesen(alt: URL, neu: URL, userID: String, deviceID: String, jetzt: Date = Date(),
                                 fileManager: FileManager = .default) -> Aufloesung {
        guard fileManager.fileExists(atPath: alt.path), fileManager.fileExists(atPath: neu.path) else { return .keineNoetig }
        if traegt(neu, userID: userID, deviceID: deviceID, fileManager: fileManager) { return .keineNoetig }
        guard !fileManager.fileExists(atPath: neu.appendingPathComponent(reparatur).path),
              traegt(alt, userID: userID, deviceID: deviceID, fileManager: fileManager) else { return .unentschieden }
        let stempel = Int(jetzt.timeIntervalSince1970)
        let abgelegt = neu.deletingLastPathComponent().appendingPathComponent("\(neu.lastPathComponent)-abgelegt-\(stempel)")
        do {
            try fileManager.moveItem(at: neu, to: abgelegt)
        } catch {
            return .unentschieden
        }
        do {
            try fileManager.moveItem(at: alt, to: neu)
            return .altUebernommen(abgelegt: abgelegt)
        } catch {
            // Back as it was: the shared store returns to its place, the old one stays where it is. Should that move
            // fail too, the shared place stays empty and `zumStart` takes the session's store from the old place.
            try? fileManager.moveItem(at: abgelegt, to: neu)
            return .unentschieden
        }
    }

    /// The store place at the start, in one step: `aufloesen`, then the session's store back at the shared place if
    /// it lies only at the old one (two failed renames in a row, or the shared directory went missing), then
    /// `nachAufloesung`. False when the session's store could not be put in place: the start must stop without
    /// offering a new sign-in, which would build a further device and drop this one's room keys. Nothing is deleted
    /// then; the next start tries the same again.
    public static func zumStart(alt: URL, neu: URL, userID: String, deviceID: String, jetzt: Date = Date(),
                                fileManager: FileManager = .default) -> (aufloesung: Aufloesung, bereit: Bool) {
        let aufloesung = aufloesen(alt: alt, neu: neu, userID: userID, deviceID: deviceID, jetzt: jetzt, fileManager: fileManager)
        if !fileManager.fileExists(atPath: neu.path), traegt(alt, userID: userID, deviceID: deviceID, fileManager: fileManager) {
            do {
                try fileManager.createDirectory(at: neu.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: alt, to: neu)
            } catch {
                return (aufloesung, false)
            }
        }
        nachAufloesung(alt: alt, neu: neu, userID: userID, deviceID: deviceID, fileManager: fileManager)
        return (aufloesung, true)
    }

    /// After `aufloesen`: once the shared place holds this session's store, outside a repair, every other copy is key
    /// material of a device without a session (no token is left for it) and goes: the directories put aside and the
    /// old place. Nothing moves otherwise; the sign-in check decides as before.
    @discardableResult
    public static func nachAufloesung(alt: URL, neu: URL, userID: String, deviceID: String,
                                      fileManager: FileManager = .default) -> [URL] {
        guard gehoert(neu, userID: userID, deviceID: deviceID, fileManager: fileManager) else { return [] }
        return resteEntfernen(neu: neu, alt: alt, fileManager: fileManager)
    }

    /// Sign-out and a new sign-in: the directories put aside beside `neu` and, given, the old place go together with
    /// the store itself. Exact names only, never a pattern wider than `<neu>-abgelegt-<seconds>`, never `neu` itself,
    /// and never a store of `schonen`, the session in the keychain: after two failed renames the old place holds it.
    /// Returns what was removed.
    @discardableResult
    public static func resteEntfernen(neu: URL, alt: URL?, schonen: (userID: String, deviceID: String)? = nil,
                                      fileManager: FileManager = .default) -> [URL] {
        var ziele = abgelegte(neben: neu, fileManager: fileManager)
        if let alt, alt.standardizedFileURL.path != neu.standardizedFileURL.path, fileManager.fileExists(atPath: alt.path) {
            ziele.append(alt)
        }
        if let schonen {
            ziele.removeAll { traegt($0, userID: schonen.userID, deviceID: schonen.deviceID, fileManager: fileManager) }
        }
        return ziele.filter { (try? fileManager.removeItem(at: $0)) != nil }
    }

    /// The directories `aufloesen` put aside beside `neu`: `<name>-abgelegt-` followed by digits only.
    static func abgelegte(neben neu: URL, fileManager: FileManager) -> [URL] {
        let ordner = neu.deletingLastPathComponent()
        let praefix = "\(neu.lastPathComponent)-abgelegt-"
        guard let namen = try? fileManager.contentsOfDirectory(atPath: ordner.path) else { return [] }
        return namen.filter { name in
            guard name.hasPrefix(praefix) else { return false }
            let stempel = name.dropFirst(praefix.count)
            return !stempel.isEmpty && stempel.allSatisfy { $0.isASCII && $0.isNumber }
        }.sorted().map { ordner.appendingPathComponent($0, isDirectory: true) }
    }

    /// The store of exactly this session: its identity file names user and device, and its crypto store exists.
    static func traegt(_ verzeichnis: URL, userID: String, deviceID: String, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: verzeichnis.appendingPathComponent(kryptoSpeicher).path),
              let data = fileManager.contents(atPath: verzeichnis.appendingPathComponent(identitaet).path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return json["userID"] as? String == userID && json["deviceID"] as? String == deviceID
    }
}
