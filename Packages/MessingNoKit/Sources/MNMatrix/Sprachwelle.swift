import AVFoundation

/// The waveform a voice message carries so other clients can draw it (MSC3245): `anzahl` values between 0 and 1.
public enum Sprachwelle {
    /// The count other clients expect (Element draws 100 bars).
    public static let anzahl = 100

    /// Peak per bucket, scaled so the loudest bucket is 1. Silence stays flat at 0. Empty input gives no waveform.
    public static func eimer(_ samples: [Float], anzahl: Int = Sprachwelle.anzahl) -> [Float] {
        guard !samples.isEmpty, anzahl > 0 else { return [] }
        var spitzen = [Float](repeating: 0, count: anzahl)
        for (index, wert) in samples.enumerated() {
            let eimer = min(anzahl - 1, index * anzahl / samples.count)
            spitzen[eimer] = max(spitzen[eimer], abs(wert))
        }
        guard let lauteste = spitzen.max(), lauteste > 0.0005 else { return [Float](repeating: 0, count: anzahl) }
        return spitzen.map { min(1, $0 / lauteste) }
    }

    /// Decodes the recorded file once. A file that cannot be read gives an empty waveform; the message then goes
    /// out without one instead of failing.
    public static func berechne(url: URL, anzahl: Int = Sprachwelle.anzahl) -> [Float] {
        guard let datei = try? AVAudioFile(forReading: url), datei.length > 0,
              let puffer = AVAudioPCMBuffer(pcmFormat: datei.processingFormat, frameCapacity: 16_384) else { return [] }
        let gesamt = Int(datei.length)
        var spitzen = [Float](repeating: 0, count: anzahl)
        var position = 0
        while position < gesamt {
            do { try datei.read(into: puffer, frameCount: 16_384) } catch { return [] }
            let laenge = Int(puffer.frameLength)
            guard laenge > 0, let kanal = puffer.floatChannelData?[0] else { break }
            for i in 0 ..< laenge {
                let eimer = min(anzahl - 1, (position + i) * anzahl / gesamt)
                spitzen[eimer] = max(spitzen[eimer], abs(kanal[i]))
            }
            position += laenge
        }
        guard let lauteste = spitzen.max(), lauteste > 0.0005 else { return [Float](repeating: 0, count: anzahl) }
        return spitzen.map { min(1, $0 / lauteste) }
    }
}
