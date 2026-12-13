import Foundation

/// Remembers which uploaded file already has an mxc URI, so the same file is not uploaded twice. The index stores no
/// file name and no content, only the streamed SHA-256, the size, the MIME and the URI — and it expires.
///
/// It is only used in unencrypted rooms: in an encrypted room every file is encrypted for that room, so a URI from
/// another upload cannot be reused there.
@MainActor
public final class MedienIndex {
    public struct Eintrag: Codable, Hashable, Sendable {
        public let mxc: String
        public let mimetype: String
        public let size: Int64
        /// Whether the media was uploaded with encryption; such an entry is never reused.
        public let verschluesselt: Bool
        public let gesehen: Date
    }

    public private(set) var eintraege: [String: Eintrag] = [:]
    private let datei: URL
    public let maxEintraege: Int
    public let haltbarkeit: TimeInterval

    public init(datei: URL, maxEintraege: Int = 2000, haltbarkeit: TimeInterval = 30 * 24 * 60 * 60) {
        self.datei = datei
        self.maxEintraege = maxEintraege
        self.haltbarkeit = haltbarkeit
        lade()
    }

    /// One account (homeserver + user) never sees another account's URIs: the account is part of the key.
    private func schluessel(_ konto: String, _ hash: String, _ size: Int64) -> String { "\(konto)|\(hash)|\(size)" }

    /// A reusable URI: same account, hash and size, not encrypted, not expired.
    public func eintrag(konto: String, hash: String, size: Int64, jetzt: Date = Date()) -> Eintrag? {
        guard let eintrag = eintraege[schluessel(konto, hash, size)], !eintrag.verschluesselt,
              jetzt.timeIntervalSince(eintrag.gesehen) < haltbarkeit else { return nil }
        return eintrag
    }

    public func merke(konto: String, hash: String, size: Int64, mxc: String, mimetype: String, verschluesselt: Bool,
                      jetzt: Date = Date()) {
        guard !konto.isEmpty, !hash.isEmpty, !mxc.isEmpty else { return }
        eintraege[schluessel(konto, hash, size)] = Eintrag(mxc: mxc, mimetype: mimetype, size: size,
                                                    verschluesselt: verschluesselt, gesehen: jetzt)
        aufraeumen(jetzt: jetzt)
        sichere()
    }

    /// The server no longer has this file (404): the entry must not be offered again.
    public func entferne(konto: String, hash: String, size: Int64) {
        guard eintraege.removeValue(forKey: schluessel(konto, hash, size)) != nil else { return }
        sichere()
    }

    /// Sign-out and account switch: memory and file are emptied together, so nothing of the old account can come back.
    public func leeren() {
        eintraege = [:]
        try? FileManager.default.removeItem(at: datei)
    }

    /// Drops expired entries and keeps the index small by dropping the oldest ones first.
    public func aufraeumen(jetzt: Date = Date()) {
        eintraege = eintraege.filter { jetzt.timeIntervalSince($0.value.gesehen) < haltbarkeit }
        if eintraege.count > maxEintraege {
            let behalten = eintraege.sorted { $0.value.gesehen > $1.value.gesehen }.prefix(maxEintraege)
            eintraege = Dictionary(uniqueKeysWithValues: behalten.map { ($0.key, $0.value) })
        }
    }

    private func lade() {
        guard let daten = try? Data(contentsOf: datei),
              let gespeichert = try? JSONDecoder().decode([String: Eintrag].self, from: daten) else { return }
        eintraege = gespeichert
        aufraeumen()
    }

    private func sichere() {
        do {
            try FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
            let daten = try JSONEncoder().encode(eintraege)
            try daten.write(to: datei, options: .atomic)
        } catch {
            return
        }
    }
}
