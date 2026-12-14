import AVFoundation
import Foundation
import Testing
@testable import MNCore

/// The reference vector was produced independently with `openssl enc -aes-256-ctr` (OpenSSL 4.1.0),
/// key `000102…1f`, IV `101112…1f`, plaintext `030a1118…`. Proving our decryption against a different
/// implementation is the only way to be sure the counter semantics match Matrix (`Ctr128BE`).
@Suite struct AESCTRTests {
    static let schluessel = AESCTRSchluessel(
        key: Data((0..<32).map { UInt8($0) }),
        iv: Data((16..<32).map { UInt8($0) }))

    static let klartext = Data((0..<100).map { UInt8(($0 * 7 + 3) % 256) })

    static let chiffrat = Data(hex: "eac9fe92ad127ed2cb36d58661b9cde28abbca12740259451d4029839ae5e50f"
                               + "c5f28deac8c2e26bfe3e5fc21b03964934e3d656bca2e7dd22202c965aa7f6e6"
                               + "9174a063aca0cd60b69e458651770fd7e83650aea15d3eae7e4b2c992988783a"
                               + "7b7bcd47")

    @Test func decryptsTheWholeFile() throws {
        let klar = try #require(AESCTR.entschluessle(Self.chiffrat, ab: 0, schluessel: Self.schluessel))
        #expect(klar == Self.klartext)
    }

    /// The property the whole feature rests on: a middle slice decrypts without touching the start.
    @Test func decryptsAnyOffsetOnItsOwn() throws {
        for (von, laenge) in [(0, 1), (1, 15), (15, 17), (16, 32), (40, 20), (99, 1), (97, 3)] {
            let stueck = Self.chiffrat.subdata(in: von..<(von + laenge))
            let klar = try #require(AESCTR.entschluessle(stueck, ab: Int64(von), schluessel: Self.schluessel))
            #expect(klar == Self.klartext.subdata(in: von..<(von + laenge)),
                    "Abschnitt ab \(von) mit \(laenge) Bytes")
        }
    }

    @Test func refusesUnusableKeyMaterial() {
        let kurz = AESCTRSchluessel(key: Data(repeating: 1, count: 16), iv: Self.schluessel.iv)
        #expect(AESCTR.entschluessle(Data([1, 2, 3]), ab: 0, schluessel: kurz) == nil)
        let schief = AESCTRSchluessel(key: Self.schluessel.key, iv: Data(repeating: 0, count: 8))
        #expect(AESCTR.entschluessle(Data([1, 2, 3]), ab: 0, schluessel: schief) == nil)
    }

    @Test func counterWrapsAtOneHundredTwentyEightBits() {
        let voll = [UInt8](repeating: 0xFF, count: 16)
        #expect(AESCTR.addiere(voll, um: 1) == [UInt8](repeating: 0, count: 16))
        let fast = [UInt8](repeating: 0xFF, count: 8) + [UInt8](repeating: 0, count: 8)
        #expect(AESCTR.addiere(fast, um: 1) == [UInt8](repeating: 0xFF, count: 8) + [UInt8](repeating: 0, count: 7) + [1])
    }
}

@Suite struct MedienQuelleTests {
    /// A plain event carries `content.url`; the size lives in `content.info`.
    @Test func aPlainEventGivesAPlainSource() throws {
        let json = #"{"content":{"msgtype":"m.video","url":"mxc://lab.local/abc","info":{"size":12}}}"#
        let roh = try #require(MedienRoh.ausEventJSON(json))
        #expect(roh.mxc == "mxc://lab.local/abc")
        #expect(roh.schluessel == nil)
        #expect(roh.groesse == 12)
        #expect(roh.quelle(mime: "video/mp4", groesse: nil).groesse == 12)
    }

    /// The encrypted file sits in `content.file`; there is no other place the key may come from.
    @Test func anEncryptedEventCarriesKeyIvAndHash() throws {
        let json = """
        {"content":{"msgtype":"m.video","file":{"url":"mxc://lab.local/xyz",
        "key":{"kty":"oct","key_ops":["encrypt","decrypt"],"alg":"A256CTR",
        "k":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","ext":true},
        "iv":"EBESExQVFhcYGRobHB0eHw",
        "hashes":{"sha256":"q83vASNFZ4mrze8BI0VniavN7wEjRWeJq83vASNFZ4m"},"v":"v2","size":4096}}}
        """
        let roh = try #require(MedienRoh.ausEventJSON(json))
        #expect(roh.schluessel?.key == Data((0..<32).map { UInt8($0) }))
        #expect(roh.schluessel?.iv == Data((16..<32).map { UInt8($0) }))
        #expect(roh.schluessel?.sha256?.count == 32)
        #expect(roh.groesse == 4096)
    }

    /// A key that is not AES-256 cannot be guessed around: the file is unusable, not "plain".
    @Test func brokenKeyMaterialIsRejected() {
        let json = #"{"content":{"file":{"url":"mxc://lab.local/xyz","key":{"k":"AAAA"},"iv":"EBESExQVFhcYGRobHB0eHw","v":"v2"}}}"#
        #expect(MedienRoh.ausEventJSON(json) == nil)
    }

    @Test func splitsMxcIntoServerAndId() {
        #expect(MedienQuelle.zerlege("mxc://lab.local/abc")?.server == "lab.local")
        #expect(MedienQuelle.zerlege("mxc://lab.local/abc")?.id == "abc")
        #expect(MedienQuelle.zerlege("mxc://lab.local") == nil)
        #expect(MedienQuelle.zerlege("https://example.org/a/b") == nil)
        #expect(MedienQuelle.zerlege("mxc://lab.local/a/b") == nil)
    }

    /// The token belongs to the request, not to the URL that ends up in a log.
    @Test func downloadUrlCarriesNoToken() throws {
        let quelle = MedienQuelle(mxc: "mxc://lab.local/abc", mime: "video/mp4", groesse: 1)
        let url = try #require(quelle.downloadURL(homeserver: URL(string: "https://hs.example/")!))
        #expect(url.absoluteString == "https://hs.example/_matrix/client/v1/media/download/lab.local/abc")
    }
}

@Suite struct MedienCacheTests {
    private func ordner() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-cache-\(UUID().uuidString)")
    }

    private func schreibe(_ daten: Data, nach url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try daten.write(to: url)
    }

    @Test func aFinishedFileComesBackAndIsTouched() async throws {
        let cache = MedienCache(ordner: ordner())
        let teil = await cache.teilDatei(fuer: "mxc://lab.local/a")
        try schreibe(Data(repeating: 7, count: 100), nach: teil)
        let ziel = try await cache.vollenden(schluessel: "mxc://lab.local/a", von: teil, name: "urlaub.mp4")
        let wieder = await cache.vollstaendigeDatei(fuer: "mxc://lab.local/a")
        #expect(wieder == ziel)
        #expect(try Data(contentsOf: ziel).count == 100)
        #expect(await cache.vollstaendigeDatei(fuer: "mxc://lab.local/b") == nil)
    }

    @Test func theCeilingEvictsTheOldestFirst() async throws {
        let cache = MedienCache(ordner: ordner(), grenze: 250)
        for (nummer, alter) in [(1, -300.0), (2, -200.0), (3, -100.0)] {
            let teil = await cache.teilDatei(fuer: "mxc://lab.local/\(nummer)")
            try schreibe(Data(repeating: UInt8(nummer), count: 100), nach: teil)
            let ziel = try await cache.vollenden(schluessel: "mxc://lab.local/\(nummer)", von: teil, name: "film.mp4")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(alter)],
                                                  ofItemAtPath: ziel.path)
        }
        await cache.raeumeAuf()
        #expect(await cache.vollstaendigeDatei(fuer: "mxc://lab.local/1") == nil, "der älteste fällt raus")
        #expect(await cache.vollstaendigeDatei(fuer: "mxc://lab.local/2") != nil)
        #expect(await cache.vollstaendigeDatei(fuer: "mxc://lab.local/3") != nil)
        #expect(await cache.belegt() <= 250)
    }

    /// The file keeps the sender's name and extension: sharing must hand out a real `.mp4`.
    @Test func theCachedFileKeepsTheSendersName() async throws {
        let cache = MedienCache(ordner: ordner())
        let teil = await cache.teilDatei(fuer: "mxc://lab.local/a")
        try schreibe(Data(repeating: 1, count: 10), nach: teil)
        let ziel = try await cache.vollenden(schluessel: "mxc://lab.local/a", von: teil, name: "../../Urlaub Film.mp4")
        #expect(ziel.pathExtension == "mp4")
        #expect(ziel.lastPathComponent.contains("Urlaub"))
        #expect(!ziel.lastPathComponent.contains("/"))
    }

    /// Key material is part of the cache identity: a wrong key can never inherit another event's copy.
    @Test func aWrongKeyDoesNotReadAnotherEventsFile() async {
        let rechts = MedienQuelle(mxc: "mxc://lab.local/x", mime: "video/mp4", groesse: 10,
                                  schluessel: AESCTRSchluessel(key: Data(repeating: 1, count: 32),
                                                               iv: Data(repeating: 2, count: 16),
                                                               sha256: Data(repeating: 3, count: 32)))
        let falsch = MedienQuelle(mxc: "mxc://lab.local/x", mime: "video/mp4", groesse: 10,
                                  schluessel: AESCTRSchluessel(key: Data(repeating: 9, count: 32),
                                                               iv: Data(repeating: 2, count: 16),
                                                               sha256: Data(repeating: 3, count: 32)))
        #expect(rechts.cacheSchluessel != falsch.cacheSchluessel)
        let plain = MedienQuelle(mxc: "mxc://lab.local/x", mime: "video/mp4", groesse: 10)
        #expect(plain.cacheSchluessel == "mxc://lab.local/x")
    }

    @Test func loggingOutTakesEverything() async throws {
        let cache = MedienCache(ordner: ordner())
        let teil = await cache.teilDatei(fuer: "mxc://lab.local/a")
        try schreibe(Data(repeating: 1, count: 10), nach: teil)
        _ = try await cache.vollenden(schluessel: "mxc://lab.local/a", von: teil, name: "film.mp4")
        await cache.loescheAlle()
        #expect(await cache.vollstaendigeDatei(fuer: "mxc://lab.local/a") == nil)
    }
}

@Suite struct MedienStromTests {
    private final class Abruf: MedienAbruf, @unchecked Sendable {
        let stuecke: [Data]
        let verzoegerung: Duration?
        let fehler: Error?
        init(_ stuecke: [Data], verzoegerung: Duration? = nil, fehler: Error? = nil) {
            self.stuecke = stuecke
            self.verzoegerung = verzoegerung
            self.fehler = fehler
        }
        func strom(_ quelle: MedienQuelle) -> AsyncThrowingStream<Data, Error> {
            AsyncThrowingStream { fortsetzung in
                let aufgabe = Task {
                    for stueck in stuecke {
                        if let verzoegerung { try? await Task.sleep(for: verzoegerung) }
                        if Task.isCancelled { fortsetzung.finish(throwing: CancellationError()); return }
                        fortsetzung.yield(stueck)
                    }
                    if let fehler { fortsetzung.finish(throwing: fehler) } else { fortsetzung.finish() }
                }
                fortsetzung.onTermination = { _ in aufgabe.cancel() }
            }
        }
    }

    private func ziel() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mn-strom-\(UUID().uuidString)")
    }

    @Test func deliversBytesThatAreStillArriving() async throws {
        let daten = Data((0..<50_000).map { UInt8($0 % 251) })
        let stuecke = stride(from: 0, to: daten.count, by: 4096).map {
            daten.subdata(in: $0..<min($0 + 4096, daten.count))
        }
        let quelle = MedienQuelle(mxc: "mxc://lab.local/v", mime: "video/mp4", groesse: Int64(daten.count))
        let cache = MedienCache(ordner: ziel())
        let strom = MedienStrom(quelle: quelle, abruf: Abruf(stuecke, verzoegerung: .milliseconds(2)),
                                ziel: ziel().appendingPathExtension("teil"), cache: cache)
        // A read at the end must wait for the last chunk instead of failing.
        let hinten = try await strom.lies(von: Int64(daten.count - 100), laenge: 100)
        #expect(hinten == daten.subdata(in: (daten.count - 100)..<daten.count))
        let vorn = try await strom.lies(von: 0, laenge: 100)
        #expect(vorn == daten.subdata(in: 0..<100))
    }

    @Test func encryptedBytesAreVerifiedBeforeTheFileIsKept() async throws {
        let klar = Data((0..<1024).map { UInt8($0 % 250) })
        // Encrypt with our own CTR so the test does not depend on a second implementation twice.
        let chiffrat = AESCTR.entschluessle(klar, ab: 0, schluessel: AESCTRSchluessel(
            key: Data(repeating: 3, count: 32), iv: Data(repeating: 9, count: 16)))!
        // Matrix hashes the ciphertext, not the plaintext.
        let schluessel = AESCTRSchluessel(key: Data(repeating: 3, count: 32),
                                          iv: Data(repeating: 9, count: 16),
                                          sha256: AESCTR.sha256(chiffrat))
        let quelle = MedienQuelle(mxc: "mxc://lab.local/e", mime: "video/mp4",
                                  groesse: Int64(klar.count), schluessel: schluessel)
        let ordner = ziel()
        let cache = MedienCache(ordner: ordner)
        let strom = MedienStrom(quelle: quelle,
                                abruf: Abruf(stride(from: 0, to: chiffrat.count, by: 300).map {
                                    chiffrat.subdata(in: $0..<min($0 + 300, chiffrat.count))
                                }),
                                ziel: ordner.appendingPathExtension("teil"), cache: cache)
        let gelesen = try await strom.lies(von: 0, laenge: Int64(klar.count))
        #expect(gelesen == klar)
        for _ in 0..<200 {
            if await strom.datei != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let datei = try #require(await strom.datei, "die geprüfte Datei wandert in den Cache")
        #expect(try Data(contentsOf: datei) == klar)
        #expect(await cache.vollstaendigeDatei(fuer: quelle.cacheSchluessel) == datei)
    }

    @Test func aWrongHashNeverEntersTheCache() async throws {
        let klar = Data(repeating: 5, count: 512)
        let chiffrat = AESCTR.entschluessle(klar, ab: 0, schluessel: AESCTRSchluessel(
            key: Data(repeating: 1, count: 32), iv: Data(repeating: 2, count: 16)))!
        let schluessel = AESCTRSchluessel(key: Data(repeating: 1, count: 32),
                                          iv: Data(repeating: 2, count: 16),
                                          sha256: Data(repeating: 0xAA, count: 32))
        let quelle = MedienQuelle(mxc: "mxc://lab.local/f", mime: "video/mp4",
                                  groesse: Int64(klar.count), schluessel: schluessel)
        let ordner = ziel()
        let cache = MedienCache(ordner: ordner)
        let strom = MedienStrom(quelle: quelle, abruf: Abruf([chiffrat]),
                                ziel: ordner.appendingPathExtension("teil"), cache: cache)
        let gelesen = try await strom.lies(von: 0, laenge: Int64(klar.count))
        #expect(gelesen == klar)
        for _ in 0..<200 {
            if !(await strom.istBrauchbar) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await cache.vollstaendigeDatei(fuer: quelle.cacheSchluessel) == nil)
    }

    @Test func aBodyThatEndsTooEarlyIsAnError() async throws {
        let quelle = MedienQuelle(mxc: "mxc://lab.local/g", mime: "video/mp4", groesse: 1000)
        let ordner = ziel()
        let strom = MedienStrom(quelle: quelle, abruf: Abruf([Data(repeating: 1, count: 400)]),
                                ziel: ordner.appendingPathExtension("teil"),
                                cache: MedienCache(ordner: ordner))
        await #expect(throws: (any Error).self) {
            _ = try await strom.lies(von: 900, laenge: 100)
        }
    }

    @Test func anUnknownSizeIsRefusedInsteadOfGuessed() async throws {
        let quelle = MedienQuelle(mxc: "mxc://lab.local/h", mime: "video/mp4", groesse: nil)
        let ordner = ziel()
        let strom = MedienStrom(quelle: quelle, abruf: Abruf([Data(repeating: 1, count: 10)]),
                                ziel: ordner.appendingPathExtension("teil"),
                                cache: MedienCache(ordner: ordner))
        await #expect(throws: (any Error).self) {
            _ = try await strom.lies(von: 0, laenge: 10)
        }
    }
}

@Suite struct VideoStromLaderTests {
    /// A real, small H.264 film written by AVAssetWriter — no fixture file, no invented base64 blob.
    private func film() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-film-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let eingang = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        eingang.expectsMediaDataInRealTime = false
        let anpasser = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: eingang,
                                                           sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160,
            kCVPixelBufferHeightKey as String: 120,
        ])
        writer.add(eingang)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for bild in 0..<12 {
            while !eingang.isReadyForMoreMediaData { usleep(2000) }
            var puffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, anpasser.pixelBufferPool!, &puffer)
            guard let puffer else { continue }
            CVPixelBufferLockBaseAddress(puffer, [])
            if let basis = CVPixelBufferGetBaseAddress(puffer) {
                memset(basis, Int32(bild * 20 % 255), CVPixelBufferGetBytesPerRow(puffer) * 120)
            }
            CVPixelBufferUnlockBaseAddress(puffer, [])
            anpasser.append(puffer, withPresentationTime: CMTime(value: CMTimeValue(bild), timescale: 12))
        }
        eingang.markAsFinished()
        let fertig = DispatchSemaphore(value: 0)
        writer.finishWriting { fertig.signal() }
        fertig.wait()
        return url
    }

    private final class Abruf: MedienAbruf, @unchecked Sendable {
        let daten: Data
        init(_ daten: Data) { self.daten = daten }
        func strom(_ quelle: MedienQuelle) -> AsyncThrowingStream<Data, Error> {
            AsyncThrowingStream { fortsetzung in
                let aufgabe = Task {
                    let groesse = 16 * 1024
                    for start in stride(from: 0, to: daten.count, by: groesse) {
                        try? await Task.sleep(for: .milliseconds(1))
                        fortsetzung.yield(daten.subdata(in: start..<min(start + groesse, daten.count)))
                    }
                    fortsetzung.finish()
                }
                fortsetzung.onTermination = { _ in aufgabe.cancel() }
            }
        }
    }

    /// The real proof: `AVFoundation` reads the film through our loader while it is still arriving.
    @Test func avFoundationReadsTheArrivingFilm() async throws {
        let datei = try film()
        defer { try? FileManager.default.removeItem(at: datei) }
        let daten = try Data(contentsOf: datei)
        let quelle = MedienQuelle(mxc: "mxc://lab.local/film", mime: "video/mp4", groesse: Int64(daten.count))
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-lader-\(UUID().uuidString)")
        let strom = MedienStrom(quelle: quelle, abruf: Abruf(daten),
                                ziel: ordner.appendingPathExtension("teil"),
                                cache: MedienCache(ordner: ordner))
        let wiedergabe = try #require(VideoStromLader(strom: strom, gesamt: Int64(daten.count), mime: "video/mp4"))
        defer { wiedergabe.beende() }
        let spur = try await wiedergabe.asset.loadTracks(withMediaType: .video).first
        let breite = try await spur?.load(.naturalSize).width
        #expect(breite == 160)
        let dauer = try await wiedergabe.asset.load(.duration).seconds
        #expect(dauer > 0.5)
    }
}

private extension Data {
    init(hex: String) {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }
}
