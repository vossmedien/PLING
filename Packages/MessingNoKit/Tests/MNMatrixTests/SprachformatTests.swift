import AVFoundation
import Foundation
import MatrixRustSDK
import MNCore
import Testing
@testable import MNMatrix

/// A recorded voice message leaves as Ogg/Opus (#64): the file is a valid stream by the rules of RFC 3533 and
/// RFC 7845, and the event names the format the bridges take. Invented sound only; the pages are read back by a
/// parser of this test, with its own bit-by-bit checksum.
@Suite(.timeLimit(.minutes(1))) struct SprachformatTests {
    private func ordner() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sprachformat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Silence, then a 440 Hz tone: AAC in an MP4 container, as the recorder writes it.
    private func aufnahme(sekunden: Double, rate: Double = 44_100, in ordner: URL) throws -> URL {
        let url = ordner.appendingPathComponent("messingno-\(UUID().uuidString).m4a")
        let ziel = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        let frames = AVAudioFrameCount(rate * sekunden)
        let puffer = try #require(AVAudioPCMBuffer(pcmFormat: ziel.processingFormat, frameCapacity: frames))
        let kanal = try #require(puffer.floatChannelData?[0])
        puffer.frameLength = frames
        for i in 0 ..< Int(frames) {
            let zeit = Double(i) / rate
            kanal[i] = zeit < 0.5 ? 0 : Float(0.5 * sin(2 * .pi * 440 * zeit))
        }
        try ziel.write(from: puffer)
        return url
    }

    private struct Seite {
        let art: UInt8
        let granule: Int64
        let seriennummer: UInt32
        let nummer: UInt32
        let pakete: [Data]
        let pruefsummeStimmt: Bool
    }

    private struct KeinOgg: Error {}

    /// Ogg's CRC-32 computed bit by bit, without the table the product uses.
    private func pruefsumme(_ bytes: [UInt8]) -> UInt32 {
        var rest: UInt32 = 0
        for byte in bytes {
            rest ^= UInt32(byte) << 24
            for _ in 0 ..< 8 { rest = rest & 0x8000_0000 != 0 ? (rest << 1) ^ 0x04C1_1DB7 : rest << 1 }
        }
        return rest
    }

    private func zahl<Zahl: FixedWidthInteger>(_ bytes: [UInt8], _ stelle: Int, _: Zahl.Type) -> Zahl {
        bytes[stelle ..< stelle + MemoryLayout<Zahl>.size].reversed().reduce(Zahl(0)) { $0 << 8 | Zahl($1) }
    }

    private func seiten(_ daten: Data) throws -> [Seite] {
        let bytes = [UInt8](daten)
        var seiten: [Seite] = []
        var stelle = 0
        while stelle < bytes.count {
            guard stelle + 27 <= bytes.count, Array(bytes[stelle ..< stelle + 4]) == Array("OggS".utf8),
                  bytes[stelle + 4] == 0 else { throw KeinOgg() }
            let segmente = Int(bytes[stelle + 26])
            guard stelle + 27 + segmente <= bytes.count else { throw KeinOgg() }
            let tabelle = bytes[stelle + 27 ..< stelle + 27 + segmente]
            let laenge = tabelle.reduce(0) { $0 + Int($1) }
            let ende = stelle + 27 + segmente + laenge
            guard ende <= bytes.count else { throw KeinOgg() }
            var pakete: [Data] = []
            var paket = Data()
            var lage = stelle + 27 + segmente
            for segment in tabelle {
                paket.append(contentsOf: bytes[lage ..< lage + Int(segment)])
                lage += Int(segment)
                if segment < 255 {
                    pakete.append(paket)
                    paket = Data()
                }
            }
            // A packet that runs over the page end would need a continued page; the product never writes one.
            guard paket.isEmpty else { throw KeinOgg() }
            var ohneSumme = Array(bytes[stelle ..< ende])
            ohneSumme.replaceSubrange(22 ..< 26, with: [0, 0, 0, 0])
            seiten.append(Seite(art: bytes[stelle + 5], granule: Int64(bitPattern: zahl(bytes, stelle + 6, UInt64.self)),
                                seriennummer: zahl(bytes, stelle + 14, UInt32.self), nummer: zahl(bytes, stelle + 18, UInt32.self),
                                pakete: pakete,
                                pruefsummeStimmt: zahl(bytes, stelle + 22, UInt32.self) == pruefsumme(ohneSumme)))
            stelle = ende
        }
        return seiten
    }

    @Test func aufnahmeWirdGueltigerOggOpusStrom() throws {
        let ordner = try ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let quelle = try aufnahme(sekunden: 2.5, in: ordner)
        let quellFrames = try AVAudioFile(forReading: quelle).length
        #expect(quellFrames == 110_250)

        let ogg = try Sprachformat.ogg(aus: quelle, in: ordner)
        #expect(ogg.pathExtension == "ogg")
        #expect(ogg.deletingPathExtension().lastPathComponent == quelle.deletingPathExtension().lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: quelle.path), "die Umwandlung löscht die Aufnahme nicht selbst")

        let seiten = try seiten(Data(contentsOf: ogg))
        #expect(seiten.allSatisfy { $0.pruefsummeStimmt })
        #expect(Set(seiten.map(\.seriennummer)).count == 1)
        #expect(seiten.map(\.nummer) == Array(0 ..< UInt32(seiten.count)))
        try #require(seiten.count >= 3)

        // Identification header alone on the first page, which alone carries the start mark (RFC 7845, 3 and 5.1).
        #expect(seiten[0].art == 0x02)
        #expect(seiten[0].granule == 0)
        let kopf = [UInt8](try #require(seiten[0].pakete.first))
        #expect(seiten[0].pakete.count == 1)
        try #require(kopf.count == 19)
        #expect(Array(kopf[0 ..< 8]) == Array("OpusHead".utf8))
        #expect(kopf[8] == 1, "Version")
        #expect(kopf[9] == 1, "ein Kanal")
        let vorlauf = Int(zahl(kopf, 10, UInt16.self))
        #expect(vorlauf > 0 && vorlauf < 4800, "Vorlauf des Kodierers, deutlich unter 100 ms")
        #expect(zahl(kopf, 12, UInt32.self) == 44_100, "Rate der Aufnahme")
        #expect(zahl(kopf, 16, UInt16.self) == 0, "keine Verstärkung")
        #expect(kopf[18] == 0, "Kanalzuordnung 0")

        // Comment header alone on the second page; vendor only, no comment that could name a device or a person.
        #expect(seiten[1].art == 0)
        #expect(seiten[1].granule == 0)
        let marken = [UInt8](try #require(seiten[1].pakete.first))
        #expect(seiten[1].pakete.count == 1)
        #expect(Array(marken[0 ..< 8]) == Array("OpusTags".utf8))
        let hersteller = Int(zahl(marken, 8, UInt32.self))
        #expect(String(decoding: marken[12 ..< 12 + hersteller], as: UTF8.self) == "Pling")
        #expect(zahl(marken, 12 + hersteller, UInt32.self) == 0)
        #expect(marken.count == 16 + hersteller)

        // Audio pages: 20 ms packets, rising positions, the end mark on the last page only, and a final position
        // that is exactly the recording's length at 48 kHz behind the pre-skip.
        let ton = Array(seiten.dropFirst(2))
        #expect(ton.dropLast().allSatisfy { $0.art == 0 })
        #expect(ton.last?.art == 0x04)
        #expect(zip(ton, ton.dropFirst()).allSatisfy { $0.granule < $1.granule })
        let pakete = ton.flatMap(\.pakete)
        #expect(pakete.allSatisfy { !$0.isEmpty })
        let dauerFrames = Int((Double(quellFrames) * 48_000 / 44_100).rounded())
        #expect(dauerFrames == 120_000)
        #expect(ton.last?.granule == Int64(vorlauf + dauerFrames))
        #expect(pakete.count == (vorlauf + dauerFrames + 959) / 960)
        #expect(ton.first?.pakete.count == 50, "eine Seite je Sekunde")
        #expect(ton.first?.granule == 48_000)
        // 32 kbit/s: far smaller than the AAC recording, and not empty.
        let groesse = try #require(try ogg.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(groesse > 2_000 && groesse < 20_000)
    }

    /// The system reads the stream back with the export that playback and transcription use (`AudioTranscode`): the
    /// length is the recording's, the silence at the start is still silence and the tone is still there.
    @Test func systemSpieltDenStrom() async throws {
        let ordner = try ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ogg = try Sprachformat.ogg(aus: try aufnahme(sekunden: 2.5, in: ordner), in: ordner)
        let m4a = ordner.appendingPathComponent("zurueck.m4a")
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: ogg), presetName: AVAssetExportPresetAppleM4A))
        try await export.export(to: m4a, as: .m4a)

        let datei = try AVAudioFile(forReading: m4a)
        let rate = datei.processingFormat.sampleRate
        #expect(abs(Double(datei.length) / rate - 2.5) < 0.05)
        let puffer = try #require(AVAudioPCMBuffer(pcmFormat: datei.processingFormat, frameCapacity: AVAudioFrameCount(datei.length)))
        try datei.read(into: puffer)
        let kanal = try #require(puffer.floatChannelData?[0])
        let werte = UnsafeBufferPointer(start: kanal, count: Int(puffer.frameLength))
        let stille = werte[..<Int(0.4 * rate)].map(abs).max() ?? 1
        let ton = werte[Int(1.0 * rate) ..< Int(2.0 * rate)].map(abs).max() ?? 0
        #expect(stille < 0.02, "vor 0,5 s ist die Aufnahme still")
        #expect(ton > 0.3 && ton < 0.7, "der Ton mit Pegel 0,5 ist erhalten")
    }

    /// The system reads the recorder's other rate too; the stream still counts in 48 kHz.
    @Test func andereAbtastrateBehaeltDieLaenge() throws {
        let ordner = try ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let quelle = try aufnahme(sekunden: 1, rate: 48_000, in: ordner)
        let seiten = try seiten(Data(contentsOf: try Sprachformat.ogg(aus: quelle, in: ordner)))
        let kopf = [UInt8](try #require(seiten.first?.pakete.first))
        #expect(seiten.allSatisfy { $0.pruefsummeStimmt })
        #expect(seiten.last?.granule == Int64(Int(zahl(kopf, 10, UInt16.self)) + 48_000))
    }

    @Test func unlesbareAufnahmeHinterlaesstNichts() throws {
        let ordner = try ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let kaputt = ordner.appendingPathComponent("messingno-kaputt.m4a")
        try Data(repeating: 7, count: 512).write(to: kaputt)
        #expect(throws: Sprachformat.Fehler(schritt: .lesen)) { try Sprachformat.ogg(aus: kaputt, in: ordner) }
        #expect(throws: Sprachformat.Fehler(schritt: .lesen)) {
            try Sprachformat.ogg(aus: ordner.appendingPathComponent("fehlt.m4a"), in: ordner)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: ordner.path) == ["messingno-kaputt.m4a"])
    }

    /// The checksum of a page whose value is known from the format itself: the empty-comment `OpusTags` page of a
    /// stream with serial 1 must sum to what the bit-by-bit rule gives, and a changed byte must break it.
    @Test func seitenpruefsummeFolgtDerOggRegel() throws {
        var strom = OggStrom(seriennummer: 1)
        let seite = try strom.seite([OggStrom.opusMarken], granule: 0)
        var bytes = [UInt8](seite)
        let summe: UInt32 = zahl(bytes, 22, UInt32.self)
        bytes.replaceSubrange(22 ..< 26, with: [0, 0, 0, 0])
        #expect(summe == pruefsumme(bytes))
        bytes[bytes.count - 1] ^= 1
        #expect(summe != pruefsumme(bytes))
        // A packet of exactly 255 bytes needs a closing segment of length 0, otherwise it would run on.
        let gelesen = try seiten(strom.seite([Data(repeating: 1, count: 255), Data(repeating: 2, count: 3)], granule: 960))
        #expect(gelesen.first?.pakete.map(\.count) == [255, 3])
        #expect(gelesen.first?.nummer == 1)
    }

    /// The event names the uploaded file's format: `audio/ogg` for a new note, `audio/mp4` only for a note that is
    /// still AAC. Duration and size are the ones handed in.
    @Test func ereignisNenntDasFormatDerDatei() throws {
        let ordner = try ordner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let ogg = try Sprachformat.ogg(aus: try aufnahme(sekunden: 1, in: ordner), in: ordner)
        let groesse = UInt64(try #require(try ogg.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let info = ConversationModel.sprachInfo(fuer: ogg, dauer: 1, size: groesse)
        #expect(info.mimetype == "audio/ogg")
        #expect(info.duration == 1)
        #expect(info.size == groesse)
        #expect(Sprachformat.mimetype(fuer: URL(fileURLWithPath: "/tmp/messingno-alt.m4a")) == "audio/mp4")
        #expect(Sprachformat.mimetype(fuer: URL(fileURLWithPath: "/tmp/NOTE.OGG")) == "audio/ogg")
        // What goes out is what the WhatsApp bridge's voice table lists.
        #expect(try #require(DienstSprachregeln.fuer(dienstID: "whatsapp")).formate.contains(try #require(info.mimetype)))
        // A service that takes `audio/mp4` as it is gets the recording unconverted, under the MIME clients expect.
        let aac = ConversationModel.sprachInfo(fuer: URL(fileURLWithPath: "/tmp/messingno-aufnahme.m4a"), dauer: 3, size: 7)
        #expect(aac.mimetype == "audio/mp4")
        #expect(try #require(DienstSprachregeln.fuer(dienstID: "instagram")).formate.contains("audio/mp4"))
    }

    /// Every network of the app has a line in the table, so a new one cannot slip in without a decision; the chat
    /// offers the recording exactly where the line allows it.
    @Test(arguments: Network.allCases)
    func jedesNetzEntscheidetDieAufnahme(netz: Network) throws {
        let regel = try #require(DienstSprachregeln.fuer(dienstID: netz.rawValue), "kein Eintrag für \(netz.rawValue)")
        #expect(ConversationModel.sprachversand(netz) == regel.versand)
        let ohneSprachweg: Set<Network> = [.x, .reddit, .nextcloudtalk]
        let mitAac: Set<Network> = [.instagram, .messenger, .slack, .linkedin]
        let erwartet: DienstSprachregel.Versand? = ohneSprachweg.contains(netz) ? nil : mitAac.contains(netz) ? .aacMp4 : .oggOpus
        #expect(ConversationModel.sprachversand(netz) == erwartet)
    }

    /// A chat opened before its summary arrived still knows its bridge: the microphone follows that service, and
    /// only a chat without a bridge counts as a Matrix room.
    @MainActor @Test func chatOhneUebersichtFolgtSeinerBridge() {
        func chat(_ protokoll: String?) -> ConversationModel {
            ConversationModel(labRoomID: "!labor:fake.local", summary: nil, rows: [],
                              bridge: protokoll.map { BridgeRoomInfo(protocolID: $0) })
        }
        #expect(!chat("twitter").sprachnachrichtErlaubt)
        #expect(!chat("reddit").sprachnachrichtErlaubt)
        #expect(chat("whatsapp").sprachnachrichtErlaubt)
        #expect(chat("meta").sprachnachrichtErlaubt)
        #expect(chat(nil).sprachnachrichtErlaubt)
    }

    @Test func tabelleKenntKeinNetzDasDieAppNichtHat() {
        #expect(Set(DienstSprachregeln.alle.map(\.dienstID)) == Set(Network.allCases.map(\.rawValue)))
    }
}
