import AVFoundation
import Foundation

/// Measures the real output length of the playback graph at a speed, without a sound card.
/// The lab and the tests use the same `AVAudioUnitTimePitch` stage as live playback, so a pass here
/// means the chosen path really reaches 2.5× (AVAudioPlayer stops at 2.0) and also 0.5×.
nonisolated enum Sprachmessung {
    struct Ergebnis: Sendable {
        let gemessen: TimeInterval
        let erwartet: TimeInterval
        var abweichung: TimeInterval { gemessen - erwartet }
    }

    static func gemesseneDauer(datei url: URL, tempo: Double) throws -> Ergebnis {
        let datei = try AVAudioFile(forReading: url)
        let format = datei.processingFormat
        let gesamt = datei.length
        guard gesamt > 0, format.sampleRate > 0 else { throw AudioFehler(.dekodierung) }
        let stufe = Sprachtempo.gueltig(tempo)

        let engine = AVAudioEngine()
        let knoten = AVAudioPlayerNode()
        let tempoEinheit = AVAudioUnitTimePitch()
        engine.attach(knoten)
        engine.attach(tempoEinheit)
        engine.connect(knoten, to: tempoEinheit, format: format)
        engine.connect(tempoEinheit, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        tempoEinheit.pitch = 0
        tempoEinheit.rate = Float(stufe)
        defer {
            engine.stop()
            engine.disableManualRenderingMode()
        }

        knoten.scheduleSegment(datei, startingFrame: 0, frameCount: AVAudioFrameCount(gesamt), at: nil)
        try engine.start()
        knoten.play()

        let puffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                      frameCapacity: engine.manualRenderingMaximumFrameCount)
        guard let puffer else { throw AudioFehler(.wiedergabe) }
        let erwartet = Double(gesamt) / format.sampleRate / stufe
        // Enough headroom for the stage's tail; the silence behind it is not part of the measurement.
        let grenze = AVAudioFramePosition((erwartet + 3) * format.sampleRate)
        var gerendert: AVAudioFramePosition = 0
        var erster: AVAudioFramePosition?
        var letzter: AVAudioFramePosition = 0
        while gerendert < grenze {
            _ = try engine.renderOffline(4096, to: puffer)
            let rahmen = Int(puffer.frameLength)
            guard rahmen > 0 else { break }
            if let kanaele = puffer.floatChannelData {
                let kanal = kanaele[0]
                for index in 0 ..< rahmen where abs(kanal[index]) > 0.002 {
                    let position = gerendert + AVAudioFramePosition(index)
                    if erster == nil { erster = position }
                    letzter = position
                }
            }
            gerendert += AVAudioFramePosition(rahmen)
        }
        let start = erster.map { Double($0) / format.sampleRate } ?? 0
        return Ergebnis(gemessen: Double(letzter) / format.sampleRate - start, erwartet: erwartet)
    }
}
