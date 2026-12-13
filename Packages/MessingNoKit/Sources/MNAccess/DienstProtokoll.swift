import Foundation

/// The plain-text log of a background service (the cockpit service, product 20.11.: it ran for days without a Matrix
/// connection and left no line anywhere). One line per event: time, event name, a few facts.
///
/// The log lives outside the service's state folder, so a clean-up of that folder never takes the reason with it.
/// It never holds a secret or a message: callers pass event names, counts, states and cleaned error sentences only,
/// and `bereinigt` cuts everything shaped like a token, key or recovery key out of each line as a second barrier.
public final class DienstProtokoll: @unchecked Sendable {
    public let datei: URL
    private let hoechstgroesse: Int
    private let jetzt: @Sendable () -> Date
    private let lock = NSLock()

    /// `~/Library/Logs/PlingSource/<name>.log`, next to the other logs Console shows for the user.
    public static func standardDatei(_ name: String) -> URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/PlingSource/\(name).log", isDirectory: false)
    }

    /// `hoechstgroesse` bytes per file; a full file becomes `<name>.log.1` (the one before it goes), so the log never
    /// holds more than twice that.
    public init(datei: URL, hoechstgroesse: Int = 1_000_000, jetzt: @escaping @Sendable () -> Date = Date.init) {
        self.datei = datei
        self.hoechstgroesse = max(1_024, hoechstgroesse)
        self.jetzt = jetzt
    }

    /// Appends one line. A log that cannot be written never stops the service: every failure is swallowed, and the
    /// next line tries again (the folder is created anew when someone removed it).
    public func schreibe(_ zeile: String) {
        let text = "\(Self.zeit(jetzt())) \(Self.bereinigt(zeile))\n"
        lock.withLock {
            let manager = FileManager.default
            let ordner = datei.deletingLastPathComponent()
            try? manager.createDirectory(at: ordner, withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
            let groesse = (try? manager.attributesOfItem(atPath: datei.path)[.size] as? Int) ?? 0
            if groesse + text.utf8.count > hoechstgroesse {
                let alt = datei.appendingPathExtension("1")
                try? manager.removeItem(at: alt)
                try? manager.moveItem(at: datei, to: alt)
            }
            if !manager.fileExists(atPath: datei.path) {
                manager.createFile(atPath: datei.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: datei) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }

    static func zeit(_ datum: Date) -> String {
        datum.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
    }

    /// The longest line the log keeps; an error text of the SDK can run to pages.
    public static let zeilenlaenge = 400

    /// One line, no control characters, nothing shaped like a secret. Cut out are runs of 24 and more characters of
    /// the base64 and token alphabets (access tokens, keys, room and event IDs) and recovery keys (twelve groups of
    /// four; ten in a row never happen in a sentence).
    public static func bereinigt(_ text: String) -> String {
        var zeile = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        for muster in [#"(?:[A-Za-z0-9]{4} ){10,}[A-Za-z0-9]{1,4}"#, #"[A-Za-z0-9+/_\-]{24,}"#] {
            zeile = zeile.replacingOccurrences(of: muster, with: "‹gekürzt›", options: .regularExpression)
        }
        return zeile.count > zeilenlaenge ? String(zeile.prefix(zeilenlaenge)) + "…" : zeile
    }
}
