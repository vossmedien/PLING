import AVFoundation
import MNCore
import Observation

/// Opus in an Ogg container: the voice-message file MSC3245 names and the only one WhatsApp and Signal take
/// (`DienstSprachregeln` in MNCore says which service gets it and names the sources). The system encodes Opus
/// (`AVAudioConverter`); the container is written here after RFC 3533 and RFC 7845, so no library is needed.
public enum Sprachformat {
    public static let mimetype = DienstSprachregel.Versand.oggOpus.mimetype
    /// Opus always decodes at 48 kHz; granule positions and the pre-skip count in this rate.
    static let rate = 48_000.0
    /// 20 ms, the packet length the system encoder writes.
    static let paketFrames = 960
    /// Speech stays clear at this rate; a minute is about 240 KB.
    static let bitrate = 32_000

    public struct Fehler: Error, Equatable {
        public enum Schritt: String, Sendable { case lesen, kodieren, schreiben }
        public let schritt: Schritt
    }

    /// The MIME the event declares, read from the file that is really uploaded.
    public static func mimetype(fuer url: URL) -> String {
        ["ogg", "oga", "opus"].contains(url.pathExtension.lowercased()) ? mimetype : ConversationModel.voiceMimetype
    }

    /// Decodes `quelle` (anything `AVAudioFile` reads, the recorder's AAC included) and writes it as mono Ogg/Opus
    /// into `ordner` under the same base name. On a failure nothing is left behind.
    public static func ogg(aus quelle: URL, in ordner: URL = FileManager.default.temporaryDirectory) throws -> URL {
        guard let datei = try? AVAudioFile(forReading: quelle), datei.length > 0 else { throw Fehler(schritt: .lesen) }
        let eingang = datei.processingFormat
        var beschreibung = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(paketFrames), mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &beschreibung),
              let wandler = AVAudioConverter(from: eingang, to: opus),
              let puffer = AVAudioPCMBuffer(pcmFormat: eingang, frameCapacity: 16_384) else {
            throw Fehler(schritt: .kodieren)
        }
        wandler.bitRate = bitrate
        // The encoder's lookahead: a decoder drops this many samples at the start (RFC 7845, 4.2).
        let vorlauf = Int(wandler.primeInfo.leadingFrames)
        // The last sample that belongs to the recording; the padding of the final packet lies behind it.
        let ende = vorlauf + Int((Double(datei.length) * rate / eingang.sampleRate).rounded())

        let ziel = ordner.appendingPathComponent(quelle.deletingPathExtension().lastPathComponent + ".ogg")
        guard FileManager.default.createFile(atPath: ziel.path, contents: nil),
              let ausgabe = try? FileHandle(forWritingTo: ziel) else { throw Fehler(schritt: .schreiben) }
        var fertig = false
        defer {
            try? ausgabe.close()
            if !fertig { try? FileManager.default.removeItem(at: ziel) }
        }
        do {
            var strom = OggStrom(seriennummer: UInt32.random(in: 1 ... UInt32.max))
            try ausgabe.write(contentsOf: strom.seite([OggStrom.opusKopf(vorlauf: vorlauf, quellrate: eingang.sampleRate)],
                                                       granule: 0, anfang: true))
            try ausgabe.write(contentsOf: strom.seite([OggStrom.opusMarken], granule: 0))
            // One page per second, as libopus writes them. The last page is held back: it carries the end mark and
            // the trimmed length.
            var wartend: [Data] = []
            var frames = 0
            var lesefehler = false
            var eingangZuEnde = false
            while true {
                let kodiert = AVAudioCompressedBuffer(format: opus, packetCapacity: 64,
                                                      maximumPacketSize: wandler.maximumOutputPacketSize)
                var fehler: NSError?
                let status = wandler.convert(to: kodiert, error: &fehler) { _, zustand in
                    if !eingangZuEnde, datei.framePosition < datei.length {
                        do {
                            try datei.read(into: puffer)
                            if puffer.frameLength > 0 {
                                zustand.pointee = .haveData
                                return puffer
                            }
                        } catch {
                            lesefehler = true
                        }
                    }
                    eingangZuEnde = true
                    zustand.pointee = .endOfStream
                    return nil
                }
                guard status != .error, fehler == nil, !lesefehler else {
                    throw Fehler(schritt: lesefehler ? .lesen : .kodieren)
                }
                let anzahl = Int(kodiert.packetCount)
                if anzahl > 0 {
                    guard let lagen = kodiert.packetDescriptions else { throw Fehler(schritt: .kodieren) }
                    for index in 0 ..< anzahl where frames < ende {
                        let lage = lagen[index]
                        let paket = Data(bytes: kodiert.data.advanced(by: Int(lage.mStartOffset)),
                                         count: Int(lage.mDataByteSize))
                        if wartend.count == 50 {
                            try ausgabe.write(contentsOf: strom.seite(wartend, granule: Int64(frames)))
                            wartend.removeAll(keepingCapacity: true)
                        }
                        wartend.append(paket)
                        frames += paketFrames
                    }
                }
                if status == .endOfStream || (anzahl == 0 && eingangZuEnde) { break }
            }
            guard !wartend.isEmpty else { throw Fehler(schritt: .kodieren) }
            try ausgabe.write(contentsOf: strom.seite(wartend, granule: Int64(min(frames, ende)), ende: true))
        } catch let fehler as Fehler {
            throw fehler
        } catch {
            throw Fehler(schritt: .schreiben)
        }
        fertig = true
        return ziel
    }
}

/// Ogg pages for one logical stream (RFC 3533). Every packet ends on the page it starts on; an Opus packet is far
/// below the 255 segments one page holds.
struct OggStrom {
    let seriennummer: UInt32
    private var seitennummer: UInt32 = 0

    init(seriennummer: UInt32) { self.seriennummer = seriennummer }

    struct ZuGross: Error {}

    /// The identification header (RFC 7845, 5.1): version 1, mono, pre-skip, the rate of the source, no gain, mapping 0.
    static func opusKopf(vorlauf: Int, quellrate: Double) -> Data {
        var kopf = Data("OpusHead".utf8)
        kopf.append(contentsOf: [1, 1])
        kopf.haengeAn(UInt16(clamping: vorlauf))
        kopf.haengeAn(UInt32(clamping: Int(quellrate)))
        kopf.haengeAn(UInt16(0))
        kopf.append(0)
        return kopf
    }

    /// The comment header (RFC 7845, 5.2): a vendor string and no comments. Nothing about the device or the person.
    static let opusMarken: Data = {
        var marken = Data("OpusTags".utf8)
        let hersteller = Data("Pling".utf8)
        marken.haengeAn(UInt32(hersteller.count))
        marken.append(hersteller)
        marken.haengeAn(UInt32(0))
        return marken
    }()

    mutating func seite(_ pakete: [Data], granule: Int64, anfang: Bool = false, ende: Bool = false) throws -> Data {
        var segmente: [UInt8] = []
        for paket in pakete {
            segmente.append(contentsOf: [UInt8](repeating: 255, count: paket.count / 255))
            segmente.append(UInt8(paket.count % 255))
        }
        guard segmente.count <= 255 else { throw ZuGross() }
        var seite = Data("OggS".utf8)
        seite.append(0)
        seite.append((anfang ? 0x02 : 0) | (ende ? 0x04 : 0))
        seite.haengeAn(UInt64(bitPattern: granule))
        seite.haengeAn(seriennummer)
        seite.haengeAn(seitennummer)
        seite.haengeAn(UInt32(0))
        seite.append(UInt8(segmente.count))
        seite.append(contentsOf: segmente)
        for paket in pakete { seite.append(paket) }
        let pruefsumme = Self.pruefsumme(seite)
        withUnsafeBytes(of: pruefsumme.littleEndian) { seite.replaceSubrange(22 ..< 26, with: $0) }
        seitennummer += 1
        return seite
    }

    /// Ogg's CRC-32: polynomial 0x04C11DB7, most significant bit first, start 0, no final inversion.
    static func pruefsumme(_ daten: Data) -> UInt32 {
        daten.reduce(UInt32(0)) { summe, byte in (summe << 8) ^ tabelle[Int(UInt8(truncatingIfNeeded: summe >> 24) ^ byte)] }
    }

    private static let tabelle: [UInt32] = (0 ..< 256).map { index in
        (0 ..< 8).reduce(UInt32(index) << 24) { wert, _ in wert & 0x8000_0000 != 0 ? (wert << 1) ^ 0x04C1_1DB7 : wert << 1 }
    }
}

private extension Data {
    mutating func haengeAn<Zahl: FixedWidthInteger>(_ zahl: Zahl) {
        Swift.withUnsafeBytes(of: zahl.littleEndian) { append(contentsOf: $0) }
    }
}

/// Records a short voice message to a temporary AAC file; `ConversationModel.sendVoice` converts it where the
/// service takes Ogg/Opus.
@MainActor
@Observable
public final class VoiceRecorder {
    public init() {}

    public private(set) var isRecording = false
    public private(set) var seconds: TimeInterval = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Every recorder that ever started, held weakly: a view that goes away while recording leaves no stale entry.
    private static let gestartete = NSHashTable<VoiceRecorder>.weakObjects()

    /// A voice message is being recorded somewhere in the app; the in-app sounds stay quiet meanwhile.
    public static var nimmtIrgendwoAuf: Bool { gestartete.allObjects.contains { $0.isRecording } }

    /// Starts recording; returns false when microphone access is denied or the recorder cannot start.
    public func start() async -> Bool {
        guard !isRecording else { return true }
        guard await AVCaptureDevice.requestAccess(for: .audio), !Task.isCancelled, !isRecording else { return false }
        #if os(iOS)
        Self.activateSession()
        #endif
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-\(UUID().uuidString).m4a")
        // A failed start can already have created a temporary recording.
        defer {
            if !isRecording {
                try? FileManager.default.removeItem(at: url)
                #if os(iOS)
                Self.deactivateSession()
                #endif
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else { return false }
        guard recorder.record() else { return false }
        self.recorder = recorder
        fileURL = url
        seconds = 0
        isRecording = true
        Self.gestartete.add(self)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.isRecording else { return }
                self.seconds = self.recorder?.currentTime ?? 0
            }
        }
        return true
    }

    /// Stops and returns the file when it is long enough to be a real message; shorter taps are discarded.
    public func stop() -> (url: URL, duration: TimeInterval)? {
        guard let recorder, let fileURL else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        reset()
        #if os(iOS)
        defer { Self.deactivateSession() }
        #endif
        // The success path deliberately leaves the file in place: ownership transfers to the caller there.
        guard duration >= 0.6, FileManager.default.fileExists(atPath: fileURL.path) else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return (fileURL, duration)
    }

    /// Lab counter: a chat switch must cancel a running recording.
    public nonisolated(unsafe) static var abbrueche = 0

    public func cancel() {
        Self.abbrueche += 1
        recorder?.stop()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        reset()
        #if os(iOS)
        Self.deactivateSession()
        #endif
    }

    #if os(iOS)
    private static func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
    }

    private static func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    #endif

    private func reset() {
        ticker?.cancel()
        ticker = nil
        recorder = nil
        fileURL = nil
        isRecording = false
        seconds = 0
    }
}
