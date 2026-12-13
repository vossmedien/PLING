import CryptoKit
import Foundation

/// SHA-256 of a file, read in 1 MiB blocks. A 120 MB video never lands in memory, and the hash is stable across a
/// copy, so the same file can be recognised before another upload.
enum MedienHash {
    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let block = (try? handle.read(upToCount: 1024 * 1024)) ?? nil
            guard let block, !block.isEmpty else { break }
            hasher.update(data: block)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
