import CommonCrypto
import Foundation

/// AES-256-CTR with a 128-bit big-endian counter — the scheme Matrix uses for `EncryptedFile`
/// (`ctr::Ctr128BE<Aes256>`). The counter starts at the IV and grows by one per 16-byte block.
///
/// Random access is the point: the keystream for any offset can be produced without touching the
/// bytes before it. That is what lets a film play while the rest is still arriving. The sender's
/// SHA-256 over the finished file remains the final authority; see `MedienStrom`.
public enum AESCTR {
    /// Decrypts `daten`, which begin at plaintext offset `offset`.
    ///
    /// Returns nil for unusable key material instead of producing plausible-looking rubbish.
    public static func entschluessle(_ daten: Data, ab offset: Int64, schluessel: AESCTRSchluessel) -> Data? {
        guard schluessel.kernBrauchbar, offset >= 0 else { return nil }
        guard !daten.isEmpty else { return Data() }
        let block = Int64(16)
        let blockIndex = offset / block
        let versatz = Int(offset % block)
        let anzahl = (versatz + daten.count + Int(block) - 1) / Int(block)

        var bloecke = [UInt8]()
        bloecke.reserveCapacity(anzahl * Int(block))
        // Every block counter is derived from the IV, never accumulated: block i uses IV + i.
        for i in 0..<anzahl {
            bloecke.append(contentsOf: addiere([UInt8](schluessel.iv), um: UInt64(blockIndex) &+ UInt64(i)))
        }
        guard let keystream = ecbVerschluesseln(bloecke, key: schluessel.key),
              keystream.count >= versatz + daten.count else { return nil }

        var aus = Data(count: daten.count)
        aus.withUnsafeMutableBytes { ziel in
            daten.withUnsafeBytes { quelle in
                keystream.withUnsafeBytes { strom in
                    guard let z = ziel.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let q = quelle.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let s = strom.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for i in 0..<daten.count { z[i] = q[i] ^ s[versatz + i] }
                }
            }
        }
        return aus
    }

    /// Adds `n` to a 128-bit big-endian counter, wrapping at 2^128 like the reference does.
    static func addiere(_ zaehler: [UInt8], um n: UInt64) -> [UInt8] {
        var aus = zaehler
        var rest = n
        var i = aus.count - 1
        while i >= 0 {
            let summe = UInt64(aus[i]) + (rest & 0xFF)
            aus[i] = UInt8(truncatingIfNeeded: summe)
            rest = (rest >> 8) + (summe >> 8)
            if rest == 0 { break }
            i -= 1
        }
        return aus
    }

    /// AES-256 in ECB mode over whole blocks, without padding. ECB over counter blocks *is* CTR.
    private static func ecbVerschluesseln(_ eingabe: [UInt8], key: Data) -> Data? {
        guard !eingabe.isEmpty, eingabe.count % 16 == 0, key.count == 32 else { return nil }
        var aus = Data(count: eingabe.count)
        var geschrieben = 0
        let laenge = aus.count
        let status = aus.withUnsafeMutableBytes { ziel in
            eingabe.withUnsafeBytes { quelle in
                key.withUnsafeBytes { schluessel in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            schluessel.baseAddress, key.count, nil,
                            quelle.baseAddress, eingabe.count,
                            ziel.baseAddress, laenge, &geschrieben)
                }
            }
        }
        return status == kCCSuccess && geschrieben == eingabe.count ? aus : nil
    }

    /// The operator the verification uses: SHA-256 over the decrypted file. Kept here so the
    /// stream and the tests share one implementation.
    public static func sha256(_ daten: Data) -> Data {
        var hash = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
        hash.withUnsafeMutableBytes { puffer in
            daten.withUnsafeBytes { quelle in
                _ = CC_SHA256(quelle.baseAddress, CC_LONG(daten.count), puffer.baseAddress)
            }
        }
        return hash
    }
}
