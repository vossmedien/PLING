import Foundation

/// The media identity of one event, taken from the event's own JSON.
///
/// `MediaSource.toJson()` deliberately exposes only the `mxc://` URI — the decryption key never
/// leaves the Rust core there. For an encrypted room the key is still in the event (`content.file`),
/// and that is the only place this app may read it from: guessing "plain" for such a file would play
/// ciphertext.
public struct MedienRoh: Sendable, Equatable {
    public let mxc: String
    public let schluessel: AESCTRSchluessel?
    /// Ciphertext length; with CTR that is also the plaintext length.
    public let groesse: Int64?

    public init(mxc: String, schluessel: AESCTRSchluessel? = nil, groesse: Int64? = nil) {
        self.mxc = mxc
        self.schluessel = schluessel
        self.groesse = groesse
    }

    public func quelle(mime: String?, groesse deklariert: Int64?) -> MedienQuelle {
        MedienQuelle(mxc: mxc, mime: mime, groesse: deklariert ?? groesse, schluessel: schluessel)
    }

    /// Reads `content.url` (plain) or `content.file` (encrypted) from a raw timeline event.
    public static func ausEventJSON(_ json: String) -> MedienRoh? {
        let daten = Data(json.utf8)
        guard let event = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              let inhalt = event["content"] as? [String: Any] else { return nil }
        if let datei = inhalt["file"] as? [String: Any] {
            return ausVerschluesseltemObjekt(datei)
        }
        if let mxc = inhalt["url"] as? String, MedienQuelle.zerlege(mxc) != nil {
            return MedienRoh(mxc: mxc, schluessel: nil,
                             groesse: (inhalt["info"] as? [String: Any]).flatMap { ($0["size"] as? NSNumber)?.int64Value })
        }
        return nil
    }

    static func ausVerschluesseltemObjekt(_ objekt: [String: Any]) -> MedienRoh? {
        // The SDK refuses an encrypted file without `v: v2` and without the ciphertext hash, and so
        // does this path: the hash is the only integrity check there is.
        guard objekt["v"] as? String == "v2",
              let mxc = objekt["url"] as? String, MedienQuelle.zerlege(mxc) != nil,
              let key = objekt["key"] as? [String: Any],
              let k = key["k"] as? String, let kDaten = MedienBase64.dekodiere(k),
              let iv = objekt["iv"] as? String, let ivDaten = MedienBase64.dekodiere(iv),
              let hash = (objekt["hashes"] as? [String: Any])?["sha256"] as? String,
              let hashDaten = MedienBase64.dekodiere(hash) else { return nil }
        let schluessel = AESCTRSchluessel(key: kDaten, iv: ivDaten, sha256: hashDaten)
        guard schluessel.istBrauchbar else { return nil }
        return MedienRoh(mxc: mxc, schluessel: schluessel,
                         groesse: (objekt["size"] as? NSNumber)?.int64Value)
    }
}

/// The AES-256-CTR material of an `EncryptedFile` (`v: "v2"`). Matrix counts with a 128-bit
/// big-endian counter starting at the IV (`ctr::Ctr128BE<Aes256>` in matrix-rust-sdk), so every
/// block can be decrypted on its own. That property is what makes progressive playback possible
/// at all; the hash over the finished file stays the final authority.
public struct AESCTRSchluessel: Sendable, Equatable {
    /// 32 bytes for AES-256.
    public let key: Data
    /// 16 bytes, the initial counter value.
    public let iv: Data
    /// The sender's SHA-256 over the plaintext file, when the event carries one.
    public let sha256: Data?

    public init(key: Data, iv: Data, sha256: Data? = nil) {
        self.key = key
        self.iv = iv
        self.sha256 = sha256
    }

    /// Key and IV are enough to decrypt; a file without them cannot be read at all.
    public var kernBrauchbar: Bool { key.count == 32 && iv.count == 16 }

    /// The streaming path additionally insists on the ciphertext hash: it is the only integrity
    /// check there is, and the SDK refuses an encrypted file without one just the same.
    public var istBrauchbar: Bool { kernBrauchbar && (sha256?.count ?? 0) == 32 }
}

/// One media file as a stream needs it: where the bytes are, what they are, how big they are and,
/// for an encrypted room, how to decrypt them.
///
/// Deliberately without a token: the token belongs to the request, never to a value that can end
/// up in a log, a cache name or a file.
public struct MedienQuelle: Sendable, Equatable {
    /// `mxc://server/mediaid`, exactly as the event carries it.
    public let mxc: String
    /// The MIME type the event declares; a hint for the player, never trusted for decoding.
    public let mime: String?
    /// Plaintext size in bytes as the event declares it. Nil when the event carries none.
    public let groesse: Int64?
    /// Present only for an encrypted file.
    public let schluessel: AESCTRSchluessel?

    public init(mxc: String, mime: String? = nil, groesse: Int64? = nil, schluessel: AESCTRSchluessel? = nil) {
        self.mxc = mxc
        self.mime = mime
        self.groesse = groesse
        self.schluessel = schluessel
    }

    public var istVerschluesselt: Bool { schluessel != nil }

    /// What identifies this file in the cache. The key material is part of it: a wrong `key` with a
    /// correct ciphertext hash must never be able to poison the copy a later event reads.
    public var cacheSchluessel: String {
        guard let schluessel else { return mxc }
        let hex = { (daten: Data) in daten.map { String(format: "%02x", $0) }.joined() }
        return mxc + "|" + hex(schluessel.key) + "|" + hex(schluessel.iv)
            + "|" + hex(schluessel.sha256 ?? Data())
    }

    /// Server name and media id of an `mxc://` URI. Nothing else is accepted.
    public static func zerlege(_ mxc: String) -> (server: String, id: String)? {
        let rest = mxc.hasPrefix("mxc://") ? String(mxc.dropFirst("mxc://".count)) : ""
        guard let trenner = rest.firstIndex(of: "/") else { return nil }
        let server = String(rest[rest.startIndex..<trenner])
        let id = String(rest[rest.index(after: trenner)...])
        guard !server.isEmpty, !id.isEmpty, !id.contains("/") else { return nil }
        return (server, id)
    }

    /// Media of this source for the authenticated download endpoint. The token never appears here.
    public func downloadURL(homeserver: URL) -> URL? {
        guard let (server, id) = Self.zerlege(mxc) else { return nil }
        var basis = homeserver.absoluteString
        while basis.hasSuffix("/") { basis.removeLast() }
        let serverTeil = server.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? server
        let idTeil = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return URL(string: "\(basis)/_matrix/client/v1/media/download/\(serverTeil)/\(idTeil)")
    }
}

/// Matrix sends `k` and `iv` as unpadded base64. Some clients use the URL-safe alphabet, so both
/// are accepted; anything that does not decode stays nil instead of being patched up.
public enum MedienBase64 {
    public static func dekodiere(_ text: String) -> Data? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}
