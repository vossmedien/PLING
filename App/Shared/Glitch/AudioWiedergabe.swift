import AVFoundation
import Foundation

/// Names the failed step of preparing a voice note; never carries message content.
nonisolated struct AudioFehler: LocalizedError {
    enum Stufe: String {
        case download = "Download"
        case audiositzung = "Audiositzung"
        case dekodierung = "Dekodierung"
        case wiedergabe = "Wiedergabe"
    }

    let stufe: Stufe
    var code: Int?
    /// Which part of the step failed, e.g. "Kategorie" or "Aktivierung" of the audio session.
    var detail: String?

    init(_ stufe: Stufe, ursache: Error? = nil, code: Int? = nil, detail: String? = nil) {
        self.stufe = stufe
        self.code = code ?? (ursache as NSError?)?.code
        self.detail = detail
    }

    var errorDescription: String? {
        "\(stufe.rawValue) fehlgeschlagen" + (detail.map { ": \($0)" } ?? "") + (code.map { " (Code \($0))" } ?? "")
    }
}

/// The audio session a voice note asks for, kept free of AVFoundation so a test can prove the pairing.
/// `.allowBluetoothA2DP` belongs to `.playAndRecord`; with `.playback` the option is at best redundant (the header calls
/// A2DP implicitly on) and at worst rejected as a whole, so playback asks for no option at all.
nonisolated enum Sprachsitzung {
    enum Kategorie: String { case playback, playAndRecord }
    enum Option: String { case allowBluetoothA2DP }

    /// Only what the category accepts: an option Apple rejects would cost the entire session.
    static func optionen(fuer kategorie: Kategorie, gewuenscht: [Option]) -> [Option] {
        kategorie == .playAndRecord ? gewuenscht : gewuenscht.filter { $0 != .allowBluetoothA2DP }
    }

    static let kategorie: Kategorie = .playback
    /// Playback needs no option: the ring switch stays silent through `.playback`, A2DP is its default route.
    static let optionen = optionen(fuer: kategorie, gewuenscht: [])

    /// The mode that keeps a spoken voice note at its own pace and volume.
    static let modus = "spokenAudio"
}

/// Builds the session in two named steps and survives a category the system refuses: the plain `.playback` category
/// without a mode is the fallback every iOS version accepts. The failure names the step and the OSStatus, so a note
/// that stays silent can be diagnosed instead of guessed.
nonisolated enum Sitzungsaufbau {
    enum Schritt: String { case kategorie = "Kategorie", aktivierung = "Aktivierung" }

    struct Fehler: Error, Equatable {
        let schritt: Schritt
        let status: Int32
    }

    /// `setze` and `aktiviere` return the OSStatus, 0 for success. The first attempt uses the mode and the options,
    /// the fallback the plain category; a refused fallback reports the category step.
    static func ausfuehren(setze: (Sprachsitzung.Kategorie, String?, [Sprachsitzung.Option]) -> Int32,
                           aktiviere: () -> Int32) -> Fehler? {
        var status = setze(.playback, Sprachsitzung.modus, Sprachsitzung.optionen)
        if status != 0 {
            // At best the mode or an option was refused: the plain category still sounds, just without the mode.
            status = setze(.playback, nil, [])
            if status != 0 { return Fehler(schritt: .kategorie, status: status) }
        }
        let aktivierung = aktiviere()
        if aktivierung == 0 { return nil }
        // A mode or a leftover route can make activation fail too: the plain category gets one more try before the
        // note gives up (review 2, point 4).
        status = setze(.playback, nil, [])
        if status != 0 { return Fehler(schritt: .kategorie, status: status) }
        let zweite = aktiviere()
        return zweite == 0 ? nil : Fehler(schritt: .aktivierung, status: zweite)
    }
}

/// Converts a voice note to AppleM4A, which every system decoder here can read.
nonisolated enum AudioTranscode {
    /// A URL `AVAudioFile` can decode. Ogg/Opus from WhatsApp, Signal and Telegram is exported to AppleM4A
    /// first. The caller owns the returned file when it differs from `url` and removes it after playback.
    static func spielbar(_ url: URL) async throws -> URL {
        if (try? AVAudioFile(forReading: url)) != nil { return url }
        return try await m4a(from: url)
    }

    /// `directory` lets the assistant keep its decoded audio in its own 0700 folder instead of the shared temp dir.
    static func m4a(from url: URL, in directory: URL = FileManager.default.temporaryDirectory) async throws -> URL {
        let quelle = mitPassenderEndung(url, in: directory)
        defer { if quelle != url { try? FileManager.default.removeItem(at: quelle) } }
        let asset = AVURLAsset(url: quelle)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return url }
        let out = directory.appendingPathComponent("pling-source-mn-speech-\(UUID().uuidString).m4a")
        export.outputURL = out
        export.outputFileType = .m4a
        await export.export()
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: out)
            throw AudioFehler(.dekodierung, ursache: export.error)
        }
        return out
    }

    /// The export trusts the file extension, and voice notes may arrive unnamed or
    /// named audio.m4a although they hold Ogg data.
    private static func mitPassenderEndung(_ url: URL, in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        guard !["ogg", "oga"].contains(url.pathExtension.lowercased()), istOgg(url) else { return url }
        let kopie = directory.appendingPathComponent("pling-source-mn-speech-\(UUID().uuidString).ogg")
        return (try? FileManager.default.copyItem(at: url, to: kopie)) != nil ? kopie : url
    }

    private static func istOgg(_ url: URL) -> Bool {
        guard let datei = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? datei.close() }
        return (try? datei.read(upToCount: 4)) == Data("OggS".utf8)
    }
}

/// Builds a player for a downloaded voice note. The player works from memory,
/// so the decrypted file can leave the disk right away.
enum AudioWiedergabe {
    /// Takes ownership of `datei`: it is deleted whether or not preparing succeeds.
    static func player(fuer datei: URL) async throws -> AVAudioPlayer {
        defer { try? FileManager.default.removeItem(at: datei) }
        let daten: Data
        do { daten = try Data(contentsOf: datei) }
        catch { throw AudioFehler(.download, ursache: error) }
        if let player = bereiterPlayer(daten) { return player }

        // AVAudioPlayer opens Ogg/Opus but cannot prepare it, so opening alone proves nothing.
        let m4a = try await AudioTranscode.m4a(from: datei)
        defer { if m4a != datei { try? FileManager.default.removeItem(at: m4a) } }
        guard let umgewandelt = try? Data(contentsOf: m4a), let player = bereiterPlayer(umgewandelt) else {
            throw AudioFehler(.dekodierung)
        }
        return player
    }

    private static func bereiterPlayer(_ daten: Data) -> AVAudioPlayer? {
        guard let player = try? AVAudioPlayer(data: daten), player.prepareToPlay() else { return nil }
        return player
    }

    #if os(iOS)
    /// `.playback` also sounds with the ring switch on silent.
    nonisolated static func sitzungStarten() throws {
        do {
            let sitzung = AVAudioSession.sharedInstance()
            try sitzung.setCategory(.playback)
            try sitzung.setActive(true)
        } catch {
            throw AudioFehler(.audiositzung, ursache: error)
        }
    }
    #endif
}
