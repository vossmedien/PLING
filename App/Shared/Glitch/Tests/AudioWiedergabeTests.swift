import AVFoundation
import MNMatrix
import XCTest

/// Prepares a voice note without ever starting playback.
nonisolated final class AudioWiedergabeTests: XCTestCase {
    /// Invented 0.4 s sine tone as Ogg/Opus, the format bridges deliver voice notes in.
    static let opusBase64 = "T2dnUwACAAAAAAAAAAC7giV9AAAAAGB8DvEBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAALuCJX0BAAAA2n43+AE+T3B1c1RhZ3MNAAAATGF2ZjYyLjEyLjEwMgEAAAAdAAAAZW5jb2Rlcj1MYXZjNjIuMjguMTAyIGxpYm9wdXNPZ2dTAAQ4TAAAAAAAALuCJX0CAAAA5A60BxUeHh4eHh4eHh4eHh4eHh4eHh4eHh5LQQKCL7A1x1eHU5sR4T8n6Uyr1v8Al/x/5Y2YAABLQQKsMUQvJGugvYrkTg9W7eD7CVwsrLdKGc1RAABLQQefaPXielPFfy5Ielu4iH1HtWn1gAAAAAAAAABInOqxQibn7qYudDSCVY5DyQzIBA3qcydnSLIM25BInC+oPRMUhW6gfLfLSir2hz8fd3aKzqnfsX0gO6BInkOJye07dczOl1q/NBPwDbXBOQfxbHy9eMq2EYBInWnMEFnSWBgBUE3pH7RgoPVv7IWgVbVDzpSHHyhLQQSb0G3Eiv/ZHMifs6/wXbKdymMwbk54gAAAAABLAZ4pEDl22b6ZYbgrhri+WCLozQK2J8GZe5aUosBLQQWh/2kr/9yW4OckGc3PaOpxovyUqRa8AAAAAABLAZxIBJhXU7MLfdDk+85HyUAU+WxZDkqgFSCZ/tBLQQGgsJhjoN1LlmXB9KvYZt7DhjemIu7LA4bhoABLQQOcgcDzcBA/TnpQdRLd3WO3KvhGmLb9pxkAAABLQQCcS/3NSQrTdEtDfmgpQ54pOzQldlgwLd4Ka9BLQQGfGF/0r9+9uNf21r1F3YbrDLNJGGh3NT0KIABLQQKeaQxCGNpwfQtT8ecPOYpqdZOXR7OerwyAAABLQQWcRo7dORznClaIyeIcs0iFxZhCV2WRAAAAAABIol+2riZBjEgIxeKGVBykSrYRp9uO5snzmJ8wBeZLAZztBB4JsohrDQKquu5Px4/tU3iaoc3vtzkQXKxInWj3vBe/NxwpNLkrogYwWOKzC8EnN5POhraV8EBLQQAFipc6Lv/sx9ulaUPnjJBy4nVoPr17hbKEwYA="

    private func datei(_ daten: Data, _ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try daten.write(to: url)
        return url
    }

    @MainActor
    func testOpusNoteBecomesPreparedPlayerUnderAnyNameAndLeavesNoFile() async throws {
        let opus = try XCTUnwrap(Data(base64Encoded: Self.opusBase64))
        let vorher = try zwischendateien()
        for name in ["probe.ogg", "audio.m4a", "Sprachnachricht", "audio.mp3"] {
            let quelle = try datei(opus, name)
            let player = try await AudioWiedergabe.player(fuer: quelle)
            XCTAssertEqual(player.duration, 0.4, accuracy: 0.05, name)
            XCTAssertFalse(player.isPlaying, name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: quelle.path), name)
        }
        XCTAssertEqual(try zwischendateien(), vorher)
    }

    @MainActor
    func testUnreadableNoteNamesDecodingStepAndLeavesNoFile() async throws {
        let vorher = try zwischendateien()
        let quelle = try datei(Data(repeating: 7, count: 256), "kaputt.ogg")
        do {
            _ = try await AudioWiedergabe.player(fuer: quelle)
            XCTFail("expected an error")
        } catch let fehler as AudioFehler {
            XCTAssertEqual(fehler.stufe, .dekodierung)
            XCTAssertTrue(fehler.localizedDescription.hasPrefix("Dekodierung fehlgeschlagen"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: quelle.path))
        XCTAssertEqual(try zwischendateien(), vorher)
    }

    @MainActor
    func testMissingFileNamesDownloadStep() async throws {
        let fehlt = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await AudioWiedergabe.player(fuer: fehlt)
            XCTFail("expected an error")
        } catch let fehler as AudioFehler {
            XCTAssertEqual(fehler.stufe, .download)
        }
    }

    /// Invented 1.5 s tone as AAC in an MP4 container: what Pling's recorder writes, and what voice notes sent by
    /// older builds are (`audio/mp4`).
    private func aufnahme() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-aufnahme.m4a")
        let rate = 44_100.0
        let ziel = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        let frames = AVAudioFrameCount(rate * 1.5)
        let puffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: ziel.processingFormat, frameCapacity: frames))
        let kanal = try XCTUnwrap(puffer.floatChannelData?[0])
        puffer.frameLength = frames
        for i in 0 ..< Int(frames) { kanal[i] = Float(0.5 * sin(2 * .pi * 440 * Double(i) / rate)) }
        try ziel.write(from: puffer)
        return url
    }

    /// A voice note recorded in Pling leaves as Ogg/Opus written by `Sprachformat` (#64). It prepares like a bridge's.
    @MainActor
    func testOwnOggVoiceNoteBecomesPreparedPlayerAndLeavesNoFile() async throws {
        let vorher = try zwischendateien()
        let quelle = try aufnahme()
        let ogg = try Sprachformat.ogg(aus: quelle)
        try FileManager.default.removeItem(at: quelle)
        XCTAssertEqual(try Data(contentsOf: ogg).prefix(4), Data("OggS".utf8))
        let player = try await AudioWiedergabe.player(fuer: ogg)
        XCTAssertEqual(player.duration, 1.5, accuracy: 0.05)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ogg.path))
        XCTAssertEqual(try zwischendateien(), vorher)
    }

    /// A voice note from an older build is AAC in an MP4 container; it still prepares, without a conversion.
    @MainActor
    func testOlderAacVoiceNoteStillPrepares() async throws {
        let vorher = try zwischendateien()
        let quelle = try aufnahme()
        let player = try await AudioWiedergabe.player(fuer: quelle)
        XCTAssertEqual(player.duration, 1.5, accuracy: 0.05)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quelle.path))
        XCTAssertEqual(try zwischendateien(), vorher)
    }

    /// Transcription and the spoken preview read a voice note through `AudioTranscode.m4a`; Pling's own Ogg passes it.
    func testOwnOggVoiceNoteTranscodesForTranscription() async throws {
        let quelle = try aufnahme()
        let ogg = try Sprachformat.ogg(aus: quelle)
        try FileManager.default.removeItem(at: quelle)
        defer { try? FileManager.default.removeItem(at: ogg) }
        let m4a = try await AudioTranscode.m4a(from: ogg)
        defer { try? FileManager.default.removeItem(at: m4a) }
        XCTAssertNotEqual(m4a, ogg)
        let datei = try AVAudioFile(forReading: m4a)
        XCTAssertEqual(Double(datei.length) / datei.processingFormat.sampleRate, 1.5, accuracy: 0.05)
    }

    /// The temp directory is shared with other processes, so tests compare snapshots.
    private func zwischendateien() throws -> Set<String> {
        let namen = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        return Set(namen.filter { $0.hasPrefix("mn-speech-") })
    }
}
