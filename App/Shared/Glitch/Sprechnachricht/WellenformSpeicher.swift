import AVFoundation
import CryptoKit
import Foundation

/// Computes a waveform from the decrypted file when the event carries none (bridges usually leave it out).
/// The result stays in this device's cache; nothing is uploaded or written next to the message.
nonisolated enum WellenformBerechnung {
    /// Raw amplitudes 0…1024, the same range the event uses.
    static func ausDatei(_ url: URL, anzahl: Int = Sprachbalken.anzahl) async throws -> [UInt16] {
        let datei = try AVAudioFile(forReading: url)
        let format = datei.processingFormat
        let gesamt = datei.length
        guard gesamt > 0, format.sampleRate > 0 else { throw AudioFehler(.dekodierung) }

        let puffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)
        guard let puffer else { throw AudioFehler(.dekodierung) }

        var summen = [Double](repeating: 0, count: anzahl)
        var zaehler = [Int](repeating: 0, count: anzahl)
        var gelesen: AVAudioFramePosition = 0
        while gelesen < gesamt {
            try datei.read(into: puffer)
            let rahmen = Int(puffer.frameLength)
            guard rahmen > 0 else { break }
            guard let kanaele = puffer.floatChannelData else { break }
            let kanal = kanaele[0]
            for index in 0 ..< rahmen {
                let position = gelesen + AVAudioFramePosition(index)
                let balken = min(anzahl - 1, Int(position * AVAudioFramePosition(anzahl) / gesamt))
                let wert = Double(kanal[index])
                summen[balken] += wert * wert
                zaehler[balken] += 1
            }
            gelesen += AVAudioFramePosition(rahmen)
        }

        let mittel = (0 ..< anzahl).map { index in
            zaehler[index] > 0 ? sqrt(summen[index] / Double(zaehler[index])) : 0
        }
        let spitze = max(mittel.max() ?? 0, 0.000_001)
        return mittel.map { UInt16(min(1024, max(0, Int(($0 / spitze) * 1024)))) }
    }
}

/// Local waveform cache, keyed by the message's stable event id. A cache hit avoids downloading the
/// note again just to draw its bars.
nonisolated enum WellenformAblage {
    static func schluessel(id: String) -> String {
        let hash = SHA256.hash(data: Data(id.utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    static func ordner() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let ordner = caches.appendingPathComponent("PlingSource/Wellenformen", isDirectory: true)
        try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        return ordner
    }

    static func laden(id: String) -> [UInt16]? {
        guard let ordner = ordner() else { return nil }
        let datei = ordner.appendingPathComponent("\(schluessel(id: id)).json")
        guard let daten = try? Data(contentsOf: datei),
              let werte = try? JSONDecoder().decode([UInt16].self, from: daten) else { return nil }
        return werte
    }

    static func sichern(id: String, werte: [UInt16]) {
        guard let ordner = ordner() else { return }
        let datei = ordner.appendingPathComponent("\(schluessel(id: id)).json")
        guard let daten = try? JSONEncoder().encode(werte) else { return }
        try? daten.write(to: datei, options: .atomic)
    }

    /// Waveform for a note, from the event, the cache, or the file in that order.
    static func wellenform(id: String, ereignis: [UInt16]?, datei: URL?) async -> [UInt16]? {
        if let ereignis, !ereignis.isEmpty { return ereignis }
        if let zwischengespeichert = laden(id: id) { return zwischengespeichert }
        guard let datei else { return nil }
        guard let werte = try? await WellenformBerechnung.ausDatei(datei) else { return nil }
        sichern(id: id, werte: werte)
        return werte
    }
}
