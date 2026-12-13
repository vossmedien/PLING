import CryptoKit
import Foundation
import Security
import MNAccess

/// Sealed JSON in the protected account folder: AES-GCM with a key from the keychain, `0600`, complete file
/// protection and excluded from backup. One implementation for every local content cache (voice previews, chat
/// transcripts), so a new cache cannot forget the protection.
struct GeschuetzteDatei {
    let directory: URL
    let dateiname: String
    let keyAccount: String
    let secrets: any SecretStorage

    var fileURL: URL { directory.appendingPathComponent(dateiname, isDirectory: false) }

    func lese<T: Decodable>(_ typ: T.Type) throws -> T? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let key = secrets.read(keyAccount) else { throw GeschuetzteDateiFehler.schluesselFehlt }
        do {
            let sealed = try Data(contentsOf: fileURL)
            let box = try AES.GCM.SealedBox(combined: sealed)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(typ, from: plain)
        } catch {
            throw GeschuetzteDateiFehler.unlesbar
        }
    }

    func schreibe<T: Encodable>(_ wert: T) throws {
        let key: Data
        if let vorhanden = secrets.read(keyAccount) {
            key = vorhanden
        } else {
            var bytes = [UInt8](repeating: 0, count: 32)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else { throw GeschuetzteDateiFehler.schreiben }
            key = Data(bytes)
            try secrets.write(key, account: keyAccount)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let plain = try encoder.encode(wert)
        guard let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else {
            throw GeschuetzteDateiFehler.schreiben
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = directory
        try? target.setResourceValues(values)
        try sealed.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Sign-out: file and key go together, so a later start cannot read what was sealed for this account.
    func loesche() {
        secrets.delete(keyAccount)
        try? FileManager.default.removeItem(at: fileURL)
    }
}

enum GeschuetzteDateiFehler: Error, Equatable {
    case schluesselFehlt
    case unlesbar
    case schreiben
}

/// The protected folder every local content cache shares (assistant history, voice previews, chat transcripts).
public enum GeschuetzterOrdner {
    public static var standard: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlingSource/assistant", isDirectory: true)
    }
}
